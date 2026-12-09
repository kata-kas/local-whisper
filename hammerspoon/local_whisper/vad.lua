-- local_whisper.vad — energy-based voice activity detection and utterance
-- scheduling for streaming transcription (no Hammerspoon dependency).
-- Unit-tested in tests/lua/test_vad.lua.
--
-- A stream's audio is fed in as raw mono s16le bytes. Each frame's RMS level
-- is compared with an adaptive noise floor to mark speech; consecutive speech
-- forms an utterance. decide() turns the state into actions:
--   { kind = "live",   segId, startSec, endSec }  preview the open utterance
--   { kind = "commit", segId, startSec, endSec }  final transcription
--   { kind = "drop",   segId }                    utterance too short; discard
local M = {}

-- Default tuning (all seconds unless noted)
M.DEFAULTS = {
    SAMPLE_RATE = 16000,
    FRAME_SECONDS = 0.1,           -- energy-analysis frame
    LIVE_INTERVAL = 1.0,           -- min wall-clock seconds between live previews
    LIVE_MIN_NEW_AUDIO = 0.4,      -- min new audio before another preview
    SILENCE_COMMIT = 0.8,          -- pause that ends an utterance
    MAX_UTTERANCE = 20,            -- force-commit long monologues
    MIN_SPEECH = 0.3,              -- ignore blips shorter than this
    PAD_SECONDS = 0.3,             -- audio kept around speech edges
    SPEECH_MIN_DBFS = -50,         -- frames quieter than this are never speech
    SPEECH_ABOVE_FLOOR_DB = 10,    -- ...and must be this far above the noise floor
    FLOOR_RISE_DB = 0.02,          -- noise floor rise per frame (falls instantly)
}

-- Fill in derived values; unspecified keys take DEFAULTS.
function M.config(overrides)
    local cfg = {}
    for k, v in pairs(M.DEFAULTS) do cfg[k] = v end
    for k, v in pairs(overrides or {}) do cfg[k] = v end
    cfg.BYTES_PER_SEC = cfg.SAMPLE_RATE * 2
    cfg.FRAME_BYTES = math.floor(cfg.BYTES_PER_SEC * cfg.FRAME_SECONDS)
    return cfg
end

-- Initialise VAD fields on a stream table (other fields are left alone).
function M.init(st)
    st.readPos = 0             -- bytes analysed so far
    st.floorDb = -60           -- adaptive noise floor
    st.committedUntil = 0      -- audio before this is done
    st.segId = 0               -- increments per utterance
    st.segStart = nil          -- start of the open utterance incl. padding (nil = silence)
    st.speechFrom = 0          -- first speech frame of the open utterance
    st.lastSpeech = 0          -- end of the most recent speech frame
    st.lastLiveAt = -math.huge -- wall clock of the last live preview
    st.liveAudioEnd = 0        -- audio covered by the last live preview
    return st
end

-- RMS level of one s16le frame in dBFS (every 4th sample is plenty).
function M.frameDbfs(data)
    local sum, n = 0, 0
    for pos = 1, #data - 1, 8 do
        local v = string.unpack("<i2", data, pos)
        sum = sum + v * v
        n = n + 1
    end
    if n == 0 or sum == 0 then return -100 end
    return 20 * math.log(math.sqrt(sum / n) / 32768, 10)
end

-- Number of whole frames available beyond st.readPos in a file of `size` bytes.
function M.framesAvailable(st, size, cfg)
    return math.max(0, math.floor((size - st.readPos) / cfg.FRAME_BYTES))
end

-- Analyse `data`, which must start at byte st.readPos and contain whole frames.
function M.feed(st, data, cfg)
    local frames = math.floor(#data / cfg.FRAME_BYTES)
    for i = 0, frames - 1 do
        local frame = data:sub(i * cfg.FRAME_BYTES + 1, (i + 1) * cfg.FRAME_BYTES)
        local frameStart = st.readPos / cfg.BYTES_PER_SEC
        local frameEnd = frameStart + cfg.FRAME_SECONDS
        local db = M.frameDbfs(frame)
        local speech = db > math.max(cfg.SPEECH_MIN_DBFS, st.floorDb + cfg.SPEECH_ABOVE_FLOOR_DB)
        if db < st.floorDb then st.floorDb = math.max(db, -80)
        else st.floorDb = math.min(st.floorDb + cfg.FLOOR_RISE_DB, -20) end
        if speech then
            if not st.segStart then
                st.segId = st.segId + 1
                st.segStart = math.max(st.committedUntil, frameStart - cfg.PAD_SECONDS)
                st.speechFrom = frameStart
                st.liveAudioEnd = 0
            end
            st.lastSpeech = frameEnd
        end
        st.readPos = st.readPos + cfg.FRAME_BYTES
    end
end

-- Decide what to do with the open utterance. `wall` is the wall clock (for
-- pacing previews); `force` commits whatever is open (used at stop).
function M.decide(st, cfg, wall, force)
    local actions = {}
    local now = st.readPos / cfg.BYTES_PER_SEC
    if not st.segStart then
        st.committedUntil = math.max(st.committedUntil, now - cfg.PAD_SECONDS)
        return actions
    end
    local silentFor = now - st.lastSpeech
    local segLen = now - st.segStart
    local paused = silentFor >= cfg.SILENCE_COMMIT
    if force or paused or segLen >= cfg.MAX_UTTERANCE then
        local segEnd = paused and math.min(now, st.lastSpeech + cfg.PAD_SECONDS) or now
        if st.lastSpeech - st.speechFrom >= cfg.MIN_SPEECH then
            table.insert(actions, { kind = "commit", segId = st.segId, startSec = st.segStart, endSec = segEnd })
        else
            table.insert(actions, { kind = "drop", segId = st.segId })
        end
        st.committedUntil = segEnd
        if paused or force then
            st.segStart = nil
        else
            -- Monologue: continue with a fresh utterance right where we cut
            st.segId = st.segId + 1
            st.segStart = segEnd
            st.speechFrom = segEnd
            st.liveAudioEnd = 0
        end
        return actions
    end
    if wall - st.lastLiveAt >= cfg.LIVE_INTERVAL and now - st.liveAudioEnd >= cfg.LIVE_MIN_NEW_AUDIO
       and st.lastSpeech - st.speechFrom >= cfg.MIN_SPEECH then
        st.lastLiveAt = wall
        st.liveAudioEnd = now
        table.insert(actions, { kind = "live", segId = st.segId, startSec = st.segStart, endSec = now })
    end
    return actions
end

return M
