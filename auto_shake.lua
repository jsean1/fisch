--[[
    Auto Shake  —  Fisch lure-shake helper (client-side / local only)

    What it does:
      Every time a line is cast and the SHAKE prompt appears, it automatically
      presses the shake button the instant the game allows another press, until
      the lure finishes shaking and the fish bites.

    How it works:
      - Watches PlayerGui with Roblox connections (ChildAdded / ChildRemoved) and
        a RenderStepped loop for the shake UI ("shakeui").
      - Grabs the game's own click handler off the shake button's Activated
        signal with getconnections(), and calls it every frame. The game's own
        click logic decides when a press counts (its cooldown), so this hits at
        the fastest rate the game permits — no server spam.

    How to use:
      1. Set ENABLED below to true (on) or false (off).
      2. Execute this script with your executor.
      3. Cast your rod as usual — the shake phase completes on its own.
      4. Optional: press TOGGLE_KEY (RightShift) any time to switch it on/off live.
]]

-- ======================= ON / OFF =======================
local ENABLED = true                          -- true = auto shake ON, false = OFF
local TOGGLE_KEY = Enum.KeyCode.RightShift    -- live toggle key (set to nil for none)
-- ========================================================

if not game:IsLoaded() then
    game.Loaded:Wait()
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local LocalPlayer = Players.LocalPlayer
local PlayerGui = LocalPlayer:WaitForChild("PlayerGui")

-- Replace a previous copy of this script if it's still running
if typeof(getgenv) == "function" then
    local old = getgenv().__AutoShakeUnload
    if typeof(old) == "function" then
        pcall(old)
    end
end

local SHAKE_GUI_NAME = "shakeui"

local enabled = ENABLED
local connections = {}
local activeGui = nil
local activeHandlers = nil -- the game's Activated connection(s) on the shake button

local function bind(signal, fn)
    local conn = signal:Connect(fn)
    table.insert(connections, conn)
    return conn
end

-- The live shake ScreenGui while a lure-shake prompt is up
local function findShakeGui()
    local gui = PlayerGui:FindFirstChild(SHAKE_GUI_NAME)
    if gui and gui:IsA("ScreenGui") then
        return gui
    end
    return nil
end

-- Collect the game's click handler(s) connected to the shake button's Activated signal
local function resolveHandlers(gui)
    local handlers = {}
    if typeof(getconnections) ~= "function" then
        return handlers
    end

    local safezone = gui:FindFirstChild("safezone")
    if not safezone then
        return handlers
    end

    for _, d in ipairs(safezone:GetDescendants()) do
        if d:IsA("GuiButton") then
            local ok, conns = pcall(getconnections, d.Activated)
            if ok and conns then
                for _, c in ipairs(conns) do
                    if c.Enabled ~= false and c.Function ~= nil and c.LuaConnection ~= false then
                        table.insert(handlers, c)
                    end
                end
            end
        end
    end

    return handlers
end

-- Roblox connections: notice the shake UI appearing / disappearing immediately
bind(PlayerGui.ChildAdded, function(inst)
    if inst.Name == SHAKE_GUI_NAME and inst:IsA("ScreenGui") then
        activeGui = nil
        activeHandlers = nil
    end
end)

bind(PlayerGui.ChildRemoved, function(inst)
    if inst == activeGui then
        activeGui = nil
        activeHandlers = nil
    end
end)

-- Every frame while the shake UI is up: hit the shake button via the game's own handler
local function step()
    if not enabled then
        return
    end

    local gui = findShakeGui()
    if not gui then
        activeGui = nil
        activeHandlers = nil
        return
    end

    if activeGui ~= gui or not activeHandlers or #activeHandlers == 0 then
        activeGui = gui
        activeHandlers = resolveHandlers(gui)
        if #activeHandlers == 0 then
            -- button connection is made just after the UI is parented; retry next frame
            return
        end
    end

    for _, conn in ipairs(activeHandlers) do
        if conn.Enabled ~= false and conn.Function ~= nil then
            pcall(conn.Function)
        end
    end
end

bind(RunService.RenderStepped, step)

if TOGGLE_KEY then
    bind(UserInputService.InputBegan, function(input, gameProcessed)
        if gameProcessed then
            return
        end
        if input.KeyCode == TOGGLE_KEY then
            enabled = not enabled
            print(("[Auto Shake] %s"):format(enabled and "ON" or "OFF"))
        end
    end)
end

local function unload()
    for _, conn in ipairs(connections) do
        conn:Disconnect()
    end
    table.clear(connections)
    activeGui = nil
    activeHandlers = nil
    if typeof(getgenv) == "function" and getgenv().__AutoShakeUnload == unload then
        getgenv().__AutoShakeUnload = nil
    end
end

if typeof(getgenv) == "function" then
    getgenv().__AutoShakeUnload = unload
end

print(
    ("[Auto Shake] loaded — %s%s"):format(
        enabled and "ON" or "OFF",
        if TOGGLE_KEY then ", toggle with " .. TOGGLE_KEY.Name else ""
    )
)
