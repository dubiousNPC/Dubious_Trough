---@omw-context none

-- Deterministic climbing geometry shared by PLAYER movement and GLOBAL
-- authority checks. The stable correction v1 payload does not carry an
-- arclength, so GLOBAL recovers it by minimizing the same target function.

local constants = require("scripts.RopeArrow.shared.constants")
local discovery = require("scripts.RopeArrow.shared.discovery")
local Core = require("scripts.RopeArrow.shared.climb_core")

local climbing = {}

local EPSILON = 1e-12

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function clamp(value, minimum, maximum)
    return math.max(minimum, math.min(maximum, value))
end

-- The native-traversal functions live in the suite's climbing core
-- (climb_core.lua, design 6.4), lifted from here unchanged; Hookshot keeps an
-- identical copy. Re-exported so every caller is unchanged.
climbing.levitationSpeed = Core.levitationSpeed
climbing.nativeControlMagnitude = Core.nativeControlMagnitude
climbing.traversalFacingTurn = Core.traversalFacingTurn
climbing.nativeTraversalControls = Core.nativeTraversalControls

local function copy(value)
    return discovery.copyPoint(value)
end

local function distanceSquared(left, right)
    local dx = right.x - left.x
    local dy = right.y - left.y
    local dz = right.z - left.z
    return dx * dx + dy * dy + dz * dz
end

local function normalize(value)
    local magnitude = math.sqrt(
        value.x * value.x + value.y * value.y + value.z * value.z
    )
    if not finiteNumber(magnitude) or magnitude <= EPSILON then
        return nil
    end
    return {
        x = value.x / magnitude,
        y = value.y / magnitude,
        z = value.z / magnitude,
    }
end

-- The one horizontal normalization. Coordinates keep copy()'s bound, so a
-- caller with raw components rejects the same values that horizontalUnit does.
local function horizontalUnitComponents(x, y)
    if not finiteNumber(x) or not finiteNumber(y)
        or math.abs(x) > constants.MAX_ABS_COORDINATE
        or math.abs(y) > constants.MAX_ABS_COORDINATE
    then
        return nil
    end
    local magnitude = math.sqrt(x * x + y * y)
    if not finiteNumber(magnitude) or magnitude <= EPSILON then
        return nil
    end
    return x / magnitude, y / magnitude
end

local function horizontalUnit(value)
    value = copy(value)
    if value == nil then
        return nil
    end
    local x, y = horizontalUnitComponents(value.x, value.y)
    if x == nil then
        return nil
    end
    return { x = x, y = y, z = 0 }
end

-- A handle owns one validated snapshot. The private key keeps its representation
-- out of callers' point/record code; no registry or cross-frame cache is retained.
local preparedPathKey = {}

local function preparedPath(value)
    return type(value) == "table" and rawget(value, preparedPathKey) or nil
end

local function prepare(points)
    local prepared = preparedPath(points)
    if prepared then return prepared end
    points = discovery.copyPoints(points)
    if points == nil then
        return nil, "malformed_points"
    end
    local cumulative = { 0 }
    local total = 0
    local usable = 0
    local degenerate_segments
    for index = 1, #points - 1 do
        -- copyPoints already validated and copied every bounded coordinate.
        local length = math.sqrt(distanceSquared(points[index], points[index + 1]))
        total = total + length
        cumulative[index + 1] = total
        if length > EPSILON then
            usable = usable + 1
        else
            degenerate_segments = degenerate_segments or {}
            degenerate_segments[index] = true
        end
    end
    if usable == 0 or not finiteNumber(total) or total <= EPSILON then
        return nil, "degenerate_rope"
    end
    return {
        points = points,
        cumulative = cumulative,
        totalLength = total,
        degenerateSegments = degenerate_segments,
    }
end

-- Geometry helpers accept either a point sequence or this opaque handle.
-- Prepare once for one synchronous operation, then discard the handle. Do not
-- mutate, persist, or use it as evidence that a later pose/query is still valid.
-- Every helper result remains independently owned by its caller.
function climbing.preparePath(points)
    if preparedPath(points) then return points end
    local path, path_err = prepare(points)
    if path == nil then return nil, path_err end
    return { [preparedPathKey] = path }
end

-- Smoothing neighbors and distance-only probes need only a position. Keep
-- segment selection and interpolation shared with the full center sample,
-- without constructing tables those probes would immediately discard.
-- Returns x, y, z, the segment index, the clamped arclength and segment t.
local function rawComponentsAt(path, arclength)
    if not finiteNumber(arclength) then
        return nil, "malformed_arclength"
    end
    local s = clamp(arclength, 0, path.totalLength)
    local chosen = nil
    for index = 1, #path.points - 1 do
        local start_s = path.cumulative[index]
        local end_s = path.cumulative[index + 1]
        if end_s - start_s > EPSILON
            and (s <= end_s or index == #path.points - 1)
        then
            chosen = index
            break
        end
    end
    if chosen == nil then
        for index = #path.points - 1, 1, -1 do
            if path.cumulative[index + 1] - path.cumulative[index]
                > EPSILON
            then
                chosen = index
                break
            end
        end
    end
    -- Cumulative-length rounding can make a sub-epsilon segment look usable.
    -- Position-only probes must retain the full sample's tangent rejection.
    if chosen == nil or (path.degenerateSegments and path.degenerateSegments[chosen]) then
        return nil, "degenerate_rope"
    end
    local start_position = path.points[chosen]
    local end_position = path.points[chosen + 1]
    local length = path.cumulative[chosen + 1]
        - path.cumulative[chosen]
    local t = clamp((s - path.cumulative[chosen]) / length, 0, 1)
    return start_position.x + (end_position.x - start_position.x) * t,
        start_position.y + (end_position.y - start_position.y) * t,
        start_position.z + (end_position.z - start_position.z) * t,
        chosen, s, t
end

local function rawPositionAt(path, arclength)
    local x, y, z, chosen, s, t = rawComponentsAt(path, arclength)
    if x == nil then return nil, y end
    return { x = x, y = y, z = z }, chosen, s, t
end

local function rawAt(path, arclength)
    local position, chosen, s, t = rawPositionAt(path, arclength)
    if position == nil then return nil, chosen end
    local start_position = path.points[chosen]
    local end_position = path.points[chosen + 1]
    local tangent = normalize({
        x = end_position.x - start_position.x,
        y = end_position.y - start_position.y,
        z = end_position.z - start_position.z,
    })
    if tangent == nil then
        return nil, "degenerate_rope"
    end
    return {
        position = position,
        tangent = tangent,
        arclength = s,
        totalLength = path.totalLength,
        segmentIndex = chosen,
        segmentT = t,
    }
end

-- Smoothed center position components for a raw center at arclength.
local function smoothedComponents(path, x, y, z, arclength, window)
    local before_x, before_y, before_z = assert(rawComponentsAt(path, arclength - window))
    local after_x, after_y, after_z = assert(rawComponentsAt(path, arclength + window))
    local endpoint_blend = 0
    if window > EPSILON then
        endpoint_blend = math.min(
            1,
            arclength / window,
            (path.totalLength - arclength) / window
        )
    end
    local position_blend = 0.5 * endpoint_blend
    return x + ((before_x + x * 2 + after_x) / 4 - x) * position_blend,
        y + ((before_y + y * 2 + after_y) / 4 - y) * position_blend,
        z + ((before_z + z * 2 + after_z) / 4 - z) * position_blend
end

local function smoothedAt(path, arclength, policy)
    policy = policy or {}
    local center, center_err = rawAt(path, arclength)
    if center == nil then
        return nil, center_err
    end
    local window = policy.smoothWindow
        or constants.CLIMB_SMOOTH_WINDOW
    local tangent_span = policy.tangentSpan
        or constants.CLIMB_TANGENT_SPAN
    if not finiteNumber(window) or window < 0
        or not finiteNumber(tangent_span) or tangent_span <= 0
    then
        return nil, "malformed_policy"
    end

    local raw = center.position
    local x, y, z = smoothedComponents(path, raw.x, raw.y, raw.z, center.arclength, window)
    center.position = { x = x, y = y, z = z }

    local before_x, before_y, before_z = assert(rawComponentsAt(
        path,
        center.arclength - tangent_span
    ))
    local after_x, after_y, after_z = assert(rawComponentsAt(
        path,
        center.arclength + tangent_span
    ))
    local tangent = normalize({
        x = after_x - before_x,
        y = after_y - before_y,
        z = after_z - before_z,
    })
    if tangent ~= nil then
        center.tangent = tangent
    end
    return center
end

-- The caller owns this sample. Enrich it once; candidates never share samples.
local function orbitTargetFromSample(sample, outward, policy)
    outward = horizontalUnit(outward)
    local chest_height = policy.chestHeight
        or constants.MOUNT_CHEST_HEIGHT
    local body_offset = policy.bodyOffset
        or constants.MOUNT_BODY_OFFSET
    if outward == nil
        or not finiteNumber(chest_height) or chest_height <= 0
        or not finiteNumber(body_offset) or body_offset < 0
    then
        return nil, "malformed_policy"
    end
    sample.outward = outward
    sample.bodyOffset = body_offset
    sample.targetPosition = {
        x = sample.position.x + outward.x * body_offset,
        y = sample.position.y + outward.y * body_offset,
        z = sample.position.z - chest_height + constants.bodyLift(body_offset),
    }
    return sample
end

-- Squared distance from target to the orbit target that findOrbitTargetArclength
-- evaluates at arclength, without building records. The policy values must
-- already have passed a full evaluation.
local function orbitDistanceSquared(path, arclength, target, preferred,
                                    window, tangent_span, chest_height, body_offset, lift)
    local x, y, z, _, s = assert(rawComponentsAt(path, clamp(arclength, 0, path.totalLength)))
    x, y, z = smoothedComponents(path, x, y, z, s, window)
    -- The tangent cannot change the distance, but its neighbors can land on a
    -- rounding-degenerate segment, which fails the full evaluation. Only a path
    -- with such segments can fail there.
    if path.degenerateSegments then
        assert(rawComponentsAt(path, s - tangent_span))
        assert(rawComponentsAt(path, s + tangent_span))
    end
    local outward_x, outward_y = horizontalUnitComponents(target.x - x, target.y - y)
    if outward_x == nil then
        outward_x, outward_y = preferred.x, preferred.y
    end
    -- orbitTargetFromSample normalizes the outward direction again. Keeping
    -- both passes preserves the existing numeric result.
    outward_x, outward_y = horizontalUnitComponents(outward_x, outward_y)
    local dx = target.x - (x + outward_x * body_offset)
    local dy = target.y - (y + outward_y * body_offset)
    local dz = target.z - (z - chest_height + lift)
    return dx * dx + dy * dy + dz * dz
end

local function orbitTargetAtPrepared(path, arclength, outward, policy)
    policy = policy or {}
    local sample, sample_err = smoothedAt(path, arclength, policy)
    if sample == nil then return nil, sample_err end
    return orbitTargetFromSample(sample, outward, policy)
end

function climbing.sample(points, arclength, policy)
    local path, path_err = prepare(points)
    if path == nil then
        return nil, path_err
    end
    return smoothedAt(path, arclength, policy)
end

function climbing.orbitTargetAt(points, arclength, outward, policy)
    local path, path_err = prepare(points)
    if path == nil then
        return nil, path_err
    end
    return orbitTargetAtPrepared(path, arclength, outward, policy)
end

function climbing.findOrbitTargetArclength(points, target, preferred, policy)
    policy = policy or {}
    target = copy(target)
    preferred = horizontalUnit(preferred)
    local path, path_err = prepare(points)
    if target == nil or preferred == nil or path == nil then
        return nil, target == nil and "malformed_target"
            or preferred == nil and "malformed_outward" or path_err
    end
    local tolerance = policy.targetTolerance or constants.CLIMB_TARGET_TOLERANCE
    local reference = policy.referenceArclength
    if not finiteNumber(tolerance) or tolerance < 0
        or (reference ~= nil and not finiteNumber(reference)) then
        return nil, "malformed_policy"
    end
    local low, high = 0, path.totalLength
    if reference ~= nil then
        local radius = policy.searchRadius or constants.CLIMB_RECOVERY_SEARCH_RADIUS
        if not finiteNumber(radius) or radius <= 0 then return nil, "malformed_policy" end
        low, high = math.max(0, reference-radius), math.min(high, reference+radius)
        if low > high then return nil, "wrong_target" end
    end
    local function evaluate(s)
        local sample = assert(smoothedAt(
            path,
            clamp(s, 0, path.totalLength),
            policy
        ))
        local outward = horizontalUnit({
            x = target.x - sample.position.x,
            y = target.y - sample.position.y,
            z = 0,
        }) or preferred
        local candidate = assert(orbitTargetFromSample(
            sample,
            outward,
            policy
        ))
        return distanceSquared(candidate.targetPosition, target), candidate
    end
    -- A horizontal body-offset target has two exact solutions; shallow spans
    -- have two competing minima. Refine EVERY sampled minimum, not just the
    -- best coarse sample. Bound mounted searches around the last attachment.
    local steps = math.max(8, math.min(512, math.ceil((high-low)/2)))
    local step = (high-low)/steps
    local best, best_error, best_angle, best_admissible
    local function consider(s)
        local squared, candidate = evaluate(s)
        local err = math.sqrt(squared)
        if err > tolerance then return end
        local angle = math.acos(clamp(candidate.outward.x*preferred.x
            + candidate.outward.y*preferred.y, -1, 1))
        local admissible = not policy.acceptCandidate or policy.acceptCandidate(candidate)
        -- Tiny numerical differences must not choose the opposite side of
        -- a geometrically identical target. Otherwise minimize real error.
        local tied = best and math.abs(err-best_error) <= 0.0001
        if not best or (admissible and not best_admissible)
            or (admissible == best_admissible and (
                (not tied and err < best_error)
                or (tied and (angle < best_angle-1e-6
                    or (math.abs(angle-best_angle)<=1e-6 and reference
                        and math.abs(s-reference)<math.abs(best.arclength-reference)))))) then
            best,best_error,best_angle,best_admissible=candidate,err,angle,admissible
        end
    end
    -- The first coarse sample is a full evaluation, so a malformed policy or
    -- path fails exactly as before. The scan and refinement need only distance;
    -- consider() keeps full candidates for selection and ownership.
    local values={}
    values[0]=evaluate(low)
    local window=policy.smoothWindow or constants.CLIMB_SMOOTH_WINDOW
    local tangent_span=policy.tangentSpan or constants.CLIMB_TANGENT_SPAN
    local chest_height=policy.chestHeight or constants.MOUNT_CHEST_HEIGHT
    local body_offset=policy.bodyOffset or constants.MOUNT_BODY_OFFSET
    local lift=constants.bodyLift(body_offset)
    local function distanceSquaredAt(s)
        return orbitDistanceSquared(path,s,target,preferred,
            window,tangent_span,chest_height,body_offset,lift)
    end
    for i=1,steps do values[i]=distanceSquaredAt(low+i*step) end
    consider(low);consider(high)
    if reference then consider(clamp(reference,low,high)) end
    for i=0,steps do
        if (i==0 or values[i]<values[i-1] or i==steps)
            and (i==0 or values[i]<=values[i-1]) and (i==steps or values[i]<=values[i+1]) then
            local a,b=math.max(low,low+(i-1)*step),math.min(high,low+(i+1)*step)
            for _=1,32 do
                local left,right=a+(b-a)/3,b-(b-a)/3
                if distanceSquaredAt(left)<=distanceSquaredAt(right) then b=right else a=left end
            end
            consider((a+b)/2)
        end
    end
    return best, best == nil and "wrong_target" or nil
end

-- Shared candidate selection for observed and reported mounted positions.
-- If every geometric solution violates authority, return the best one so the
-- caller can retain the specific speed/orbit rejection instead of hiding it.
function climbing.recoveryPolicy(arclength, outward, elapsed, body_offset, speeds, tolerance)
    return {
        referenceArclength=arclength, bodyOffset=body_offset, targetTolerance=tolerance,
        searchRadius=math.max(constants.CLIMB_RECOVERY_SEARCH_RADIUS,
            math.max(speeds.climbSpeed,speeds.descentSpeed)*constants.CLIMB_MAX_AUTHORITY_ELAPSED
                + constants.CLIMB_ARCLENGTH_TOLERANCE + constants.CLIMB_ENGINE_PATH_TOLERANCE),
        acceptCandidate=function(candidate)
            return climbing.arclengthAllowed(arclength,candidate.arclength,elapsed,speeds)
                and climbing.orbitAllowed(outward,candidate.outward,elapsed)
        end,
    }
end

-- GLOBAL runs after physics, which can consume the current engine frame even
-- when requestedAt == now. Permit bounded longitudinal/orbit travel, not a
-- larger arbitrary sphere around the reported position. Radial error stays 16.
function climbing.progressPositionAllowed(points, position, candidate, receipt_elapsed, speeds)
    if not finiteNumber(receipt_elapsed) or receipt_elapsed < 0 then return false end
    local policy=climbing.recoveryPolicy(candidate.arclength,candidate.outward,receipt_elapsed,
        candidate.bodyOffset,speeds,constants.CLIMB_PROGRESS_POSITION_TOLERANCE)
    local actual=climbing.findOrbitTargetArclength(points,position,candidate.outward,policy)
    return actual ~= nil and policy.acceptCandidate(actual)
end

function climbing.outwardAngle(left, right)
    left = horizontalUnit(left)
    right = horizontalUnit(right)
    if left == nil or right == nil then
        return nil, "malformed_outward"
    end
    local dot = clamp(left.x * right.x + left.y * right.y, -1, 1)
    return math.acos(dot)
end

function climbing.orbitAllowed(previous, proposed, elapsed, policy)
    policy = policy or {}
    local angle = climbing.outwardAngle(previous, proposed)
    local maximum_speed = policy.maximumAngularSpeed
        or constants.CLIMB_ORBIT_MAX_ANGULAR_SPEED
    local tolerance = policy.tolerance
        or constants.CLIMB_ORBIT_ANGLE_TOLERANCE
    if angle == nil
        or not finiteNumber(elapsed) or elapsed < 0
        or not finiteNumber(maximum_speed) or maximum_speed <= 0
        or not finiteNumber(tolerance) or tolerance < 0
    then
        return false
    end
    return angle <= maximum_speed
        * math.min(elapsed, constants.CLIMB_MAX_AUTHORITY_ELAPSED)
        + tolerance
end

function climbing.crossesBodyLiftCorner(previous, proposed)
    local corner = constants.BODY_LIFT_START_OFFSET
    return (previous < corner and proposed > corner)
        or (previous > corner and proposed < corner)
end

-- A checked teleport must stop at the exact lift corner before crossing it.
-- Position proximity cannot advance GLOBAL's acknowledged radius.
function climbing.clearanceBodyOffsetAllowed(previous, proposed)
    if not finiteNumber(previous) or not finiteNumber(proposed)
        or previous < constants.MOUNT_BODY_OFFSET or previous > constants.MAX_BODY_OFFSET
        or proposed < constants.MOUNT_BODY_OFFSET or proposed > constants.MAX_BODY_OFFSET then return false end
    return math.abs(proposed-previous) <= constants.BODY_OFFSET_TELEPORT_MAX_STEP+0.001
        and not climbing.crossesBodyLiftCorner(previous, proposed)
end

function climbing.bodyOffsetAllowed(previous, proposed, elapsed)
    previous = previous or constants.MOUNT_BODY_OFFSET
    proposed = proposed or constants.MOUNT_BODY_OFFSET
    if not finiteNumber(previous) or not finiteNumber(proposed)
        or previous < constants.MOUNT_BODY_OFFSET or previous > constants.MAX_BODY_OFFSET
        or proposed < constants.MOUNT_BODY_OFFSET or proposed > constants.MAX_BODY_OFFSET
        or not finiteNumber(elapsed) or elapsed < 0 then return false end
    return math.abs(proposed-previous) <= constants.BODY_OFFSET_SPEED
        * math.min(elapsed, constants.CLIMB_MAX_AUTHORITY_ELAPSED)
        + constants.BODY_OFFSET_AUTHORITY_TOLERANCE
end

function climbing.arclengthAllowed(previous, proposed, elapsed, policy)
    policy = policy or {}
    if not finiteNumber(previous) or not finiteNumber(proposed)
        or not finiteNumber(elapsed) or elapsed < 0
    then
        return false
    end
    local ascent_speed = policy.climbSpeed
    local descent_speed = policy.descentSpeed
    local tolerance = policy.tolerance
        or constants.CLIMB_ARCLENGTH_TOLERANCE
    local maximum_elapsed = policy.maximumElapsed
        or constants.CLIMB_MAX_AUTHORITY_ELAPSED
    if not finiteNumber(ascent_speed) or ascent_speed <= 0
        or not finiteNumber(descent_speed) or descent_speed <= 0
        or not finiteNumber(tolerance) or tolerance < 0
        or not finiteNumber(maximum_elapsed) or maximum_elapsed <= 0
    then
        return false
    end
    local delta = proposed - previous
    local speed = delta < 0 and ascent_speed or descent_speed
    return math.abs(delta)
        <= speed * math.min(elapsed, maximum_elapsed) + tolerance
end

local function topDirections(anchor_normal, preferred)
    -- The mounted player's current radial side is the intended ledge side.
    -- Anchor normal remains a fallback for legacy or malformed state.
    local base = horizontalUnit(preferred)
        or horizontalUnit(anchor_normal)
        or { x = 1, y = 0, z = 0 }
    local side = { x = -base.y, y = base.x, z = 0 }
    local left = assert(normalize({
        x = base.x + side.x * 0.5,
        y = base.y + side.y * 0.5,
        z = 0,
    }))
    local right = assert(normalize({
        x = base.x - side.x * 0.5,
        y = base.y - side.y * 0.5,
        z = 0,
    }))
    return { base, left, right }
end

function climbing.topLandingColumns(anchor_position, anchor_normal,
                                     preferred)
    anchor_position = copy(anchor_position)
    if anchor_position == nil then
        return nil, "malformed_anchor"
    end
    local result = {}
    for _, direction in ipairs(topDirections(anchor_normal, preferred)) do
        for _, distance in ipairs(constants.TOP_LANDING_DISTANCES) do
            result[#result + 1] = {
                x = anchor_position.x + direction.x * distance,
                y = anchor_position.y + direction.y * distance,
                topZ = anchor_position.z
                    + constants.TOP_GROUND_PROBE_ABOVE,
                bottomZ = anchor_position.z
                    - constants.TOP_GROUND_PROBE_BELOW,
                direction = copy(direction),
                distance = distance,
            }
        end
    end
    return result
end

-- The top exit's landing height over ground found at a landing column: the
-- skin, plus what the ground's plane rises across the checked box's
-- half-width (tracker B13: on a pitched roof the box's uphill side is
-- otherwise inside the roof), at most TOP_LANDING_RISE_LIMIT.
function climbing.topLandingHeight(ground_position, ground_normal, half_width)
    local rise = 0
    if ground_normal.z > 0 then
        rise = math.min(constants.TOP_LANDING_RISE_LIMIT,
            half_width * (math.abs(ground_normal.x) + math.abs(ground_normal.y)) / ground_normal.z)
    end
    return ground_position.z + constants.TOP_LANDING_SKIN + rise
end

function climbing.matchesTopLanding(anchor_position, anchor_normal,
                                    preferred, target)
    anchor_position = copy(anchor_position)
    target = copy(target)
    if anchor_position == nil or target == nil then
        return false
    end
    local z_offset = target.z - anchor_position.z
    if z_offset < constants.TOP_LANDING_MIN_Z_OFFSET
        or z_offset > constants.TOP_LANDING_MAX_Z_OFFSET
            + constants.TOP_LANDING_RISE_LIMIT
    then
        return false
    end
    local columns = climbing.topLandingColumns(
        anchor_position,
        anchor_normal,
        preferred
    )
    for _, column in ipairs(columns or {}) do
        local dx = target.x - column.x
        local dy = target.y - column.y
        if math.sqrt(dx * dx + dy * dy)
            <= constants.TOP_LANDING_XY_TOLERANCE
        then
            return true
        end
    end
    return false
end

return climbing
