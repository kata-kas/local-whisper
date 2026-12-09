-- luacheck config for the Hammerspoon runtime (Lua 5.4)
std = "lua54"

-- Hammerspoon API
read_globals = {
    hs = { other_fields = true, fields = { shutdownCallback = { read_only = false } } },
}

-- Intentional globals: reachable from `hs -c`, the menu bar and voice-command hooks
globals = { "WhisperActions", "_whisper", "updateMenuBar", "emergencyStop" }

-- Hammerspoon callbacks receive arguments we often don't need
unused_args = false

-- Long log/prompt strings are fine
max_line_length = false

-- Test runner helpers (tests/lua/run.lua)
files["tests/lua"] = { globals = { "test", "eq", "near" } }
