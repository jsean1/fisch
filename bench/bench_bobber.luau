--[[
    Live benchmark: Auto Drop Bobber detection + load, baseline vs optimized.
    Run inside Roblox through the executor (reads files from the executor workspace).

    Method:
      - Same probe points are tested against both versions in ABBA order
        (baseline, optimized, optimized, baseline) to reduce drift.
      - Per-point timing wraps api.detectAt() itself with os.clock().
      - Timing is reported in milliseconds: min / p50 / p95 / max / mean.
      - Outputs are cross-checked so both versions must agree on every point.
      - Load test times loadstring(source) (compile) and compile+execute.
]]

local ITER = 120
local WARMUP = 12
local COMPILE_ITER = 60
local EXEC_ITER = 12

local Players = game:GetService("Players")
local LocalPlayer = Players.LocalPlayer
local root = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")

local function unload()
    local old = getgenv().__AutoBobberUnload
    if typeof(old) == "function" then
        pcall(old)
    end
end

local function loadScript(name)
    local src = readfile(name)
    local fn = assert(loadstring(src))
    fn()
    local api = getgenv().__AutoBobber
    assert(api and api.detectAt, "script did not expose api: " .. name)
    return api
end

local function summarize(samples)
    local n = #samples
    local sum = 0
    local sorted = table.clone(samples)
    table.sort(sorted)
    for i = 1, n do
        sum += sorted[i]
    end
    local function pct(p)
        local idx = math.clamp(math.ceil(n * p), 1, n)
        return sorted[idx]
    end
    return {
        n = n,
        minMs = sorted[1],
        p50Ms = pct(0.5),
        p95Ms = pct(0.95),
        maxMs = sorted[n],
        meanMs = sum / n,
    }
end

local points = {
    { id = "dock_covered", x = root.Position.X, z = root.Position.Z, y = root.Position.Y },
    { id = "open_water", x = 350, z = 237.4, y = 130.6 },
    { id = "shore_close", x = 357.5, z = 237.4, y = 133.9 },
    { id = "pond_open", x = 545, z = 309, y = 150.0 },
    { id = "dry_land_far", x = 370, z = 237.4, y = 133.9 },
    { id = "dry_land_near", x = 360, z = 237.4, y = 133.9 },
}

local function signature(target)
    if not target then
        return "nil"
    end
    return string.format("%s|%.2f|%.2f|%.2f|%.2f", target.mode, target.x, target.y, target.z, target.offset)
end

local function measurePass(api, raw, sigs, mismatches)
    for _, pt in ipairs(points) do
        local bucket = raw[pt.id]
        if not bucket then
            bucket = {}
            raw[pt.id] = bucket
        end
        for _ = 1, WARMUP do
            api.detectAt(pt.x, pt.z, pt.y)
        end
        local expected = signature(api.detectAt(pt.x, pt.z, pt.y))
        local seen = sigs[pt.id]
        if seen == nil then
            sigs[pt.id] = expected
        elseif seen ~= expected then
            mismatches[pt.id] = (mismatches[pt.id] or 0) + 1
        end
        for _ = 1, ITER do
            local t0 = os.clock()
            local target = api.detectAt(pt.x, pt.z, pt.y)
            local dtMs = (os.clock() - t0) * 1000
            bucket[#bucket + 1] = dtMs
            if signature(target) ~= expected then
                mismatches[pt.id] = (mismatches[pt.id] or 0) + 1
            end
        end
    end
end

local baselineSrc = readfile("baseline_auto_bobber.lua")
local optimizedSrc = readfile("auto_bobber.lua")

local out = {
    meta = {
        iterPerPass = ITER,
        passesPerVersion = 2,
        compileIter = COMPILE_ITER,
        execIter = EXEC_ITER,
        baselineBytes = #baselineSrc,
        optimizedBytes = #optimizedSrc,
    },
    points = points,
    raw = { baseline = {}, optimized = {} },
    signatures = { baseline = {}, optimized = {} },
    mismatches = { baseline = {}, optimized = {} },
}

-- ABBA: baseline -> optimized -> optimized -> baseline
unload()
local api = loadScript("baseline_auto_bobber.lua")
measurePass(api, out.raw.baseline, out.signatures.baseline, out.mismatches.baseline)
unload()

api = loadScript("auto_bobber.lua")
measurePass(api, out.raw.optimized, out.signatures.optimized, out.mismatches.optimized)
unload()

api = loadScript("auto_bobber.lua")
measurePass(api, out.raw.optimized, out.signatures.optimized, out.mismatches.optimized)
unload()

api = loadScript("baseline_auto_bobber.lua")
measurePass(api, out.raw.baseline, out.signatures.baseline, out.mismatches.baseline)
unload()

-- Summaries + cross-version equality check
out.detect = { baseline = {}, optimized = {} }
out.sameOutput = true
for _, pt in ipairs(points) do
    out.detect.baseline[pt.id] = summarize(out.raw.baseline[pt.id])
    out.detect.optimized[pt.id] = summarize(out.raw.optimized[pt.id])
    if out.signatures.baseline[pt.id] ~= out.signatures.optimized[pt.id] then
        out.sameOutput = false
    end
end

-- Compile-only benchmark
out.compile = {}
for name, src in pairs({ baseline = baselineSrc, optimized = optimizedSrc }) do
    local fn = assert(loadstring(src))
    fn = nil
    local samples = {}
    for _ = 1, COMPILE_ITER do
        local t0 = os.clock()
        local chunk = assert(loadstring(src))
        samples[#samples + 1] = (os.clock() - t0) * 1000
        chunk = nil
    end
    out.compile[name] = summarize(samples)
end

-- Compile + execute benchmark (includes unload of previous copy)
out.load = {}
for _, name in ipairs({ "baseline", "optimized" }) do
    local src = name == "baseline" and baselineSrc or optimizedSrc
    local samples = {}
    local warm = assert(loadstring(src))
    warm()
    warm = nil
    for _ = 1, EXEC_ITER do
        unload()
        task.wait(0.01)
        local t0 = os.clock()
        local chunk = assert(loadstring(src))
        chunk()
        samples[#samples + 1] = (os.clock() - t0) * 1000
        chunk = nil
    end
    out.load[name] = summarize(samples)
end

-- Leave the optimized version active
unload()
loadScript("auto_bobber.lua")
out.active = getgenv().__AutoBobber ~= nil

return out
