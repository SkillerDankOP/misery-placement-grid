local TAG = "[MiseryGrid] "
local function log(message) print(TAG .. message .. "\n") end

local settings = Hub.settings({
    title = "Placement grid",
    translate = Hub.translate({
        ru = {
            ["Placement grid"] = "Сетка размещения",
            ["Snap placement"] = "Привязка к сетке",
            ["Grid size (cm)"] = "Шаг сетки (см)",
            ["Rotation snap"] = "Шаг поворота",
            ["15 degrees"] = "15 градусов",
            ["45 degrees"] = "45 градусов",
            ["90 degrees"] = "90 градусов",
            ["Show grid"] = "Показывать сетку",
            ["Grid radius (m)"] = "Радиус сетки (м)",
        },
    }),
    { key = "snap", label = "Snap placement", type = "toggle", default = true },
    { key = "grid_size", label = "Grid size (cm)", type = "number", min = 10, max = 100, step = 5, default = 25 },
    {
        key = "rotation_step", label = "Rotation snap", type = "choice", default = "45",
        choices = { { value = "15", label = "15 degrees" }, { value = "45", label = "45 degrees" }, { value = "90", label = "90 degrees" } },
    },
    { key = "show_grid", label = "Show grid", type = "toggle", default = true },
    { key = "grid_extent", label = "Grid radius (m)", type = "number", min = 0.5, max = 4, step = 0.5, default = 1.5 },
})

local COMPONENT = "/Game/SurvivalGameKitV2/Components/BP_PlayerBuildingComponent.BP_PlayerBuildingComponent_C"
local BUILD_PART = "/Game/SurvivalGameKitV2/Blueprints/BuildParts/BP_MasterBuildPart.BP_MasterBuildPart_C"
local CUBE = "/Engine/BasicShapes/Cube.Cube"
local LINE_WIDTH, LINE_HEIGHT, LIFT = 1.2, 0.4, 0.6

local function valid(object)
    if object == nil then return false end
    local ok, result = pcall(function() return object:IsValid() end)
    return ok and result == true
end

local function try(fn)
    local ok, result = pcall(fn)
    if ok then return result end
end

local state = { hooked = false, lines = {}, owner = nil, frameKey = nil, lastSeen = -100, buildPart = nil }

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

local function toLocal(frame, x, y)
    local angle = math.rad(-frame.yaw)
    local dx, dy = x - frame.X, y - frame.Y
    return dx * math.cos(angle) - dy * math.sin(angle), dx * math.sin(angle) + dy * math.cos(angle)
end

local function toWorld(frame, u, v)
    local angle = math.rad(frame.yaw)
    return frame.X + u * math.cos(angle) - v * math.sin(angle), frame.Y + u * math.sin(angle) + v * math.cos(angle)
end

local function placing(component)
    if not valid(component) then return nil end
    if try(function() return component.PlacementOnGrid end) == true then return nil end
    if (try(function() return component.PlacementEnabled end) or 0) == 0 then return nil end
    local preview = try(function() return component.PreviewActor end)
    if valid(preview) then return preview end
end

local function hideLines()
    for _, line in ipairs(state.lines) do
        if valid(line) then pcall(function() line:SetVisibility(false, false) end) end
    end
    state.frameKey = nil
end

local function ensureLines(owner, count, material)
    if state.owner ~= owner then
        for _, line in ipairs(state.lines) do
            if valid(line) then pcall(function() line:K2_DestroyComponent(line) end) end
        end
        state.lines, state.owner, state.frameKey = {}, owner, nil
    end
    local mesh = StaticFindObject(CUBE)
    if not valid(mesh) and type(LoadAsset) == "function" then mesh = try(function() return LoadAsset(CUBE) end) end
    local class = StaticFindObject("/Script/Engine.StaticMeshComponent")
    if not valid(mesh) or not valid(class) then return false end
    local identity = { Translation = { X = 0, Y = 0, Z = 0 }, Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Scale3D = { X = 1, Y = 1, Z = 1 } }
    while #state.lines < count do
        local line = try(function() return owner:AddComponentByClass(class, false, identity, false) end)
        if not valid(line) then return false end
        pcall(function() line:SetCollisionEnabled(0) end)
        pcall(function() line:SetGenerateOverlapEvents(false) end)
        pcall(function() line:SetCastShadow(false) end)
        pcall(function() line:SetAbsolute(true, true, true) end)
        pcall(function() line:SetStaticMesh(mesh) end)
        if valid(material) then pcall(function() line:SetMaterial(0, material) end) end
        state.lines[#state.lines + 1] = line
    end
    return true
end

local function drawGrid(component, preview, frame, centerU, centerV, z)
    local size = settings.grid_size
    local half = math.max(1, math.floor(settings.grid_extent * 100 / size))
    local key = string.format("%.1f|%.1f|%.1f|%.2f|%d|%.1f", centerU, centerV, z, frame.yaw, half, size)
    if key == state.frameKey then return end
    local owner = try(function() return component.OwningCharacter end)
    if not valid(owner) then return end
    local perAxis = half * 2 + 1
    if not ensureLines(owner, perAxis * 2, try(function() return component.EnabledMaterial end)) then return end
    state.frameKey = key
    local length = half * 2 * size
    for index, line in ipairs(state.lines) do
        if index > perAxis * 2 then
            pcall(function() line:SetVisibility(false, false) end)
        else
            local along = index <= perAxis
            local offset = ((index - 1) % perAxis - half) * size
            local u, v = centerU, centerV
            if along then v = v + offset else u = u + offset end
            local x, y = toWorld(frame, u, v)
            local yaw = frame.yaw + (along and 0 or 90)
            pcall(function()
                line:K2_SetWorldLocationAndRotation({ X = x, Y = y, Z = z + LIFT }, { Pitch = 0, Yaw = yaw, Roll = 0 }, false, {}, true)
                line:SetWorldScale3D({ X = length / 100, Y = LINE_WIDTH / 100, Z = LINE_HEIGHT / 100 })
                line:SetVisibility(true, false)
            end)
        end
    end
end

local function snap(component)
    local preview = placing(component)
    if not preview then return end
    state.lastSeen = os.clock()
    local spot = try(function() return preview:K2_GetActorLocation() end)
    local rotation = try(function() return preview:K2_GetActorRotation() end)
    if not spot or not rotation then return end
    local frame = frameFor(component)
    local size = settings.grid_size
    local u, v = toLocal(frame, spot.X, spot.Y)
    if settings.snap then
        local snappedU, snappedV = round(u, size), round(v, size)
        local x, y = toWorld(frame, snappedU, snappedV)
        local step = tonumber(settings.rotation_step) or 45
        local yaw = round(rotation.Yaw - frame.yaw, step) + frame.yaw
        if math.abs(x - spot.X) > 0.01 or math.abs(y - spot.Y) > 0.01 or math.abs(yaw - rotation.Yaw) > 0.01 then
            pcall(function()
                preview:K2_SetActorLocationAndRotation({ X = x, Y = y, Z = spot.Z }, { Pitch = rotation.Pitch, Yaw = yaw, Roll = rotation.Roll }, false, {}, true)
            end)
        end
        u, v = snappedU, snappedV
    end
    if settings.show_grid then
        drawGrid(component, preview, frame, round(u, size), round(v, size), spot.Z)
    elseif state.frameKey then
        hideLines()
    end
end

local function hook()
    if state.hooked then return true end
    if not valid(StaticFindObject(COMPONENT .. ":PreviewLocation")) then return false end
    local ok = true
    for _, name in ipairs({ "GroundCheck", "PreviewLocation" }) do
        ok = pcall(function()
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
        end) and ok
    end
    state.hooked = ok
    if ok then log("hooked placement preview") end
    return ok
end

LoopInGameThreadWithDelay(1000, function() pcall(hook) end)
LoopInGameThreadWithDelay(100, function()
    if state.frameKey and os.clock() - state.lastSeen > 0.15 then pcall(hideLines) end
end)
Hub.onUnload(function()
    for _, line in ipairs(state.lines) do
        if valid(line) then pcall(function() line:K2_DestroyComponent(line) end) end
    end
    state.lines = {}
end)
log("START grid=" .. settings.grid_size .. " rotation=" .. settings.rotation_step)
