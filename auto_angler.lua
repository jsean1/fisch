--[[
    Auto Angler  —  Fisch reel-minigame helper (client-side / local only)

    What it does:
      While the reel minigame is running, it pins the control bar directly onto
      the fish every frame, so the fish is always "on the bar" and progress fills.
      You still cast / hook / reel in as normal — the bar just plays the minigame.

    How to use:
      1. Set ENABLED below to true (on) or false (off).
      2. Execute this script with your executor.
      3. Cast and fish as usual; the bar locks onto the fish automatically.
      4. Optional: press TOGGLE_KEY (RightShift) any time to switch it on/off live.
]]

-- ======================= ON / OFF =======================
local ENABLED = true                          -- true = auto angler ON, false = OFF
local TOGGLE_KEY = Enum.KeyCode.RightShift    -- live toggle key (set to nil for none)
-- ========================================================

if not game:IsLoaded() then
    game.Loaded:Wait()
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local LocalPlayer = Players.LocalPlayer

-- Replace a previous copy of this script if it's still running
if typeof(getgenv) == "function" then
    local old = getgenv().__AutoAnglerUnload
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
local controlling = false

-- Returns the live reel-minigame controller while a minigame is actually running.
local function getActiveReel()
    local cur = ReelController.ActiveReel
    if not (cur and cur.active) then
        return nil
    end
    if not cur.core or not cur.core.rod or not cur.core.fish then
        return nil
    end
    if cur.core.rod.Disabled or cur.core.fish.Disabled then
        return nil
    end
    return cur
end

-- Where the bar should sit: on the fish (or the midpoint of all fish markers)
local function getFishPos(cur)
    local fp = cur.fishPosition
    local markers = cur.core.markers and cur.core.markers.Markers
    if markers and #markers > 0 then
        local lo, hi = fp, fp
        for _, marker in ipairs(markers) do
            local p = marker.Fish:GetPosition()
            if p < lo then lo = p end
            if p > hi then hi = p end
        end
        fp = (lo + hi) * 0.5
    end
    return fp
end

-- Called every frame: pin the bar to the fish.
local function step()
    local cur = getActiveReel()

    if not cur then
        controlling = false
        return
    end

    local rod = cur.core.rod
    local fish = cur.core.fish

    if not enabled then
        if controlling then
            -- behave as if the mouse button was released
            rod.CurrentInputDirection = -1
            controlling = false
        end
        return
    end

    controlling = true

    local targetPos = getFishPos(cur)
    local fishVel = fish.CurrentVelocity or 0

    -- Snap the bar onto the fish and let it glide with the fish's own velocity
    -- between frames, so the game's own tick keeps it there smoothly.
    cur.barPosition = targetPos
    rod.CurrentVelocity = fishVel
    rod.CurrentInputDirection = if fishVel >= 0 then 1 else -1
end

bind(RunService.Heartbeat, step)

if TOGGLE_KEY then
    bind(UserInputService.InputBegan, function(input, gameProcessed)
        if gameProcessed then
            return
        end
        if input.KeyCode == TOGGLE_KEY then
            enabled = not enabled
            if not enabled then
                local cur = getActiveReel()
                if cur then
                    cur.core.rod.CurrentInputDirection = -1
                end
                controlling = false
            end
            print(("[Auto Angler] %s"):format(enabled and "ON" or "OFF"))
        end
    end)
end

local function unload()
    local cur = getActiveReel()
    if cur and controlling then
        pcall(function()
            cur.core.rod.CurrentInputDirection = -1
        end)
    end
    for _, conn in ipairs(connections) do
        conn:Disconnect()
    end
    table.clear(connections)
    if typeof(getgenv) == "function" and getgenv().__AutoAnglerUnload == unload then
        getgenv().__AutoAnglerUnload = nil
    end
end

if typeof(getgenv) == "function" then
    getgenv().__AutoAnglerUnload = unload
end

print(
    ("[Auto Angler] loaded — %s%s"):format(
        enabled and "ON" or "OFF",
        if TOGGLE_KEY then ", toggle with " .. TOGGLE_KEY.Name else ""
    )
)
