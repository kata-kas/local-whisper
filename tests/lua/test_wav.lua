local wav = require("local_whisper.wav")

test("header is a valid 44-byte mono 16-bit WAV header", function()
    local h = wav.header(32000, 16000)
    eq(#h, 44)
    local riff, size, wave, fmt, fmtLen, format, channels, rate, byteRate, align, bits, data, dataLen =
        string.unpack("<c4I4c4c4I4I2I2I4I4I2I2c4I4", h)
    eq(riff, "RIFF"); eq(size, 36 + 32000); eq(wave, "WAVE"); eq(fmt, "fmt ")
    eq(fmtLen, 16); eq(format, 1); eq(channels, 1); eq(rate, 16000)
    eq(byteRate, 32000); eq(align, 2); eq(bits, 16); eq(data, "data"); eq(dataLen, 32000)
end)

test("byteRange aligns to whole samples", function()
    local a, b = wav.byteRange(1.0, 2.5, 16000)
    eq(a, 32000); eq(b, 80000)
    local c = wav.byteRange(0.00003, 1, 16000)
    eq(c % 2, 0)
end)

test("byteRange rejects empty or inverted ranges", function()
    eq(wav.byteRange(2, 2, 16000), nil)
    eq(wav.byteRange(3, 2, 16000), nil)
end)

test("byteRange clamps negative start to zero", function()
    local a = wav.byteRange(-1, 1, 16000)
    eq(a, 0)
end)
