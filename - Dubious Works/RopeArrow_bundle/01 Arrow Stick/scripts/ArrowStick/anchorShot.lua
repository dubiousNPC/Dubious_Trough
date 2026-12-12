---@omw-context none

-- Pure impact classification for registered anchor projectiles. Rendering and
-- physical rays must agree closely, and only static objects or terrain pass.

local anchorShot = {
    MAX_RAY_DISAGREEMENT = 64,
    WATER_TOLERANCE = 1,
}

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function field(value, key)
    if value == nil then
        return nil, false
    end
    if type(value) == "table" then
        return rawget(value, key), true
    end
    local ok, result = pcall(function() return value[key] end)
    return ok and result or nil, ok
end

local function point(value)
    local x, ok_x = field(value, "x")
    local y, ok_y = field(value, "y")
    local z, ok_z = field(value, "z")
    if not ok_x or not ok_y or not ok_z
        or not finiteNumber(x)
        or not finiteNumber(y)
        or not finiteNumber(z)
    then
        return nil
    end
    return { x = x, y = y, z = z }
end

local function subtract(left, right)
    return {
        x = left.x - right.x,
        y = left.y - right.y,
        z = left.z - right.z,
    }
end

local function dot(left, right)
    return left.x * right.x + left.y * right.y + left.z * right.z
end

local function magnitude(value)
    return math.sqrt(dot(value, value))
end

local function normalized(value)
    value = point(value)
    if value == nil then
        return nil
    end
    local length = magnitude(value)
    if not finiteNumber(length) or length <= 1e-12 then
        return nil
    end
    return {
        x = value.x / length,
        y = value.y / length,
        z = value.z / length,
    }
end

local function distance(left, right)
    return magnitude(subtract(left, right))
end

local function hitSnapshot(result)
    local hit = field(result, "hit")
    local hit_position = point(field(result, "hitPos"))
    local hit_normal = point(field(result, "hitNormal"))
    local hit_object = field(result, "hitObject")
    if hit ~= true or hit_position == nil then
        return nil
    end
    return {
        position = hit_position,
        normal = hit_normal,
        object = hit_object,
    }
end

local function predicate(callback, value)
    if type(callback) ~= "function" or value == nil then
        return false
    end
    local ok, result = pcall(callback, value)
    return ok and result == true
end

function anchorShot.validate(params)
    params = params or {}
    local rendering = hitSnapshot(params.rendering)
    local physical = hitSnapshot(params.physical)
    local origin = point(params.origin)
    local direction = normalized(params.direction)
    if rendering == nil or physical == nil
        or origin == nil or direction == nil
    then
        return nil, "missing_hit"
    end

    if predicate(params.isActor, rendering.object)
        or predicate(params.isActor, physical.object)
    then
        return nil, "actor_hit"
    end

    local category
    if physical.object ~= nil then
        if not predicate(params.isStatic, physical.object) then
            return nil, "unsupported_object"
        end
        if rendering.object ~= physical.object then
            return nil, "ambiguous_object"
        end
        category = "static"
    else
        if rendering.object ~= nil then
            return nil, "ambiguous_object"
        end
        category = "terrain"
    end

    if distance(rendering.position, physical.position)
        > anchorShot.MAX_RAY_DISAGREEMENT
    then
        return nil, "ray_disagreement"
    end

    local impact_distance = distance(origin, physical.position)
    local water = hitSnapshot(params.water)
    if water ~= nil
        and distance(origin, water.position)
            <= impact_distance + anchorShot.WATER_TOLERANCE
    then
        return nil, "water_hit"
    end
    if finiteNumber(params.waterLevel)
        and physical.position.z < params.waterLevel
    then
        return nil, "underwater"
    end

    local normal = normalized(physical.normal)
        or normalized(rendering.normal)
        or { x = -direction.x, y = -direction.y, z = -direction.z }
    if dot(normal, direction) > 0 then
        normal.x = -normal.x
        normal.y = -normal.y
        normal.z = -normal.z
    end

    return {
        position = physical.position,
        normal = normal,
        direction = direction,
        hitCategory = category,
        hitObject = physical.object,
        distance = impact_distance,
    }
end

anchorShot.point = point
anchorShot.distance = function(left, right)
    left = point(left)
    right = point(right)
    return left ~= nil and right ~= nil and distance(left, right) or nil
end

return anchorShot
