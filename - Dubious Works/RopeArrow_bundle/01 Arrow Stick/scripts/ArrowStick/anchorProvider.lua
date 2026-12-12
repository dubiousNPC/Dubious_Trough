---@omw-context global | player | none

-- Versioned contracts for specialized projectile consumers. The provider
-- keeps ordinary Arrow Stick behavior isolated while registered records use a
-- strict request/event path with GLOBAL authority over object placement.

local provider = {
    API_VERSION = 1,
    INTERFACE_NAME = "ArrowStickAnchorProvider_v1",
    PLACEMENT_SCHEMA_VERSION = 1,
    ANCHOR_SCHEMA_VERSION = 1,
    ANCHOR_EVENT = "ArrowStick_AnchorPlaced_v1",

    MAX_REGISTERED_PROJECTILES = 16,
    MAX_SAFE_INTEGER = 9007199254740991,
    MAX_ABS_COORDINATE = 1000000000000,
    MAX_RECORD_ID_BYTES = 128,
    MAX_CONSUMER_ID_BYTES = 64,
    MAX_SHOT_TOKEN_BYTES = 96,
    MAX_SPACE_KEY_BYTES = 256,
    MAX_MATERIAL_BYTES = 64,
    MAX_FLIGHT_TIME = 30,
    MAX_PLACEMENT_LATENESS = 2,
    MAX_ANCHOR_AGE = 2,
    MAX_FUTURE_SKEW = 0.1,
}

local PLACEMENT_KEYS = {
    firingPosition = true,
    rayOrigin = true,
    schemaVersion = true,
    shotToken = true,
    source = true,
    recordId = true,
    position = true,
    normal = true,
    direction = true,
    proposedSpaceKey = true,
    hitCategory = true,
    estimatedFlightTime = true,
    firedAt = true,
}

local POLICY_KEYS = {
    schemaVersion = true,
    consumerId = true,
    recordId = true,
    bypassStickChance = true,
    surfacePolicy = true,
    despawnPolicy = true,
    eventName = true,
}

local ANCHOR_KEYS = {
    firingPosition = true,
    rayOrigin = true,
    schemaVersion = true,
    shotToken = true,
    source = true,
    item = true,
    recordId = true,
    position = true,
    normal = true,
    direction = true,
    proposedSpaceKey = true,
    hitCategory = true,
    material = true,
    estimatedFlightTime = true,
    placedAt = true,
}

local POINT_KEYS = {
    x = true,
    y = true,
    z = true,
}

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function boundedNumber(value)
    return finiteNumber(value)
        and math.abs(value) <= provider.MAX_ABS_COORDINATE
end

local function plainTable(value)
    return type(value) == "table" and getmetatable(value) == nil
end

local function exactKeys(value, allowed)
    if not plainTable(value) then
        return false
    end
    for key in next, value do
        if type(key) ~= "string" or not allowed[key] then
            return false
        end
    end
    return true
end

local function boundedText(value, maximum)
    return type(value) == "string"
        and value ~= ""
        and #value <= maximum
        and value:find("[%z\1-\31\127]") == nil
end

local function sanitizeMaterial(value)
    if value == nil then
        return nil
    end
    return boundedText(value, provider.MAX_MATERIAL_BYTES)
        and value or nil
end

local function normalizedRecordId(value)
    if not boundedText(value, provider.MAX_RECORD_ID_BYTES) then
        return nil
    end
    return string.lower(value)
end

local function identifier(value, maximum)
    return boundedText(value, maximum)
        and value:match("^[%w%._:%-]+$") ~= nil
end

local function consumerId(value)
    return boundedText(value, provider.MAX_CONSUMER_ID_BYTES)
        and value:match("^[a-z0-9][a-z0-9%._%-]*$") ~= nil
end

local function validSpaceKey(value)
    if not boundedText(value, provider.MAX_SPACE_KEY_BYTES) then
        return false
    end
    local interior = "interior:"
    local exterior = "exterior:"
    return (value:sub(1, #interior) == interior and #value > #interior)
        or (value:sub(1, #exterior) == exterior and #value > #exterior)
end

local function objectCandidate(value)
    local kind = type(value)
    return kind == "userdata" or kind == "table"
end

local function eventPoint(value)
    if not exactKeys(value, POINT_KEYS)
        or not boundedNumber(rawget(value, "x"))
        or not boundedNumber(rawget(value, "y"))
        or not boundedNumber(rawget(value, "z"))
    then
        return nil
    end
    return {
        x = rawget(value, "x"),
        y = rawget(value, "y"),
        z = rawget(value, "z"),
    }
end

local function guardedField(value, key)
    if value == nil then
        return nil, false
    end
    local ok, result = pcall(function() return value[key] end)
    if not ok then
        return nil, false
    end
    return result, true
end

-- Convert OpenMW vectors or plain test fixtures into detached event data.
local function plainVector(value)
    local x, ok_x = guardedField(value, "x")
    local y, ok_y = guardedField(value, "y")
    local z, ok_z = guardedField(value, "z")
    if not ok_x or not ok_y or not ok_z
        or not boundedNumber(x)
        or not boundedNumber(y)
        or not boundedNumber(z)
    then
        return nil
    end
    return { x = x, y = y, z = z }
end

local function opaqueId(value)
    if type(value) == "string"
        and value ~= ""
        and #value <= provider.MAX_SPACE_KEY_BYTES
        and value:find("[%z\1-\31\127]") == nil
    then
        return value
    end
    return nil
end

local function exteriorFlag(cell)
    local value, readable = guardedField(cell, "isExterior")
    if not readable then
        return nil
    end
    if type(value) == "function" then
        local ok, result = pcall(value, cell)
        if not ok then
            return nil
        end
        value = result
    end
    if type(value) ~= "boolean" then
        return nil
    end
    return value
end

function provider.spaceKeyForCell(cell)
    local is_exterior = exteriorFlag(cell)
    if is_exterior == nil then
        return nil, "invalid_space_key"
    end
    local id
    if is_exterior then
        id = opaqueId(guardedField(cell, "worldSpaceId"))
        if id == nil then
            id = opaqueId(guardedField(cell, "id"))
        end
        if id ~= nil then
            local result = "exterior:" .. id
            if validSpaceKey(result) then
                return result
            end
            return nil, "invalid_space_key"
        end
    else
        id = opaqueId(guardedField(cell, "id"))
        if id ~= nil then
            local result = "interior:" .. id
            if validSpaceKey(result) then
                return result
            end
            return nil, "invalid_space_key"
        end
    end
    return nil, "invalid_space_key"
end

local function normalizedEventVector(value)
    local point = eventPoint(value)
    if point == nil then
        return nil
    end
    local magnitude = math.sqrt(
        point.x * point.x + point.y * point.y + point.z * point.z
    )
    if not finiteNumber(magnitude)
        or magnitude <= 1e-12
        or math.abs(magnitude - 1) > 0.05
    then
        return nil
    end
    return {
        x = point.x / magnitude,
        y = point.y / magnitude,
        z = point.z / magnitude,
    }
end

local function copyPolicy(value)
    return {
        schemaVersion = value.schemaVersion,
        consumerId = value.consumerId,
        recordId = value.recordId,
        bypassStickChance = value.bypassStickChance,
        surfacePolicy = value.surfacePolicy,
        despawnPolicy = value.despawnPolicy,
        eventName = value.eventName,
    }
end

local function samePolicy(left, right)
    for key in next, POLICY_KEYS do
        if left[key] ~= right[key] then
            return false
        end
    end
    return true
end

local recordAllowed

function provider.validateRegistrationPolicy(value)
    if not exactKeys(value, POLICY_KEYS)
        or rawget(value, "schemaVersion") ~= provider.API_VERSION
        or not consumerId(rawget(value, "consumerId"))
        or rawget(value, "bypassStickChance") ~= true
        or rawget(value, "surfacePolicy") ~= "static_terrain_only"
        or rawget(value, "despawnPolicy") ~= "consumer_owned"
        or rawget(value, "eventName") ~= provider.ANCHOR_EVENT
    then
        return nil, "malformed_policy"
    end
    local record_id = normalizedRecordId(rawget(value, "recordId"))
    if record_id == nil then
        return nil, "malformed_policy"
    end
    local result = copyPolicy(value)
    result.recordId = record_id
    return result
end

function provider.validatePlacementRequest(payload, policy)
    policy = policy or {}
    if not exactKeys(payload, PLACEMENT_KEYS)
        or rawget(payload, "schemaVersion")
            ~= provider.PLACEMENT_SCHEMA_VERSION
        or not identifier(
            rawget(payload, "shotToken"),
            provider.MAX_SHOT_TOKEN_BYTES
        )
    then
        return nil, "malformed"
    end

    local source = rawget(payload, "source")
    if not objectCandidate(source) then
        return nil, "malformed"
    end
    if policy.expectedSource ~= nil and source ~= policy.expectedSource then
        return nil, "wrong_source"
    end

    local record_id = normalizedRecordId(rawget(payload, "recordId"))
    if record_id == nil then
        return nil, "malformed"
    end
    if not recordAllowed(record_id, policy) then
        return nil, "wrong_record"
    end

    local position_value = rawget(payload, "position")
    local normal_value = rawget(payload, "normal")
    local direction_value = rawget(payload, "direction")
    if position_value == normal_value
        or position_value == direction_value
        or normal_value == direction_value
    then
        return nil, "malformed"
    end
    local position = eventPoint(position_value)
    local normal = normalizedEventVector(normal_value)
    local direction = normalizedEventVector(direction_value)
    local firing_value = rawget(payload, "firingPosition")
    local firing_position = eventPoint(firing_value)
    -- Where the rays that chose the impact started: the camera.
    local ray_origin_value = rawget(payload, "rayOrigin")
    local ray_origin = eventPoint(ray_origin_value)
    if position == nil or normal == nil or direction == nil
        or (firing_value ~= nil and firing_position == nil)
        or (ray_origin_value ~= nil and ray_origin == nil) then
        return nil, "malformed"
    end

    local proposed_space = rawget(payload, "proposedSpaceKey")
    if not validSpaceKey(proposed_space) then
        return nil, "malformed"
    end
    if policy.currentSpaceKey ~= nil
        and proposed_space ~= policy.currentSpaceKey
    then
        return nil, "wrong_space"
    end

    local category = rawget(payload, "hitCategory")
    if category ~= "terrain" and category ~= "static" then
        return nil, "unsupported_surface"
    end

    local flight_time = rawget(payload, "estimatedFlightTime")
    local fired_at = rawget(payload, "firedAt")
    if not finiteNumber(flight_time)
        or flight_time < 0
        or flight_time > provider.MAX_FLIGHT_TIME
        or not finiteNumber(fired_at)
        or fired_at < 0
    then
        return nil, "malformed"
    end
    if finiteNumber(policy.now) then
        local due_at = fired_at + flight_time
        local future_skew = finiteNumber(policy.maxFutureSkew)
            and math.max(0, policy.maxFutureSkew)
            or provider.MAX_FUTURE_SKEW
        local maximum_lateness = finiteNumber(policy.maxLateness)
            and math.max(0, policy.maxLateness)
            or provider.MAX_PLACEMENT_LATENESS
        if policy.now < due_at - future_skew then
            return nil, "early"
        end
        if policy.now > due_at + maximum_lateness then
            return nil, "stale"
        end
    end

    return {
        schemaVersion = provider.PLACEMENT_SCHEMA_VERSION,
        shotToken = rawget(payload, "shotToken"),
        source = source,
        recordId = record_id,
        position = position,
        normal = normal,
        direction = direction,
        proposedSpaceKey = proposed_space,
        hitCategory = category,
        estimatedFlightTime = flight_time,
        firedAt = fired_at,
        firingPosition = firing_position,
        rayOrigin = ray_origin,
    }
end

recordAllowed = function(record_id, policy)
    if policy.expectedRecordId ~= nil then
        return record_id == normalizedRecordId(policy.expectedRecordId)
    end
    if type(policy.allowedRecordIds) == "table" then
        return policy.allowedRecordIds[record_id] == true
    end
    return true
end

local function validateTimestamp(value, policy)
    if not finiteNumber(value) or value < 0 then
        return nil, "malformed"
    end
    local now = policy.now
    if finiteNumber(now) then
        local maximum_age = finiteNumber(policy.maxAge)
            and math.max(0, policy.maxAge) or provider.MAX_ANCHOR_AGE
        local future_skew = finiteNumber(policy.maxFutureSkew)
            and math.max(0, policy.maxFutureSkew) or provider.MAX_FUTURE_SKEW
        if value < now - maximum_age then
            return nil, "stale"
        end
        if value > now + future_skew then
            return nil, "future"
        end
    end
    return true
end

function provider.validateAnchorPlacement(payload, policy)
    policy = policy or {}
    if not exactKeys(payload, ANCHOR_KEYS)
        or rawget(payload, "schemaVersion")
            ~= provider.ANCHOR_SCHEMA_VERSION
        or not identifier(
            rawget(payload, "shotToken"),
            provider.MAX_SHOT_TOKEN_BYTES
        )
    then
        return nil, "malformed"
    end

    local source = rawget(payload, "source")
    if not objectCandidate(source) then
        return nil, "malformed"
    end
    if policy.expectedSource ~= nil and source ~= policy.expectedSource then
        return nil, "wrong_source"
    end

    local item = rawget(payload, "item")
    if not objectCandidate(item) or item == source then
        return nil, "invalid_item"
    end
    if type(policy.validateItem) == "function" then
        local ok, accepted = pcall(policy.validateItem, item)
        if not ok or accepted ~= true then
            return nil, "invalid_item"
        end
    end

    local record_id = normalizedRecordId(rawget(payload, "recordId"))
    if record_id == nil then
        return nil, "malformed"
    end
    if not recordAllowed(record_id, policy) then
        return nil, "wrong_record"
    end

    local position_value = rawget(payload, "position")
    local normal_value = rawget(payload, "normal")
    local direction_value = rawget(payload, "direction")
    if position_value == normal_value
        or position_value == direction_value
        or normal_value == direction_value
    then
        return nil, "malformed"
    end
    local position = eventPoint(position_value)
    local normal = normalizedEventVector(normal_value)
    local direction = normalizedEventVector(direction_value)
    local firing_value = rawget(payload, "firingPosition")
    local firing_position = eventPoint(firing_value)
    -- Where the rays that chose the impact started: the camera.
    local ray_origin_value = rawget(payload, "rayOrigin")
    local ray_origin = eventPoint(ray_origin_value)
    if position == nil or normal == nil or direction == nil
        or (firing_value ~= nil and firing_position == nil)
        or (ray_origin_value ~= nil and ray_origin == nil) then
        return nil, "malformed"
    end

    local proposed_space = rawget(payload, "proposedSpaceKey")
    if not validSpaceKey(proposed_space) then
        return nil, "malformed"
    end
    if policy.currentSpaceKey ~= nil
        and proposed_space ~= policy.currentSpaceKey
    then
        return nil, "wrong_space"
    end

    local category = rawget(payload, "hitCategory")
    if category ~= "terrain" and category ~= "static" then
        return nil, "unsupported_surface"
    end
    local material = rawget(payload, "material")
    if material ~= nil
        and not boundedText(material, provider.MAX_MATERIAL_BYTES)
    then
        return nil, "malformed"
    end

    local flight_time = rawget(payload, "estimatedFlightTime")
    if not finiteNumber(flight_time)
        or flight_time < 0
        or flight_time > provider.MAX_FLIGHT_TIME
    then
        return nil, "malformed"
    end
    local placed_at = rawget(payload, "placedAt")
    local timestamp_ok, timestamp_err = validateTimestamp(placed_at, policy)
    if not timestamp_ok then
        return nil, timestamp_err
    end

    return {
        schemaVersion = provider.ANCHOR_SCHEMA_VERSION,
        shotToken = rawget(payload, "shotToken"),
        source = source,
        item = item,
        recordId = record_id,
        position = position,
        normal = normal,
        direction = direction,
        proposedSpaceKey = proposed_space,
        hitCategory = category,
        material = material,
        estimatedFlightTime = flight_time,
        placedAt = placed_at,
        firingPosition = firing_position,
        rayOrigin = ray_origin,
    }
end

function provider.newRegistry(options)
    options = options or {}
    local maximum = options.maximum or provider.MAX_REGISTERED_PROJECTILES
    if not finiteNumber(maximum)
        or maximum < 1
        or maximum > provider.MAX_REGISTERED_PROJECTILES
        or maximum ~= math.floor(maximum)
    then
        return nil, "invalid_registry_limit"
    end

    local policies = {}
    local count = 0

    local function registerProjectile(value)
        local policy, err = provider.validateRegistrationPolicy(value)
        if policy == nil then
            return nil, err
        end
        local existing = policies[policy.recordId]
        if existing ~= nil then
            if samePolicy(existing, policy) then
                return copyPolicy(existing)
            end
            return nil, "record_already_registered"
        end
        if count >= maximum then
            return nil, "registry_full"
        end
        policies[policy.recordId] = copyPolicy(policy)
        count = count + 1
        return copyPolicy(policy)
    end

    local function getProjectilePolicy(record_id)
        record_id = normalizedRecordId(record_id)
        local policy = record_id ~= nil and policies[record_id] or nil
        return policy ~= nil and copyPolicy(policy) or nil
    end

    local interface = {
        apiVersion = provider.API_VERSION,
        placementSchemaVersion = provider.PLACEMENT_SCHEMA_VERSION,
        anchorSchemaVersion = provider.ANCHOR_SCHEMA_VERSION,
        anchorEventName = provider.ANCHOR_EVENT,
        registerProjectile = registerProjectile,
        getProjectilePolicy = getProjectilePolicy,
    }

    return {
        interface = interface,
        policyFor = getProjectilePolicy,
        registeredCount = function() return count end,
    }
end

provider.normalizedRecordId = normalizedRecordId
provider.isValidSpaceKey = validSpaceKey
provider.eventPoint = eventPoint
provider.plainVector = plainVector
provider.sanitizeMaterial = sanitizeMaterial

return provider
