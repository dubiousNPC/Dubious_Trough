---@omw-context none

-- Mantle geometry shared by PLAYER, which plans a mantle, and GLOBAL, which
-- checks it (mantle design 5.5, 5.9-5.11 and section 6): the local rope
-- interval, hand reach, the rope-to-edge distance, the route's shape and
-- bounds, and the one duration rule. No scale input: reach stays in fixed
-- world units until step 8, as the climbing pose's chest height does.

local constants = require("scripts.RopeArrow.shared.constants")

local mantle = {}

local EPSILON = 1e-6

local function finiteNumber(value)
    return type(value) == "number" and value == value
        and value ~= math.huge and value ~= -math.huge
end

local function horizontalDistance(left, right)
    local dx, dy = right.x - left.x, right.y - left.y
    return math.sqrt(dx * dx + dy * dy)
end

-- The pose's own fixed chest height (shared/climbing.lua orbit targets).
function mantle.chestPoint(feet)
    return { x = feet.x, y = feet.y, z = feet.z + constants.MOUNT_CHEST_HEIGHT }
end

-- Straight-line distance from the chest to the edge's top point E'.
function mantle.handReach(feet, edge)
    local chest = mantle.chestPoint(feet)
    local dx, dy, dz = edge.x - chest.x, edge.y - chest.y, edge.z - chest.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- The arclengths of the rope near the grip (5.5): 192 above it toward the knot
-- and 32 below it, so a remote fold of the rope cannot vouch for a ledge.
function mantle.localInterval(total_length, grip_arclength)
    return math.max(0, grip_arclength - constants.MANTLE_LOCAL_ROPE_ABOVE),
        math.min(total_length, grip_arclength + constants.MANTLE_LOCAL_ROPE_BELOW)
end

-- The rope's raw polyline: its cumulative arclengths and total length.
local function polyline(points)
    if type(points) ~= "table" or #points < 2 then return nil end
    local cumulative, total = { 0 }, 0
    for index = 2, #points do
        local a, b = points[index - 1], points[index]
        local length = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2 + (b.z - a.z) ^ 2)
        total = total + length
        cumulative[index] = total
    end
    if not finiteNumber(total) or total <= EPSILON then return nil end
    return cumulative, total
end

function mantle.ropeLength(points)
    local _, total = polyline(points)
    return total
end

-- Horizontal distance between the 2D segments a-b and c-d.
local function segmentSegmentDistance(a, b, c, d)
    local function pointSegment(p, s, e)
        local ex, ey = e.x - s.x, e.y - s.y
        local length = ex * ex + ey * ey
        local t = length > EPSILON and math.max(0, math.min(1, ((p.x - s.x) * ex + (p.y - s.y) * ey) / length)) or 0
        local dx, dy = p.x - (s.x + ex * t), p.y - (s.y + ey * t)
        return math.sqrt(dx * dx + dy * dy)
    end
    local function cross(o, p, q) return (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x) end
    local d1, d2 = cross(c, d, a), cross(c, d, b)
    local d3, d4 = cross(a, b, c), cross(a, b, d)
    if ((d1 > 0 and d2 < 0) or (d1 < 0 and d2 > 0)) and ((d3 > 0 and d4 < 0) or (d3 < 0 and d4 > 0)) then
        return 0
    end
    return math.min(pointSegment(a, c, d), pointSegment(b, c, d), pointSegment(c, a, b), pointSegment(d, a, b))
end

-- The horizontal distance from the segment from-to (a point when to is nil)
-- to the rope's polyline between arclengths low and high. nil for an unusable
-- rope.
function mantle.ropeDistance(points, low, high, from, to)
    local cumulative, total = polyline(points)
    if cumulative == nil or total == nil or not finiteNumber(low) or not finiteNumber(high) then return nil end
    low, high = math.max(0, low), math.min(total, high)
    if low > high then return nil end
    to = to or from
    local best = math.huge
    for index = 2, #points do
        local start_s, end_s = cumulative[index - 1], cumulative[index]
        if end_s >= low and start_s <= high and end_s - start_s > EPSILON then
            local a, b = points[index - 1], points[index]
            local function at(s)
                local t = (s - start_s) / (end_s - start_s)
                return { x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t }
            end
            local c = at(math.max(start_s, low))
            local d = at(math.min(end_s, high))
            best = math.min(best, segmentSegmentDistance(from, to, c, d))
        end
    end
    return best < math.huge and best or nil
end

-- The route PLAYER flies and GLOBAL checks (5.9): the feet, the end of an
-- optional outward leg, the top of the rise, and the finish.
function mantle.routePoints(plan)
    local start = plan.outwardPosition or plan.feetPosition
    return { plan.feetPosition, start, plan.risePosition, plan.finishPosition }
end

function mantle.routeLength(plan)
    local points = mantle.routePoints(plan)
    local length = 0
    for index = 2, #points do
        local a, b = points[index - 1], points[index]
        length = length + math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2 + (b.z - a.z) ^ 2)
    end
    return length
end

-- One duration rule for both sides (5.11; Astra, F4), for the finalized plan:
-- PLAYER's limit is twice the planned duration plus 1 s; GLOBAL's expiry is 1
-- s later. Both count from the start's request time on the simulation clock.
-- The plan's shape picks the branch (F2 R10.1): the legacy tuple
-- (finishDistance 0) pays its route at the planned speed; M2 pays its slow
-- part, its hang, and its fast finish but at least the mantle clip's length.
-- Each adds its own allowance.
function mantle.durations(route_length, plan)
    local speed, hang = plan.plannedSpeed, plan.hangTime
    local finish_speed, finish_distance = plan.finishSpeed, plan.finishDistance
    if not finiteNumber(route_length) or route_length < 0
        or not finiteNumber(speed) or speed < constants.MANTLE_MIN_SPEED
        or not finiteNumber(hang) or hang < 0
        or not finiteNumber(finish_speed) or finish_speed < speed
        or not finiteNumber(finish_distance) or finish_distance < 0 or finish_distance > route_length + EPSILON
    then
        return nil
    end
    local planned
    if finish_distance == 0 then
        planned = route_length / speed + constants.MANTLE_LEGACY_ALLOWANCE
    else
        planned = (route_length - finish_distance) / speed + hang
            + math.max(finish_distance / finish_speed, constants.MANTLE_CLIP_TIME) + constants.MANTLE_FINISH_ALLOWANCE
    end
    local limit = constants.MANTLE_TIME_FACTOR * planned + constants.MANTLE_TIME_MARGIN
    return planned, limit, limit + constants.MANTLE_EXPIRY_MARGIN
end

-- The outward leg (5.9): only when the straight rise is blocked and the body
-- centre is past -(w + 8) along u from the edge, the distance that clears the
-- checked column from the edge by 8. nil when no outward leg can help.
function mantle.outwardDistance(feet, direction, edge, half_width)
    local along = (feet.x - edge.x) * direction.x + (feet.y - edge.y) * direction.y
    local clearance = half_width + constants.MANTLE_PUSH_MARGIN
    if along <= -clearance then return nil end
    return along + clearance
end

-- The crossing's longest horizontal travel for a hand reach: a stand's push
-- beyond the reach, with margin (160 at the default 96).
function mantle.maxTravel(reach)
    return reach + constants.MANTLE_TRAVEL_BEYOND_REACH
end

-- Checks a plan's reach, rope-to-edge distance, route shape and bounds, and
-- planned speed (5.5, 5.9, section 6). context: points (the rope sample),
-- gripArclength, ropeGap, reach and climbSpeed (the attachment's limits), and
-- optionally crossingLimit: the highest stand crossing above the edge
-- (PLAYER's menu value; GLOBAL omits it and allows the menu's widest). Returns
-- true, or nil and a reason GLOBAL can reply with: too_far, wrong_target or
-- too_slow.
function mantle.checkPlan(plan, context)
    local reach = context.reach
    assert(finiteNumber(reach), "the plan check needs the attachment's reach")
    local tolerance = constants.MANTLE_ROUTE_TOLERANCE
    local feet, direction, edge = plan.feetPosition, plan.direction, plan.edgePosition
    local start = plan.outwardPosition or feet
    local rise, finish = plan.risePosition, plan.finishPosition
    local total = mantle.ropeLength(context.points)
    if total == nil or not finiteNumber(context.gripArclength) then return nil, "wrong_target" end
    local low, high = mantle.localInterval(total, context.gripArclength)
    if math.abs(direction.z) > EPSILON
        or math.abs(direction.x * direction.x + direction.y * direction.y - 1) > 1e-3
    then
        return nil, "wrong_target"
    end
    -- Reach from the feet, and again from the rise start after an outward leg.
    if mantle.handReach(feet, edge) > reach + EPSILON
        or mantle.handReach(start, edge) > reach + EPSILON
        or edge.z < feet.z + constants.MANTLE_EDGE_MIN_HEIGHT - EPSILON
    then
        return nil, "too_far"
    end
    local gap = mantle.ropeDistance(context.points, low, high, edge)
    if gap == nil or gap > context.ropeGap + EPSILON then return nil, "too_far" end
    -- The outward leg: level, along -u, at most 64.
    if plan.outwardPosition ~= nil then
        local dx, dy = start.x - feet.x, start.y - feet.y
        local along = -(dx * direction.x + dy * direction.y)
        local across = math.abs(dx * direction.y - dy * direction.x)
        if math.abs(start.z - feet.z) > tolerance or across > tolerance or along <= 0 then
            return nil, "wrong_target"
        end
        if along > constants.MANTLE_MAX_OUTWARD + tolerance then return nil, "too_far" end
    end
    -- The rise: vertical, upward; the crossing: level at the rise's top.
    if horizontalDistance(start, rise) > tolerance or rise.z < start.z - tolerance
        or math.abs(finish.z - rise.z) > tolerance
    then
        return nil, "wrong_target"
    end
    if horizontalDistance(rise, finish) > mantle.maxTravel(reach) + tolerance then
        return nil, "too_far"
    end
    -- The finish beyond the edge, at a height the finish kind allows. A stand
    -- may finish with the body's centre up to exactly MANTLE_NARROW_MAX_OUTSIDE
    -- outside the edge, a narrow ledge's footing lying behind it (the
    -- per-shape proposal, G1); the footing itself is PLAYER's to check.
    local past = (finish.x - edge.x) * direction.x + (finish.y - edge.y) * direction.y
    local least = plan.finish == "stand" and -constants.MANTLE_NARROW_MAX_OUTSIDE or -tolerance
    local height = finish.z - edge.z
    local highest = plan.finish == "stand"
        and (context.crossingLimit or constants.MANTLE_CROSSING_LIMIT_MAXIMUM)
        or constants.MANTLE_SLOPE_MAX_HEIGHT
    if (plan.finish ~= "stand" and plan.finish ~= "rope") or past < least
        or height < constants.MANTLE_CROSS_CLEARANCE - tolerance or height > highest + tolerance
    then
        return nil, "wrong_target"
    end
    -- Every point of the route stays within today's body offset of the rope.
    for _, point in ipairs(mantle.routePoints(plan)) do
        local separation = mantle.ropeDistance(context.points, low, high, point)
        if separation == nil or separation > constants.MAX_BODY_OFFSET + tolerance then
            return nil, "too_far"
        end
    end
    local speed = plan.plannedSpeed
    if not finiteNumber(speed) or speed < constants.MANTLE_MIN_SPEED
        or speed > context.climbSpeed + EPSILON
    then
        return nil, "too_slow"
    end
    -- F2 R7.1: the legacy tuple or M2. A legacy plan has no fast travel, no
    -- hang, and finishes at its planned speed, whatever that is. M2 flies at
    -- most the rise from its start plus the crossing fast, hangs at most
    -- MANTLE_MAX_HANG, and finishes at its planned speed or, boosted, at most
    -- MANTLE_MAX_FINISH_SPEED.
    local hang, finish_speed, finish_distance = plan.hangTime, plan.finishSpeed, plan.finishDistance
    if not finiteNumber(finish_speed) then return nil, "too_slow" end
    if not finiteNumber(hang) or not finiteNumber(finish_distance) or finish_distance < 0 then
        return nil, "wrong_target"
    end
    if finish_distance == 0 then
        if hang ~= 0 then return nil, "wrong_target" end
        if finish_speed ~= speed then return nil, "too_slow" end
        return true
    end
    local function distance(a, b)
        return math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2 + (b.z - a.z) ^ 2)
    end
    if hang < 0 or hang > constants.MANTLE_MAX_HANG + EPSILON
        or finish_distance > distance(start, rise) + distance(rise, finish) + tolerance
    then
        return nil, "wrong_target"
    end
    if finish_speed < speed
        or (finish_speed ~= speed and finish_speed > constants.MANTLE_MAX_FINISH_SPEED + EPSILON)
    then
        return nil, "too_slow"
    end
    return true
end

return mantle
