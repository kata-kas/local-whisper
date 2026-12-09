-- Minimal test runner for the pure local_whisper modules.
-- Usage (from the repo root):  lua5.4 tests/lua/run.lua
package.path = "hammerspoon/?.lua;tests/lua/?.lua;" .. package.path

local SUITES = { "test_text", "test_wav", "test_vad" }
local passed, failed = 0, 0
local current = ""

function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
    else
        failed = failed + 1
        io.stderr:write(string.format("FAIL %s: %s\n  %s\n", current, name, tostring(err)))
    end
end

function eq(actual, expected, msg)
    if actual ~= expected then
        error(string.format("%sexpected %q, got %q", msg and (msg .. ": ") or "",
            tostring(expected), tostring(actual)), 2)
    end
end

function near(actual, expected, tolerance, msg)
    if type(actual) ~= "number" or math.abs(actual - expected) > tolerance then
        error(string.format("%sexpected %s ± %s, got %s", msg and (msg .. ": ") or "",
            tostring(expected), tostring(tolerance), tostring(actual)), 2)
    end
end

for _, suite in ipairs(SUITES) do
    current = suite
    require(suite)
end

print(string.format("%d passed, %d failed", passed, failed))
os.exit(failed == 0 and 0 or 1)
