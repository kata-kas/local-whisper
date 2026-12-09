-- local_whisper.audio_route — BlackHole + aggregate output routing for meeting mode
-- Part of local-whisper; loaded by ~/.hammerspoon/init.lua.
local C = require("local_whisper.config")
local log = C.log
local CONFIG_DIR = C.CONFIG_DIR

local M = {}

local MEETING_HELPER_BIN = CONFIG_DIR .. "/bin/aggregate-audio"
-- Native system-audio capture (Core Audio process tap; tools/system-audio-capture.swift)
local SYSTEM_AUDIO_BIN = CONFIG_DIR .. "/bin/system-audio-capture"
local meetingPriorOutputUID = nil

-- Run the aggregate-audio helper synchronously; returns (stdout, exitCode).
local function runAudioHelper(...)
    if not hs.fs.attributes(MEETING_HELPER_BIN) then return nil, -1 end
    local args = { ... }
    local quoted = {}
    for _, a in ipairs(args) do table.insert(quoted, "'" .. tostring(a):gsub("'", "'\\''") .. "'") end
    local cmd = "'" .. MEETING_HELPER_BIN .. "' " .. table.concat(quoted, " ")
    local out, ok, _, code = hs.execute(cmd)
    if out then out = out:gsub("%s+$", "") end
    if ok then return out, 0 end
    return out, code or -1
end

-- Native capture: helper built by install.sh and macOS 14.4+ (process taps).
-- Preferred: no virtual driver and the user's output device is left alone.
local CALL_AUDIO_FILE = CONFIG_DIR .. "/call_audio"  -- "blackhole" forces the fallback
local function hasNativeCapture()
    if not hs.fs.attributes(SYSTEM_AUDIO_BIN) then return false end
    if C.readFile(CALL_AUDIO_FILE):gsub("%s+", "") == "blackhole" then return false end
    local v = hs.host.operatingSystemVersion()
    return v.major > 14 or (v.major == 14 and v.minor >= 4)
end

-- Fallback (older macOS): BlackHole + aggregate output helper in place.
local function hasBlackHole()
    if not hs.audiodevice.findInputByName("BlackHole 2ch") then return false end
    if not hs.fs.attributes(MEETING_HELPER_BIN) then return false end
    return true
end

-- Get BlackHole device string for ffmpeg (audio-only via avfoundation)
local function getBlackHoleDevice()
    local devices = hs.audiodevice.allInputDevices()
    for _, dev in ipairs(devices) do
        if dev:name() == "BlackHole 2ch" then
            return ":BlackHole 2ch"
        end
    end
    return nil
end

-- Show setup instructions when meeting mode wasn't enabled at install time.
local function showBlackHoleSetup()
    local msg = "Meeting mode is disabled.\n\n"
        .. "To enable it, re-run the installer and answer 'y' when asked\n"
        .. "about meeting recording mode:\n\n"
        .. "  cd <your local-whisper clone> && ./install.sh\n\n"
        .. "On macOS 14.4+ it builds a small helper that captures call audio\n"
        .. "natively. On older macOS it installs the BlackHole 2ch driver and\n"
        .. "sets up a Multi-Output Device automatically.\n\n"
        .. "No manual Audio MIDI Setup steps required."
    hs.dialog.blockAlert("Meeting Mode Setup", msg, "OK")
end

-- Pick a sensible audible fallback output (anything that's not the
-- aggregate and not BlackHole). Used when the user is stranded on the
-- aggregate (e.g., a previous meeting got stuck and didn't restore).
local function pickFallbackOutput()
    local out, code = runAudioHelper("list")
    if code ~= 0 or not out then return nil end
    for line in out:gmatch("[^\n]+") do
        local uid, name = line:match("^([^\t]+)\t(.+)$")
        if uid and name
           and uid ~= "com.local-whisper.aggregate-output"
           and not name:find("BlackHole") then
            return uid
        end
    end
    return nil
end

-- Switch system default output to a freshly-built aggregate so audio
-- flows to both the user's current speakers and BlackHole. Always
-- recreates the aggregate so it tracks the user's current audible
-- device (handles disconnected monitors, headphones plugged in mid-day,
-- etc.). Saves the previous default for restoration on stopMeeting.
local function switchToAggregateOutput()
    local prior, code = runAudioHelper("default-uid")
    if code ~= 0 or not prior or prior == "" then
        log("meeting: cannot read system default output")
        return false
    end

    -- If the user is already stranded on our aggregate (previous meeting
    -- failed to restore), pick a fallback as the audible side first so
    -- the recreated aggregate has a real audible sub-device.
    if prior == "com.local-whisper.aggregate-output" then
        local fallback = pickFallbackOutput()
        if not fallback then
            log("meeting: stranded on aggregate, no audible fallback available")
            return false
        end
        log("meeting: stranded on aggregate, falling back to " .. fallback)
        runAudioHelper("set-default", fallback)
        prior = fallback
    end

    -- Tear down the old aggregate and rebuild against current default.
    local aggUid, aggCode = runAudioHelper("recreate")
    if aggCode ~= 0 or not aggUid or aggUid == "" then
        log("meeting: aggregate recreate failed (helper missing or BlackHole gone)")
        return false
    end

    meetingPriorOutputUID = prior
    local _, setCode = runAudioHelper("set-default", aggUid)
    if setCode ~= 0 then
        log("meeting: failed to switch system output to aggregate")
        meetingPriorOutputUID = nil
        return false
    end
    log("meeting: rebuilt aggregate, switched system output to it (was " .. prior .. ")")
    return true
end

-- On Hammerspoon load, if we boot with system default already on the
-- aggregate, a previous meeting got stuck and never restored. Drop us
-- onto a sensible fallback so the user has audible sound at startup.
local function recoverIfStrandedOnAggregate()
    if not hs.fs.attributes(MEETING_HELPER_BIN) then return end
    local prior = runAudioHelper("default-uid")
    if prior ~= "com.local-whisper.aggregate-output" then return end
    local fallback = pickFallbackOutput()
    if fallback then
        runAudioHelper("set-default", fallback)
        log("meeting: startup recovery — switched stranded output to " .. fallback)
    end
end

-- Restore the system default output saved by switchToAggregateOutput.
local function restorePriorOutput()
    if not meetingPriorOutputUID then return end
    local prior = meetingPriorOutputUID
    meetingPriorOutputUID = nil
    local _, code = runAudioHelper("set-default", prior)
    if code == 0 then
        log("meeting: restored system output to " .. prior)
    else
        log("meeting: failed to restore system output to " .. prior)
    end
end

M.hasBlackHole = hasBlackHole
M.hasNativeCapture = hasNativeCapture
M.SYSTEM_AUDIO_BIN = SYSTEM_AUDIO_BIN
M.getBlackHoleDevice = getBlackHoleDevice
M.showBlackHoleSetup = showBlackHoleSetup
M.switchToAggregateOutput = switchToAggregateOutput
M.recoverIfStrandedOnAggregate = recoverIfStrandedOnAggregate
M.restorePriorOutput = restorePriorOutput
M.priorOutputUID = function() return meetingPriorOutputUID end

return M
