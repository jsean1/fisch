--[[
    Auto Drop Bobber  -  Fisch cast helper (client-side / local only)

    What it does:
      Reacts only when YOU cast. After your bobber leaves the rod it moves the
      bobber onto fishing water:
        1. Water directly below your body -> placed straight down at your
           exact X/Z, never in front of you. This includes solid cover with
           real water underneath it (docks, piers, bridges, overhangs).
        2. No usable water below, but water within CLOSE_RADIUS studs ->
           placed on the nearest water surface close to you.
        3. No water below or close -> nothing is touched; your cast lands
           exactly as the game intended.
      It never casts for you, never rotates your character, and never writes to
      the character, camera or HumanoidRootPart.

    How it works:
      - Event-driven: only listens to the equipped rod's values.state. There
        is no Heartbeat / RenderStepped loop and no idle polling.
      - Placement starts at state 5 (Searching), once the bobber is actually
        unanchored from the rod. State 4 (Casting) is the bobber still attached
        to the rod tip and is ignored.
      - Covered-water test: finds the fishing-zone surface at an X/Z, casts
        one ray down to look for open water, and for solid cover checks that
        the water surface point itself is clear (not buried in terrain / solid
        map geometry). Solid cover over real water passes; dry land does not.
      - Fishing-zone boxes, ring-search offsets, raycast params and overlap
        params are cached, so one cast normally costs one zone scan, one ray
        and one CFrame write.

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
local MAX_WATER_DEPTH = 30       -- deepest water surface (studs below you) still treated as "below you"
local CLOSE_RADIUS = 3.0         -- if no water below, search this far around your body for water
local CLOSE_RING_STEP = 0.5      -- ring spacing of the close-water search
local CLOSE_ARC_STEP = 0.75      -- spacing along each ring
local CLOSE_PUSH_IN = 1.0        -- extra nudge inside a found close-water edge
local SURFACE_CLEARANCE = 0.35   -- radius tested at the water surface to reject water buried in solid geometry
local BOBBER_WAIT = 1.2          -- seconds to wait for the bobber to be released after state 5
-- ========================================================

-- RodState.Searching = 5. State 4 (Casting) is still attached to the rod.
local CAST_STATE = 5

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

-- Cached fishing-zone data. Each entry is an axis-aligned box in the normal
-- case; if a zone is rotated, the rotated path is kept as a fallback.
local zoneList = {}
local zoneLookup = {}
local zoneFolder = nil
local zoneConnAdded = nil
local zoneConnRemoved = nil

local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude

local overlapParams = OverlapParams.new()
overlapParams.FilterType = Enum.RaycastFilterType.Exclude
overlapParams.MaxParts = 1

local function setFilters(char)
    local zonesRoot = Workspace:FindFirstChild("zones")
    if char then
        rayParams.FilterDescendantsInstances = { char }
        if zonesRoot then
            overlapParams.FilterDescendantsInstances = { char, zonesRoot }
        else
            overlapParams.FilterDescendantsInstances = { char }
        end
    else
        rayParams.FilterDescendantsInstances = {}
        if zonesRoot then
            overlapParams.FilterDescendantsInstances = { zonesRoot }
        else
            overlapParams.FilterDescendantsInstances = {}
        end
    end
end

local function rebuildZones()
    table.clear(zoneList)
    table.clear(zoneLookup)
    setFilters(LocalPlayer.Character)
    if not zoneFolder then return end

    for _, child in ipairs(zoneFolder:GetChildren()) do
        if child:IsA("BasePart") then
            local cf = child.CFrame
            local size = child.Size
            local hx, hy, hz = size.X * 0.5, size.Y * 0.5, size.Z * 0.5
            local cx, cy, cz = cf.Position.X, cf.Position.Y, cf.Position.Z
            local r, u = cf.RightVector, cf.UpVector
            local axisAligned = math.abs(r.Y) < 1e-4 and math.abs(r.Z) < 1e-4
                and math.abs(u.X) < 1e-4 and math.abs(u.Z) < 1e-4

            local entry = { part = child }
            if axisAligned then
                entry.axisAligned = true
                entry.minX, entry.maxX = cx - hx, cx + hx
                entry.minZ, entry.maxZ = cz - hz, cz + hz
                entry.top = cy + hy
            else
                entry.cframe = cf
                entry.cy = cy
                entry.hx, entry.hy, entry.hz = hx, hy, hz
            end
            zoneList[#zoneList + 1] = entry
            zoneLookup[child] = true
        end
    end
end

local function attachZoneFolder(folder)
    if zoneConnAdded then zoneConnAdded:Disconnect() end
    if zoneConnRemoved then zoneConnRemoved:Disconnect() end
    zoneConnAdded, zoneConnRemoved = nil, nil
    zoneFolder = folder
    if folder then
        zoneConnAdded = folder.ChildAdded:Connect(rebuildZones)
        zoneConnRemoved = folder.ChildRemoved:Connect(rebuildZones)
    end
    rebuildZones()
end

local function refreshZoneFolder()
    local zones = Workspace:FindFirstChild("zones")
    local folder = zones and zones:FindFirstChild("fishing")
    if folder ~= zoneFolder or (folder and folder.Parent == nil) then
        attachZoneFolder(folder)
    elseif folder and #zoneList == 0 and #folder:GetChildren() > 0 then
        rebuildZones()
    end
end

-- Highest top-face Y of any fishing-zone box covering (x, z).
local function zoneTopAt(x, z)
    local top = nil
    local list = zoneList
    for i = 1, #list do
        local zone = list[i]
        if zone.axisAligned then
            if x >= zone.minX and x <= zone.maxX and z >= zone.minZ and z <= zone.maxZ then
                local y = zone.top
                if not top or y > top then
                    top = y
                end
            end
        else
            local cf = zone.cframe
            local p = cf:PointToObjectSpace(Vector3.new(x, zone.cy, z))
            if math.abs(p.X) <= zone.hx and math.abs(p.Z) <= zone.hz then
                local y = (cf * Vector3.new(p.X, zone.hy, p.Z)).Y
                if not top or y > top then
                    top = y
                end
            end
        end
    end
    return top
end

-- Returns the water surface Y when (x, z) has usable water, otherwise nil.
-- Solid cover (dock, pier, bridge, overhang) is allowed as long as the water
-- surface point itself is not buried inside solid geometry.
local function waterSurfaceAt(x, z, rootY)
    local top = zoneTopAt(x, z)
    if not top then return nil end
    if top > rootY + 4 or top < rootY - MAX_WATER_DEPTH then return nil end

    local originY = (rootY > top and rootY or top) + 1.5
    local hit = Workspace:Raycast(
        Vector3.new(x, originY, z),
        Vector3.new(0, -(originY - top + 1.5), 0),
        rayParams
    )
    if not hit then return nil end
    if zoneLookup[hit.Instance] then
        return hit.Position.Y -- open water: first thing below is a fishing zone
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
        return nil -- water surface is buried inside solid geometry
    end
    return top -- solid cover with a real water gap underneath
end

-- Ring-search offsets for close water, built once in increasing radius order.
local closeProbes = {}
do
    local steps = math.floor(CLOSE_RADIUS / CLOSE_RING_STEP + 0.5)
    for step = 1, steps do
        local radius = step * CLOSE_RING_STEP
        local count = math.max(8, math.ceil((2 * math.pi * radius) / CLOSE_ARC_STEP))
        local push = 1 + CLOSE_PUSH_IN / radius
        for i = 0, count - 1 do
            local angle = (i / count) * math.pi * 2
            local dx, dz = math.cos(angle) * radius, math.sin(angle) * radius
            closeProbes[#closeProbes + 1] = {
                x = dx,
                z = dz,
                px = dx * push,
                pz = dz * push,
            }
        end
    end
end

-- Finds where the bobber should land for this cast.
-- Returns targetX, targetY, targetZ, mode ("below" | "close"), offset; or nil.
local function findWaterTarget(rx, ry, rz)
    refreshZoneFolder()
    if #zoneList == 0 then return nil end

    -- 1. Directly below the body: exact X/Z, including under solid cover.
    local y = waterSurfaceAt(rx, rz, ry)
    if y then
        return rx, y, rz, "below", 0
    end

    -- 2. No usable water directly below: nearest water close to the body.
    local probes = closeProbes
    for i = 1, #probes do
        local probe = probes[i]
        local tx, tz = rx + probe.x, rz + probe.z
        local ringY = waterSurfaceAt(tx, tz, ry)
        if ringY then
            local nx, nz = rx + probe.px, rz + probe.pz
            local pushedY = waterSurfaceAt(nx, nz, ry)
            if pushedY then
                tx, tz, ringY = nx, nz, pushedY
            end
            local ox, oz = tx - rx, tz - rz
            return tx, ringY, tz, "close", math.sqrt(ox * ox + oz * oz)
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
            if state.Value ~= CAST_STATE then break end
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
        local rx, ry, rz = root.Position.X, root.Position.Y, root.Position.Z
        local tx, ty, tz, mode, offset = findWaterTarget(rx, ry, rz)
        stats.lastDetectMs = (os.clock() - detectStart) * 1000
        if not tx then
            stats.noWater += 1
            stats.lastMode = nil
            return
        end

        local placed = pcall(function()
            bobber.CFrame = CFrame.new(tx, ty + DROP_HEIGHT, tz)
            bobber.AssemblyLinearVelocity = Vector3.zero
            bobber.AssemblyAngularVelocity = Vector3.zero
        end)
        if not placed then return end

        stats.lastMode = mode
        stats.lastOffset = offset
        if mode == "below" then
            stats.placedBelow += 1
        else
            stats.placedClose += 1
        end
    end)
end

local function onStateChanged(tool, state)
    if tool ~= boundTool or state ~= boundState then return end
    if state.Value == CAST_STATE then
        if not enabled then return end
        if activeCast and activeCast.tool == tool then return end
        startCast(tool, state)
    elseif activeCast and activeCast.tool == tool then
        activeCast = nil
        generation += 1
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
    setFilters(char)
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
    local tx, ty, tz, mode, offset = findWaterTarget(x, y, z)
    local elapsed = (os.clock() - started) * 1000
    if not tx then return nil, elapsed end
    return { x = tx, y = ty, z = tz, mode = mode, offset = offset }, elapsed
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
    if zoneConnAdded then zoneConnAdded:Disconnect() end
    if zoneConnRemoved then zoneConnRemoved:Disconnect() end
    zoneConnAdded, zoneConnRemoved = nil, nil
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
refreshZoneFolder()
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
    ("[Auto Drop Bobber] loaded - %s%s"):format(
        enabled and "ON" or "OFF",
        if TOGGLE_KEY then ", toggle with " .. TOGGLE_KEY.Name else ""
    )
)
