--[[
    Auto Progress  —  Fisch reel-minigame speed helper (client-side / local only)

    What it does:
      The moment a reel minigame is created, it adds +inf to the reel's
      Progress Speed and True Progress Speed (the two numbers the reel bar shows
      under the bar: "+inf% Progress Speed" / "+inf% True Progress Speed").
      The game computes reel progress from those efficiencies, so progress
      becomes infinite. On the very first frame the reel becomes active, the
      game's own minigame tick sees progress >= 100, calls EndMinigame() and
      sends its normal Reel/Finish payload (perfect catch, e = inf). The catch
      resolves in one frame instead of the usual ~10-20 seconds.

    Why it still waits ~2 seconds:
      The reel only starts accepting progress once the game puts the rod into
      its "Reeling" state (state 7 -> 8, ~2.2s after the reel starts). Finishing
      earlier gets the Reel/Finish silently rejected by the server (the rod
      hangs in the reeling state and then resets, no catch). So the script lets
      the game's own Reeling gate wake the reel and finishes on that first
      active frame — the fastest catch the server accepts.

    How to use:
      1. Set ENABLED below to true (on) or false (off).
      2. Execute this script with your executor.
      3. Fish as usual (cast / shake / hook) — every reel completes instantly
         once its bar becomes active.
      4. Optional: press TOGGLE_KEY (RightShift) any time to switch it on/off live.
]]

-- ======================= ON / OFF =======================
local ENABLED = true                          -- true = auto progress ON, false = OFF
local TOGGLE_KEY = Enum.KeyCode.RightShift    -- live toggle key (set to nil for none)
-- ========================================================

-- ======================= TUNING =========================
local INF = math.huge                         -- progress speed value (+inf%)

-- true = force the reel active immediately (1-frame finish). The server rejects
-- finishes that arrive before the rod's Reeling state, so keep this false.
local SKIP_STARTUP_DELAY = false

-- Seconds after reel creation to force the reel active (nil = let the game's
-- own ~2.2s Reeling gate start it). Tested safe values: nil; values below the
-- Reeling transition (~2.17s) are rejected by the server.
local WAKE_AFTER = nil

-- Seconds before the finished reel is destroyed (nil = game default 1.25s).
-- Shorter lets the next reel start sooner.
local FAST_CLEANUP_DELAY = 0.05
-- ========================================================

if not game:IsLoaded() then
    game.Loaded:Wait()
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- Replace a previous copy of this script if it's still running
if typeof(getgenv) == "function" then
    local old = getgenv().__AutoProgressUnload
    if typeof(old) == "function" then
        pcall(old)
    end
end

local ReelController = require(
    (ReplicatedStorage:WaitForChild("client"):WaitForChild("legacyControllers"):WaitForChild("ReelController")) :: any
)

local connections = {}
local function bind(signal, fn)
    local conn = signal:Connect(fn)
    table.insert(connections, conn)
    return conn
end

local enabled = ENABLED
local boosted = setmetatable({}, { __mode = "k" }) -- reels already boosted

-- Push progress efficiency to +inf (and optionally wake the reel)
local function boost(cur, reason)
    if not enabled or not cur or boosted[cur] then
        return
    end
    if not cur._active_modifiers then
        return
    end

    boosted[cur] = true

    -- Both efficiencies feed the progress math:
    --   progressefficiency      -> how fast the bar gains progress each tick
    --   trueprogressefficiency  -> multiplies the stored progress value
    -- force_add lands on top of any base/forced value, so fish with a forced
    -- or negative progress efficiency still evaluate to +inf.
    cur:AddModifier("progressefficiency", "force_add", INF)
    cur:AddModifier("trueprogressefficiency", "force_add", INF)

    if FAST_CLEANUP_DELAY and (cur.cleanup_delay or math.huge) > FAST_CLEANUP_DELAY then
        cur.cleanup_delay = FAST_CLEANUP_DELAY
    end

    if SKIP_STARTUP_DELAY then
        cur.ready = true
        cur.active = true
    elseif WAKE_AFTER then
        task.delay(WAKE_AFTER, function()
            if boosted[cur] and cur.reel and not cur.active then
                cur.ready = true
                cur.active = true
            end
        end)
    end

    print(("[Auto Progress] boosted %s — %s"):format(
        cur.fish and cur.fish.Name or "reel",
        reason or "reel created"
    ))
end

-- New reel: fires inside StartReel right after the reel UI is built
bind(ReelController.OnReelCreated, function(cur)
    boost(cur, "reel created")
end)

-- Fallback for a reel that was already running when the script loaded / toggled on
bind(RunService.RenderStepped, function()
    if not enabled then
        return
    end
    boost(ReelController.ActiveReel, "live reel")
end)

if TOGGLE_KEY then
    bind(UserInputService.InputBegan, function(input, gameProcessed)
        if gameProcessed then
            return
        end
        if input.KeyCode == TOGGLE_KEY then
            enabled = not enabled
            if enabled then
                boost(ReelController.ActiveReel, "toggled on")
            end
            print(("[Auto Progress] %s"):format(enabled and "ON" or "OFF"))
        end
    end)
end

local function unload()
    for _, conn in ipairs(connections) do
        conn:Disconnect()
    end
    table.clear(connections)
    if typeof(getgenv) == "function" and getgenv().__AutoProgressUnload == unload then
        getgenv().__AutoProgressUnload = nil
    end
end

if typeof(getgenv) == "function" then
    getgenv().__AutoProgressUnload = unload
end

print(
    ("[Auto Progress] loaded — %s%s"):format(
        enabled and "ON" or "OFF",
        if TOGGLE_KEY then ", toggle with " .. TOGGLE_KEY.Name else ""
    )
)
