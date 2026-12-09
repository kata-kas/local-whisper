-- init.lua — local-whisper: Hammerspoon-only dictation
-- Hold a modifier key → record → transcribe → insert at cursor
-- No Karabiner needed. Just Hammerspoon + ffmpeg + whisper.cpp
--
-- This file only wires things together. The code lives in
-- ~/.hammerspoon/local_whisper/ (hammerspoon/local_whisper/ in the repo):
--   config     paths, settings files, utilities
--   dictation  hold-to-talk recording → transcription → insertion
--   overlay    floating dictation overlay
--   actions    user voice-command hooks (local_whisper_actions.lua)
--   llm        Ollama refine + meeting summaries (Ollama / Claude CLI)
--   menubar    menu bar icon and menu
--   meeting    meeting mode (streaming Me/Them transcription)
--   notepad    meeting notepad window
--   audio_route BlackHole + aggregate output switching
--   text, vad, wav  pure logic, unit-tested in tests/lua

require("hs.ipc")

local C = require("local_whisper.config")

--------------------------------------------------------------------------------
-- Trigger key mapping
--------------------------------------------------------------------------------

local TRIGGER_MASKS = {
    rightAlt  = hs.eventtap.event.rawFlagMasks["deviceRightAlternate"],
    rightCmd  = hs.eventtap.event.rawFlagMasks["deviceRightCommand"],
    rightCtrl = hs.eventtap.event.rawFlagMasks["deviceRightControl"],
}

local triggerMask = TRIGGER_MASKS[C.TRIGGER_KEY]
if not triggerMask then
    hs.notify.new({ title = "local-whisper", informativeText = "ERROR: Invalid C.TRIGGER_KEY: " .. C.TRIGGER_KEY }):send()
    return
end

local overlay = require("local_whisper.overlay")
local dictation = require("local_whisper.dictation")
local actions = require("local_whisper.actions")
local meeting = require("local_whisper.meeting")
local audio = require("local_whisper.audio_route")
local menubar = require("local_whisper.menubar")

overlay.setup({ isRecording = dictation.isRecording, emergencyStop = dictation.emergencyStop })

-- Globals: callable from modules (menu refresh) and via `hs -c` / hotkeys
function updateMenuBar() menubar.update() end
function emergencyStop() dictation.emergencyStop() end

--------------------------------------------------------------------------------
-- Key detection (replaces Karabiner)
--------------------------------------------------------------------------------

-- Map trigger key to generic modifier name for polling
local GENERIC_MOD = { rightAlt = "alt", rightCmd = "cmd", rightCtrl = "ctrl" }
local genericMod = GENERIC_MOD[C.TRIGGER_KEY]

local releasePoller = nil

-- Global so we can inspect state via hs -c
_whisper = { modTap = nil, recording = false }

local modTap = hs.eventtap.new({ hs.eventtap.event.types.flagsChanged }, function(event)
    -- Wrap in pcall so errors don't kill the eventtap
    local ok, err = pcall(function()
        local rawFlags = event:rawFlags()
        local triggered = (rawFlags & triggerMask) > 0

        if triggered and not dictation.isRecording() then
            dictation.start()
            -- Poll for release since flagsChanged doesn't fire on key-up
            if releasePoller then releasePoller:stop() end
            releasePoller = hs.timer.doEvery(0.1, function()
                local mods = hs.eventtap.checkKeyboardModifiers()
                if not mods[genericMod] then
                    releasePoller:stop()
                    releasePoller = nil
                    dictation.stop()
                end
            end)
        elseif not triggered and dictation.isRecording() then
            if releasePoller then releasePoller:stop(); releasePoller = nil end
            dictation.stop()
        end
    end)
    if not ok then C.log("eventtap error: " .. tostring(err)) end

    return false
end)
modTap:start()
_whisper.modTap = modTap

-- Re-enable eventtap if it gets disabled (e.g. by secure input)
hs.timer.doEvery(5, function()
    if not modTap:isEnabled() then
        C.log("eventtap was disabled, re-enabling")
        modTap:start()
    end
end)

--------------------------------------------------------------------------------
-- Startup
--------------------------------------------------------------------------------

-- Request mic permission (child processes via hs.task inherit it)
if type(hs.microphoneState) == "function" and not hs.microphoneState() then
    C.log("requesting microphone permission")
    hs.microphoneState(true)
end

-- If a previous Hammerspoon session left us stranded on the meeting
-- aggregate (e.g., the meeting got stuck and never restored), drop us
-- onto an audible fallback so the user has sound at startup.
audio.recoverIfStrandedOnAggregate()

-- One-shot meeting state dump for tools/meeting-doctor.sh:
--   hs -c "meetingDoctor()"
_G.meetingDoctor = meeting.doctor

-- Restore audio output etc. if a meeting is mid-flight on reload/quit
hs.shutdownCallback = function() meeting.shutdown() end

-- Create default preferred langs file if it doesn't exist
if C.readFile(C.PREFERRED_LANGS_FILE) == "" then
    C.writeFile(C.PREFERRED_LANGS_FILE, "en,pt")
end

menubar.create()

-- Load action hooks
local actionsEnabled = actions.load() ~= nil
C.log("actions: " .. (actionsEnabled and "enabled" or "disabled"))

local enterStatus = C.getEnterMode() and "⏎" or ""
local actionsFlag = actionsEnabled and " +actions" or ""
C.log("loaded (trigger=" .. C.TRIGGER_KEY .. ", lang=" .. C.getLang() .. ", output=" .. C.getOutputMode() .. ", model=" .. C.getModelName() .. ", preferred=" .. table.concat(C.getPreferredLangs(), ",") .. ")")
hs.notify.new({
    title = "local-whisper",
    informativeText = "Loaded (" .. C.getLang():upper() .. " / " .. C.getOutputMode():upper() .. enterStatus .. " / " .. C.getModelName() .. actionsFlag .. ") — hold " .. C.TRIGGER_KEY
}):send()
