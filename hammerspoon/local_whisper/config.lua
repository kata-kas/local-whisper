-- local_whisper.config — paths, settings files and small utilities
-- Part of local-whisper; loaded by ~/.hammerspoon/init.lua.
local M = {}

local HOME = os.getenv("HOME")

local TMPDIR = os.getenv("TMPDIR")
if not TMPDIR or TMPDIR == "" then
    -- Per-user private temp dir; never fall back to the shared /tmp
    TMPDIR = (hs.execute("/usr/bin/getconf DARWIN_USER_TEMP_DIR") or ""):gsub("%s+$", "")
end
local WHISPER_TMP = TMPDIR .. "/whisper-dictate"
local CHUNK_DIR = WHISPER_TMP .. "/chunks"

-- Config directory (all user settings live here)
local CONFIG_DIR = HOME .. "/.local-whisper"
os.execute("mkdir -p '" .. CONFIG_DIR .. "' && chmod 700 '" .. CONFIG_DIR .. "'")

-- External binaries (absolute paths, with ARM/Intel fallback)
local FFMPEG = hs.fs.attributes("/opt/homebrew/bin/ffmpeg") and "/opt/homebrew/bin/ffmpeg" or "/usr/local/bin/ffmpeg"
local WHISPER_BIN = HOME .. "/whisper.cpp/build/bin/whisper-cli"
local MODELS_DIR = HOME .. "/whisper.cpp/models"
local MODEL_FILE = CONFIG_DIR .. "/model"

-- Scan available models
local function getAvailableModels()
    local models = {}
    local ok, iter, dir = pcall(hs.fs.dir, MODELS_DIR)
    if not ok then return models end
    for file in iter, dir do
        local name = file:match("^ggml%-(.+)%.bin$")
        if name then table.insert(models, name) end
    end
    table.sort(models)
    return models
end

-- Get/set active model
local function getModelName()
    local saved = ""
    local f = io.open(MODEL_FILE, "r")
    if f then saved = f:read("*a"):gsub("%s+", ""); f:close() end
    if saved ~= "" then
        -- Verify model file exists
        local path = MODELS_DIR .. "/ggml-" .. saved .. ".bin"
        local attr = hs.fs.attributes(path)
        if attr then return saved end
    end
    return "medium"  -- default
end

local function getModelPath()
    return MODELS_DIR .. "/ggml-" .. getModelName() .. ".bin"
end

-- Audio device: ":default" for system default, ":0", ":1" etc. for specific
-- Note: avfoundation requires colon prefix for audio-only (":0" not "0")
local AUDIO_DEVICE = ":default"

-- Auto-fix missing colon prefix (common setup mistake)
if AUDIO_DEVICE ~= ":default" and not AUDIO_DEVICE:match("^:") then
    AUDIO_DEVICE = ":" .. AUDIO_DEVICE
end

-- Trigger key: "rightAlt", "rightCmd", "rightCtrl"
local TRIGGER_KEY = "rightCmd"

-- User preference files (all in CONFIG_DIR)
local LANG_FILE = CONFIG_DIR .. "/lang"
local OUTPUT_FILE = CONFIG_DIR .. "/output"
local PREFERRED_LANGS_FILE = CONFIG_DIR .. "/preferred_langs"
local ENTER_FILE = CONFIG_DIR .. "/enter"
local PROMPT_FILE = CONFIG_DIR .. "/prompt"
local RECENT_FILE = CONFIG_DIR .. "/recent.json"
local LOG_FILE = WHISPER_TMP .. "/whisper-dictate.log"

-- Action hooks config
local ACTIONS_FILE = HOME .. "/.hammerspoon/local_whisper_actions.lua"

-- Auto-stop on silence
local AUTO_STOP_SILENCE_SECONDS = 3
local AUTO_STOP_THRESHOLD_DB = -40

-- LLM refinement (requires Ollama)
local REFINE_FILE = CONFIG_DIR .. "/refine"
local REFINE_PROMPT_FILE = CONFIG_DIR .. "/refine_prompt"
local REFINE_MODEL_FILE = CONFIG_DIR .. "/refine_model"
local REFINE_DEFAULT_MODEL = "gemma3:4b"
local REFINE_MIN_CHARS = 50  -- skip refinement for short text
local REFINE_DEFAULT_PROMPT = "You are a text cleanup tool. Output ONLY the cleaned text, nothing else. Fix punctuation and capitalization. Remove ONLY filler words like um, uh, you know, I mean. Do NOT remove sentences or meaningful content. When the text lists sequential items using first/second/third or one/two/three, convert them into a numbered list with each item on a new line. NEVER add commentary or preamble. Just output the cleaned text."

local function getRefineModel()
    local f = io.open(REFINE_MODEL_FILE, "r")
    if f then
        local val = f:read("*a"):gsub("%s+", ""); f:close()
        if val ~= "" then return val end
    end
    return REFINE_DEFAULT_MODEL
end

local function getRefinePrompt()
    local f = io.open(REFINE_PROMPT_FILE, "r")
    if f then
        local content = f:read("*a"); f:close()
        content = content:gsub("^%s+", ""):gsub("%s+$", "")
        if content ~= "" then return content end
    end
    return REFINE_DEFAULT_PROMPT
end

local function hasOllama()
    -- Check if Ollama API is reachable
    local ok = os.execute("curl -s -o /dev/null -w '' http://localhost:11434/api/tags 2>/dev/null")
    if ok then return true end
    -- Fallback: check if binary exists
    return os.execute("command -v ollama >/dev/null 2>&1")
end

local function getRefineMode()
    local f = io.open(REFINE_FILE, "r")
    if not f then return false end
    local val = f:read("*a"):gsub("%s+", ""); f:close()
    return val == "on"
end

local function setRefineMode(on)
    local f = io.open(REFINE_FILE, "w")
    if f then f:write(on and "on" or "off"); f:close() end
end

local function cycleRefine()
    local current = getRefineMode()
    setRefineMode(not current)
end

-- Meeting summary provider
--   "ollama" (default): local, requires LLM Refine ON and Ollama running
--   "claude": Claude Code CLI (`claude -p`) — NOTE: sends the transcript to Anthropic
local SUMMARY_PROVIDER_FILE = CONFIG_DIR .. "/summary_provider"
local SUMMARY_MODEL_FILE = CONFIG_DIR .. "/summary_model"  -- claude model alias (default: sonnet)
local SUMMARY_DEFAULT_CLAUDE_MODEL = "sonnet"
local SUMMARY_CLAUDE_TIMEOUT_SECONDS = 180
local CLAUDE_BIN_CANDIDATES = {
    HOME .. "/.local/bin/claude",
    HOME .. "/.claude/local/claude",
    "/opt/homebrew/bin/claude",
    "/usr/local/bin/claude",
}

local function findClaudeBin()
    for _, path in ipairs(CLAUDE_BIN_CANDIDATES) do
        if hs.fs.attributes(path) then return path end
    end
    return nil
end

local function getSummaryProvider()
    local f = io.open(SUMMARY_PROVIDER_FILE, "r")
    if f then
        local val = f:read("*a"):gsub("%s+", ""); f:close()
        if val == "claude" then return "claude" end
    end
    return "ollama"
end

local function setSummaryProvider(provider)
    local f = io.open(SUMMARY_PROVIDER_FILE, "w")
    if f then f:write(provider); f:close() end
end

local function cycleSummaryProvider()
    setSummaryProvider(getSummaryProvider() == "claude" and "ollama" or "claude")
end

local function getSummaryClaudeModel()
    local f = io.open(SUMMARY_MODEL_FILE, "r")
    if f then
        local val = f:read("*a"):gsub("%s+", ""); f:close()
        if val ~= "" then return val end
    end
    return SUMMARY_DEFAULT_CLAUDE_MODEL
end

-- Timing
local PARTIAL_INTERVAL = 2.0   -- seconds between partial transcriptions
local OVERLAY_LINGER = 0.5     -- seconds to show final text before closing

--------------------------------------------------------------------------------
-- Utilities
--------------------------------------------------------------------------------

os.execute("mkdir -p '" .. WHISPER_TMP .. "'")

local function log(msg)
    local f = io.open(LOG_FILE, "a")
    if f then
        f:write(os.date("[%H:%M:%S] ") .. msg .. "\n")
        f:close()
    end
end

local function readFile(path)
    local f = io.open(path, "r")
    if not f then return "" end
    local content = f:read("*a") or ""
    f:close()
    return content
end

local function writeFile(path, content)
    local f = io.open(path, "w")
    if not f then return end
    f:write(content)
    f:close()
end

local function getLang()
    local lang = readFile(LANG_FILE):gsub("%s+", "")
    if lang == "en" or lang == "pt" or lang == "auto" then return lang end
    return "en"
end

local function getOutputMode()
    local mode = readFile(OUTPUT_FILE):gsub("%s+", "")
    if mode == "type" then return "type" end
    return "paste"
end

local function getPreferredLangs()
    local content = readFile(PREFERRED_LANGS_FILE):gsub("%s+$", "")
    if content == "" then return {"en", "pt"} end
    local langs = {}
    for lang in content:gmatch("[^,]+") do
        lang = lang:match("^%s*(.-)%s*$")
        if lang ~= "" then table.insert(langs, lang) end
    end
    return #langs > 0 and langs or {"en", "pt"}
end

local function getEnterMode()
    local mode = readFile(ENTER_FILE):gsub("%s+", "")
    return mode == "on"
end

local function shellQuote(text)
    return "'" .. tostring(text):gsub("'", "'\\''") .. "'"
end

local function expandPath(path)
    if type(path) ~= "string" then return nil end
    if path:sub(1, 2) == "~/" then return HOME .. path:sub(2) end
    return path
end

local function ensureParentDir(path)
    local parent = path:match("^(.*)/[^/]+$")
    if not parent or parent == "" then return true end
    local ok = os.execute("mkdir -p " .. shellQuote(parent))
    return ok == true or ok == 0
end

local function getChunkFiles()
    local chunks = {}
    local ok, iter, dir = pcall(hs.fs.dir, CHUNK_DIR)
    if not ok then return chunks end
    for file in iter, dir do
        if file:match("^chunk_.*%.wav$") then
            table.insert(chunks, CHUNK_DIR .. "/" .. file)
        end
    end
    table.sort(chunks)
    return chunks
end

-- Cycle helpers
local function cycleLang()
    local cycle = { en = "pt", pt = "auto", auto = "en" }
    local next = cycle[getLang()] or "en"
    writeFile(LANG_FILE, next)
    return next
end

local function cycleModel()
    local models = getAvailableModels()
    if #models == 0 then return getModelName() end
    local current = getModelName()
    local next = models[1]
    for i, m in ipairs(models) do
        if m == current and models[i + 1] then
            next = models[i + 1]
            break
        end
    end
    if next == current then next = models[1] end
    writeFile(MODEL_FILE, next)
    return next
end

local function cycleOutput()
    local next = (getOutputMode() == "paste") and "type" or "paste"
    writeFile(OUTPUT_FILE, next)
    return next
end

local function cycleEnter()
    local next = getEnterMode() and "off" or "on"
    writeFile(ENTER_FILE, next)
    return next
end

-- Pick fastest available model for live partial transcription
local function getPartialModelPath()
    local preferred = { "tiny", "tiny.en", "base", "base.en", "small", "small.en" }
    for _, name in ipairs(preferred) do
        local path = MODELS_DIR .. "/ggml-" .. name .. ".bin"
        if hs.fs.attributes(path) then return path end
    end
    return getModelPath()  -- fall back to main model
end

-- Read custom vocabulary prompt for whisper
local function getPromptArgs()
    local content = readFile(PROMPT_FILE):gsub("%s+$", "")
    if content ~= "" then return { "--prompt", content } end
    return {}
end


M.getAvailableModels = getAvailableModels
M.getModelName = getModelName
M.getModelPath = getModelPath
M.getRefineModel = getRefineModel
M.getRefinePrompt = getRefinePrompt
M.hasOllama = hasOllama
M.getRefineMode = getRefineMode
M.setRefineMode = setRefineMode
M.cycleRefine = cycleRefine
M.findClaudeBin = findClaudeBin
M.getSummaryProvider = getSummaryProvider
M.setSummaryProvider = setSummaryProvider
M.cycleSummaryProvider = cycleSummaryProvider
M.getSummaryClaudeModel = getSummaryClaudeModel
M.log = log
M.readFile = readFile
M.writeFile = writeFile
M.getLang = getLang
M.getOutputMode = getOutputMode
M.getPreferredLangs = getPreferredLangs
M.getEnterMode = getEnterMode
M.shellQuote = shellQuote
M.expandPath = expandPath
M.ensureParentDir = ensureParentDir
M.getChunkFiles = getChunkFiles
M.cycleLang = cycleLang
M.cycleModel = cycleModel
M.cycleOutput = cycleOutput
M.cycleEnter = cycleEnter
M.getPartialModelPath = getPartialModelPath
M.getPromptArgs = getPromptArgs
M.HOME = HOME
M.TMPDIR = TMPDIR
M.WHISPER_TMP = WHISPER_TMP
M.CHUNK_DIR = CHUNK_DIR
M.CONFIG_DIR = CONFIG_DIR
M.FFMPEG = FFMPEG
M.WHISPER_BIN = WHISPER_BIN
M.MODELS_DIR = MODELS_DIR
M.MODEL_FILE = MODEL_FILE
M.AUDIO_DEVICE = AUDIO_DEVICE
M.TRIGGER_KEY = TRIGGER_KEY
M.LANG_FILE = LANG_FILE
M.OUTPUT_FILE = OUTPUT_FILE
M.PREFERRED_LANGS_FILE = PREFERRED_LANGS_FILE
M.ENTER_FILE = ENTER_FILE
M.PROMPT_FILE = PROMPT_FILE
M.RECENT_FILE = RECENT_FILE
M.LOG_FILE = LOG_FILE
M.ACTIONS_FILE = ACTIONS_FILE
M.AUTO_STOP_SILENCE_SECONDS = AUTO_STOP_SILENCE_SECONDS
M.AUTO_STOP_THRESHOLD_DB = AUTO_STOP_THRESHOLD_DB
M.REFINE_FILE = REFINE_FILE
M.REFINE_PROMPT_FILE = REFINE_PROMPT_FILE
M.REFINE_MODEL_FILE = REFINE_MODEL_FILE
M.REFINE_DEFAULT_MODEL = REFINE_DEFAULT_MODEL
M.REFINE_MIN_CHARS = REFINE_MIN_CHARS
M.REFINE_DEFAULT_PROMPT = REFINE_DEFAULT_PROMPT
M.SUMMARY_PROVIDER_FILE = SUMMARY_PROVIDER_FILE
M.SUMMARY_MODEL_FILE = SUMMARY_MODEL_FILE
M.SUMMARY_DEFAULT_CLAUDE_MODEL = SUMMARY_DEFAULT_CLAUDE_MODEL
M.SUMMARY_CLAUDE_TIMEOUT_SECONDS = SUMMARY_CLAUDE_TIMEOUT_SECONDS
M.CLAUDE_BIN_CANDIDATES = CLAUDE_BIN_CANDIDATES
M.PARTIAL_INTERVAL = PARTIAL_INTERVAL
M.OVERLAY_LINGER = OVERLAY_LINGER

return M
