-- local_whisper.wav — 16-bit mono PCM helpers (no Hammerspoon dependency).
-- Unit-tested in tests/lua/test_wav.lua.
local M = {}

-- Byte range [startByte, endByte) of a mono s16le stream for [startSec, endSec),
-- aligned to whole samples. Returns nil when the range is empty.
function M.byteRange(startSec, endSec, sampleRate)
    local startByte = math.floor(math.max(0, startSec) * sampleRate) * 2
    local endByte = math.floor(math.max(0, endSec) * sampleRate) * 2
    if endByte <= startByte then return nil end
    return startByte, endByte
end

-- 44-byte RIFF/WAVE header for `dataBytes` of mono 16-bit PCM.
function M.header(dataBytes, sampleRate)
    return string.pack("<c4I4c4c4I4I2I2I4I4I2I2c4I4",
        "RIFF", 36 + dataBytes, "WAVE",
        "fmt ", 16, 1, 1, sampleRate, sampleRate * 2, 2, 16,
        "data", dataBytes)
end

return M
