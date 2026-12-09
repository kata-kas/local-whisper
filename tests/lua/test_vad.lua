local vad = require("local_whisper.vad")

-- Deterministic noise generator (LCG + sum of uniforms ≈ gaussian)
local seed = 12345
local function rand()
    seed = (seed * 1103515245 + 12345) % 2147483648
    return seed / 2147483648
end
local function gauss()
    return (rand() + rand() + rand() + rand() - 2) * 1.7
end

-- Build PCM from { {seconds, dBFS}, ... } (dBFS <= -100 means digital silence)
local function pcm(plan, rate)
    local parts = {}
    for _, p in ipairs(plan) do
        local amp = p[2] > -100 and 32768 * 10 ^ (p[2] / 20) or 0
        local n = math.floor(p[1] * rate)
        local buf = {}
        for i = 1, n do
            local v = math.floor(gauss() * amp)
            buf[i] = string.pack("<i2", math.max(-32767, math.min(32767, v)))
        end
        parts[#parts + 1] = table.concat(buf)
    end
    return table.concat(parts)
end

-- Feed audio in real-time-sized ticks, collecting actions with the tick time.
local function simulate(plan, overrides)
    local cfg = vad.config(overrides)
    local data = pcm(plan, cfg.SAMPLE_RATE)
    local st = vad.init({})
    local tick, t, pos = 0.25, 0, 0
    local actions = {}
    local carry = ""
    while pos < #data do
        local chunk = data:sub(pos + 1, pos + math.floor(cfg.BYTES_PER_SEC * tick))
        pos = pos + #chunk
        t = t + tick
        carry = carry .. chunk
        local whole = math.floor(#carry / cfg.FRAME_BYTES) * cfg.FRAME_BYTES
        vad.feed(st, carry:sub(1, whole), cfg)
        carry = carry:sub(whole + 1)
        for _, a in ipairs(vad.decide(st, cfg, t, false)) do a.at = t; actions[#actions + 1] = a end
    end
    for _, a in ipairs(vad.decide(st, cfg, t, true)) do a.at = t; a.forced = true; actions[#actions + 1] = a end
    return actions, st
end

local function only(actions, kind)
    local out = {}
    for _, a in ipairs(actions) do if a.kind == kind then out[#out + 1] = a end end
    return out
end

test("frameDbfs: silence, full-scale and a known level", function()
    eq(vad.frameDbfs(string.rep("\0\0", 1600)), -100)
    local cfg = vad.config()
    local tone = pcm({ { 0.1, -20 } }, cfg.SAMPLE_RATE)
    near(vad.frameDbfs(tone), -20, 2)
end)

test("a phrase followed by a pause is committed once, padded", function()
    local actions = simulate({ { 1, -70 }, { 3, -20 }, { 2, -70 } })
    local commits = only(actions, "commit")
    eq(#commits, 1)
    near(commits[1].startSec, 0.7, 0.11)    -- speech at 1.0 minus 0.3 pad
    near(commits[1].endSec, 4.3, 0.11)      -- speech end 4.0 plus 0.3 pad
    near(commits[1].at, 4.8, 0.3)           -- committed ~0.8 s into the pause
end)

test("live previews come about once a second while talking", function()
    local actions = simulate({ { 1, -70 }, { 5, -20 }, { 2, -70 } })
    local lives = only(actions, "live")
    eq(#lives >= 4 and #lives <= 6, true, "number of previews (" .. #lives .. ")")
    for i = 2, #lives do
        eq(lives[i].at - lives[i - 1].at >= 1.0 - 1e-9, true, "previews at least 1 s apart")
        eq(lives[i].segId, lives[1].segId, "same utterance")
    end
end)

test("no previews or commits during silence", function()
    local actions = simulate({ { 10, -70 } })
    eq(#actions, 0)
end)

test("digital silence (BlackHole idle) never triggers speech", function()
    local actions = simulate({ { 5, -200 } })
    eq(#actions, 0)
end)

test("blips shorter than MIN_SPEECH are dropped, not committed", function()
    local actions = simulate({ { 2, -70 }, { 0.15, -20 }, { 2, -70 } })
    eq(#only(actions, "commit"), 0)
    eq(#only(actions, "live"), 0)
    eq(#only(actions, "drop"), 1)
end)

test("a long monologue is cut at MAX_UTTERANCE and continues", function()
    local actions = simulate({ { 1, -70 }, { 25, -20 }, { 2, -70 } })
    local commits = only(actions, "commit")
    eq(#commits, 2)
    near(commits[1].endSec - commits[1].startSec, 20, 0.3)
    near(commits[2].startSec, commits[1].endSec, 1e-9, "continuation starts at the cut")
    eq(commits[2].segId, commits[1].segId + 1)
end)

test("two utterances get separate ids and don't overlap", function()
    local actions = simulate({ { 1, -70 }, { 2, -20 }, { 1.5, -70 }, { 2, -20 }, { 2, -70 } })
    local commits = only(actions, "commit")
    eq(#commits, 2)
    eq(commits[2].segId > commits[1].segId, true)
    eq(commits[2].startSec >= commits[1].endSec, true)
end)

test("stop forces a commit of an utterance still in progress", function()
    local actions = simulate({ { 1, -70 }, { 3, -20 } })
    local commits = only(actions, "commit")
    eq(#commits, 1)
    eq(commits[1].forced, true)
end)

test("quiet room tone below the floor margin is not speech", function()
    -- mic noise floor around -66 dBFS (measured on a real mic), speech at -25
    local actions = simulate({ { 3, -66 }, { 2, -25 }, { 2, -66 } })
    eq(#only(actions, "commit"), 1)
end)
