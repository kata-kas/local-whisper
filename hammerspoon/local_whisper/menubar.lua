-- local_whisper.menubar — menu bar icon and menu
-- Part of local-whisper; loaded by ~/.hammerspoon/init.lua.
local overlay = require("local_whisper.overlay")
local recent = require("local_whisper.recent")
local dictation = require("local_whisper.dictation")
local meeting = require("local_whisper.meeting")
local C = require("local_whisper.config")
local getModelName = C.getModelName
local getRefineModel = C.getRefineModel
local hasOllama = C.hasOllama
local getRefineMode = C.getRefineMode
local cycleRefine = C.cycleRefine
local findClaudeBin = C.findClaudeBin
local getSummaryProvider = C.getSummaryProvider
local cycleSummaryProvider = C.cycleSummaryProvider
local getSummaryClaudeModel = C.getSummaryClaudeModel
local getLang = C.getLang
local getOutputMode = C.getOutputMode
local getPreferredLangs = C.getPreferredLangs
local getEnterMode = C.getEnterMode
local cycleLang = C.cycleLang
local cycleModel = C.cycleModel
local cycleOutput = C.cycleOutput
local cycleEnter = C.cycleEnter

local M = {}

local menuBar = nil

local function makeWaveformIcon(color, asTemplate)
    local w, h = 18, 18
    local c = hs.canvas.new({ x = 0, y = 0, w = w, h = h })
    -- Bar heights (symmetric waveform: short-medium-tall-medium-short)
    local bars = { 0.3, 0.55, 1.0, 0.55, 0.3 }
    local barW = 2
    local gap = 1.5
    local totalW = #bars * barW + (#bars - 1) * gap
    local startX = (w - totalW) / 2
    for i, scale in ipairs(bars) do
        local barH = math.floor(h * 0.75 * scale)
        local x = startX + (i - 1) * (barW + gap)
        local y = (h - barH) / 2
        c:appendElements({
            type = "rectangle",
            frame = { x = x, y = y, w = barW, h = barH },
            fillColor = color,
            roundedRectRadii = { xRadius = 1, yRadius = 1 },
            action = "fill",
        })
    end
    local img = c:imageFromCanvas()
    c:delete()
    img:template(asTemplate)
    return img
end

local function update()
    if not menuBar then return end
    if dictation.isRecording() then
        local icon = makeWaveformIcon({ red = 1, green = 0.15, blue = 0.15, alpha = 1 }, false)
        menuBar:setIcon(icon, false)
    else
        local icon = makeWaveformIcon({ red = 0, green = 0, blue = 0, alpha = 1 }, true)
        menuBar:setIcon(icon, true)
    end
end


local function buildMenuBarMenu()
    local items = {}

    -- Current status
    table.insert(items, { title = dictation.isRecording() and "● Recording..." or "Idle", disabled = true })
    table.insert(items, { title = "-" })

    -- Language
    local langDisplay = getLang():upper()
    table.insert(items, {
        title = "Language: " .. langDisplay,
        fn = function() cycleLang(); update() end,
    })

    -- Model
    table.insert(items, {
        title = "Model: " .. getModelName(),
        fn = function() cycleModel(); update() end,
    })

    -- Output mode
    table.insert(items, {
        title = "Output: " .. getOutputMode():upper(),
        fn = function() cycleOutput(); update() end,
    })

    -- Enter mode
    local enterState = getEnterMode() and "ON" or "OFF"
    table.insert(items, {
        title = "Enter after insert: " .. enterState,
        fn = function() cycleEnter(); update() end,
    })

    -- LLM refinement
    if hasOllama() then
        local refineState = getRefineMode() and "ON" or "OFF"
        table.insert(items, {
            title = "LLM Refine: " .. refineState .. " (" .. getRefineModel() .. ")",
            fn = function() cycleRefine(); update() end,
        })
    else
        table.insert(items, {
            title = "LLM Refine (install ollama.com)",
            disabled = true,
        })
    end

    -- Meeting summary provider
    local summaryLabel
    if getSummaryProvider() == "claude" then
        summaryLabel = findClaudeBin() and ("Claude (" .. getSummaryClaudeModel() .. ")") or "Claude (CLI not found)"
    else
        summaryLabel = "Ollama (local, needs LLM Refine ON)"
    end
    table.insert(items, {
        title = "Meeting summary: " .. summaryLabel,
        fn = function() cycleSummaryProvider(); update() end,
    })

    -- Preferred langs
    local preferred = table.concat(getPreferredLangs(), ", ")
    table.insert(items, { title = "Preferred: " .. preferred, disabled = true })

    table.insert(items, { title = "-" })

    -- Meeting mode
    if meeting.isRecording() then
        local elapsed = hs.timer.secondsSinceEpoch() - (meeting.startTime() or 0)
        local mins = math.floor(elapsed / 60)
        table.insert(items, {
            title = "⏹ Stop Meeting Notes (" .. mins .. "m)",
            fn = function() meeting.stop() end,
        })
    else
        table.insert(items, {
            title = "🎙 Start Meeting Notes",
            fn = function() meeting.start() end,
        })
    end

    table.insert(items, { title = "-" })

    -- Settings overlay
    table.insert(items, {
        title = "Settings...",
        fn = function() overlay.toggleSettings() end,
    })

    -- Recent dictations
    if #recent.list > 0 then
        table.insert(items, { title = "-" })
        table.insert(items, { title = "Recent Dictations", disabled = true })
        for _, entry in ipairs(recent.list) do
            local ago = os.time() - entry.time
            local timeStr
            if ago < 60 then timeStr = "just now"
            elseif ago < 3600 then timeStr = math.floor(ago / 60) .. "m ago"
            else timeStr = math.floor(ago / 3600) .. "h ago"
            end
            local preview = entry.text
            if #preview > 40 then preview = preview:sub(1, 37) .. "..." end
            local icon = entry.inserted and "⏎" or "⚡"
            table.insert(items, {
                title = icon .. " " .. preview .. "  " .. timeStr,
                fn = function()
                    hs.pasteboard.setContents(entry.text)
                    hs.eventtap.keyStroke({"cmd"}, "v")
                    hs.notify.new({ title = "Pasted", informativeText = entry.text }):send()
                end,
            })
        end
    end

    table.insert(items, { title = "-" })

    -- Reload actions
    table.insert(items, {
        title = "Reload Actions",
        fn = function() WhisperActions.reload() end,
    })

    -- Emergency stop
    table.insert(items, { title = "-" })
    table.insert(items, {
        title = "Emergency Stop",
        fn = function() emergencyStop() end,
    })

    return items
end

local function createMenuBar()
    -- Clean up previous instance on reload
    if menuBar then menuBar:delete(); menuBar = nil end
    menuBar = hs.menubar.new()
    if not menuBar then return end
    update()
    menuBar:setMenu(buildMenuBarMenu)
end

M.update = update
M.create = createMenuBar

return M
