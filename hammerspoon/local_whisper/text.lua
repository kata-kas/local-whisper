-- local_whisper.text — pure text processing (no Hammerspoon dependency).
-- Unit-tested in tests/lua/test_text.lua.
local M = {}

-- Known whisper hallucinations on silence/short audio
M.HALLUCINATIONS = {
    "you", "thank you", "thanks for watching", "thanks for listening",
    "bye", "goodbye", "the end", "thank you for watching",
    "subscribe", "like and subscribe", "see you", "you.",
    "(applause)", "(keyboard clicking)", "(typing)", "(silence)",
    "(soft music)", "(lighter clicking)", "(applauding)",
    "[BLANK_AUDIO]", "[silence]",
}

-- App bundle IDs where auto-capitalize (and auto-Enter) are skipped:
-- terminals and code editors
M.NO_CAPITALIZE_APPS = {
    ["com.apple.Terminal"] = true,
    ["com.googlecode.iterm2"] = true,
    ["com.mitchellh.ghostty"] = true,
    ["dev.warp.Warp-Stable"] = true,
    ["com.microsoft.VSCode"] = true,
    ["com.apple.dt.Xcode"] = true,
    ["com.jetbrains.intellij"] = true,
    ["com.sublimetext.4"] = true,
    ["com.github.atom"] = true,
    ["dev.zed.Zed"] = true,
}

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Collapse all whitespace (incl. newlines) to single spaces and trim.
-- Text is always single-line before it is typed, so it can't inject Enter.
function M.normalize(text)
    return trim((text or ""):gsub("%s+", " "))
end

-- Dictation post-processing: remove fillers, clean whitespace, and
-- capitalize the first letter unless the target app is a terminal/editor.
function M.postProcess(text, appBundleID)
    text = trim(text or "")
    if text == "" then return text end
    -- Remove filler words (standalone, case-insensitive)
    text = text:gsub("%f[%w][Uu][Mm]%f[%W]", "")
    text = text:gsub("%f[%w][Uu][Hh]%f[%W]", "")
    text = text:gsub("%f[%w][Hh][Mm][Mm]+%f[%W]", "")
    -- Remove "like," used as filler (comma-following)
    text = text:gsub("%f[%w][Ll]ike,%s*", "")
    -- Tidy spacing left behind (", ," / " ," / double spaces)
    text = text:gsub("%s+([,%.%!%?])", "%1"):gsub(",+", ","):gsub("^[,%s]+", ""):gsub("%s+", " ")
    text = trim(text)
    if not (appBundleID and M.NO_CAPITALIZE_APPS[appBundleID]) then
        text = text:gsub("^%l", string.upper)
    end
    return text
end

function M.isHallucination(text)
    local lower = trim((text or ""):lower())
    local stripped = lower:gsub("[%.%!%?]+$", "")
    for _, h in ipairs(M.HALLUCINATIONS) do
        local hl = h:lower()
        if stripped == hl or lower == hl then return true end
    end
    -- Anything entirely in brackets/parens is a whisper noise marker
    if lower:match("^%[.*%]$") or lower:match("^%(.*%)$") then return true end
    return false
end

-- Remove an LLM preamble line such as "Here is the cleaned text:" or
-- "Sure! Here's the refined text:". Only a first line that introduces the
-- output (ends with a colon) is removed — a dictation that merely starts
-- with "Sure, ..." is left alone.
function M.stripPreamble(text)
    text = trim(text or "")
    local first, rest = text:match("^([^\n]*)\n(.*)$")
    first = first or text
    local lower = first:lower()
    local intro = lower:match("^(.-):%s*$")
    if intro then
        for _, w in ipairs({ "sure", "okay", "ok", "certainly" }) do
            intro = intro:gsub("^" .. w .. "[,!%.]?%s*", "")
        end
        if intro:match("^here'?s?%s") or intro:match("^here%s+is%s") or intro:match("^here%s+are%s") then
            return trim(rest or "")
        end
    end
    return text
end

-- Clean whisper output for display: drop [markers]/(sounds), collapse
-- whitespace; returns "" for hallucinations.
function M.cleanWhisper(text)
    text = (text or ""):gsub("%[[^%]]*%]", ""):gsub("%([^%)]*%)", "")
    text = M.normalize(text)
    if text == "" or M.isHallucination(text) then return "" end
    return text
end

-- Fraction of the shorter text's distinct words that also appear in the other.
function M.wordOverlap(a, b)
    local function set(s)
        local t, n = {}, 0
        for w in (s or ""):lower():gmatch("[%w']+") do
            if not t[w] then t[w] = true; n = n + 1 end
        end
        return t, n
    end
    local sa, na = set(a)
    local sb, nb = set(b)
    if na == 0 or nb == 0 then return 0 end
    local common = 0
    for w in pairs(sa) do if sb[w] then common = common + 1 end end
    return common / math.min(na, nb)
end

return M
