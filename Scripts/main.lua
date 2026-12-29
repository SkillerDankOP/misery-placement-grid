local TAG = "[MiseryGrid] "
local function log(message) print(TAG .. message .. "\n") end

local T = Hub.translate({
    ru = {
        ["Placement grid"] = "Сетка размещения",
        ["Snap placement"] = "Привязка к сетке",
        ["Pause snapping while placing"] = "Пауза привязки при размещении",
        ["Snapping paused"] = "Привязка на паузе",
        ["Snapping on"] = "Привязка включена",
        ["Grid size (cm)"] = "Шаг сетки (см)",
        ["Rotation snap"] = "Шаг поворота",
        ["15 degrees"] = "15 градусов",
        ["45 degrees"] = "45 градусов",
        ["90 degrees"] = "90 градусов",
        ["Show grid"] = "Показывать сетку",
        ["Grid radius (m)"] = "Радиус сетки (м)",
        ["Align edges to grid"] = "Края по сетке",
        ["Snap to walls and furniture"] = "Прижимать к стенам и мебели",
        ["Alignment guides"] = "Направляющие выравнивания",
        ["Lock rotation to the R key"] = "Поворот только клавишей R",
        ["Keep last rotation"] = "Запоминать поворот",
        ["Show footprint"] = "Показывать контур",
    },
})

local settings = Hub.settings({
    title = "Placement grid",
    translate = T,
    { key = "snap", label = "Snap placement", type = "toggle", default = true },
    { key = "pauseKey", label = "Pause snapping while placing", type = "keybind", default = "G" },
    { key = "grid_size", label = "Grid size (cm)", type = "number", min = 10, max = 100, step = 5, default = 25 },
    {
        key = "rotation_step", label = "Rotation snap", type = "choice", default = "45",
        choices = { { value = "15", label = "15 degrees" }, { value = "45", label = "45 degrees" }, { value = "90", label = "90 degrees" } },
    },
    { key = "snap_edges", label = "Align edges to grid", type = "toggle", default = true },
    { key = "wall_snap", label = "Snap to walls and furniture", type = "toggle", default = true },
    { key = "guides", label = "Alignment guides", type = "toggle", default = true },
    { key = "rotation_lock", label = "Lock rotation to the R key", type = "toggle", default = false },
    { key = "keep_rotation", label = "Keep last rotation", type = "toggle", default = true },
    { key = "show_grid", label = "Show grid", type = "toggle", default = true },
    { key = "show_footprint", label = "Show footprint", type = "toggle", default = true },
    { key = "grid_extent", label = "Grid radius (m)", type = "number", min = 0.5, max = 4, step = 0.5, default = 1.5 },
})

local COMPONENT = "/Game/SurvivalGameKitV2/Components/BP_PlayerBuildingComponent.BP_PlayerBuildingComponent_C"
local BUILD_PART = "/Game/SurvivalGameKitV2/Blueprints/BuildParts/BP_MasterBuildPart.BP_MasterBuildPart_C"
local CUBE = "/Engine/BasicShapes/Cube.Cube"
local MESH_COMPONENT = "/Script/Engine.StaticMeshComponent"
local KISMET = "/Script/Engine.Default__KismetSystemLibrary"
local LINE_WIDTH, LINE_HEIGHT, LIFT, OUTLINE_WIDTH = 1.2, 0.4, 0.6, 2.4
local SESSION_GAP, CLEARANCE, TRACE_CHANNEL = 0.5, 0.5, 0
local GUIDE_RADIUS, GUIDE_SNAP, GUIDE_RESCAN, GUIDE_OVERHANG, GUIDE_MAX_SIZE, ALIGNED = 400, 8, 1, 20, 400, 1
local GUIDE_BUDGET, UPRIGHT, PLACING_GAP = 4, 0.7, 0.3
local NO_COLOR = { R = 0, G = 0, B = 0, A = 0 }
local TINTS = { guides = { R = 0.4, G = 0.22, B = 0.02, A = 1 } }
local OBJECT_TYPES = {}
for index = 0, 15 do OBJECT_TYPES[#OBJECT_TYPES + 1] = index end

local function valid(object)
    if object == nil then return false end
    local ok, result = pcall(function() return object:IsValid() end)
    return ok and result == true
end

local function try(fn)
    local ok, result = pcall(fn)
    if ok then return result end
end

local state = {
    hooked = {}, pools = { grid = {}, outline = {}, guides = {} }, owner = nil, keys = {}, lastSeen = -100, buildPart = nil,
    session = nil, lastYaw = nil, wall = nil, neighbors = nil, footprints = {}, placingAt = -100, paused = false,
}

local function buildPartClass()
    if not valid(state.buildPart) then state.buildPart = StaticFindObject(BUILD_PART) end
    return state.buildPart
end

local function frameFor(component)
    local actor = try(function() return component.ClientHitResult.Component:Get():GetOwner() end)
    local class = buildPartClass()
    if valid(actor) and valid(class) and try(function() return actor:IsA(class) end) == true then
        local grids = try(function() return actor.GridComponents:GetArrayNum() end) or 0
        if grids > 0 then
            local spot = try(function() return actor:K2_GetActorLocation() end)
            local yaw = try(function() return actor:K2_GetActorRotation().Yaw end)
            if spot and yaw then return { X = spot.X, Y = spot.Y, yaw = yaw } end
        end
    end
    return { X = 0, Y = 0, yaw = 0 }
end

local function round(value, step) return math.floor(value / step + 0.5) * step end

local function turnBetween(a, b) return (a - b + 180) % 360 - 180 end

local function rotate(x, y, degrees)
    local angle = math.rad(degrees)
    return x * math.cos(angle) - y * math.sin(angle), x * math.sin(angle) + y * math.cos(angle)
end

local function toLocal(frame, x, y) return rotate(x - frame.X, y - frame.Y, -frame.yaw) end

local function toWorld(frame, u, v)
    local x, y = rotate(u, v, frame.yaw)
    return frame.X + x, frame.Y + y
end

local function placing(component)
    if not valid(component) then return nil end
    if try(function() return component.PlacementOnGrid end) == true then return nil end
    if (try(function() return component.PlacementEnabled end) or 0) == 0 then return nil end
    local preview = try(function() return component.PreviewActor end)
    if valid(preview) then return preview end
end

local function meshBounds(preview, yaw)
    local class = StaticFindObject(MESH_COMPONENT)
    if not valid(class) then return nil end
    local origin = try(function() return preview:K2_GetActorLocation() end)
    local list = try(function() return preview:K2_GetComponentsByClass(class) end)
    if not origin or type(list) ~= "table" then return nil end
    local box
    for _, entry in ipairs(list) do
        local part = entry
        if not valid(part) then part = try(function() return entry:get() end) end
        if valid(part) and try(function() return part:IsVisible() end) == true then
            local low, high = {}, {}
            local place = try(function() return part:K2_GetComponentLocation() end)
            local turn = try(function() return part:K2_GetComponentRotation().Yaw end)
            local scale = try(function() return part:K2_GetComponentScale() end)
            if pcall(function() part:GetLocalBounds(low, high) end) and type(low.X) == "number" and type(high.X) == "number" and place and turn and scale then
                local offsetX, offsetY = rotate(place.X - origin.X, place.Y - origin.Y, -yaw)
                for _, corner in ipairs({ { low.X, low.Y }, { low.X, high.Y }, { high.X, low.Y }, { high.X, high.Y } }) do
                    local x, y = rotate(corner[1] * scale.X, corner[2] * scale.Y, turn - yaw)
                    x, y = x + offsetX, y + offsetY
                    box = box or { minX = x, maxX = x, minY = y, maxY = y, minZ = math.huge, maxZ = -math.huge }
                    box.minX, box.maxX = math.min(box.minX, x), math.max(box.maxX, x)
                    box.minY, box.maxY = math.min(box.minY, y), math.max(box.maxY, y)
                end
                local base = place.Z - origin.Z
                box.minZ = math.min(box.minZ, base + low.Z * scale.Z)
                box.maxZ = math.max(box.maxZ, base + high.Z * scale.Z)
            end
        end
    end
    if box and box.maxX - box.minX > 1 and box.maxY - box.minY > 1 then return box end
end

local function frameBox(box, turn)
    local result
    for _, corner in ipairs({ { box.minX, box.minY }, { box.minX, box.maxY }, { box.maxX, box.minY }, { box.maxX, box.maxY } }) do
        local u, v = rotate(corner[1], corner[2], turn)
        result = result or { minU = u, maxU = u, minV = v, maxV = v }
        result.minU, result.maxU = math.min(result.minU, u), math.max(result.maxU, u)
        result.minV, result.maxV = math.min(result.minV, v), math.max(result.maxV, v)
    end
    return result
end

local function startSession(preview, natural, control)
    local address = try(function() return preview:GetAddress() end)
    local session = state.session
    if session and session.address == address and os.clock() - state.lastSeen <= SESSION_GAP then return session end
    local base = control
    if settings.keep_rotation and state.lastYaw then base = state.lastYaw - (natural - control) end
    local yaw = try(function() return preview:K2_GetActorRotation().Yaw end) or natural
    local box = meshBounds(preview, yaw)
    state.session = { address = address, base = base, box = box }
    state.wall, state.neighbors = nil, nil
    log(box and string.format("placing: footprint %.0fx%.0f cm", box.maxX - box.minX, box.maxY - box.minY) or "placing: no footprint")
    return state.session
end

local function controlYaw(component)
    local owner = try(function() return component.OwningCharacter end)
    if not valid(owner) then return nil end
    return try(function() return owner:GetControlRotation().Yaw end)
end

local function blocking(component, hit)
    if not hit.bBlockingHit or type(hit.Distance) ~= "number" or hit.Distance < 1 then return nil end
    local part = try(function() return hit.Component:Get() end)
    if not valid(part) then return nil end
    local owner = try(function() return part:GetOwner() end)
    local character = try(function() return component.OwningCharacter end)
    if valid(owner) and valid(character) and owner:GetAddress() == character:GetAddress() then return nil end
    return hit.Distance
end

local function wallShift(component, preview, frame, u, v, z, box)
    local kismet = StaticFindObject(KISMET)
    if not valid(kismet) then return 0, 0 end
    local reach = settings.grid_size
    local centerU, centerV = u + (box.minU + box.maxU) / 2, v + (box.minV + box.maxV) / 2
    local halfU, halfV = (box.maxU - box.minU) / 2, (box.maxV - box.minV) / 2
    local height = z + math.max(2, math.min(box.height / 2, 50))
    local startX, startY = toWorld(frame, centerU, centerV)
    local function gap(du, dv, half)
        local endX, endY = toWorld(frame, centerU + du * (half + reach), centerV + dv * (half + reach))
        local hit = {}
        local ok = pcall(function()
            kismet:LineTraceSingle(preview, { X = startX, Y = startY, Z = height }, { X = endX, Y = endY, Z = height },
                TRACE_CHANNEL, false, {}, 0, hit, true, NO_COLOR, NO_COLOR, 0)
        end)
        local distance = ok and blocking(component, hit)
        if not distance then return nil end
        return distance - half - CLEARANCE
    end
    local function axis(half, du, dv)
        local ahead, behind = gap(du, dv, half), gap(-du, -dv, half)
        if ahead and (not behind or math.abs(ahead) <= math.abs(behind)) then return ahead end
        if behind then return -behind end
        return 0
    end
    return axis(halfU, 1, 0), axis(halfV, 0, 1)
end

local function address(object) return try(function() return object:GetAddress() end) end

local function footprint(actor, budget)
    local key = address(actor)
    local spot = try(function() return actor:K2_GetActorLocation() end)
    local yaw = try(function() return actor:K2_GetActorRotation().Yaw end)
    if not key or not spot or not yaw then return nil end
    local cached = state.footprints[key]
    if cached ~= nil and cached.X == spot.X and cached.Y == spot.Y and cached.yaw == yaw then return cached.corners and cached end
    if budget.left <= 0 then
        budget.short = true
        return nil
    end
    budget.left = budget.left - 1
    local box = meshBounds(actor, yaw)
    local entry = { X = spot.X, Y = spot.Y, yaw = yaw, actor = actor }
    if box and box.maxX - box.minX <= GUIDE_MAX_SIZE and box.maxY - box.minY <= GUIDE_MAX_SIZE then
        entry.corners = {}
        for _, corner in ipairs({ { box.minX, box.minY }, { box.maxX, box.maxY } }) do
            local x, y = rotate(corner[1], corner[2], yaw)
            entry.corners[#entry.corners + 1] = { X = spot.X + x, Y = spot.Y + y }
        end
    end
    state.footprints[key] = entry
    return entry.corners and entry
end

local function nearby(component, preview, spot)
    local scan = state.neighbors
    if scan and os.clock() - scan.at < GUIDE_RESCAN then return scan.list end
    local kismet, class = StaticFindObject(KISMET), buildPartClass()
    local list = {}
    state.neighbors = { at = os.clock(), list = list }
    for key, entry in pairs(state.footprints) do
        if not valid(entry.actor) then state.footprints[key] = nil end
    end
    if not valid(kismet) or not valid(class) then return list end
    local skip = { [address(preview) or 0] = true }
    local collision = try(function() return component.PreviewCollision end)
    if valid(collision) then skip[address(collision)] = true end
    local found = {}
    pcall(function() kismet:SphereOverlapActors(preview, spot, GUIDE_RADIUS, OBJECT_TYPES, class, {}, found) end)
    local budget = { left = GUIDE_BUDGET }
    for _, entry in ipairs(found) do
        local actor = entry
        if not valid(actor) then actor = try(function() return entry:get() end) end
        if valid(actor) and not skip[address(actor)] then
            local shape = footprint(actor, budget)
            if shape then list[#list + 1] = shape end
        end
    end
    if budget.short then state.neighbors.at = os.clock() - GUIDE_RESCAN end
    return list
end

local function inFrame(neighbors, frame)
    local result = {}
    for _, entry in ipairs(neighbors) do
        local turn = entry.yaw - frame.yaw
        if math.abs(turnBetween(turn, round(turn, 90))) <= ALIGNED then
            local u1, v1 = toLocal(frame, entry.corners[1].X, entry.corners[1].Y)
            local u2, v2 = toLocal(frame, entry.corners[2].X, entry.corners[2].Y)
            result[#result + 1] = { minU = math.min(u1, u2), maxU = math.max(u1, u2), minV = math.min(v1, v2), maxV = math.max(v1, v2) }
        end
    end
    return result
end

local function align(position, low, high, neighbors, lowKey, highKey)
    local best
    for _, other in ipairs(neighbors) do
        local otherLow, otherHigh = other[lowKey], other[highKey]
        local matches = {
            { otherLow, low }, { otherHigh, high }, { otherLow, high }, { otherHigh, low },
            { (otherLow + otherHigh) / 2, (low + high) / 2 },
        }
        for _, match in ipairs(matches) do
            local delta = match[1] - (position + match[2])
            if math.abs(delta) <= GUIDE_SNAP and (not best or math.abs(delta) < math.abs(best.delta)) then
                best = { delta = delta, at = match[1], other = other }
            end
        end
    end
    return best
end

local function destroyPool(pool)
    for _, line in ipairs(pool) do
        if valid(line) then pcall(function() line:K2_DestroyComponent(line) end) end
    end
end

local function hidePool(name)
    for _, line in ipairs(state.pools[name]) do
        if valid(line) then pcall(function() line:SetVisibility(false, false) end) end
    end
    state.keys[name] = nil
end

local function hideLines()
    hidePool("grid")
    hidePool("outline")
    hidePool("guides")
end

local function ensureLines(owner, name, count, material)
    if state.owner ~= owner then
        for key, pool in pairs(state.pools) do
            destroyPool(pool)
            state.pools[key] = {}
        end
        state.owner, state.keys = owner, {}
    end
    local pool = state.pools[name]
    for index = #pool, 1, -1 do
        if not valid(pool[index]) then table.remove(pool, index) end
    end
    local mesh = StaticFindObject(CUBE)
    if not valid(mesh) and type(LoadAsset) == "function" then mesh = try(function() return LoadAsset(CUBE) end) end
    local class = StaticFindObject(MESH_COMPONENT)
    if not valid(mesh) or not valid(class) then return nil end
    local identity = { Translation = { X = 0, Y = 0, Z = 0 }, Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Scale3D = { X = 1, Y = 1, Z = 1 } }
    while #pool < count do
        local line = try(function() return owner:AddComponentByClass(class, false, identity, false) end)
        if not valid(line) then return nil end
        pcall(function() line:SetCollisionEnabled(0) end)
        pcall(function() line:SetGenerateOverlapEvents(false) end)
        pcall(function() line:SetCastShadow(false) end)
        pcall(function() line:SetAbsolute(true, true, true) end)
        pcall(function() line:SetStaticMesh(mesh) end)
        if valid(material) then
            pcall(function() line:SetMaterial(0, material) end)
            local tint = TINTS[name]
            local dynamic = tint and try(function() return line:CreateDynamicMaterialInstance(0, material, FName("None")) end)
            if valid(dynamic) then pcall(function() dynamic:SetVectorParameterValue(FName("Color"), tint) end) end
        end
        pool[#pool + 1] = line
    end
    return pool
end

local function placeLine(line, x, y, z, yaw, length, width)
    pcall(function()
        line:K2_SetWorldLocationAndRotation({ X = x, Y = y, Z = z }, { Pitch = 0, Yaw = yaw, Roll = 0 }, false, {}, true)
        line:SetWorldScale3D({ X = length / 100, Y = width / 100, Z = LINE_HEIGHT / 100 })
        line:SetVisibility(true, false)
    end)
end

local function drawPool(component, name, key, count, place)
    if key == state.keys[name] then return end
    local owner = try(function() return component.OwningCharacter end)
    if not valid(owner) then return end
    local pool = ensureLines(owner, name, count, try(function() return component.EnabledMaterial end))
    if not pool then return end
    state.keys[name] = key
    for index, line in ipairs(pool) do
        if not valid(line) then
            state.keys[name] = nil
        elseif index > count then
            pcall(function() line:SetVisibility(false, false) end)
        else
            place(index, line)
        end
    end
end

local function drawGrid(component, frame, centerU, centerV, z)
    local size = settings.grid_size
    local half = math.max(1, math.floor(settings.grid_extent * 100 / size))
    local perAxis = half * 2 + 1
    local length = half * 2 * size
    local key = string.format("%.1f|%.1f|%.1f|%.2f|%d|%.1f", centerU, centerV, z, frame.yaw, half, size)
    drawPool(component, "grid", key, perAxis * 2, function(index, line)
        local along = index <= perAxis
        local offset = ((index - 1) % perAxis - half) * size
        local u, v = centerU, centerV
        if along then v = v + offset else u = u + offset end
        local x, y = toWorld(frame, u, v)
        placeLine(line, x, y, z + LIFT, frame.yaw + (along and 0 or 90), length, LINE_WIDTH)
    end)
end

local function drawOutline(component, box, x, y, z, yaw)
    local key = string.format("%.1f|%.1f|%.1f|%.2f", x, y, z, yaw)
    local midX, midY = (box.minX + box.maxX) / 2, (box.minY + box.maxY) / 2
    local sizeX, sizeY = box.maxX - box.minX, box.maxY - box.minY
    local sides = {
        { midX, box.minY, 0, sizeX }, { midX, box.maxY, 0, sizeX },
        { box.minX, midY, 90, sizeY }, { box.maxX, midY, 90, sizeY },
    }
    drawPool(component, "outline", key, #sides, function(index, line)
        local side = sides[index]
        local dx, dy = rotate(side[1], side[2], yaw)
        placeLine(line, x + dx, y + dy, z + LIFT * 2, yaw + side[3], side[4] + OUTLINE_WIDTH, OUTLINE_WIDTH)
    end)
end

local function drawGuides(component, frame, guides, z)
    if #guides == 0 then
        if state.keys.guides then hidePool("guides") end
        return
    end
    local parts = {}
    for _, guide in ipairs(guides) do parts[#parts + 1] = string.format("%s%.1f|%.1f|%.1f", guide.across and "v" or "u", guide.at, guide.from, guide.to) end
    local key = string.format("%.1f|%.2f|", z, frame.yaw) .. table.concat(parts, "|")
    drawPool(component, "guides", key, #guides, function(index, line)
        local guide = guides[index]
        local middle = (guide.from + guide.to) / 2
        local u, v = guide.at, middle
        if guide.across then u, v = middle, guide.at end
        local x, y = toWorld(frame, u, v)
        placeLine(line, x, y, z + LIFT * 3, frame.yaw + (guide.across and 0 or 90), guide.to - guide.from, OUTLINE_WIDTH)
    end)
end

local function guideSpan(guide, low, high, otherLow, otherHigh, across)
    return {
        at = guide.at, across = across,
        from = math.min(low, otherLow) - GUIDE_OVERHANG, to = math.max(high, otherHigh) + GUIDE_OVERHANG,
    }
end

-- WHY: the game turns wall pieces to face the surface they hang on and puts them exactly at the hit point, so a
-- grid step or yaw change pushes them into the wall; floor and ceiling pieces stay upright and still snap.
local function onWall(rotation)
    return math.abs(math.cos(math.rad(rotation.Pitch)) * math.cos(math.rad(rotation.Roll))) < UPRIGHT
end

local function snap(component)
    local preview = placing(component)
    if not preview then return end
    local builder = try(function() return component.OwningCharacter end)
    if not valid(builder) or try(function() return builder:IsLocallyControlled() end) ~= true then return end
    local spot = try(function() return preview:K2_GetActorLocation() end)
    local rotation = try(function() return preview:K2_GetActorRotation() end)
    local control = controlYaw(component)
    if not spot or not rotation or not control then return end
    state.placingAt = os.clock()
    if state.paused or onWall(rotation) then return end
    local session = startSession(preview, rotation.Yaw, control)
    state.lastSeen = os.clock()
    local applied = session.applied
    if applied and math.abs(spot.X - applied.X) < 0.01 and math.abs(spot.Y - applied.Y) < 0.01 and math.abs(turnBetween(rotation.Yaw, applied.yaw)) < 0.01 then return end
    local frame = frameFor(component)
    local size = settings.grid_size
    local yaw = rotation.Yaw
    if settings.rotation_lock then yaw = rotation.Yaw - control + session.base end
    if settings.snap then
        local step = tonumber(settings.rotation_step) or 45
        yaw = round(yaw - frame.yaw, step) + frame.yaw
    end
    yaw = turnBetween(yaw, 0)
    local u, v = toLocal(frame, spot.X, spot.Y)
    local box = session.box and frameBox(session.box, yaw - frame.yaw)
    if box then box.height = session.box.maxZ - session.box.minZ end
    local guideU, guideV
    if settings.snap then
        if settings.guides and box then
            local neighbors = inFrame(nearby(component, preview, spot), frame)
            guideU = align(u, box.minU, box.maxU, neighbors, "minU", "maxU")
            guideV = align(v, box.minV, box.maxV, neighbors, "minV", "maxV")
        end
        local function gridded(value, low)
            if settings.snap_edges and box then return round(value + low, size) - low end
            return round(value, size)
        end
        u = guideU and u + guideU.delta or gridded(u, box and box.minU or 0)
        v = guideV and v + guideV.delta or gridded(v, box and box.minV or 0)
        if settings.wall_snap and box then
            local key = string.format("%.1f|%.1f|%.1f|%.2f|%.2f|%d", u, v, spot.Z, yaw, frame.yaw, size)
            if not state.wall or state.wall.key ~= key then
                local shiftU, shiftV = wallShift(component, preview, frame, u, v, spot.Z, box)
                state.wall = { key = key, u = shiftU, v = shiftV }
            end
            u, v = u + state.wall.u, v + state.wall.v
            if math.abs(state.wall.u) > CLEARANCE * 2 then guideU = nil end
            if math.abs(state.wall.v) > CLEARANCE * 2 then guideV = nil end
        end
    end
    local x, y = toWorld(frame, u, v)
    if math.abs(x - spot.X) > 0.01 or math.abs(y - spot.Y) > 0.01 or math.abs(turnBetween(yaw, rotation.Yaw)) > 0.01 then
        pcall(function()
            preview:K2_SetActorLocationAndRotation({ X = x, Y = y, Z = spot.Z }, { Pitch = rotation.Pitch, Yaw = yaw, Roll = rotation.Roll }, false, {}, true)
        end)
    end
    session.applied = { X = x, Y = y, yaw = yaw }
    state.lastYaw = yaw
    if settings.show_grid then
        drawGrid(component, frame, round(u, size), round(v, size), spot.Z)
    elseif state.keys.grid then
        hidePool("grid")
    end
    if settings.show_footprint and session.box then
        drawOutline(component, session.box, x, y, spot.Z, yaw)
    elseif state.keys.outline then
        hidePool("outline")
    end
    local guides = {}
    if guideU then guides[#guides + 1] = guideSpan(guideU, v + box.minV, v + box.maxV, guideU.other.minV, guideU.other.maxV, false) end
    if guideV then guides[#guides + 1] = guideSpan(guideV, u + box.minU, u + box.maxU, guideV.other.minU, guideV.other.maxU, true) end
    drawGuides(component, frame, guides, spot.Z)
end

local HOOKS = { "GroundCheck", "PreviewLocation" }

local function hooked()
    for _, name in ipairs(HOOKS) do
        if not state.hooked[name] then return false end
    end
    return true
end

local function hook()
    if hooked() then return true end
    if not valid(StaticFindObject(COMPONENT .. ":PreviewLocation")) then return false end
    for _, name in ipairs(HOOKS) do
        if not state.hooked[name] then
            state.hooked[name] = pcall(function()
                RegisterHook(COMPONENT .. ":" .. name, function(context)
                    local started = os.clock()
                    local done, problem = pcall(snap, context:get())
                    local spent = (os.clock() - started) * 1000
                    if spent >= 4 and os.clock() - (state.slowAt or -100) > 1 then
                        state.slowAt = os.clock()
                        log(string.format("slow snap %.1fms", spent))
                    end
                    if not done and not state.reported then
                        state.reported = true
                        log("snap failed: " .. tostring(problem))
                    end
                end)
            end)
            if state.hooked[name] then log("hooked " .. name) end
        end
    end
    return hooked()
end

settings.onPress("pauseKey", function()
    if os.clock() - state.placingAt > PLACING_GAP then return end
    state.paused = not state.paused
    if state.paused then hideLines() end
    Hub.notify(T(state.paused and "Snapping paused" or "Snapping on"))
end)

LoopInGameThreadWithDelay(1000, function() pcall(hook) end)
LoopInGameThreadWithDelay(100, function()
    if (state.keys.grid or state.keys.outline or state.keys.guides) and os.clock() - state.lastSeen > 0.15 then pcall(hideLines) end
end)
Hub.onUnload(function()
    for key, pool in pairs(state.pools) do
        destroyPool(pool)
        state.pools[key] = {}
    end
end)
log("START grid=" .. settings.grid_size .. " rotation=" .. settings.rotation_step)
