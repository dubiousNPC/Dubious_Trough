---@omw-context none

-- Opt-in registered-shot policy. Provenance and engine vectors stay in PLAYER;
-- placement continues to use the existing schema-1 request and timer payload.
local anchorShot = require("scripts.ArrowStick.anchorShot")

local renderImpact = {
    SEGMENT_TOLERANCE = 1,
    BLOCKER_TOLERANCE = 1,
    TERRAIN_TOLERANCE = 1,
    WATER_TOLERANCE = 1,
}

local function finite(value)
    return type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end

local function subtract(left, right)
    return { x = left.x - right.x, y = left.y - right.y, z = left.z - right.z }
end

local function dot(left, right)
    return left.x * right.x + left.y * right.y + left.z * right.z
end

local function normalize(value)
    local length = math.sqrt(dot(value, value))
    if not finite(length) or length <= 1e-12 then return nil end
    return { x = value.x / length, y = value.y / length, z = value.z / length }, length
end

local function snapshot(result, origin, direction, length, provenance)
    if (type(result) ~= "table" and type(result) ~= "userdata")
        or type(result.hit) ~= "boolean" then
        return nil, "unknown_query"
    end
    if result.hit == false then return false end

    local position = anchorShot.point(result.hitPos)
    if not position then return nil, "invalid_position" end
    local offset = subtract(position, origin)
    local distance = dot(offset, direction)
    if not finite(distance) or distance <= 1e-6
        or distance > length + renderImpact.SEGMENT_TOLERANCE then
        return nil, "outside_segment"
    end
    local lateral = {
        x = offset.x - distance * direction.x,
        y = offset.y - distance * direction.y,
        z = offset.z - distance * direction.z,
    }
    if dot(lateral, lateral) > renderImpact.SEGMENT_TOLERANCE ^ 2 then
        return nil, "off_axis"
    end
    return {
        position = position,
        enginePosition = result.hitPos,
        normal = anchorShot.point(result.hitNormal),
        hitObject = result.hitObject,
        distance = distance,
        provenance = provenance,
    }
end

function renderImpact.validate(params)
    local origin = anchorShot.point(params.origin)
    local destination = anchorShot.point(params.destination)
    if not origin or not destination then return nil, "invalid_segment" end
    local direction, length = normalize(subtract(destination, origin))
    if not direction then return nil, "invalid_segment" end

    local rendering, renderingError = snapshot(params.rendering, origin, direction, length, "rendering")
    local physical, physicalError = snapshot(params.physical, origin, direction, length, "physical")
    local water, waterError = snapshot(params.water, origin, direction, length, "water")
    if rendering == nil or physical == nil or water == nil then
        return nil, renderingError or physicalError or waterError
    end
    if not rendering and not physical then return nil, "missing_hit" end

    local terrain
    if params.terrain ~= nil then
        local terrainError
        terrain, terrainError = snapshot(params.terrain, origin, direction, length, "heightmap")
        if terrain == nil then return nil, terrainError end
    end

    local candidates = { rendering, physical }
    for _, candidate in ipairs(candidates) do
        if candidate then
            local object = candidate.hitObject
            if object ~= nil then
                if not params.isValid(object) then return nil, "invalid_object" end
                -- Native projectiles are not intercepted by visual-only anchors.
                if params.isActor(object) then return nil, "actor_hit" end
                if params.isStatic(object) then candidate.hitCategory = "static" end
            elseif terrain and terrain.hitObject == nil then
                local difference = subtract(candidate.position, terrain.position)
                if dot(difference, difference) <= renderImpact.TERRAIN_TOLERANCE ^ 2 then
                    candidate.hitCategory = "terrain"
                end
            end
        end
    end

    local selected
    for _, candidate in ipairs(candidates) do
        if candidate and candidate.hitCategory
            and (not selected or candidate.distance < selected.distance) then
            selected = candidate
        end
    end
    if not selected then return nil, "unsupported_surface" end
    for _, candidate in ipairs(candidates) do
        if candidate and not candidate.hitCategory
            and candidate.distance <= selected.distance + renderImpact.BLOCKER_TOLERANCE then
            return nil, "blocked_surface"
        end
    end

    if water and water.distance <= selected.distance + renderImpact.WATER_TOLERANCE then
        return nil, "water_hit"
    end
    if params.waterLevel ~= nil then
        if not finite(params.waterLevel) then return nil, "invalid_water_level" end
        if selected.position.z < params.waterLevel then return nil, "underwater" end
    end

    local normal = selected.normal and normalize(selected.normal)
    if not normal then return nil, "invalid_normal" end
    local facing = dot(normal, direction)
    if math.abs(facing) <= 1e-6 then return nil, "grazing_normal" end
    if facing > 0 then
        normal = { x = -normal.x, y = -normal.y, z = -normal.z }
    end
    selected.normal = normal
    selected.direction = direction
    return selected
end

return renderImpact
