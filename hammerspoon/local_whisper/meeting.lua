-- local_whisper.meeting — meeting mode: streaming Me/Them transcription, notepad, save + summary
-- Part of local-whisper; loaded by ~/.hammerspoon/init.lua.
local lwText = require("local_whisper.text")
local lwVad = require("local_whisper.vad")
local lwWav = require("local_whisper.wav")
local llm = require("local_whisper.llm")
local notepad = require("local_whisper.notepad")
local audio = require("local_whisper.audio_route")
local C = require("local_whisper.config")
local getModelPath = C.getModelPath
local log = C.log
local HOME = C.HOME
local WHISPER_TMP = C.WHISPER_TMP
local CONFIG_DIR = C.CONFIG_DIR
local FFMPEG = C.FFMPEG
local MODELS_DIR = C.MODELS_DIR

local MEETINGS_DIR = CONFIG_DIR .. "/meetings"
-- Streaming transcription: the mic ("Me") and system audio ("Them": native
-- Core Audio tap on macOS 14.4+, BlackHole on older macOS) are recorded to separate PCM files and transcribed by a resident
-- whisper-server (model stays loaded). Each source is split into utterances
-- by energy-based voice activity detection: while someone talks, a grey
-- "live" line refreshes about every second; when they pause, the utterance
-- is transcribed once more and committed as a final, speaker-labelled line.
local MC = {
    SAMPLE_RATE = 16000,              -- 16 kHz, mono, s16le
    TICK_SECONDS = 0.25,              -- analysis/scheduling tick
    REQUEST_TIMEOUT = 30,             -- per-request watchdog (seconds)
    SERVER_START_TIMEOUT = 60,        -- model load timeout (seconds)
    ECHO_SIMILARITY = 0.6,            -- "Me" lines this similar to overlapping "Them" lines are echo
    SERVER_BIN = HOME .. "/whisper.cpp/build/bin/whisper-server",
    PREFERRED_MODEL = MODELS_DIR .. "/ggml-large-v3-turbo-q5_0.bin",
    SERVER_SOCKET = WHISPER_TMP .. "/whisper-server.sock",   -- private Unix socket, no network port
    SERVER_LOG = WHISPER_TMP .. "/whisper-server.log",
    CURL = "/usr/bin/curl",
}
MC.PCM_BYTES_PER_SEC = MC.SAMPLE_RATE * 2
-- Voice-activity tuning (see local_whisper/vad.lua for the knobs)
MC.VAD = lwVad.config({ SAMPLE_RATE = MC.SAMPLE_RATE })
local meetingRecording = false
local meetingStartTime = nil
local startMeeting, stopMeeting
local meetingChunkDir = WHISPER_TMP .. "/meeting_chunks"
local meetingTranscript = {}       -- committed lines: { id, speaker, time, startSec, endSec, text }
local meetingControlTimer = nil
-- Streaming runtime state
local ms = {
    streams = {},       -- per-source capture + VAD state (see newMeetingStream)
    queue = {},         -- pending whisper requests (commits before lives)
    inFlight = nil,     -- the request currently at the server
    serverTask = nil,
    serverReady = false,
    tickTimer = nil,
    requestSeq = 0,
    lineSeq = 0,
}
local meetingStopFlushed = false
local meetingStopping = false
local meetingSavingOutput = false
-- Strong refs to in-flight hs.task objects so they can't be garbage-collected
-- before their callbacks fire. Hammerspoon's hs.task wraps a Lua userdata
-- whose __gc tears down the callback; without this table, locals in the
-- request closures may be reaped between spawn and completion and silently
-- drop the callback. Keyed by an opaque token; cleared in callback.
local meetingActiveTasks = {}
local meetingActiveTasksSeq = 0
local saveMeetingOutput
local stopMeetingServer

local function pollMeetingControls()
    if not meetingRecording or meetingStopping then return end
    notepad.checkStopRequested(function() stopMeeting() end)
end

local function maybeFinalizeMeetingSave()
    if not meetingStopping or meetingSavingOutput or not meetingStopFlushed then return end
    if #ms.queue > 0 or ms.inFlight then return end
    meetingSavingOutput = true
    notepad.setStatus("Saving meeting notes...")
    notepad.getNotes(function(notes)
        saveMeetingOutput(notes, function(filepath)
            meetingStopping = false
            if meetingControlTimer then meetingControlTimer:stop(); meetingControlTimer = nil end
            audio.restorePriorOutput()
            stopMeetingServer()
            notepad.setSaved()
            updateMenuBar()
            hs.notify.new({
                title = "Meeting notes saved",
                informativeText = filepath,
            }):send()
        end)
    end)
end

--------------------------------------------------------------------------------
-- Streaming transcription engine
--------------------------------------------------------------------------------

-- Only these escape the engine's do-block
local newMeetingStream, meetingTick, flushMeetingStreams, startMeetingCapture, stopMeetingCapture, startMeetingServer

do
local function fmtMeetingTime(sec)
    sec = math.max(0, math.floor(sec))
    return string.format("%d:%02d", math.floor(sec / 60), sec % 60)
end

newMeetingStream = function(key, speaker, device)
    return lwVad.init({
        key = key,                 -- "me" / "them" (file names)
        speaker = speaker,         -- "Me" / "Them" (labels)
        device = device,           -- "system" (native tap) or an avfoundation device, e.g. ":BlackHole 2ch"
        pcm = meetingChunkDir .. "/" .. key .. ".pcm",
        ffmpeg = nil,
        liveSegId = nil,           -- utterance the on-screen live line belongs to
        lastCommitted = "",        -- previous final text (whisper prompt context)
        offset = nil,              -- seconds this stream started after the meeting (capture start-up delay)
    })
end

-- Read newly recorded audio and update the utterance state for one stream.
local function analyzeMeetingStream(st)
    local attr = hs.fs.attributes(st.pcm)
    if not attr then return end
    -- Devices start capturing at different moments (BlackHole can lag the mic
    -- by seconds); measure it once so both streams share one meeting clock.
    if not st.offset and attr.size > 0 then
        local elapsed = hs.timer.secondsSinceEpoch() - (meetingStartTime or 0)
        st.offset = math.max(0, elapsed - attr.size / MC.PCM_BYTES_PER_SEC)
        log(string.format("meeting: %s stream started %.2fs after meeting start", st.key, st.offset))
    end
    local frames = lwVad.framesAvailable(st, attr.size, MC.VAD)
    if frames <= 0 then return end
    local f = io.open(st.pcm, "rb")
    if not f then return end
    f:seek("set", st.readPos)
    local data = f:read(frames * MC.VAD.FRAME_BYTES) or ""
    f:close()
    -- Any non-zero byte means real audio arrived (a refused System Audio
    -- Recording permission yields pure digital silence)
    if not st.heardSignal and data:find("[^%z]") then st.heardSignal = true end
    lwVad.feed(st, data:sub(1, math.floor(#data / MC.VAD.FRAME_BYTES) * MC.VAD.FRAME_BYTES), MC.VAD)
end

-- Write [startSec, endSec) of a stream's PCM as a 16 kHz mono WAV file.
local function writeMeetingWav(st, startSec, endSec, path)
    local startByte, endByte = lwWav.byteRange(startSec, endSec, MC.SAMPLE_RATE)
    if not startByte then return false end
    local f = io.open(st.pcm, "rb")
    if not f then return false end
    f:seek("set", startByte)
    local data = f:read(endByte - startByte) or ""
    f:close()
    if #data % 2 == 1 then data = data:sub(1, -2) end
    if #data < 2 then return false end
    local out = io.open(path, "wb")
    if not out then return false end
    out:write(lwWav.header(#data, MC.SAMPLE_RATE), data)
    out:close()
    return true
end

-- With speakers instead of headphones the mic hears the call too. Drop a
-- "Me" line when it overlaps in time with a near-identical "Them" line.
local function isEchoPair(meLine, themLine)
    if meLine.endSec < themLine.startSec - 2 or meLine.startSec > themLine.endSec + 2 then return false end
    return lwText.wordOverlap(meLine.text, themLine.text) >= MC.ECHO_SIMILARITY
end

local function addMeetingLine(st, startSec, endSec, text)
    -- Stream-relative seconds -> shared meeting clock
    startSec = startSec + (st.offset or 0)
    endSec = endSec + (st.offset or 0)
    local line = { speaker = st.speaker, startSec = startSec, endSec = endSec,
        time = fmtMeetingTime(startSec), text = text }
    for i = #meetingTranscript, 1, -1 do
        local other = meetingTranscript[i]
        if other.speaker ~= line.speaker then
            local me = line.speaker == "Me" and line or other
            local them = line.speaker == "Me" and other or line
            if isEchoPair(me, them) then
                if me == line then
                    log("meeting: dropped echo (Me ≈ Them): " .. text:sub(1, 60))
                    return
                end
                log("meeting: removed earlier echo (Me ≈ Them): " .. other.text:sub(1, 60))
                table.remove(meetingTranscript, i)
                notepad.removeLine(other.id)
            end
        end
    end
    ms.lineSeq = ms.lineSeq + 1
    line.id = ms.lineSeq
    table.insert(meetingTranscript, line)
    notepad.commitLine(line)
    log(string.format("meeting: %s [%s] %d chars", line.speaker, line.time, #text))
end

local pumpMeetingQueue  -- forward decl

-- Commits jump ahead of live previews; at most one live request per speaker.
local function enqueueMeetingRequest(req)
    for i = #ms.queue, 1, -1 do
        local q = ms.queue[i]
        if q.kind == "live" and q.stream == req.stream then table.remove(ms.queue, i) end
    end
    if req.kind == "commit" then
        local pos = #ms.queue + 1
        for i, q in ipairs(ms.queue) do
            if q.kind == "live" then pos = i; break end
        end
        table.insert(ms.queue, pos, req)
    else
        table.insert(ms.queue, req)
    end
end

local function finishMeetingRequest(req, text)
    local st = req.stream
    if req.kind == "live" then
        -- Only show it if that utterance is still the open one
        if text ~= "" and st.segStart and st.segId == req.segId then
            st.liveSegId = req.segId
            notepad.setLive(st.speaker, text)
        end
    else
        if text ~= "" then
            addMeetingLine(st, req.startSec, req.endSec, text)
            st.lastCommitted = text
        end
        if st.liveSegId == req.segId then
            st.liveSegId = nil
            notepad.setLive(st.speaker, "")
        end
    end
end

local function runMeetingRequest(req)
    ms.requestSeq = ms.requestSeq + 1
    local seq = ms.requestSeq
    local wavPath = string.format("%s/%s_%s_%d.wav", meetingChunkDir, req.stream.key, req.kind, seq)
    if not writeMeetingWav(req.stream, req.startSec, req.endSec, wavPath) then
        ms.inFlight = nil
        return false
    end
    ms.inFlight = req
    local args = {
        "-s", "--max-time", tostring(MC.REQUEST_TIMEOUT),
        "--unix-socket", MC.SERVER_SOCKET, "http://localhost/inference",
        "-F", "file=@" .. wavPath,
        "--form-string", "response_format=json",
        "--form-string", "temperature=0",
        "--form-string", "suppress_nst=true",
    }
    if req.kind == "live" then
        -- Previews: no temperature fallback, keep them quick
        table.insert(args, "--form-string"); table.insert(args, "temperature_inc=0")
    end
    local prompt = req.stream.lastCommitted
    if prompt ~= "" then
        table.insert(args, "--form-string"); table.insert(args, "prompt=" .. prompt:sub(-200))
    end
    meetingActiveTasksSeq = meetingActiveTasksSeq + 1
    local token = "req_" .. meetingActiveTasksSeq
    local done = false
    local function complete(text)
        if done then return end
        done = true
        meetingActiveTasks[token] = nil
        os.remove(wavPath)
        ms.inFlight = nil
        local ok, err = pcall(finishMeetingRequest, req, text)
        if not ok then log("meeting: request handler error: " .. tostring(err)) end
        maybeFinalizeMeetingSave()
        pumpMeetingQueue()
    end
    local task = hs.task.new(MC.CURL, function(code, stdout, stderr)
        local text = ""
        if code == 0 and stdout and #stdout > 0 then
            local ok, result = pcall(hs.json.decode, stdout)
            if ok and type(result) == "table" and type(result.text) == "string" then
                text = lwText.cleanWhisper(result.text)
            else
                log("meeting: unexpected server response: " .. stdout:sub(1, 120))
            end
        else
            log(string.format("meeting: %s request failed (curl exit %s)", req.kind, tostring(code)))
        end
        complete(text)
    end, args)
    task:setEnvironment({ HOME = HOME, PATH = "/usr/bin:/bin" })
    meetingActiveTasks[token] = task
    if not task:start() then
        log("meeting: curl failed to start")
        complete("")
        return true
    end
    return true
end

pumpMeetingQueue = function()
    if ms.inFlight or not ms.serverReady then return end
    while #ms.queue > 0 do
        local req = table.remove(ms.queue, 1)
        if runMeetingRequest(req) then return end
    end
    maybeFinalizeMeetingSave()
end

-- Turn the stream's VAD decisions into whisper requests / live-line updates.
local function scheduleMeetingStream(st, force)
    for _, action in ipairs(lwVad.decide(st, MC.VAD, hs.timer.secondsSinceEpoch(), force)) do
        if action.kind == "drop" then
            if st.liveSegId == action.segId then
                st.liveSegId = nil
                notepad.setLive(st.speaker, "")
            end
        else
            enqueueMeetingRequest({ kind = action.kind, stream = st, segId = action.segId,
                startSec = action.startSec, endSec = action.endSec })
        end
    end
end

meetingTick = function()
    for _, st in ipairs(ms.streams) do
        local ok, err = pcall(function()
            analyzeMeetingStream(st)
            if meetingRecording then scheduleMeetingStream(st, false) end
        end)
        if not ok then log("meeting: stream " .. st.key .. " error: " .. tostring(err)) end
    end
    pumpMeetingQueue()
end

-- Stop-time flush: analyse the tail and commit whatever is still open.
flushMeetingStreams = function()
    if meetingStopFlushed then return end
    for _, st in ipairs(ms.streams) do
        pcall(function()
            analyzeMeetingStream(st)
            scheduleMeetingStream(st, true)
        end)
    end
    meetingStopFlushed = true
    pumpMeetingQueue()
end

startMeetingCapture = function(st)
    if st.device == "system" then
        -- Native system-audio capture writes the same 16 kHz mono s16le PCM
        st.ffmpeg = hs.task.new(audio.SYSTEM_AUDIO_BIN, function(code, _, stderr)
            log("meeting: system-audio-capture (" .. st.key .. ") exited " .. tostring(code))
            if code ~= 0 and stderr and stderr ~= "" then log("meeting: " .. stderr:gsub("%s+$", "")) end
        end, { st.pcm })
        st.ffmpeg:setEnvironment({ HOME = HOME, PATH = "/usr/bin:/bin" })
        if not st.ffmpeg:start() then log("meeting: system-audio-capture failed to start") end
        return
    end
    local args = { "-y", "-hide_banner", "-loglevel", "error",
        "-f", "avfoundation", "-i", st.device,
        "-ac", "1", "-ar", tostring(MC.SAMPLE_RATE),
        "-flush_packets", "1", "-f", "s16le", st.pcm }
    st.ffmpeg = hs.task.new(FFMPEG, function(code)
        log("meeting: ffmpeg (" .. st.key .. ") exited " .. tostring(code))
    end, args)
    st.ffmpeg:setEnvironment({ HOME = HOME, PATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" })
    if not st.ffmpeg:start() then log("meeting: ffmpeg (" .. st.key .. ") failed to start") end
end

stopMeetingCapture = function()
    for _, st in ipairs(ms.streams) do
        if st.ffmpeg and st.ffmpeg:isRunning() then st.ffmpeg:interrupt() end
        st.ffmpeg = nil
    end
end

-- Resident whisper-server on a private Unix socket (no network port).
startMeetingServer = function()
    ms.serverReady = false
    -- Clean up a server left over from a crashed session
    os.execute("/usr/bin/pkill -f " .. "'" .. MC.SERVER_SOCKET:gsub("'", "'\\''") .. "' >/dev/null 2>&1")
    os.remove(MC.SERVER_SOCKET)
    if not hs.fs.attributes(MC.SERVER_BIN) then
        log("meeting: whisper-server not found at " .. MC.SERVER_BIN)
        notepad.setStatus("whisper-server not found — rebuild whisper.cpp (see README)")
        return
    end
    local model = hs.fs.attributes(MC.PREFERRED_MODEL) and MC.PREFERRED_MODEL or getModelPath()
    local function shquote(v) return "'" .. tostring(v):gsub("'", "'\\''") .. "'" end
    local cmd = "exec " .. shquote(MC.SERVER_BIN)
        .. " -m " .. shquote(model)
        .. " --host " .. shquote(MC.SERVER_SOCKET)
        .. " -t 4 -l auto -nt"
        .. " >" .. shquote(MC.SERVER_LOG) .. " 2>&1"
    ms.serverTask = hs.task.new("/bin/sh", function(code)
        log("meeting: whisper-server exited " .. tostring(code))
        ms.serverReady = false
    end, { "-c", cmd })
    ms.serverTask:setEnvironment({ HOME = HOME, PATH = "/usr/bin:/bin" })
    ms.serverTask:start()
    log("meeting: starting whisper-server with " .. model:match("[^/]+$"))
    local started = hs.timer.secondsSinceEpoch()
    local waiter
    waiter = hs.timer.doEvery(0.25, function()
        if not ms.serverTask then waiter:stop(); return end
        if hs.fs.attributes(MC.SERVER_SOCKET) then
            waiter:stop()
            ms.serverReady = true
            log(string.format("meeting: whisper-server ready in %.1fs", hs.timer.secondsSinceEpoch() - started))
            notepad.setStatus("Live — Me: microphone · Them: call audio")
            pumpMeetingQueue()
        elseif not ms.serverTask:isRunning()
            or hs.timer.secondsSinceEpoch() - started > MC.SERVER_START_TIMEOUT then
            waiter:stop()
            log("meeting: whisper-server failed to start (see " .. MC.SERVER_LOG .. ")")
            notepad.setStatus("Transcription model failed to load — see whisper-server.log")
        end
    end)
end

stopMeetingServer = function()
    ms.serverReady = false
    if ms.serverTask and ms.serverTask:isRunning() then ms.serverTask:terminate() end
    ms.serverTask = nil
    os.remove(MC.SERVER_SOCKET)
end
end -- streaming engine

-- Save meeting output as markdown
saveMeetingOutput = function(notes, callback)
    os.execute("mkdir -p '" .. MEETINGS_DIR .. "'")
    local filename = os.date("%Y-%m-%d-%H%M") .. ".md"
    local filepath = MEETINGS_DIR .. "/" .. filename

    -- Build transcript text
    local lines = {}
    for _, line in ipairs(meetingTranscript) do table.insert(lines, line) end
    table.sort(lines, function(x, y) return x.startSec < y.startSec end)
    local parts = {}
    for _, line in ipairs(lines) do
        table.insert(parts, "[" .. line.time .. "] **" .. line.speaker .. ":** " .. line.text .. "\n\n")
    end
    local transcriptText = table.concat(parts)

    -- Build the markdown (summary section added when one was generated)
    local function buildMarkdown(summary)
        local out = "# Meeting Notes — " .. os.date("%Y-%m-%d %H:%M") .. "\n\n"
        if summary then
            out = out .. "## Summary\n\n" .. summary .. "\n\n"
        end
        if notes and notes:gsub("%s+", "") ~= "" then
            out = out .. "## My Notes\n\n" .. notes .. "\n\n"
        end
        if transcriptText ~= "" then
            out = out .. (summary and "## Full Transcript\n\n" or "## Transcript\n\n") .. transcriptText
        end
        return out
    end

    -- Save regardless of summary success; guarded so it runs exactly once
    local saved = false
    local function finish(summary)
        if saved then return end
        saved = true
        if summary then
            summary = summary:gsub("^%s+", ""):gsub("%s+$", "")
            if summary == "" then summary = nil end
        end
        if summary then log("meeting: summary generated (" .. #summary .. " chars)") end
        local fout = io.open(filepath, "w")
        if fout then fout:write(buildMarkdown(summary)); fout:close() end
        log("meeting: saved to " .. filepath)
        notepad.setStatus("Saved to " .. filepath)
        callback(filepath)
    end

    llm.summarize(transcriptText, notepad.setStatus, finish)
end

-- Start meeting recording
startMeeting = function()
    if meetingRecording then return end
    local native = audio.hasNativeCapture()
    if not native and not audio.hasBlackHole() then
        audio.showBlackHoleSetup()
        return
    end

    meetingRecording = true
    meetingStartTime = hs.timer.secondsSinceEpoch()
    meetingTranscript = {}
    ms.queue = {}
    ms.inFlight = nil
    ms.requestSeq = 0
    ms.lineSeq = 0
    meetingStopFlushed = false
    meetingStopping = false
    meetingSavingOutput = false

    os.execute("rm -rf '" .. meetingChunkDir .. "'")
    os.execute("mkdir -p '" .. meetingChunkDir .. "' && chmod 700 '" .. meetingChunkDir .. "'")

    log("meeting: start")

    -- Fallback path only: route system audio through the aggregate so
    -- BlackHole receives it. Native capture leaves the output device alone.
    if not native then audio.switchToAggregateOutput() end

    notepad.show()
    startMeetingServer()

    -- Separate streams: call audio = "Them", microphone = "Me"
    local callSource = native and "system" or (audio.getBlackHoleDevice() or ":BlackHole 2ch")
    ms.streams = { newMeetingStream("them", "Them", callSource) }
    local micDev = hs.audiodevice.defaultInputDevice()
    local micName = micDev and micDev:name() or nil
    if micName and micName ~= "BlackHole 2ch" then
        table.insert(ms.streams, 1, newMeetingStream("me", "Me", ":" .. micName))
        log("meeting: capturing call audio via " .. (native and "native tap" or "BlackHole")
            .. " (Them) + mic '" .. micName .. "' (Me)")
    else
        log("meeting: capturing call audio only (no usable default input device)")
    end
    for _, st in ipairs(ms.streams) do startMeetingCapture(st) end

    ms.tickTimer = hs.timer.doEvery(MC.TICK_SECONDS, meetingTick)
    if meetingControlTimer then meetingControlTimer:stop(); meetingControlTimer = nil end
    meetingControlTimer = hs.timer.doEvery(0.5, pollMeetingControls)

    updateMenuBar()
    hs.notify.new({ title = "local-whisper", informativeText = "Meeting recording started" }):send()
end

-- Stop meeting recording
stopMeeting = function()
    if not meetingRecording then return end
    meetingRecording = false
    log("meeting: stop")

    -- Native capture that never delivered a single non-zero sample over a
    -- real meeting almost certainly lacks the System Audio Recording permission
    local duration = hs.timer.secondsSinceEpoch() - (meetingStartTime or 0)
    for _, st in ipairs(ms.streams) do
        if st.device == "system" and not st.heardSignal and duration > 30 then
            log("meeting: native call-audio capture received only silence — permission missing?")
            hs.notify.new({ title = "local-whisper: no call audio",
                informativeText = "Nothing was captured from your Mac's audio. Allow \"local-whisper system audio\" in "
                    .. "System Settings › Privacy & Security › Screen & System Audio Recording, "
                    .. "or write 'blackhole' to ~/.local-whisper/call_audio to use BlackHole." }):send()
        end
    end

    stopMeetingCapture()
    if meetingControlTimer then meetingControlTimer:stop(); meetingControlTimer = nil end
    meetingStopping = true
    notepad.setStopping()
    notepad.setStatus("Finishing transcription...")

    -- Give ffmpeg a moment to flush, then commit whatever is still open
    hs.timer.doAfter(0.6, function()
        if ms.tickTimer then ms.tickTimer:stop(); ms.tickTimer = nil end
        flushMeetingStreams()
        maybeFinalizeMeetingSave()
    end)

    updateMenuBar()
end

local M = {}

-- Global state-dump callable from outside Hammerspoon via:
--   /Applications/Hammerspoon.app/Contents/Frameworks/hs/hs -c "meetingDoctor()"
-- Used by tools/meeting-doctor.sh. Prints a one-shot snapshot of meeting
-- state — exactly what's needed to debug a stuck meeting without poking
-- around init.lua internals.
function M.doctor()
    local lines = {}
    local function add(k, v) table.insert(lines, k .. "=" .. tostring(v)) end
    add("meetingRecording", meetingRecording)
    add("meetingStopping", meetingStopping)
    add("meetingSavingOutput", meetingSavingOutput)
    add("meetingStopFlushed", meetingStopFlushed)
    add("serverReady", ms.serverReady)
    add("serverRunning", ms.serverTask and ms.serverTask:isRunning() or false)
    add("queueLen", #ms.queue)
    add("inFlight", ms.inFlight and (ms.inFlight.kind .. ":" .. ms.inFlight.stream.key) or "<none>")
    add("committedLines", #meetingTranscript)
    add("meetingPriorOutputUID", audio.priorOutputUID() or "<nil>")
    for _, st in ipairs(ms.streams) do
        local attr = hs.fs.attributes(st.pcm)
        add(st.key .. ".ffmpegRunning", st.ffmpeg and st.ffmpeg:isRunning() or false)
        add(st.key .. ".recordedSec", string.format("%.1f", (attr and attr.size or 0) / MC.PCM_BYTES_PER_SEC))
        add(st.key .. ".analysedSec", string.format("%.1f", st.readPos / MC.PCM_BYTES_PER_SEC))
        add(st.key .. ".noiseFloorDb", string.format("%.1f", st.floorDb))
        add(st.key .. ".inUtterance", st.segStart ~= nil)
    end
    local active = 0
    for _ in pairs(meetingActiveTasks) do active = active + 1 end
    add("meetingActiveTasks", active)
    return table.concat(lines, "\n")
end

M.start = function() startMeeting() end
M.stop = function() stopMeeting() end
M.isRecording = function() return meetingRecording end
M.startTime = function() return meetingStartTime end

-- Hammerspoon shutdown / reload mid-meeting: stop the server and capture,
-- and give the user their audio output back.
function M.shutdown()
    stopMeetingServer()
    if meetingRecording or meetingStopping then
        stopMeetingCapture()
        audio.restorePriorOutput()
    end
end

return M
