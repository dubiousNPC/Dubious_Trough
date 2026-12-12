---@omw-context none

-- Pure rope discovery geometry shared by PLAYER selection and GLOBAL
-- correction validation. It never trusts or mutates the caller's points.

local constants = require("scripts.RopeArrow.shared.constants")

local discovery = {}

local EPSILON = 1e-12

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function point(value)
    if type(value) ~= "table"
        or not finiteNumber(value.x)
        or not finiteNumber(value.y)
        or not finiteNumber(value.z)
        or math.abs(value.x) > constants.MAX_ABS_COORDINATE
        or math.abs(value.y) > constants.MAX_ABS_COORDINATE
        or math.abs(value.z) > constants.MAX_ABS_COORDINATE
    then
        return nil
    end
    return { x = value.x, y = value.y, z = value.z }
end

local function distanceSquared(left, right)
    local dx = right.x - left.x
    local dy = right.y - left.y
    local dz = right.z - left.z
    return dx * dx + dy * dy + dz * dz
end

local function distance(left, right)
    return math.sqrt(distanceSquared(left, right))
end

function discovery.copyPoint(value)
    return point(value)
end

function discovery.copyPoints(values)
    if type(values) ~= "table" then
        return nil, "malformed_points"
    end
    local count = 0
    for key in next, values do
        if type(key) ~= "number"
            or key < 1
            or key ~= math.floor(key)
            or key > constants.MAX_POINT_COUNT
        then
            return nil, "malformed_points"
        end
        count = count + 1
    end
    if count < 2 or count > constants.MAX_POINT_COUNT then
        return nil, "malformed_points"
    end
    local result = {}
    for index = 1, count do
        result[index] = point(rawget(values, index))
        if result[index] == nil then
            return nil, "malformed_points"
        end
    end
    return result
end

function discovery.distance(left, right)
    left = point(left)
    right = point(right)
    if left == nil or right == nil then
        return nil
    end
    return distance(left, right)
end

function discovery.closestPoint(points, query, minimum_height)
    points = discovery.copyPoints(points)
    query = point(query)
    if points == nil or query == nil
        or (minimum_height ~= nil and not finiteNumber(minimum_height)) then
        return nil, "malformed"
    end

    local best = nil
    local cumulative = 0
    local total = 0
    for index = 1, #points - 1 do
        local start_position = points[index]
        local end_position = points[index + 1]
        local dx = end_position.x - start_position.x
        local dy = end_position.y - start_position.y
        local dz = end_position.z - start_position.z
        local length_squared = dx * dx + dy * dy + dz * dz
        local length = math.sqrt(length_squared)
        local low, high = 0, 1
        if minimum_height ~= nil then
            if math.abs(dz) <= EPSILON then
                if start_position.z < minimum_height then high = -1 end
            elseif dz > 0 then
                low = math.max(0,(minimum_height-start_position.z)/dz)
            else
                high = math.min(1,(minimum_height-start_position.z)/dz)
            end
        end
        if length_squared > EPSILON and low <= high then
            local t = (
                (query.x - start_position.x) * dx
                    + (query.y - start_position.y) * dy
                    + (query.z - start_position.z) * dz
            ) / length_squared
            t = math.max(low, math.min(high, t))
            local candidate = {
                x = start_position.x + dx * t,
                y = start_position.y + dy * t,
                z = start_position.z + dz * t,
            }
            local candidate_distance_squared = distanceSquared(query, candidate)
            if best == nil
                or candidate_distance_squared < best.distanceSquared
            then
                best = {
                    position = candidate,
                    segmentIndex = index,
                    segmentT = t,
                    arclength = cumulative + length * t,
                    distanceSquared = candidate_distance_squared,
                    tangent = {
                        x = dx / length,
                        y = dy / length,
                        z = dz / length,
                    },
                }
            end
        end
        cumulative = cumulative + length
        total = total + length
    end
    if best == nil then
        return nil, "degenerate_rope"
    end
    best.distance = math.sqrt(best.distanceSquared)
    best.totalLength = total
    best.distanceSquared = nil
    return best
end

local function horizontalDirection(closest, chest, anchor_normal)
    local x = chest.x - closest.position.x
    local y = chest.y - closest.position.y
    local magnitude = math.sqrt(x * x + y * y)
    if magnitude <= EPSILON and anchor_normal ~= nil then
        x = anchor_normal.x
        y = anchor_normal.y
        magnitude = math.sqrt(x * x + y * y)
    end
    if magnitude <= EPSILON then
        x = -closest.tangent.y
        y = closest.tangent.x
        magnitude = math.sqrt(x * x + y * y)
    end
    if magnitude <= EPSILON then
        return { x = 1, y = 0, z = 0 }
    end
    return { x = x / magnitude, y = y / magnitude, z = 0 }
end

function discovery.findMount(points, player_position, policy)
    policy = policy or {}
    player_position = point(player_position)
    if player_position == nil then
        return nil, "malformed_player_position"
    end
    local grab_radius = policy.grabRadius or 96
    local chest_height = policy.chestHeight
        or constants.MOUNT_CHEST_HEIGHT
    local body_offset = policy.bodyOffset
        or constants.MOUNT_BODY_OFFSET
    if not finiteNumber(grab_radius) or grab_radius <= 0
        or not finiteNumber(chest_height) or chest_height <= 0
        or not finiteNumber(body_offset) or body_offset < 0
    then
        return nil, "malformed_policy"
    end
    local chest = {
        x = player_position.x,
        y = player_position.y,
        z = player_position.z + chest_height,
    }
    local closest, closest_err = discovery.closestPoint(points, chest, policy.minimumRopeHeight)
    if closest == nil then
        return nil, closest_err
    end
    if closest.distance > grab_radius then
        return nil, "too_far"
    end
    local anchor_normal = point(policy.anchorNormal)
    local outward = horizontalDirection(closest, chest, anchor_normal)
    local target = {
        x = closest.position.x + outward.x * body_offset,
        y = closest.position.y + outward.y * body_offset,
        z = closest.position.z - chest_height + constants.bodyLift(body_offset),
    }
    if point(target) == nil then
        return nil, "invalid_target"
    end
    return {
        position = closest.position,
        targetPosition = target,
        chestPosition = chest,
        outward = outward,
        bodyOffset = body_offset,
        tangent = closest.tangent,
        segmentIndex = closest.segmentIndex,
        segmentT = closest.segmentT,
        arclength = closest.arclength,
        totalLength = closest.totalLength,
        distance = closest.distance,
    }
end

-- A body target lies on a horizontal circle with a radius-derived lift.
-- Remove that lift, then intersect each link with chest height and the circle.
-- Projecting the offset chest onto an inclined link in 3D is not the inverse.
local function recoverMountPoint(points, chest, player_chest, radius, tolerance)
    points = discovery.copyPoints(points)
    if points == nil then
        return nil, "malformed"
    end
    local best
    local cumulative = 0
    for index = 1, #points - 1 do
        local start = points[index]
        local finish = points[index + 1]
        local dx, dy, dz = finish.x - start.x, finish.y - start.y,
            finish.z - start.z
        local length_squared = dx * dx + dy * dy + dz * dz
        local link_length = math.sqrt(length_squared)
        if length_squared > EPSILON then
            local function consider(t)
                t = math.max(0, math.min(1, t))
                local position = {
                    x = start.x + dx * t,
                    y = start.y + dy * t,
                    z = start.z + dz * t,
                }
                local ox, oy = chest.x - position.x, chest.y - position.y
                local horizontal = math.sqrt(ox * ox + oy * oy)
                if horizontal <= EPSILON
                    or math.abs(chest.z - position.z) > tolerance
                    or math.abs(horizontal - radius) > tolerance
                then
                    return
                end
                local player_distance = distance(player_chest, position)
                if best == nil or player_distance < best.distance then
                    best = {
                        position = position,
                        tangent = {
                            x = dx / link_length,
                            y = dy / link_length,
                            z = dz / link_length,
                        },
                        outward = { x = ox / horizontal, y = oy / horizontal, z = 0 },
                        arclength = cumulative + t * link_length,
                        segmentIndex = index,
                        segmentT = t,
                        distance = player_distance,
                    }
                end
            end
            consider(0)
            consider(1)
            if math.abs(dz) > EPSILON then
                consider((chest.z - start.z) / dz)
            end
            local horizontal_squared = dx * dx + dy * dy
            if horizontal_squared > EPSILON then
                local ox, oy = start.x - chest.x, start.y - chest.y
                local projection = -(ox * dx + oy * dy) / horizontal_squared
                consider(projection)
                local closest_x, closest_y = ox + dx * projection,
                    oy + dy * projection
                local remainder = radius * radius
                    - closest_x * closest_x - closest_y * closest_y
                if remainder >= -EPSILON then
                    local offset = math.sqrt(math.max(0, remainder) / horizontal_squared)
                    consider(projection - offset)
                    consider(projection + offset)
                end
            end
        end
        cumulative = cumulative + link_length
    end
    if best == nil then
        return nil, cumulative <= EPSILON and "degenerate_rope" or "wrong_target"
    end
    best.totalLength = cumulative
    return best
end

-- Recover a mount from the requested body target rather than recomputing its
-- outward side from a player position observed one global frame later. Near a
-- rope, a tiny actor movement can otherwise rotate or flip the recomputed
-- outward vector and reject an otherwise valid same-rope remount.
function discovery.recoverMount(points, target_position, player_position,
                                policy)
    policy = policy or {}
    target_position = point(target_position)
    player_position = point(player_position)
    if target_position == nil or player_position == nil then
        return nil, "malformed_player_position"
    end
    local grab_radius = policy.grabRadius or 96
    local chest_height = policy.chestHeight
        or constants.MOUNT_CHEST_HEIGHT
    local body_offset = policy.bodyOffset
        or constants.MOUNT_BODY_OFFSET
    local geometry_tolerance = policy.geometryTolerance
        or constants.MOUNT_GEOMETRY_TOLERANCE
    local latency_tolerance = policy.playerLatencyTolerance
        or constants.MOUNT_PLAYER_LATENCY_TOLERANCE
    if not finiteNumber(grab_radius) or grab_radius <= 0
        or not finiteNumber(chest_height) or chest_height <= 0
        or not finiteNumber(body_offset) or body_offset <= 0
        or not finiteNumber(geometry_tolerance) or geometry_tolerance < 0
        or not finiteNumber(latency_tolerance) or latency_tolerance < 0
    then
        return nil, "malformed_policy"
    end

    local requested_chest = {
        x = target_position.x,
        y = target_position.y,
        z = target_position.z + chest_height - constants.bodyLift(body_offset),
    }
    local player_chest = {
        x = player_position.x,
        y = player_position.y,
        z = player_position.z + chest_height,
    }
    local closest, closest_err = recoverMountPoint(
        points,
        requested_chest,
        player_chest,
        body_offset,
        geometry_tolerance
    )
    if closest == nil then
        return nil, closest_err
    end
    if distance(player_chest, closest.position)
            > grab_radius + latency_tolerance
    then
        return nil, "too_far"
    end
    return {
        position = closest.position,
        targetPosition = target_position,
        chestPosition = player_chest,
        outward = closest.outward,
        bodyOffset = body_offset,
        tangent = closest.tangent,
        segmentIndex = closest.segmentIndex,
        segmentT = closest.segmentT,
        arclength = closest.arclength,
        totalLength = closest.totalLength,
        distance = distance(player_chest, closest.position),
    }
end

function discovery.lineOfSightClear(ray_result, target, tolerance)
    if type(ray_result) ~= "table" or type(ray_result.hit) ~= "boolean" then
        return false
    end
    if not ray_result.hit then
        return true
    end
    local hit_position = point(ray_result.hitPos)
    target = point(target)
    if hit_position == nil or target == nil then
        return false
    end
    tolerance = tolerance or constants.MOUNT_LOS_TOLERANCE
    return finiteNumber(tolerance)
        and tolerance >= 0
        and distance(hit_position, target) <= tolerance
end

function discovery.targetMatches(actual, expected, tolerance)
    actual = point(actual)
    expected = point(expected)
    tolerance = tolerance or constants.MOUNT_TARGET_TOLERANCE
    return actual ~= nil
        and expected ~= nil
        and finiteNumber(tolerance)
        and tolerance >= 0
        and distance(actual, expected) <= tolerance
end

return discovery
