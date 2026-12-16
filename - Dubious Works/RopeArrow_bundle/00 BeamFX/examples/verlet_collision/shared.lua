---@omw-context global | player | local | none

-- Pure validation and geometry helpers for the optional Verlet collision
-- fixture. Engine objects are compared only by identity here; the GLOBAL
-- adapter remains responsible for checking their validity and player type.

local space = require("scripts.beamfx.shared.space")

local shared = {
    SCHEMA_VERSION = 1,
    SAMPLE_EVENT = "beamfx.example.verlet_collision.sample.v1",
    STATE_EVENT = "beamfx.example.verlet_collision.state.v1",

    SEGMENT_COUNT = 16,
    EXPECTED_POINT_COUNT = 17,
    MAX_SAFE_INTEGER = 9007199254740991,
    MAX_ABS_COORDINATE = 1000000000000,

    MAX_PLAYER_DISTANCE = 2048,
    MAX_START_ANCHOR_DISTANCE = 256,
    -- The collision-limited synthetic endpoint may approach the near anchor
    -- when the player walks up to a wall. Point count, per-link length, total
    -- path length, and player distance remain the actual envelope bounds.
    MIN_ENDPOINT_SPAN = 0,
    MAX_ENDPOINT_SPAN = 1000,
    MAX_LINK_LENGTH = 256,
    MAX_PATH_LENGTH = 2048,
    START_HEIGHT = 125,

    COLLISION_RADIUS = 1.5,
    COLLISION_SKIN = 0.35,
    -- Reuse a verified contact plane briefly between link iterations. This
    -- adds no castRay calls and bounds stale local planes to 2 fixed steps.
    COLLISION_CONTACT_CACHE_STEPS = 2,
    CONSTRAINT_ITERATIONS = 20,
    -- Particle corrections are bounded against their actual sweep length;
    -- this remains the absolute guard against malformed distant results.
    MAX_CORRECTION_DISTANCE = 1024,
    MAX_ANCHOR_CORRECTION_DISTANCE = 1024,
    MAX_LIMITED_ANCHOR_STEP = 128,
    ANCHOR_COLLISION_TEST_BUDGET = 1,
    FIXED_STEP = 1 / 60,
    MAX_HIT_OBJECT_LABEL_BYTES = 160,
    -- Verified in OpenMW 0.51 on 2026-08-19: paired point and radius-1.5
    -- casts reported hit positions on the same collision plane.
    HIT_POSITION_ADDS_RADIUS = true,

    PUBLICATION_INTERVAL = 1 / 30,
    SAMPLE_TTL = 0.5,
    LEASE_SECONDS = 1.0,
    MAX_EVENT_RATE = 90,
    EVENT_BURST = 4,
    TELEPORT_DISTANCE = 512,
}

local SAMPLE_KEYS = {
    schemaVersion = true,
    source = true,
    solverGeneration = true,
    sequence = true,
    proposedSpaceKey = true,
    points = true,
}

local STATE_KEYS = {
    schemaVersion = true,
    source = true,
    solverGeneration = true,
    sequence = true,
    state = true,
}

local POINT_KEYS = {
    x = true,
    y = true,
    z = true,
}

local appearance = {
    preset = "fishing_line",
    radius = 1.2,
    minPixelWidth = 0.75,
    depthSoftness = 3,
    fogInfluence = 1,
}

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function boundedNumber(value)
    return finiteNumber(value)
        and math.abs(value) <= shared.MAX_ABS_COORDINATE
end

local function safeInteger(value)
    return finiteNumber(value)
        and value >= 1
        and value <= shared.MAX_SAFE_INTEGER
        and value == math.floor(value)
end

local function exactKeys(value, allowed)
    if type(value) ~= "table" then
        return false
    end
    for key in next, value do
        if type(key) ~= "string" or not allowed[key] then
            return false
        end
    end
    return true
end

local function guardedField(value, key)
    if value == nil then
        return nil, false
    end
    if type(value) == "table" then
        return rawget(value, key), true
    end
    local ok, field = pcall(function()
        return value[key]
    end)
    if not ok then
        return nil, false
    end
    return field, true
end

local function plainVector(value)
    if type(value) ~= "table" and type(value) ~= "userdata" then
        return nil
    end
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

local function eventPoint(value)
    if not exactKeys(value, POINT_KEYS)
        or rawget(value, "x") == nil
        or rawget(value, "y") == nil
        or rawget(value, "z") == nil
    then
        return nil
    end
    return plainVector(value)
end

local function copyVector(value)
    return { x = value.x, y = value.y, z = value.z }
end

local function diagnosticLabel(value)
    if type(value) ~= "string" then
        return "nil"
    end
    value = string.gsub(value, "[%c]", "?")
    if #value > shared.MAX_HIT_OBJECT_LABEL_BYTES then
        value = string.sub(value, 1, shared.MAX_HIT_OBJECT_LABEL_BYTES)
    end
    return value
end

local function add(left, right)
    return {
        x = left.x + right.x,
        y = left.y + right.y,
        z = left.z + right.z,
    }
end

local function subtract(left, right)
    return {
        x = left.x - right.x,
        y = left.y - right.y,
        z = left.z - right.z,
    }
end

local function scale(value, amount)
    return {
        x = value.x * amount,
        y = value.y * amount,
        z = value.z * amount,
    }
end

local function dot(left, right)
    return left.x * right.x + left.y * right.y + left.z * right.z
end

local function length(value)
    return math.sqrt(dot(value, value))
end

local function distance(left, right)
    return length(subtract(right, left))
end

local function normalized(value)
    value = plainVector(value)
    if value == nil then
        return nil
    end
    local magnitude = length(value)
    if not finiteNumber(magnitude) or magnitude <= 1e-12 then
        return nil
    end
    return scale(value, 1 / magnitude)
end

local function denseLength(value, maximum)
    if type(value) ~= "table" then
        return nil
    end
    local count = 0
    local highest = 0
    for key in next, value do
        if type(key) ~= "number"
            or not finiteNumber(key)
            or key < 1
            or key ~= math.floor(key)
        then
            return nil
        end
        count = count + 1
        highest = math.max(highest, key)
        if count > maximum or highest > maximum then
            return nil
        end
    end
    if count ~= highest then
        return nil
    end
    return count
end

local function copyPointSequence(value, expected)
    local count = denseLength(value, shared.EXPECTED_POINT_COUNT)
    if count ~= expected then
        return nil
    end
    local result = {}
    for index = 1, count do
        result[index] = eventPoint(rawget(value, index))
        if result[index] == nil then
            return nil
        end
    end
    return result
end

local function validateSequence(generation, sequence, policy)
    if not safeInteger(generation) or not safeInteger(sequence) then
        return nil, "malformed"
    end
    local last_generation = policy.lastGeneration
    local last_sequence = policy.lastSequence or 0
    if last_generation ~= nil then
        if generation < last_generation then
            return nil, "stale_generation"
        end
        if generation == last_generation and sequence <= last_sequence then
            return nil, "stale_sequence"
        end
    end
    return true
end

local function validateHeader(payload, allowed, policy)
    if not exactKeys(payload, allowed)
        or rawget(payload, "schemaVersion") ~= shared.SCHEMA_VERSION
        or rawget(payload, "source") == nil
        or rawget(payload, "source") ~= policy.expectedSource
    then
        if type(payload) == "table"
            and rawget(payload, "source") ~= nil
            and rawget(payload, "source") ~= policy.expectedSource
        then
            return nil, "wrong_source"
        end
        return nil, "malformed"
    end
    return validateSequence(
        rawget(payload, "solverGeneration"),
        rawget(payload, "sequence"),
        policy
    )
end

local function validateEnvelope(points, player_position)
    player_position = plainVector(player_position)
    if player_position == nil then
        return nil, "malformed"
    end
    local expected_start = add(player_position, {
        x = 0,
        y = 0,
        z = shared.START_HEIGHT,
    })
    if distance(points[1], expected_start)
        > shared.MAX_START_ANCHOR_DISTANCE
    then
        return nil, "out_of_envelope", "start_anchor", {
            distance = distance(points[1], expected_start),
            maximum = shared.MAX_START_ANCHOR_DISTANCE,
        }
    end
    local endpoint_span = distance(points[1], points[#points])
    if endpoint_span < shared.MIN_ENDPOINT_SPAN
        or endpoint_span > shared.MAX_ENDPOINT_SPAN
    then
        return nil, "out_of_envelope", "endpoint_span", {
            distance = endpoint_span,
            minimum = shared.MIN_ENDPOINT_SPAN,
            maximum = shared.MAX_ENDPOINT_SPAN,
        }
    end

    local path_length = 0
    for index, point in ipairs(points) do
        if distance(point, player_position) > shared.MAX_PLAYER_DISTANCE then
            return nil, "out_of_envelope", "player_distance", {
                pointIndex = index,
                distance = distance(point, player_position),
                maximum = shared.MAX_PLAYER_DISTANCE,
            }
        end
        if index > 1 then
            local link_length = distance(points[index - 1], point)
            if link_length > shared.MAX_LINK_LENGTH then
                return nil, "out_of_envelope", "link_length", {
                    linkIndex = index - 1,
                    length = link_length,
                    maximum = shared.MAX_LINK_LENGTH,
                    startPos = copyVector(points[index - 1]),
                    endPos = copyVector(point),
                }
            end
            path_length = path_length + link_length
            if not finiteNumber(path_length)
                or path_length > shared.MAX_PATH_LENGTH
            then
                return nil, "out_of_envelope", "path_length", {
                    pointIndex = index,
                    length = path_length,
                    maximum = shared.MAX_PATH_LENGTH,
                }
            end
        end
    end
    return true
end

function shared.plainPoint(value)
    return plainVector(value)
end

function shared.distance(left, right)
    left = plainVector(left)
    right = plainVector(right)
    if left == nil or right == nil then
        return nil
    end
    return distance(left, right)
end

function shared.correctionEnvelope(previous, predicted, corrected, radius,
                                   skin, absolute_maximum)
    previous = plainVector(previous)
    predicted = plainVector(predicted)
    corrected = plainVector(corrected)
    if previous == nil
        or predicted == nil
        or corrected == nil
        or not boundedNumber(radius)
        or radius < 0
        or not boundedNumber(skin)
        or skin < 0
        or not boundedNumber(absolute_maximum)
        or absolute_maximum <= 0
    then
        return nil, "invalid_correction_envelope"
    end
    local sweep_distance = distance(previous, predicted)
    local correction_distance = distance(predicted, corrected)
    local maximum_correction_distance = math.min(
        absolute_maximum,
        sweep_distance + radius + skin + 1e-6
    )
    return {
        accepted = correction_distance <= maximum_correction_distance,
        sweepDistance = sweep_distance,
        correctionDistance = correction_distance,
        maximumCorrectionDistance = maximum_correction_distance,
    }
end

function shared.saturatingAdd(left, right)
    left = finiteNumber(left) and math.max(0, left) or 0
    right = finiteNumber(right) and math.max(0, right)
        or shared.MAX_SAFE_INTEGER
    if right >= shared.MAX_SAFE_INTEGER - left then
        return shared.MAX_SAFE_INTEGER
    end
    return left + right
end

function shared.validatePointEnvelope(points, player_position)
    local copied = copyPointSequence(points, shared.EXPECTED_POINT_COUNT)
    if copied == nil then
        return nil, "malformed"
    end
    local ok, err, envelope_reason, envelope_detail = validateEnvelope(
        copied,
        player_position
    )
    if not ok then
        return nil, err, envelope_reason, envelope_detail
    end
    return copied
end

function shared.validateSample(payload, policy)
    policy = policy or {}
    local ok, err = validateHeader(payload, SAMPLE_KEYS, policy)
    if not ok then
        return nil, err
    end
    local proposed_space = rawget(payload, "proposedSpaceKey")
    if not space.isValidKey(proposed_space) then
        return nil, "malformed"
    end
    if proposed_space ~= policy.currentSpaceKey then
        return nil, "wrong_space"
    end
    local points, envelope_reason, envelope_detail
    points, err, envelope_reason, envelope_detail =
        shared.validatePointEnvelope(
        rawget(payload, "points"),
        policy.playerPosition
    )
    if points == nil then
        return nil, err, envelope_reason, envelope_detail
    end
    return {
        schemaVersion = shared.SCHEMA_VERSION,
        source = rawget(payload, "source"),
        solverGeneration = rawget(payload, "solverGeneration"),
        sequence = rawget(payload, "sequence"),
        proposedSpaceKey = proposed_space,
        points = points,
    }
end

function shared.validateInactive(payload, policy)
    policy = policy or {}
    local ok, err = validateHeader(payload, STATE_KEYS, policy)
    if not ok then
        return nil, err
    end
    if rawget(payload, "state") ~= "inactive" then
        return nil, "malformed"
    end
    return {
        schemaVersion = shared.SCHEMA_VERSION,
        source = rawget(payload, "source"),
        solverGeneration = rawget(payload, "solverGeneration"),
        sequence = rawget(payload, "sequence"),
        state = "inactive",
    }
end

function shared.correctedSphereCenter(hit_position, hit_normal, radius, skin,
                                      add_radius)
    hit_position = plainVector(hit_position)
    local normal = normalized(hit_normal)
    if hit_position == nil
        or normal == nil
        or not finiteNumber(radius)
        or radius < 0
        or radius > 4096
        or not finiteNumber(skin)
        or skin < 0
        or skin > 4096
        or type(add_radius) ~= "boolean"
    then
        return nil, "invalid_hit"
    end
    local offset = skin + (add_radius and radius or 0)
    local corrected = add(hit_position, scale(normal, offset))
    if plainVector(corrected) == nil then
        return nil, "invalid_hit"
    end
    return corrected, normal
end

function shared.correctionFromRayResult(result, radius, skin, add_radius)
    if type(result) ~= "table" and type(result) ~= "userdata" then
        return nil, "invalid_result"
    end
    local hit, hit_ok = guardedField(result, "hit")
    if not hit_ok or type(hit) ~= "boolean" then
        return nil, "invalid_result"
    end
    if not hit then
        return nil, "no_hit"
    end
    local hit_position, position_ok = guardedField(result, "hitPos")
    local hit_normal, normal_ok = guardedField(result, "hitNormal")
    if not position_ok or not normal_ok then
        return nil, "invalid_hit"
    end
    local corrected, normal = shared.correctedSphereCenter(
        hit_position,
        hit_normal,
        radius,
        skin,
        add_radius
    )
    if corrected == nil then
        return nil, normal
    end
    local copied_hit_position = plainVector(hit_position)
    return corrected, {
        normal = normal,
    }, {
        hitPos = copied_hit_position,
        normal = copyVector(normal),
        offset = skin + (add_radius and radius or 0),
    }
end

function shared.orientSweepContact(start_position, end_position, detail)
    start_position = plainVector(start_position)
    end_position = plainVector(end_position)
    local hit_position = type(detail) == "table"
        and plainVector(rawget(detail, "hitPos")) or nil
    local normal = type(detail) == "table"
        and normalized(rawget(detail, "normal")) or nil
    local offset = type(detail) == "table"
        and rawget(detail, "offset") or nil
    if start_position == nil
        or end_position == nil
        or hit_position == nil
        or normal == nil
        or not boundedNumber(offset)
        or offset < 0
    then
        return nil, "invalid_sweep_contact"
    end

    -- Triangle winding is not a reliable outward-side signal for two-sided
    -- OpenMW geometry. The sweep origin is the last known side, so keep the
    -- corrected sphere center there. The travel direction resolves the rare
    -- case where the origin lies numerically on the hit plane.
    local origin_offset = subtract(start_position, hit_position)
    local travel = subtract(end_position, start_position)
    local origin_side = dot(normal, origin_offset)
    local normal_flipped = false
    if origin_side < -1e-9
        or (math.abs(origin_side) <= 1e-9 and dot(normal, travel) > 0)
    then
        normal = scale(normal, -1)
        normal_flipped = true
    end
    local corrected = add(hit_position, scale(normal, offset))
    if plainVector(corrected) == nil then
        return nil, "invalid_sweep_contact"
    end
    return corrected, { normal = copyVector(normal) }, {
        hitPos = copyVector(hit_position),
        normal = copyVector(normal),
        offset = offset,
        normalFlipped = normal_flipped,
    }
end

function shared.fixedStepWillBeConsumed(accumulator, dt, fixed_step)
    if not finiteNumber(accumulator)
        or accumulator < 0
        or not finiteNumber(dt)
        or dt < 0
        or not finiteNumber(fixed_step)
        or fixed_step <= 0
        or fixed_step > 1
        or accumulator >= fixed_step + 1e-12
    then
        return nil, "invalid_timing"
    end
    local safe_dt = math.min(dt, 1000000)
    local available = math.floor(
        (accumulator + safe_dt + fixed_step * 1e-10) / fixed_step
    )
    return available >= 1
end

function shared.limitDesiredAnchor(start_position, desired, result, radius,
                                   skin, add_radius, maximum_correction)
    start_position = plainVector(start_position)
    desired = plainVector(desired)
    if start_position == nil
        or desired == nil
        or not boundedNumber(maximum_correction)
        or maximum_correction < 0
    then
        return nil, "invalid_anchor"
    end
    local corrected, contact, detail = shared.correctionFromRayResult(
        result,
        radius,
        skin,
        add_radius
    )
    if corrected == nil then
        if contact == "no_hit" then
            return copyVector(desired), nil, {
                hit = false,
                correctionDistance = 0,
            }
        end
        return nil, contact
    end

    corrected, contact, detail = shared.orientSweepContact(
        start_position,
        desired,
        detail
    )
    if corrected == nil then
        return nil, contact
    end
    local normal = copyVector(detail.normal)
    local correction_distance = distance(desired, corrected)
    if not boundedNumber(correction_distance) then
        return nil, "invalid_anchor"
    end
    local anchor_detail = {
        hit = true,
        hitPos = copyVector(detail.hitPos),
        normal = copyVector(normal),
        proposedCorrected = copyVector(corrected),
        correctionDistance = correction_distance,
        normalFlipped = detail.normalFlipped,
    }
    if correction_distance > maximum_correction then
        return nil, "suspicious_correction", anchor_detail
    end
    return corrected, contact, anchor_detail
end


function shared.sweepSafeInitialPoints(start_position, end_position)
    start_position = plainVector(start_position)
    end_position = plainVector(end_position)
    if start_position == nil or end_position == nil then
        return nil, "invalid_initialization"
    end
    local chord = subtract(end_position, start_position)
    local points = {}
    for index = 0, shared.SEGMENT_COUNT do
        points[index + 1] = add(
            start_position,
            scale(chord, index / shared.SEGMENT_COUNT)
        )
    end
    points[1] = copyVector(start_position)
    points[shared.EXPECTED_POINT_COUNT] = copyVector(end_position)
    return points
end

function shared.rejectedCorrectionDiagnostic(index, previous, predicted,
                                             detail, corrected,
                                             correction_distance,
                                             sweep_distance,
                                             maximum_correction_distance,
                                             desired_forward_anchor,
                                             limited_forward_anchor,
                                             hit_object_label,
                                             anchor_detail,
                                             anchor_hit_object_label)
    previous = plainVector(previous)
    predicted = plainVector(predicted)
    corrected = plainVector(corrected)
    desired_forward_anchor = plainVector(desired_forward_anchor)
    limited_forward_anchor = plainVector(limited_forward_anchor)
    local hit_position = type(detail) == "table"
        and plainVector(rawget(detail, "hitPos")) or nil
    local normal = type(detail) == "table"
        and plainVector(rawget(detail, "normal")) or nil
    if not safeInteger(index)
        or index > shared.EXPECTED_POINT_COUNT
        or previous == nil
        or predicted == nil
        or hit_position == nil
        or normal == nil
        or corrected == nil
        or desired_forward_anchor == nil
        or limited_forward_anchor == nil
        or not boundedNumber(correction_distance)
        or not boundedNumber(sweep_distance)
        or not boundedNumber(maximum_correction_distance)
        or maximum_correction_distance <= 0
        or maximum_correction_distance > shared.MAX_CORRECTION_DISTANCE
        or correction_distance <= maximum_correction_distance
    then
        return nil, "invalid_diagnostic"
    end
    local diagnostic = {
        particleIndex = index,
        previous = previous,
        predicted = predicted,
        hitPos = hit_position,
        normal = normal,
        proposedCorrected = corrected,
        correctionDistance = correction_distance,
        sweepDistance = sweep_distance,
        maximumCorrectionDistance = maximum_correction_distance,
        desiredForwardAnchor = desired_forward_anchor,
        limitedForwardAnchor = limited_forward_anchor,
        hitObjectLabel = diagnosticLabel(hit_object_label),
        anchorHit = false,
    }
    if type(anchor_detail) == "table" and rawget(anchor_detail, "hit") == true then
        local anchor_hit_position = plainVector(rawget(anchor_detail, "hitPos"))
        local anchor_normal = plainVector(rawget(anchor_detail, "normal"))
        local anchor_correction_distance = rawget(
            anchor_detail,
            "correctionDistance"
        )
        if anchor_hit_position ~= nil
            and anchor_normal ~= nil
            and boundedNumber(anchor_correction_distance)
        then
            diagnostic.anchorHit = true
            diagnostic.anchorHitPos = anchor_hit_position
            diagnostic.anchorNormal = anchor_normal
            diagnostic.anchorCorrectionDistance = anchor_correction_distance
            diagnostic.anchorHitObjectLabel = diagnosticLabel(
                anchor_hit_object_label
            )
        end
    end
    return diagnostic
end

function shared.pointsToSegments(points)
    local copied = copyPointSequence(points, shared.EXPECTED_POINT_COUNT)
    if copied == nil then
        return nil, "invalid_points"
    end
    local segments = {}
    local cumulative = 0
    for index = 1, shared.SEGMENT_COUNT do
        local segment_length = distance(copied[index], copied[index + 1])
        if not finiteNumber(segment_length) then
            return nil, "invalid_points"
        end
        segments[index] = {
            startPos = copyVector(copied[index]),
            endPos = copyVector(copied[index + 1]),
            preset = appearance.preset,
            radius = appearance.radius,
            minPixelWidth = appearance.minPixelWidth,
            depthSoftness = appearance.depthSoftness,
            fogInfluence = appearance.fogInfluence,
            seed = ((index - 1) % 15) + 1,
            longitudinal = {
                mode = "solid",
                pathOffset = cumulative,
            },
        }
        cumulative = cumulative + segment_length
    end
    return segments
end

function shared.appearance()
    return {
        preset = appearance.preset,
        radius = appearance.radius,
        minPixelWidth = appearance.minPixelWidth,
        depthSoftness = appearance.depthSoftness,
        fogInfluence = appearance.fogInfluence,
    }
end

return shared
