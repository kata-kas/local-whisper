-- local_whisper.overlay — floating dictation overlay (status labels, live text, recording dot)
-- Part of local-whisper; loaded by ~/.hammerspoon/init.lua.
local C = require("local_whisper.config")
local getModelName = C.getModelName
local hasOllama = C.hasOllama
local getRefineMode = C.getRefineMode
local cycleRefine = C.cycleRefine
local log = C.log
local getLang = C.getLang
local getOutputMode = C.getOutputMode
local getEnterMode = C.getEnterMode
local cycleLang = C.cycleLang
local cycleModel = C.cycleModel
local cycleOutput = C.cycleOutput
local cycleEnter = C.cycleEnter

local M = {}

-- Overlay UI
--------------------------------------------------------------------------------

local overlay = nil

-- isRecording / emergencyStop come from the dictation module (set via
-- M.setup) to avoid a require cycle.
local deps = { isRecording = function() return false end, emergencyStop = function() end }
local overlayPinned = false
local hideOverlay  -- forward declaration (used by the mouse callback)
local btnColor = { red = 0.5, green = 0.8, blue = 1.0, alpha = 1.0 }
local btnHover = { red = 0.7, green = 0.9, blue = 1.0, alpha = 1.0 }

-- Element indices: 1=bg, 2=lang, 3=sep1, 4=output, 5=sep2, 6=enter, 7=sep3, 8=model, 9=sep4, 10=refine, 11=text, 12=dot, 13=timer, 14=close
local EL = { lang = 2, output = 4, enter = 6, model = 8, refine = 10, text = 11, dot = 12, timer = 13, close = 14 }

local enterOnColor = { red = 0.3, green = 1.0, blue = 0.3, alpha = 1.0 }
local enterOffColor = { red = 0.5, green = 0.5, blue = 0.5, alpha = 0.5 }
local refineOnColor = { red = 0.4, green = 0.8, blue = 1.0, alpha = 1.0 }
local refineOffColor = { red = 0.5, green = 0.5, blue = 0.5, alpha = 0.5 }

local function refreshOverlayLabels()
    if not overlay then return end
    overlay[EL.lang].text = getLang():upper()
    overlay[EL.output].text = getOutputMode():upper()
    overlay[EL.enter].text = "⏎"
    overlay[EL.enter].textColor = getEnterMode() and enterOnColor or enterOffColor
    overlay[EL.model].text = getModelName()
    local refineOn = getRefineMode() and hasOllama()
    overlay[EL.refine].text = refineOn and "refine ✓" or "refine ✗"
    overlay[EL.refine].textColor = refineOn and refineOnColor or refineOffColor
end

local function createOverlay()
    local screen = hs.screen.mainScreen()
    local frame = screen:frame()
    local width, height = 420, 100
    local padding = 20
    local x = frame.x + frame.w - width - padding
    local y = frame.y + frame.h - height - padding - 50

    overlay = hs.canvas.new({ x = x, y = y, w = width, h = height })

    -- 1: Background (click to pin overlay open)
    overlay:appendElements({
        id = "bg",
        type = "rectangle", action = "fill",
        roundedRectRadii = { xRadius = 10, yRadius = 10 },
        fillColor = { red = 0.1, green = 0.1, blue = 0.1, alpha = 0.85 },
        trackMouseUp = true,
    })

    -- Clickable status labels (each cycles on click)
    local sepColor = { red = 0.4, green = 0.4, blue = 0.4, alpha = 1 }

    -- 2: Language
    overlay:appendElements({
        id = "lang", type = "text", text = getLang():upper(),
        textColor = btnColor, textSize = 11,
        frame = { x = "4%", y = "6%", w = "10%", h = "25%" },
        trackMouseUp = true, trackMouseEnterExit = true,
    })
    -- 3: Separator
    overlay:appendElements({
        id = "sep1", type = "text", text = "|",
        textColor = sepColor, textSize = 11,
        frame = { x = "13%", y = "6%", w = "2%", h = "25%" },
    })
    -- 4: Output mode
    overlay:appendElements({
        id = "output", type = "text", text = getOutputMode():upper(),
        textColor = btnColor, textSize = 11,
        frame = { x = "15%", y = "6%", w = "13%", h = "25%" },
        trackMouseUp = true, trackMouseEnterExit = true,
    })
    -- 5: Separator
    overlay:appendElements({
        id = "sep2", type = "text", text = "|",
        textColor = sepColor, textSize = 11,
        frame = { x = "27%", y = "6%", w = "2%", h = "25%" },
    })
    -- 6: Enter mode (⏎ green=on, gray=off)
    overlay:appendElements({
        id = "enter", type = "text", text = "⏎",
        textColor = getEnterMode() and enterOnColor or enterOffColor, textSize = 11,
        frame = { x = "29%", y = "6%", w = "5%", h = "25%" },
        trackMouseUp = true, trackMouseEnterExit = true,
    })
    -- 7: Separator
    overlay:appendElements({
        id = "sep3", type = "text", text = "|",
        textColor = sepColor, textSize = 11,
        frame = { x = "34%", y = "6%", w = "2%", h = "25%" },
    })
    -- 8: Model
    overlay:appendElements({
        id = "model", type = "text", text = getModelName(),
        textColor = btnColor, textSize = 11,
        frame = { x = "36%", y = "6%", w = "20%", h = "25%" },
        trackMouseUp = true, trackMouseEnterExit = true,
    })
    -- 9: Separator
    overlay:appendElements({
        id = "sep4", type = "text", text = "|",
        textColor = sepColor, textSize = 11,
        frame = { x = "54%", y = "6%", w = "2%", h = "25%" },
    })
    -- 10: LLM refine toggle
    overlay:appendElements({
        id = "refine", type = "text",
        text = (getRefineMode() and hasOllama()) and "refine ✓" or "refine ✗",
        textColor = (getRefineMode() and hasOllama()) and refineOnColor or refineOffColor,
        textSize = 11,
        frame = { x = "57%", y = "6%", w = "18%", h = "25%" },
        trackMouseUp = true, trackMouseEnterExit = true,
    })
    -- 11: Transcript text
    overlay:appendElements({
        id = "text", type = "text", text = "Listening...",
        textColor = { red = 1, green = 1, blue = 1, alpha = 1.0 },
        textSize = 14,
        frame = { x = "5%", y = "35%", w = "90%", h = "60%" },
    })
    -- 12: Recording indicator (pulsing red dot)
    overlay:appendElements({
        id = "dot", type = "oval", action = "fill",
        fillColor = { red = 1, green = 0.15, blue = 0.15, alpha = 0.0 },
        frame = { x = "89%", y = "8%", w = "3%", h = "12%" },
    })
    -- 13: Elapsed time display
    overlay:appendElements({
        id = "timer", type = "text", text = "",
        textColor = { red = 1, green = 0.4, blue = 0.4, alpha = 0.0 },
        textSize = 10,
        frame = { x = "75%", y = "8%", w = "14%", h = "20%" },
        textAlignment = "right",
    })
    -- 14: Close button (X) — last element so it's on top and clickable
    overlay:appendElements({
        id = "close", type = "text", text = "✕",
        textColor = { red = 1, green = 0.4, blue = 0.4, alpha = 0.8 },
        textSize = 16, textAlignment = "center",
        frame = { x = "90%", y = "10%", w = "8%", h = "20%" },
        trackMouseDown = true, trackMouseUp = true, trackMouseEnterExit = true,
    })

    overlay:level(hs.canvas.windowLevels.floating)
    overlay:behavior(hs.canvas.windowBehaviors.canJoinAllSpaces)

    -- Map string IDs to numeric indices for element access
    local idMap = { bg = 1, lang = EL.lang, output = EL.output, enter = EL.enter, model = EL.model, refine = EL.refine, close = EL.close }

    -- Mouse handler: click bg to pin, click labels to cycle settings, X to close
    overlay:canvasMouseEvents(true, true, true, false)  -- mouseDown + mouseUp + enterExit
    overlay:mouseCallback(function(canvas, event, id, mx, my)
        -- Close button — hide immediately, delete deferred
        if id == "close" then
            if event == "mouseDown" then
                log("overlay: X close")
                canvas:hide()
                hs.timer.doAfter(0.01, function()
                    overlayPinned = false
                    if deps.isRecording() then
                        deps.emergencyStop()
                    else
                        if overlay then overlay:delete(); overlay = nil end
                    end
                end)
            end
            return
        end

        if event == "mouseUp" then
            if id == "bg" then
                overlayPinned = not overlayPinned
                if overlayPinned then
                    canvas[1].fillColor = { red = 0.15, green = 0.15, blue = 0.2, alpha = 0.92 }
                    log("overlay pinned")
                else
                    canvas[1].fillColor = { red = 0.1, green = 0.1, blue = 0.1, alpha = 0.85 }
                    log("overlay unpinned")
                    if not deps.isRecording() then hideOverlay() end
                end
                return
            end

            if id == "lang" then cycleLang()
            elseif id == "output" then cycleOutput()
            elseif id == "enter" then cycleEnter()
            elseif id == "model" then cycleModel()
            elseif id == "refine" then cycleRefine()
            end
            refreshOverlayLabels()

        elseif event == "mouseEnter" then
            local idx = idMap[id]
            if not idx or id == "bg" then return end
            if id == "close" then
                canvas[idx].textColor = { red = 1, green = 0.3, blue = 0.3, alpha = 1 }
            elseif id == "enter" then
                canvas[idx].textColor = enterOnColor
            elseif id == "refine" then
                canvas[idx].textColor = refineOnColor
            else
                canvas[idx].textColor = btnHover
            end

        elseif event == "mouseExit" then
            local idx = idMap[id]
            if not idx or id == "bg" then return end
            if id == "close" then
                canvas[idx].textColor = { red = 1, green = 1, blue = 1, alpha = 0.5 }
            elseif id == "enter" then
                canvas[idx].textColor = getEnterMode() and enterOnColor or enterOffColor
            elseif id == "refine" then
                canvas[idx].textColor = (getRefineMode() and hasOllama()) and refineOnColor or refineOffColor
            else
                canvas[idx].textColor = btnColor
            end
        end
    end)
end

local function showOverlay()
    overlayPinned = false
    if overlay then overlay:delete() end
    createOverlay()
    overlay:show()
end

hideOverlay = function()
    if overlayPinned then return end  -- pinned overlay stays open
    if overlay then overlay:delete(); overlay = nil end
end

local function forceHideOverlay()
    overlayPinned = false
    if overlay then overlay:delete(); overlay = nil end
end

local function setOverlayText(text)
    if overlay then overlay[EL.text].text = text end
end

-- Recording indicator state
local pulseTimer = nil
local clockTimer = nil
local recordingStartTime = 0
local pulseAlpha = 1.0
local pulseFading = true

local function startRecordingIndicator()
    if not overlay then return end
    recordingStartTime = hs.timer.secondsSinceEpoch()
    pulseAlpha = 1.0
    pulseFading = true

    -- Show dot and timer
    overlay[EL.dot].fillColor = { red = 1, green = 0.15, blue = 0.15, alpha = 1.0 }
    overlay[EL.timer].textColor = { red = 1, green = 0.4, blue = 0.4, alpha = 1.0 }

    -- Pulse the red dot
    pulseTimer = hs.timer.doEvery(0.05, function()
        if not overlay then return end
        if pulseFading then
            pulseAlpha = pulseAlpha - 0.03
            if pulseAlpha <= 0.2 then pulseFading = false end
        else
            pulseAlpha = pulseAlpha + 0.03
            if pulseAlpha >= 1.0 then pulseFading = true end
        end
        overlay[EL.dot].fillColor = { red = 1, green = 0.15, blue = 0.15, alpha = pulseAlpha }
    end)

    -- Update elapsed time every second
    clockTimer = hs.timer.doEvery(1, function()
        if not overlay then return end
        local elapsed = math.floor(hs.timer.secondsSinceEpoch() - recordingStartTime)
        local min = math.floor(elapsed / 60)
        local sec = elapsed % 60
        overlay[EL.timer].text = string.format("%d:%02d", min, sec)
    end)
end

local function stopRecordingIndicator()
    if pulseTimer then pulseTimer:stop(); pulseTimer = nil end
    if clockTimer then clockTimer:stop(); clockTimer = nil end
    if overlay then
        overlay[EL.dot].fillColor = { red = 1, green = 0.15, blue = 0.15, alpha = 0.0 }
        overlay[EL.timer].textColor = { red = 1, green = 0.4, blue = 0.4, alpha = 0.0 }
        overlay[EL.timer].text = ""
    end
end

function M.setup(d)
    for k, v in pairs(d) do deps[k] = v end
end

M.show = showOverlay
M.hide = function() hideOverlay() end
M.forceHide = forceHideOverlay
M.setText = setOverlayText
M.startIndicator = startRecordingIndicator
M.stopIndicator = stopRecordingIndicator

-- Menu bar "Settings...": toggle a pinned overlay with clickable labels
function M.toggleSettings()
    if overlay then
        forceHideOverlay()
    else
        showOverlay()
        overlayPinned = true
        overlay[1].fillColor = { red = 0.15, green = 0.15, blue = 0.2, alpha = 0.92 }
        setOverlayText("Click labels to change settings")
    end
end

return M
