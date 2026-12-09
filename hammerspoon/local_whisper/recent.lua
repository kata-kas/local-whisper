-- local_whisper.recent — recent dictations (persisted to ~/.local-whisper/recent.json)
-- Part of local-whisper; loaded by ~/.hammerspoon/init.lua.
local C = require("local_whisper.config")
local RECENT_FILE = C.RECENT_FILE

local M = {}

-- Recent dictations (newest first, max 10)
local MAX_RECENT = 10

local recentDictations = {}

local function loadRecentDictations()
    local f = io.open(RECENT_FILE, "r")
    if not f then return end
    local data = f:read("*a"); f:close()
    local ok, result = pcall(hs.json.decode, data)
    if ok and type(result) == "table" then
        -- Clear and populate in-place (preserve table reference)
        for i = #recentDictations, 1, -1 do recentDictations[i] = nil end
        for i, entry in ipairs(result) do recentDictations[i] = entry end
    end
end

local function saveRecentDictations()
    local ok, json = pcall(hs.json.encode, recentDictations)
    if not ok then return end
    local f = io.open(RECENT_FILE, "w")
    if f then f:write(json); f:close() end
end

loadRecentDictations()

M.list = recentDictations  -- never reassigned: menu closures read it

function M.add(entry)
    table.insert(recentDictations, 1, entry)
    while #recentDictations > MAX_RECENT do
        table.remove(recentDictations)
    end
    saveRecentDictations()
end

return M
