--[[
    Auto Drop Bobber  —  Fisch cast helper (client-side / local only)

    What it does:
      Reacts only when YOU cast. After the bobber spawns it looks for fishing
      water underneath / close to you and moves that bobber onto the water:
        - Water directly below your body (including solid cover such as docks
          or bridges with water underneath) -> placed straight down at your
          exact X/Z, never in front of you.
        - No water below, but water within CLOSE_RADIUS studs -> placed on the
          nearest water surface beside you.
        - No water underneath or close -> nothing is touched; your cast lands
          exactly as the game intended.
      It never casts for you, never rotates your character, and never touches
      the bobber while disabled.

    How it works:
      - Event-driven: listens to the equipped rod's values.state changes. No
        Heartbeat / RenderStepped loop and no idle polling.
      - Water test: finds the fishing zone top at an X/Z, casts one ray from
        above to check for open water, and for covered spots (dock, bridge,
        overhang) checks that the water surface point is not buried inside
        solid map geometry before accepting it.
      - One cast = one water lookup, then one bobber placement.

    How to use:
      1. Set ENABLED below to true (on) or false (off).
      2. Execute this script with your executor.
      3. Cast your rod as usual.
      4. Optional: press TOGGLE_KEY (RightShift) any time to switch it on/off.
]]

-- ======================= ON / OFF =======================
local ENABLED = true                          -- true = auto drop bobber ON, false = OFF
local TOGGLE_KEY = Enum.KeyCode.RightShift    -- live toggle key (set to nil for none)
-- ========================================================

-- ======================= TUNING =========================
local DROP_HEIGHT = 1.5          -- studs above the water surface to release the bobber
local MAX_WATER_DEPTH = 30       -- deepest water zone (studs below you) still considered "below you"
local CLOSE_RADIUS = 3.0         -- if no water below, try the nearest water within this many studs
local CLOSE_RING_STEP = 0.5
local CLOSE_ARC_STEP = 0.75
local CLOSE_PUSH_IN = 1.0        -- nudge inside a close water edge so the bobber settles cleanly
local SURFACE_CLEARANCE = 0.35   -- overlap radius used to reject water buried inside solid map geometry
local BOBBER_WAIT = 1.2          -- seconds to wait for the bobber part after a cast state change
-- ========================================================

-- RodState.Searching = 5: the bobber has just left the rod tip. State 4
-- (Casting) is still anchored to the rod and must never be moved.
local CAST_STATES = { [5] = true }

if not game:IsLoaded() then
    game.Loaded:Wait()
end

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local UserInputService = game:GetService("UserInputService")
local LocalPlayer = Players.LocalPlayer

-- Replace a previous copy of this script if it's still running
if typeof(getgenv) == "function" then
    local old = getgenv().__AutoBobberUnload
    if typeof(old) == "function" then
        pcall(old)
    end
end

local enabled = ENABLED
local connections = {}
local stats = {
    casts = 0,
    placedBelow = 0,
    placedClose = 0,
    noWater = 0,
    missed = 0,
    lastDetectMs = 0,
    lastMode = nil,
    lastOffset = 0,
}

local function bind(signal, fn)
    local conn = signal:Connect(fn)
    table.insert(connections, conn)
    return conn
end

-- ===================== WATER DETECTION =====================

-- Highest top-face Y of any fishing-zone box covering (x, z).
local function zoneTopAt(parts, x, z)
    local top = nil
    for _, part in ipairs(parts) do
        local localPoint = part.CFrame:PointToObjectSpace(Vector3.new(x, part.Position.Y, z))
        local hx, hz = part.Size.X * 0.5, part.Size.Z * 0.5
        if math.abs(localPoint.X) <= hx and math.abs(localPoint.Z) <= hz then
            local y = (part.CFrame * Vector3.new(localPoint.X, part.Size.Y * 0.5, localPoint.Z)).Y
            if not top or y > top then
                top = y
            end
        end
    end
    return top
end

-- Returns the water surface Y when (x, z) has usable water, otherwise nil.
-- Solid cover (dock, bridge, overhang) is allowed as long as the water surface
-- point itself is not buried inside solid geometry (solid land over a real
-- water gap passes; water boxes hidden inside thick terrain do not).
local function waterSurfaceAt(parts, folder, x, z, rootY, rayParams, overlapParams)
    local top = zoneTopAt(parts, x, z)
    if not top then return nil end
    if top > rootY + 4 or top < rootY - MAX_WATER_DEPTH then return nil end

    local originY = math.max(rootY, top) + 1.5
    local hit = Workspace:Raycast(
        Vector3.new(x, originY, z),
        Vector3.new(0, -(originY - top + 1.5), 0),
        rayParams
    )
    if not hit then return nil end
    if hit.Instance:IsDescendantOf(folder) then
        return hit.Position.Y -- open water: first thing below is the water zone
    end
    if hit.Instance == Workspace.Terrain then
        return nil -- terrain sits above the water here
    end

    local blocking = Workspace:GetPartBoundsInRadius(
        Vector3.new(x, top - 0.05, z),
        SURFACE_CLEARANCE,
        overlapParams
    )
    if #blocking > 0 then
        return nil -- water surface is buried inside solid map geometry
    end
    return top -- solid cover with a real water gap underneath
end

-- Finds where the bobber should land for this cast.
-- Returns { x, y, z, mode = "below" | "close", offset } or nil when no water.
local function findWaterTarget(rootPos, char)
    local zones = Workspace:FindFirstChild("zones")
    local folder = zones and zones:FindFirstChild("fishing")
    if not folder then return nil end

    local parts = {}
    for _, child in ipairs(folder:GetChildren()) do
        if child:IsA("BasePart") then
            parts[#parts + 1] = child
        end
    end
    if #parts == 0 then return nil end

    local rayParams = RaycastParams.new()
    rayParams.FilterType = Enum.RaycastFilterType.Exclude
    rayParams.FilterDescendantsInstances = { char }

    local overlapParams = OverlapParams.new()
    overlapParams.FilterType = Enum.RaycastFilterType.Exclude
    overlapParams.FilterDescendantsInstances = { char, zones }
    overlapParams.MaxParts = 1

    local rx, ry, rz = rootPos.X, rootPos.Y, rootPos.Z

    -- 1. Directly below the body: exact X/Z, even under solid cover.
    local belowY = waterSurfaceAt(parts, folder, rx, rz, ry, rayParams, overlapParams)
    if belowY then
        return { x = rx, y = belowY, z = rz, mode = "below", offset = 0 }
    end

    -- 2. No water directly below: nearest water close to the player.
    local steps = math.floor(CLOSE_RADIUS / CLOSE_RING_STEP + 0.5)
    for step = 1, steps do
        local radius = step * CLOSE_RING_STEP
        local count = math.max(8, math.ceil((2 * math.pi * radius) / CLOSE_ARC_STEP))
        for i = 0, count - 1 do
            local angle = (i / count) * math.pi * 2
            local dx, dz = math.cos(angle) * radius, math.sin(angle) * radius
            local y = waterSurfaceAt(parts, folder, rx + dx, rz + dz, ry, rayParams, overlapParams)
            if y then
                local tx, tz, ty = rx + dx, rz + dz, y
                local nx, nz = tx + (dx / radius) * CLOSE_PUSH_IN, tz + (dz / radius) * CLOSE_PUSH_IN
                local pushedY = waterSurfaceAt(parts, folder, nx, nz, ry, rayParams, overlapParams)
                if pushedY then
                    tx, tz, ty = nx, nz, pushedY
                end
                return {
                    x = tx,
                    y = ty,
                    z = tz,
                    mode = "close",
                    offset = math.sqrt((tx - rx) ^ 2 + (tz - rz) ^ 2),
                }
            end
        end
    end

    return nil
end

-- ======================= CAST WATCHING =======================

local boundTool = nil
local boundState = nil
local activeCast = nil
local generation = 0
local stateConn = nil
local toolChildConn = nil
local boundChar = nil
local charConns = {}

local function disconnectAll(list)
    for _, conn in ipairs(list) do
        conn:Disconnect()
    end
    table.clear(list)
end

local function startCast(tool, state)
    generation += 1
    local token = generation
    activeCast = { tool = tool, token = token }
    stats.casts += 1

    task.spawn(function()
        local bobber = nil
        local started = os.clock()
        while token == generation and enabled do
            local child = tool:FindFirstChild("bobber")
            -- The released bobber is unanchored. While it is still anchored
            -- it is the visual sitting on the rod and physics would undo any
            -- write once the cast launches it.
            if child and child:IsA("BasePart") and not child.Anchored then
                bobber = child
                break
            end
            local value = state.Value
            if value ~= 5 then break end
            if os.clock() - started > BOBBER_WAIT then break end
            task.wait(0.005)
        end

        if token ~= generation or not enabled then return end
        if not bobber then
            stats.missed += 1
            return
        end

        local char = LocalPlayer.Character
        local root = char and char:FindFirstChild("HumanoidRootPart")
        if not (char and root) then return end

        local detectStart = os.clock()
        local target = findWaterTarget(root.Position, char)
        stats.lastDetectMs = (os.clock() - detectStart) * 1000
        if not target then
            stats.noWater += 1
            stats.lastMode = nil
            return
        end

        local placed = pcall(function()
            bobber.CFrame = CFrame.new(target.x, target.y + DROP_HEIGHT, target.z)
            bobber.AssemblyLinearVelocity = Vector3.zero
            bobber.AssemblyAngularVelocity = Vector3.zero
        end)
        if not placed then return end

        stats.lastMode = target.mode
        stats.lastOffset = target.offset
        if target.mode == "below" then
            stats.placedBelow += 1
        else
            stats.placedClose += 1
        end
    end)
end

local function onStateChanged(tool, state)
    if tool ~= boundTool or state ~= boundState then return end
    local value = state.Value
    if CAST_STATES[value] then
        if not enabled then return end
        if activeCast and activeCast.tool == tool then return end
        startCast(tool, state)
    else
        if activeCast and activeCast.tool == tool then
            activeCast = nil
            generation += 1
        end
    end
end

local function unbindTool()
    if stateConn then
        stateConn:Disconnect()
        stateConn = nil
    end
    if toolChildConn then
        toolChildConn:Disconnect()
        toolChildConn = nil
    end
    boundTool = nil
    boundState = nil
end

local function bindTool(tool)
    unbindTool()
    if not tool or not tool:IsA("Tool") then return end

    local values = tool:FindFirstChild("values")
    local state = values and values:FindFirstChild("state")
    if not (state and state:IsA("ValueBase")) then
        -- values/state can replicate a moment after the tool itself
        toolChildConn = tool.ChildAdded:Connect(function(child)
            if child.Name == "values" or child.Name == "state" then
                if boundTool ~= tool then
                    bindTool(tool)
                end
            end
        end)
        return
    end

    boundTool = tool
    boundState = state
    stateConn = state:GetPropertyChangedSignal("Value"):Connect(function()
        onStateChanged(tool, state)
    end)
end

local function setupCharacter(char)
    unbindTool()
    disconnectAll(charConns)
    activeCast = nil
    generation += 1
    boundChar = char
    if not char then return end

    local existing = char:FindFirstChildOfClass("Tool")
    if existing then
        bindTool(existing)
    end
    charConns[#charConns + 1] = char.ChildAdded:Connect(function(child)
        if child:IsA("Tool") then
            bindTool(child)
        end
    end)
    charConns[#charConns + 1] = char.ChildRemoved:Connect(function(child)
        if child == boundTool then
            unbindTool()
        end
    end)
end

-- ====================== PUBLIC / LIFECYCLE ======================

local api = {}

api.detectAt = function(x, z, rootY)
    local char = LocalPlayer.Character
    local root = char and char:FindFirstChild("HumanoidRootPart")
    if not (char and root) then return nil end
    local y = rootY or root.Position.Y
    local started = os.clock()
    local target = findWaterTarget(Vector3.new(x, y, z), char)
    return target, (os.clock() - started) * 1000
end
api.stats = stats

local function unload()
    enabled = false
    generation += 1
    activeCast = nil
    for _, conn in ipairs(connections) do
        conn:Disconnect()
    end
    table.clear(connections)
    unbindTool()
    disconnectAll(charConns)
    boundChar = nil
    if typeof(getgenv) == "function" then
        if getgenv().__AutoBobberUnload == unload then
            getgenv().__AutoBobberUnload = nil
        end
        if getgenv().__AutoBobber == api then
            getgenv().__AutoBobber = nil
        end
    end
end
api.unload = unload

setupCharacter(LocalPlayer.Character)
bind(LocalPlayer.CharacterAdded, function(char)
    setupCharacter(char)
end)
bind(LocalPlayer.CharacterRemoving, function()
    setupCharacter(nil)
end)

if TOGGLE_KEY then
    bind(UserInputService.InputBegan, function(input, gameProcessed)
        if gameProcessed then
            return
        end
        if input.KeyCode == TOGGLE_KEY then
            enabled = not enabled
            if not enabled then
                activeCast = nil
                generation += 1
            end
            print(("[Auto Drop Bobber] %s"):format(enabled and "ON" or "OFF"))
        end
    end)
end

if typeof(getgenv) == "function" then
    getgenv().__AutoBobberUnload = unload
    getgenv().__AutoBobber = api
end

print(
    ("[Auto Drop Bobber] loaded — %s%s"):format(
        enabled and "ON" or "OFF",
        if TOGGLE_KEY then ", toggle with " .. TOGGLE_KEY.Name else ""
    )
)
