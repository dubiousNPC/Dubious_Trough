---@omw-context none

-- Adapted for Alpha.15 on 2026-12-15 as an optional module with material export.
-- A deterministic, engine-independent position-Verlet chain.  The module
-- deliberately accepts and returns plain { x, y, z } tables so consumers can
-- keep gameplay state and OpenMW object access outside BeamFX.

local traceback = require("scripts.beamfx.shared.log").traceback
local routes = require("scripts.beamfx.shared.rope_routes")
local verlet = {
    VERSION = "1.11.0",
    MAX_SEGMENTS = 256,
}
verlet.version = verlet.VERSION

function verlet.capabilities()
    return {
        version = verlet.VERSION,
        maxSegments = verlet.MAX_SEGMENTS,
        defaultSegmentCount = 12,
        defaultFixedStep = 1 / 60,
        defaultMaxSubsteps = 4,
        defaultConstraintIterations = 6,
        collisionProjection = true,
        collisionResponses = { "project", "slide" },
        perStepCollisionBudget = true,
        collisionContactCache = true,
        maxCollisionContactCacheSteps = 8,
        collisionContactManifolds = true,
        maxCollisionContactPlanes = 2,
        collisionConstraintReconciliation = true,
        minCollisionConstraintReconciliationIterations = 4,
        maxCollisionConstraintReconciliationIterations = 16,
        collisionAwareDistanceConstraints = true,
        predictiveCollisionAwareDistanceConstraints = true,
        finiteCollisionAwareDistanceCorrections = true,
        slidingRouteGuides = true,
        barycentricLinkContacts = true,
        contactedLinkPriority = true,
        collisionContactTangentialDamping = true,
        maxCollisionContactTangentialDampingRate = 100,
        collisionContactLinkDamping = true,
        maxCollisionContactLinkDampingRate = 100,
        linkCollisionProjection = true,
        perStepLinkCollisionBudget = true,
        mutableRestLengths = true,
        interpolation = true,
        segmentExport = true,
    }
end

local Chain = {}
Chain.__index = Chain

local DEFAULT_FIXED_STEP = 1 / 60
local DEFAULT_MAX_SUBSTEPS = 4
local DEFAULT_CONSTRAINT_ITERATIONS = 6
local DEFAULT_SEGMENTS = 12
local DEFAULT_DRAG = 0
local MIN_DRAG_RETENTION = 1e-6
local MAX_ABS_COORDINATE = 1000000000000
local MAX_SAFE_COUNTER = 9007199254740991
local MAX_FIXED_STEP = 1
local MIN_FIXED_STEP = 1e-6
local MAX_SUBSTEPS = 64
local MAX_CONSTRAINT_ITERATIONS = 64
local MAX_COLLISION_PASSES = 16
local MAX_COLLISION_TESTS = 4096
local MAX_COLLISION_CONTACT_CACHE_STEPS = 8
local MAX_COLLISION_CONTACT_PLANES = 2
local MAX_COLLISION_CONTACT_TANGENTIAL_DAMPING_RATE = 100
local MAX_COLLISION_CONTACT_LINK_DAMPING_RATE = 100
local COLLISION_CONTACT_NORMAL_MERGE_DOT = 0.95
local COLLISION_CONTACT_NORMAL_OPPOSED_DOT = -0.98
local COLLISION_CONTACT_ACTIVE_SLOP = 1e-6
local MIN_COLLISION_DIRECTIONAL_RESPONSE = 1e-6
local MIN_COLLISION_RECONCILIATION_ITERATIONS = 4
local MAX_COLLISION_RECONCILIATION_ITERATIONS = 16
local COLLISION_RECONCILIATION_LINKS_PER_ITERATION = 4
local MAX_SAFE_UPDATE_TIME = 1000000
local EPSILON = 1e-12

local CONSTRUCTOR_KEYS = {
    startPos = true,
    endPos = true,
    segmentCount = true,
    slack = true,
    totalRestLength = true,
    initialDirection = true,
    fixedStep = true,
    maxSubsteps = true,
    constraintIterations = true,
    acceleration = true,
    drag = true,
    initialVelocity = true,
    initialVelocities = true,
}

local UPDATE_KEYS = {
    projectCollision = true,
    projectLinkCollision = true,
    projectLinkContact = true,
    collisionPasses = true,
    maxCollisionTests = true,
    maxCollisionTestsPerStep = true,
    collisionRadius = true,
    collisionResponse = true,
    collisionContactCacheSteps = true,
    collisionContactTangentialDampingRate = true,
    collisionContactLinkDampingRate = true,
    maxLinkCollisionTestsPerStep = true,
}

local UNPIN_KEYS = {
    inheritVelocity = true,
}

local RESET_KEYS = {
    velocity = true,
    velocities = true,
}

local SAMPLE_KEYS = {
    interpolated = true,
    alpha = true,
    pinOverrides = true,
}

local SEGMENT_DEFAULT_KEYS = {
    radius = true,
    startRadius = true,
    endRadius = true,
    minPixelWidth = true,
    outerColor = true,
    coreColor = true,
    coreRatio = true,
    intensity = true,
    opacity = true,
    baseColor = true,
    baseOpacity = true,
    startFadeLength = true,
    endFadeLength = true,
    depthSoftness = true,
    fogInfluence = true,
    style = true,
    styleScale = true,
    plasmaFlowSpeed = true,
    plasmaNoise = true,
    seed = true,
    originGlow = true,
    longitudinal = true,
    surface = true,
    shading = true,
    duration = true,
    fadeDuration = true,
    preset = true,
    color = true,
}

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function boundedNumber(value)
    return finiteNumber(value) and math.abs(value) <= MAX_ABS_COORDINATE
end

local function vector(value)
    if type(value) ~= "table"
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

local function zeroVector()
    return { x = 0, y = 0, z = 0 }
end

local function copyVector(value)
    return { x = value.x, y = value.y, z = value.z }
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

local function cross(left, right)
    return {
        x = left.y * right.z - left.z * right.y,
        y = left.z * right.x - left.x * right.z,
        z = left.x * right.y - left.y * right.x,
    }
end

local function lengthSquared(value)
    return dot(value, value)
end

local function length(value)
    return math.sqrt(lengthSquared(value))
end

local function distance(left, right)
    return length(subtract(right, left))
end

local function normalized(value)
    local magnitude = length(value)
    if not finiteNumber(magnitude) or magnitude <= EPSILON then
        return nil
    end
    return scale(value, 1 / magnitude)
end

local function lerp(left, right, alpha)
    return {
        x = left.x + (right.x - left.x) * alpha,
        y = left.y + (right.y - left.y) * alpha,
        z = left.z + (right.z - left.z) * alpha,
    }
end

local function vectorIsFinite(value)
    return value ~= nil
        and boundedNumber(value.x)
        and boundedNumber(value.y)
        and boundedNumber(value.z)
end

local function firstUnknownKey(value, allowed)
    if type(value) ~= "table" then
        return nil
    end
    for key in next, value do
        if type(key) ~= "string" or not allowed[key] then
            return key
        end
    end
    return nil
end

local function denseArrayLength(value, maximum)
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

local function boundedInteger(value, minimum, maximum)
    return finiteNumber(value)
        and value == math.floor(value)
        and value >= minimum
        and value <= maximum
end

local function saturatingAdd(left, right)
    left = finiteNumber(left) and math.max(0, left) or 0
    right = finiteNumber(right) and math.max(0, right) or MAX_SAFE_COUNTER
    if right >= MAX_SAFE_COUNTER - left then
        return MAX_SAFE_COUNTER
    end
    return left + right
end

local function axisLeastAligned(direction)
    local ax = math.abs(direction.x)
    local ay = math.abs(direction.y)
    local az = math.abs(direction.z)
    if ax <= ay and ax <= az then
        return { x = 1, y = 0, z = 0 }
    end
    if ay <= az then
        return { x = 0, y = 1, z = 0 }
    end
    return { x = 0, y = 0, z = 1 }
end

local function perpendicular(value, direction)
    return normalized(subtract(value, scale(direction, dot(value, direction))))
end

local function deterministicPerpendicular(direction, preferred, acceleration)
    local result = perpendicular(acceleration, direction)
    if result ~= nil then
        return result
    end
    if preferred ~= nil then
        result = perpendicular(preferred, direction)
        if result ~= nil then
            return result
        end
    end
    return perpendicular(axisLeastAligned(direction), direction)
end

local function polylineLength(points)
    local total = 0
    for index = 1, #points - 1 do
        total = total + distance(points[index], points[index + 1])
    end
    return total
end

local function saggedPoints(start_position, end_position, count, total_length,
                            sag_direction)
    local result = {}
    local function fill(amplitude)
        for index = 0, count do
            local t = index / count
            local base = lerp(start_position, end_position, t)
            result[index + 1] = add(
                base,
                scale(sag_direction, amplitude * math.sin(math.pi * t))
            )
        end
        result[1] = copyVector(start_position)
        result[count + 1] = copyVector(end_position)
        return polylineLength(result)
    end

    local chord_length = distance(start_position, end_position)
    if count <= 1 or total_length <= chord_length + EPSILON then
        fill(0)
        return result
    end

    local low = 0
    local high = math.max(total_length, chord_length, 1)
    while fill(high) < total_length and high < MAX_ABS_COORDINATE / 4 do
        high = high * 2
    end
    for _ = 1, 64 do
        local middle = (low + high) * 0.5
        if fill(middle) < total_length then
            low = middle
        else
            high = middle
        end
    end
    fill((low + high) * 0.5)
    return result
end

local function coincidentPoints(origin, count, total_length, first_direction)
    local result = { copyVector(origin) }
    local rest_length = total_length / count
    if count == 1 then
        result[2] = copyVector(origin)
        return result
    end
    if count == 2 then
        result[2] = add(origin, scale(first_direction, rest_length))
        result[3] = copyVector(origin)
        return result
    end

    local second_direction = deterministicPerpendicular(
        first_direction,
        nil,
        zeroVector()
    )
    local current = copyVector(origin)
    local turn = 2 * math.pi / count
    for index = 0, count - 2 do
        local direction = add(
            scale(first_direction, math.cos(turn * index)),
            scale(second_direction, math.sin(turn * index))
        )
        current = add(current, scale(direction, rest_length))
        result[#result + 1] = current
    end
    result[count + 1] = copyVector(origin)
    return result
end

local function initialPrevious(position, velocity, acceleration, step, retention)
    -- This convention yields v*h + 0.5*a*h^2 on the first prediction.
    local intended_displacement = subtract(
        scale(velocity, step),
        scale(acceleration, 0.5 * step * step)
    )
    return subtract(position, scale(intended_displacement, 1 / retention))
end

local function copyPointArray(points)
    local result = {}
    for index, point in ipairs(points) do
        result[index] = copyVector(point)
    end
    return result
end

local function validatePointArray(value, expected)
    local count = denseArrayLength(value, verlet.MAX_SEGMENTS + 1)
    if count == nil or (expected ~= nil and count ~= expected) then
        return nil
    end
    local result = {}
    for index = 1, count do
        result[index] = vector(value[index])
        if result[index] == nil then
            return nil
        end
    end
    return result
end

local function validateRestLengthArray(value, expected)
    local count = denseArrayLength(value, verlet.MAX_SEGMENTS)
    if count == nil or count ~= expected then
        return nil
    end
    local result = {}
    local total = 0
    for index = 1, count do
        local rest_length = value[index]
        if not boundedNumber(rest_length) or rest_length <= EPSILON then
            return nil
        end
        total = total + rest_length
        if not boundedNumber(total) then
            return nil
        end
        result[index] = rest_length
    end
    return result, total
end

local function velocityArray(uniform, values, count)
    if uniform ~= nil and values ~= nil then
        return nil
    end
    local result = {}
    if uniform ~= nil then
        uniform = vector(uniform)
        if uniform == nil then
            return nil
        end
        for index = 1, count do
            result[index] = copyVector(uniform)
        end
        return result
    end
    if values ~= nil then
        values = validatePointArray(values, count)
        if values == nil then
            return nil
        end
        return values
    end
    for index = 1, count do
        result[index] = zeroVector()
    end
    return result
end

local function deepCopySerializable(value, seen, depth, budget)
    local value_type = type(value)
    if value_type == "number" then
        if not finiteNumber(value) then
            return nil, false
        end
        return value, true
    end
    if value_type == "string" or value_type == "boolean" then
        return value, true
    end
    if value_type ~= "table" or depth > 8 or seen[value] then
        return nil, false
    end
    seen[value] = true
    local result = {}
    for key, child in next, value do
        budget.count = budget.count + 1
        if budget.count > 256
            or (type(key) ~= "string"
                and not (type(key) == "number"
                    and finiteNumber(key)
                    and key >= 1
                    and key == math.floor(key)))
        then
            seen[value] = nil
            return nil, false
        end
        local copied, ok = deepCopySerializable(child, seen, depth + 1, budget)
        if not ok then
            seen[value] = nil
            return nil, false
        end
        result[key] = copied
    end
    seen[value] = nil
    return result, true
end

local function copySegmentDefaults(value)
    if value == nil then
        return {}
    end
    if type(value) ~= "table" or firstUnknownKey(value, SEGMENT_DEFAULT_KEYS) ~= nil then
        return nil
    end
    local result = {}
    local budget = { count = 0 }
    for key, child in next, value do
        local copied, ok = deepCopySerializable(child, {}, 0, budget)
        if not ok then
            return nil
        end
        result[key] = copied
    end
    return result
end

local function copyParticle(particle)
    return {
        position = copyVector(particle.position),
        previous = copyVector(particle.previous),
        renderPrevious = copyVector(particle.renderPrevious),
        inverseMass = particle.inverseMass,
        pinned = particle.pinned,
        previousPinTarget = particle.previousPinTarget
            and copyVector(particle.previousPinTarget) or nil,
        pinTarget = particle.pinTarget and copyVector(particle.pinTarget) or nil,
        pinVelocity = copyVector(particle.pinVelocity),
    }
end

local function copyCollisionContacts(contacts)
    local result = {}
    for index, manifold in next, contacts do
        local copy = { planes = {} }
        for plane_index, plane in ipairs(manifold.planes) do
            copy.planes[plane_index] = {
                point = copyVector(plane.point),
                normal = copyVector(plane.normal),
                remainingSteps = plane.remainingSteps,
            }
        end
        result[index] = copy
    end
    return result
end

local function checkpoint(chain)
    local result = {
        accumulator = chain._accumulator,
        collisionCursor = chain._collisionCursor,
        linkCollisionCursor = chain._linkCollisionCursor,
        linkCollisionPriorityCursor = chain._linkCollisionPriorityCursor,
        collisionContacts = copyCollisionContacts(chain._collisionContacts),
        routes = routes.copy(chain._routes),
        sweepForward = chain._sweepForward,
        particles = {},
        lastDirections = copyPointArray(chain._lastDirections),
    }
    for index, particle in ipairs(chain._particles) do
        result.particles[index] = copyParticle(particle)
    end
    return result
end

local function restoreCheckpoint(chain, value)
    chain._accumulator = value.accumulator
    chain._collisionCursor = value.collisionCursor
    chain._linkCollisionCursor = value.linkCollisionCursor
    chain._linkCollisionPriorityCursor = value.linkCollisionPriorityCursor
    chain._collisionContacts = value.collisionContacts
    chain._routes = value.routes
    chain._sweepForward = value.sweepForward
    chain._particles = value.particles
    chain._lastDirections = value.lastDirections
end

local function mutationAllowed(chain)
    if chain._updating then
        return nil, "reentrant_update"
    end
    return true
end

local function validIndex(chain, index)
    return boundedInteger(index, 1, #chain._particles)
end

local function allStateFinite(chain)
    if not finiteNumber(chain._accumulator)
        or chain._accumulator < 0
        or chain._accumulator >= chain._fixedStep + EPSILON
    then
        return false
    end
    for _, particle in ipairs(chain._particles) do
        if not vectorIsFinite(particle.position)
            or not vectorIsFinite(particle.previous)
            or not vectorIsFinite(particle.renderPrevious)
            or not vectorIsFinite(particle.pinVelocity)
            or (particle.previousPinTarget ~= nil
                and not vectorIsFinite(particle.previousPinTarget))
            or (particle.pinTarget ~= nil
                and not vectorIsFinite(particle.pinTarget))
        then
            return false
        end
    end
    for index, manifold in next, chain._collisionContacts do
        if not validIndex(chain, index)
            or type(manifold) ~= "table"
            or type(manifold.planes) ~= "table"
            or #manifold.planes < 1
            or #manifold.planes > MAX_COLLISION_CONTACT_PLANES
        then
            return false
        end
        for _, plane in ipairs(manifold.planes) do
            if type(plane) ~= "table"
                or not vectorIsFinite(plane.point)
                or not vectorIsFinite(plane.normal)
                or not boundedInteger(
                    plane.remainingSteps,
                    1,
                    MAX_COLLISION_CONTACT_CACHE_STEPS
                )
            then
                return false
            end
        end
    end
    return true
end

local function routeStateFinite(chain)
    local previous_index = 1
    for _, guide in ipairs(chain._routes.guides) do
        if not boundedInteger(guide.linkIndex, previous_index, #chain._restLengths)
            or not vectorIsFinite(guide.position) or not vectorIsFinite(guide.crossingNormal)
            or (guide.materialCoordinate ~= nil and not finiteNumber(guide.materialCoordinate))
            or (guide.lambda ~= nil and not finiteNumber(guide.lambda)) then return false end
        previous_index = guide.linkIndex
    end
    for index, contacts in pairs(chain._routes.contacts) do
        if not boundedInteger(index, 1, #chain._restLengths) or #contacts>2 then return false end
        for _, contact in ipairs(contacts) do
            if not vectorIsFinite(contact.point) or not vectorIsFinite(contact.normal)
                or not vectorIsFinite(contact.fixed) or not finiteNumber(contact.a)
                or not finiteNumber(contact.b) or contact.a<0 or contact.b<0
                or contact.a+contact.b>1+EPSILON then return false end
        end
    end
    return true
end

local function measureConstraintError(chain, observe)
    local maximum = 0
    for index = 1, #chain._restLengths do
        local error = math.abs(
            routes.length(chain, index) - chain._restLengths[index]
        )
        maximum = math.max(maximum, error)
    end
    chain._diagnostics.constraintError = maximum
    if observe then
        chain._diagnostics.maxConstraintError = math.max(
            chain._diagnostics.maxConstraintError,
            maximum
        )
    end
    return maximum
end

local function measureOverstretch(chain)
    local pinned = {}
    for index, particle in ipairs(chain._particles) do
        if particle.pinned then
            pinned[#pinned + 1] = index
        end
    end
    local maximum = 0
    for left_index = 1, #pinned - 1 do
        local left = pinned[left_index]
        local right = pinned[left_index + 1]
        local available = 0
        for link = left, right - 1 do
            available = available + chain._restLengths[link]
        end
        local residual = distance(
            chain._particles[left].position,
            chain._particles[right].position
        ) - available
        maximum = math.max(maximum, residual)
    end
    maximum = math.max(0, maximum)
    chain._diagnostics.spanError = maximum
    chain._diagnostics.overstretched = maximum > 1e-9
end

local function refreshDiagnostics(chain, observe)
    measureConstraintError(chain, observe)
    measureOverstretch(chain)
end

local function restorePins(chain, anchors)
    for index, particle in ipairs(chain._particles) do
        if particle.pinned then
            particle.position = copyVector(anchors[index])
        end
    end
end

-- Project a proposed unit endpoint motion into the one- or two-plane contact
-- cone. The returned dot response is the endpoint's effective directional mass
-- for the distance solve; blocked normal work can therefore move its free
-- neighbor instead of being reintroduced for the cache to remove.
local function collisionConstrainedDirectionXYZ(chain, particle, index, dx, dy,
                                                dz, maximum_displacement)
    local manifold = chain._collisionContacts[index]
    if manifold == nil then
        return dx, dy, dz, 1, false, false, 0
    end

    -- Scalar form, no temporary tables: a manifold holds at most
    -- MAX_COLLISION_CONTACT_PLANES (2) planes. The operations, their order,
    -- the candidate order (zero, each feasible projection, then the crease
    -- axis) and the strict-less tie rule are those of the table form, so the
    -- result is bit-identical. Returns the direction as three numbers, then
    -- response, restricted, predictive, prediction distance.
    local position = particle.position
    local px, py, pz = position.x, position.y, position.z
    local count = 0
    local n1x, n1y, n1z, n2x, n2y, n2z
    local restricted = false
    local predictive = false
    local maximum_prediction_distance = 0
    for _, plane in ipairs(manifold.planes) do
        local normal, point = plane.normal, plane.point
        local nx, ny, nz = normal.x, normal.y, normal.z
        local signed_distance = (px - point.x) * nx + (py - point.y) * ny
            + (pz - point.z) * nz
        local normal_motion = dx * nx + dy * ny + dz * nz
        if signed_distance
            <= maximum_displacement + COLLISION_CONTACT_ACTIVE_SLOP
        then
            count = count + 1
            if count == 1 then
                n1x, n1y, n1z = nx, ny, nz
            else
                n2x, n2y, n2z = nx, ny, nz
            end
            if normal_motion < 0
                and signed_distance <= COLLISION_CONTACT_ACTIVE_SLOP
            then
                restricted = true
            elseif normal_motion < 0
                and signed_distance
                    + normal_motion * maximum_displacement < -EPSILON
            then
                restricted = true
                predictive = true
                maximum_prediction_distance = math.max(
                    maximum_prediction_distance,
                    math.max(0, signed_distance)
                )
            end
        end
    end
    if not restricted then
        return dx, dy, dz, 1, false, false, 0
    end

    -- Candidate 1: the zero vector.
    local bx, by, bz = 0, 0, 0
    local ex, ey, ez = dx - 0, dy - 0, dz - 0
    local best_error = ex * ex + ey * ey + ez * ez
    -- Each later candidate (cx, cy, cz) replaces the best only if strictly
    -- closer to the direction. Written out at each site: a local closure here
    -- would be created per call, which LuaJIT 2.1 cannot compile (FNEW).
    -- Candidates 2..: each normal's projection, if feasible against the other.
    do
        local along = dx * n1x + dy * n1y + dz * n1z
        local qx, qy, qz = dx - n1x * along, dy - n1y * along, dz - n1z * along
        if count < 2 or not (qx * n2x + qy * n2y + qz * n2z < -EPSILON) then
            local fx, fy, fz = dx - qx, dy - qy, dz - qz
            local error = fx * fx + fy * fy + fz * fz
            if error < best_error then
                bx, by, bz, best_error = qx, qy, qz, error
            end
        end
    end
    if count == 2 then
        local along = dx * n2x + dy * n2y + dz * n2z
        local qx, qy, qz = dx - n2x * along, dy - n2y * along, dz - n2z * along
        if not (qx * n1x + qy * n1y + qz * n1z < -EPSILON) then
            local fx, fy, fz = dx - qx, dy - qy, dz - qz
            local error = fx * fx + fy * fy + fz * fz
            if error < best_error then
                bx, by, bz, best_error = qx, qy, qz, error
            end
        end
        -- Last: the crease axis, normalized(cross(n1, n2)), scaled by the
        -- direction's component along it.
        local cx = n1y * n2z - n1z * n2y
        local cy = n1z * n2x - n1x * n2z
        local cz = n1x * n2y - n1y * n2x
        local magnitude = math.sqrt(cx * cx + cy * cy + cz * cz)
        if finiteNumber(magnitude) and magnitude > EPSILON then
            local inverse = 1 / magnitude
            local ax, ay, az = cx * inverse, cy * inverse, cz * inverse
            local along_axis = dx * ax + dy * ay + dz * az
            local cx2, cy2, cz2 = ax * along_axis, ay * along_axis, az * along_axis
            local fx, fy, fz = dx - cx2, dy - cy2, dz - cz2
            local error = fx * fx + fy * fy + fz * fz
            if error < best_error then
                bx, by, bz, best_error = cx2, cy2, cz2, error
            end
        end
    end

    local response = math.max(0, math.min(1, dx * bx + dy * by + dz * bz))
    if response < MIN_COLLISION_DIRECTIONAL_RESPONSE then
        return 0, 0, 0, 0, true, predictive, maximum_prediction_distance
    end
    return bx, by, bz, response, true, predictive, maximum_prediction_distance
end

-- The table form, for rope_routes (routes.solve's `constrain`): the input
-- table itself when nothing restricts it, otherwise a new table.
local function collisionConstrainedDirection(chain, particle, index, direction,
                                             maximum_displacement)
    local x, y, z, response, restricted, predictive, prediction_distance =
        collisionConstrainedDirectionXYZ(chain, particle, index, direction.x,
            direction.y, direction.z, maximum_displacement)
    if not restricted then
        return direction, 1, false, false, 0
    end
    return { x = x, y = y, z = z }, response, true, predictive,
        prediction_distance
end

-- Once contact removes part of an endpoint direction, distance is nonlinear
-- along the remaining motion. Dividing the error by its initial directional
-- derivative is only a Newton estimate: near a surface normal it can grow
-- without bound, overshoot, and lift the node off its support on the next
-- iteration. Solve the finite line/sphere intersection instead. If shortening
-- is infeasible along this direction, stop at the closest approach and leave
-- the residual for the other constraints rather than reversing the error.
local function collisionConstrainedScaleXYZ(ddx, ddy, ddz, magnitude,
                                            rest_length, rx, ry, rz)
    local relative_length = math.sqrt(rx * rx + ry * ry + rz * rz)
    if relative_length <= EPSILON then
        return 0
    end
    local inverse = 1 / relative_length
    local along = ddx * (rx * inverse) + ddy * (ry * inverse)
        + ddz * (rz * inverse)
    local squared_error = (magnitude - rest_length) * (magnitude + rest_length)
    local discriminant = along * along - squared_error
    local travel
    if squared_error > 0 then
        if discriminant <= 0 then
            travel = math.max(0, -along)
        else
            -- Rationalized nearer root avoids cancellation for small errors.
            local denominator = -along + math.sqrt(discriminant)
            travel = denominator > EPSILON and squared_error / denominator or 0
        end
    else
        local denominator = along + math.sqrt(math.max(0, discriminant))
        travel = denominator > EPSILON and -squared_error / denominator or 0
    end
    return math.max(0, travel) / relative_length
end

-- The common link: no guide on it and no cached contact at a movable end.
-- collisionConstrainedDirection would return each base direction unchanged
-- with response 1, the restriction loop would settle on its first pass, and no
-- counter would change; so this is solveConstraint with those steps folded
-- away. Every floating-point operation is the one solveConstraint performs, in
-- the same order, so the result is bit-identical; only the temporary tables
-- are gone (about seven per call). Each moved end still receives a new
-- position table, because integration keeps the old one as `previous`.
local function solveFreeConstraint(chain, index, left, right, left_weight,
                                   right_weight)
    local lp, rp = left.position, right.position
    local dx, dy, dz = rp.x - lp.x, rp.y - lp.y, rp.z - lp.z
    local magnitude = math.sqrt(dx * dx + dy * dy + dz * dz)
    local ux, uy, uz
    if magnitude > EPSILON and finiteNumber(magnitude) then
        local inverse = 1 / magnitude
        ux, uy, uz = dx * inverse, dy * inverse, dz * inverse
        chain._lastDirections[index] = { x = ux, y = uy, z = uz }
    else
        local direction = chain._lastDirections[index]
            or chain._restDirections[index]
        ux, uy, uz = direction.x, direction.y, direction.z
        magnitude = 0
    end
    local error = magnitude - chain._restLengths[index]
    if math.abs(error) <= EPSILON then
        return
    end
    local error_sign = error < 0 and -1 or 1
    local unconstrained_weight = left_weight + right_weight
    if unconstrained_weight <= 0 then
        return
    end
    -- The restriction loop's single pass: weight = left_weight * response +
    -- right_weight * response, each response 1 for a movable end, and the
    -- scale it recomputes from that weight.
    local weight = left_weight * (left_weight > 0 and 1 or 0)
        + right_weight * (right_weight > 0 and 1 or 0)
    if weight <= 0 then
        return
    end
    local correction_scale = math.abs(error) / weight
    if left_weight > 0 then
        local amount = correction_scale * left_weight
        local sx, sy, sz = ux * error_sign, uy * error_sign, uz * error_sign
        left.position = {
            x = lp.x + sx * amount,
            y = lp.y + sy * amount,
            z = lp.z + sz * amount,
        }
    end
    if right_weight > 0 then
        local amount = correction_scale * right_weight
        local opposite = -error_sign
        local sx, sy, sz = ux * opposite, uy * opposite, uz * opposite
        right.position = {
            x = rp.x + sx * amount,
            y = rp.y + sy * amount,
            z = rp.z + sz * amount,
        }
    end
end

local function solveConstraint(chain, index, counters)
    if routes.solve(chain, index, collisionConstrainedDirection, counters) then
        return
    end
    local left = chain._particles[index]
    local right = chain._particles[index + 1]
    do
        local left_weight = left.pinned and 0 or left.inverseMass
        local right_weight = right.pinned and 0 or right.inverseMass
        local contacts = chain._collisionContacts
        if (left_weight <= 0 or contacts[index] == nil)
            and (right_weight <= 0 or contacts[index + 1] == nil)
        then
            return solveFreeConstraint(chain, index, left, right,
                left_weight, right_weight)
        end
    end
    -- A link with a cached contact at a movable end: the full solve, on
    -- numbers. Same operations, same order as the table form it replaces.
    local lp, rp = left.position, right.position
    local ddx, ddy, ddz = rp.x - lp.x, rp.y - lp.y, rp.z - lp.z
    local magnitude = math.sqrt(ddx * ddx + ddy * ddy + ddz * ddz)
    local ux, uy, uz
    if magnitude > EPSILON and finiteNumber(magnitude) then
        local inverse = 1 / magnitude
        ux, uy, uz = ddx * inverse, ddy * inverse, ddz * inverse
        chain._lastDirections[index] = { x = ux, y = uy, z = uz }
    else
        local direction = chain._lastDirections[index]
            or chain._restDirections[index]
        ux, uy, uz = direction.x, direction.y, direction.z
        magnitude = 0
    end

    local error = magnitude - chain._restLengths[index]
    if math.abs(error) <= EPSILON then
        return
    end
    local error_sign = error < 0 and -1 or 1
    local lbx, lby, lbz = ux * error_sign, uy * error_sign, uz * error_sign
    local opposite = -error_sign
    local rbx, rby, rbz = ux * opposite, uy * opposite, uz * opposite
    local ldx, ldy, ldz = lbx, lby, lbz
    local rdx, rdy, rdz = rbx, rby, rbz

    local left_weight = left.pinned and 0 or left.inverseMass
    local right_weight = right.pinned and 0 or right.inverseMass
    local unconstrained_weight = left_weight + right_weight
    if unconstrained_weight <= 0 then
        return
    end
    local left_response = left_weight > 0 and 1 or 0
    local right_response = right_weight > 0 and 1 or 0
    local left_restricted = false
    local right_restricted = false
    local left_predictive = false
    local right_predictive = false
    local maximum_prediction_distance = 0
    local correction_scale = math.abs(error) / unconstrained_weight
    local weight = unconstrained_weight

    -- Restrict against the correction's swept endpoint displacement, not only
    -- the endpoint's current position. One restriction can transfer more work
    -- to the other endpoint, so a second bounded pass catches that larger
    -- displacement without introducing an unbounded constraint iteration.
    for _ = 1, 2 do
        local previous_weight = weight
        if left_weight > 0 then
            local predictive
            local prediction_distance
            ldx, ldy, ldz, left_response, left_restricted, predictive,
                prediction_distance = collisionConstrainedDirectionXYZ(
                    chain, left, index, lbx, lby, lbz,
                    correction_scale * left_weight)
            left_predictive = left_predictive or predictive
            maximum_prediction_distance = math.max(
                maximum_prediction_distance,
                prediction_distance
            )
        end
        if right_weight > 0 then
            local predictive
            local prediction_distance
            rdx, rdy, rdz, right_response, right_restricted, predictive,
                prediction_distance = collisionConstrainedDirectionXYZ(
                    chain, right, index + 1, rbx, rby, rbz,
                    correction_scale * right_weight)
            right_predictive = right_predictive or predictive
            maximum_prediction_distance = math.max(
                maximum_prediction_distance,
                prediction_distance
            )
        end
        weight = left_weight * left_response
            + right_weight * right_response
        if weight <= 0 then
            break
        end
        local next_scale = math.abs(error) / weight
        if math.abs(next_scale - correction_scale) <= EPSILON
            or math.abs(weight - previous_weight) <= EPSILON
        then
            correction_scale = next_scale
            break
        end
        correction_scale = next_scale
    end
    if weight <= 0 then
        if counters ~= nil and (left_restricted or right_restricted) then
            counters.contactConstraintApplications =
                counters.contactConstraintApplications + 1
            if left_predictive or right_predictive then
                counters.predictiveContactConstraintApplications =
                    counters.predictiveContactConstraintApplications + 1
                counters.maxPredictiveContactDistance = math.max(
                    counters.maxPredictiveContactDistance,
                    math.min(
                        MAX_ABS_COORDINATE,
                        maximum_prediction_distance
                    )
                )
            end
        end
        return
    end
    if left_restricted or right_restricted then
        correction_scale = collisionConstrainedScaleXYZ(
            ddx, ddy, ddz,
            magnitude,
            chain._restLengths[index],
            rdx * right_weight - ldx * left_weight,
            rdy * right_weight - ldy * left_weight,
            rdz * right_weight - ldz * left_weight
        )
    end
    if left_weight > 0 then
        local amount = correction_scale * left_weight
        left.position = {
            x = lp.x + ldx * amount,
            y = lp.y + ldy * amount,
            z = lp.z + ldz * amount,
        }
    end
    if right_weight > 0 then
        local amount = correction_scale * right_weight
        right.position = {
            x = rp.x + rdx * amount,
            y = rp.y + rdy * amount,
            z = rp.z + rdz * amount,
        }
    end
    if counters ~= nil and (left_restricted or right_restricted) then
        counters.contactConstraintApplications =
            counters.contactConstraintApplications + 1
        local restriction = 0
        if left_restricted then
            restriction = math.max(
                restriction,
                correction_scale * left_weight
                    * math.sqrt(math.max(0, 1 - left_response))
            )
        end
        if right_restricted then
            restriction = math.max(
                restriction,
                correction_scale * right_weight
                    * math.sqrt(math.max(0, 1 - right_response))
            )
        end
        counters.maxContactConstraintRestriction = math.max(
            counters.maxContactConstraintRestriction,
            math.min(MAX_ABS_COORDINATE, restriction)
        )
        if left_predictive or right_predictive then
            counters.predictiveContactConstraintApplications =
                counters.predictiveContactConstraintApplications + 1
            counters.maxPredictiveContactDistance = math.max(
                counters.maxPredictiveContactDistance,
                math.min(
                    MAX_ABS_COORDINATE,
                    maximum_prediction_distance
                )
            )
        end
    end
end

local function rememberCollisionContact(chain, index, point, normal,
                                        remaining_steps)
    local manifold = chain._collisionContacts[index]
    if manifold == nil then
        manifold = { planes = {} }
        chain._collisionContacts[index] = manifold
    end

    local merge_index
    local opposed_index
    local closest_index
    local largest_dot = -math.huge
    for plane_index, plane in ipairs(manifold.planes) do
        local normal_dot = dot(plane.normal, normal)
        if normal_dot >= COLLISION_CONTACT_NORMAL_MERGE_DOT then
            merge_index = plane_index
            break
        end
        if normal_dot <= COLLISION_CONTACT_NORMAL_OPPOSED_DOT then
            opposed_index = plane_index
        end
        if normal_dot > largest_dot then
            largest_dot = normal_dot
            closest_index = plane_index
        end
    end

    local plane = {
        point = copyVector(point),
        normal = copyVector(normal),
        -- Contacts are aged after all contact consumers in the fixed step.
        -- The extra internal count preserves the documented/external lifetime
        -- while letting distance restriction and damping see the same planes.
        remainingSteps = remaining_steps + 1,
    }
    if merge_index ~= nil then
        manifold.planes[merge_index] = plane
    elseif opposed_index ~= nil then
        -- Nearly opposing half-spaces can form an impossible sliver when they
        -- come from a triangle-normal flip. Prefer the newly verified plane.
        manifold.planes[opposed_index] = plane
    elseif #manifold.planes < MAX_COLLISION_CONTACT_PLANES then
        manifold.planes[#manifold.planes + 1] = plane
    else
        manifold.planes[opposed_index or closest_index or 1] = plane
    end
end

local function projectCachedCollisionPlane(particle, contact, counters)
    local signed_distance = dot(
        subtract(particle.position, contact.point),
        contact.normal
    )
    if signed_distance >= -EPSILON then
        return
    end
    local projection = scale(contact.normal, -signed_distance)
    local corrected = add(particle.position, projection)
    local translated_previous = add(particle.previous, projection)
    local displacement = subtract(corrected, translated_previous)
    local normal_component = dot(displacement, contact.normal)
    if normal_component < 0 then
        displacement = subtract(
            displacement,
            scale(contact.normal, normal_component)
        )
    end
    local next_previous = subtract(corrected, displacement)
    if not vectorIsFinite(corrected)
        or not vectorIsFinite(translated_previous)
        or not vectorIsFinite(next_previous)
    then
        error("non_finite_state")
    end
    particle.position = corrected
    particle.previous = next_previous
    counters.cachedProjections = counters.cachedProjections + 1
    counters.maxCachedProjection = math.max(
        counters.maxCachedProjection,
        math.min(MAX_ABS_COORDINATE, length(projection))
    )
end

local function projectCachedCollisionContacts(chain, counters)
    if next(chain._collisionContacts) == nil then
        return
    end
    for index, particle in ipairs(chain._particles) do
        local manifold = chain._collisionContacts[index]
        if manifold ~= nil then
            if particle.pinned or particle.inverseMass <= 0 then
                chain._collisionContacts[index] = nil
            else
                for _, contact in ipairs(manifold.planes) do
                    projectCachedCollisionPlane(particle, contact, counters)
                end
            end
        end
    end
end

local function dampCollisionContactTangents(chain, rate, counters)
    if rate <= 0 or next(chain._collisionContacts) == nil then
        return
    end
    local retention = math.exp(-rate * chain._fixedStep)
    for index, particle in ipairs(chain._particles) do
        local manifold = chain._collisionContacts[index]
        if manifold ~= nil
            and not particle.pinned
            and particle.inverseMass > 0
        then
            local displacement = subtract(
                particle.position,
                particle.previous
            )
            local tangential
            if #manifold.planes == 1 then
                local normal = manifold.planes[1].normal
                tangential = subtract(
                    displacement,
                    scale(normal, dot(displacement, normal))
                )
            else
                -- At an edge, damp only motion along the common tangent. Motion
                -- in either normal direction remains free to separate.
                local axis = normalized(cross(
                    manifold.planes[1].normal,
                    manifold.planes[2].normal
                ))
                if axis ~= nil then
                    tangential = scale(axis, dot(displacement, axis))
                end
            end
            if tangential ~= nil then
                local adjustment = scale(tangential, 1 - retention)
                local adjustment_length = length(adjustment)
                if adjustment_length > EPSILON then
                    local previous = add(particle.previous, adjustment)
                    if not vectorIsFinite(previous) then
                        error("non_finite_state")
                    end
                    particle.previous = previous
                    counters.contactDampingApplications =
                        counters.contactDampingApplications + 1
                    counters.maxContactDamping = math.max(
                        counters.maxContactDamping,
                        math.min(MAX_ABS_COORDINATE, adjustment_length)
                    )
                end
            end
        end
    end
end

-- A retained contact acts as the local support for each adjacent free link.
-- Reduce only the free endpoint's implicit displacement relative to that
-- support. This is a contact-local dashpot: free/free and contact/contact links
-- are untouched, and positions are not changed. Bullet's soft-body link
-- velocity solve removes relative link motion; this narrower adaptation keeps
-- that work at the observed contact-to-free seam and treats the supported
-- endpoint as the reference rather than damping the entire rope.
local function dampCollisionContactLinks(chain, rate, counters)
    if rate <= 0 or next(chain._collisionContacts) == nil then
        return
    end
    local retention = math.exp(-rate * chain._fixedStep)
    for index = 1, #chain._restLengths do
        local left_contact = chain._collisionContacts[index] ~= nil
        local right_contact = chain._collisionContacts[index + 1] ~= nil
        if left_contact ~= right_contact then
            local contact_particle = left_contact
                and chain._particles[index]
                or chain._particles[index + 1]
            local free_particle = left_contact
                and chain._particles[index + 1]
                or chain._particles[index]
            if not free_particle.pinned and free_particle.inverseMass > 0 then
                local contact_displacement = subtract(
                    contact_particle.position,
                    contact_particle.previous
                )
                local free_displacement = subtract(
                    free_particle.position,
                    free_particle.previous
                )
                local relative_displacement = subtract(
                    free_displacement,
                    contact_displacement
                )
                local adjustment = scale(
                    relative_displacement,
                    1 - retention
                )
                local adjustment_length = length(adjustment)
                if adjustment_length > EPSILON then
                    local previous = add(free_particle.previous, adjustment)
                    if not vectorIsFinite(previous) then
                        error("non_finite_state")
                    end
                    free_particle.previous = previous
                    counters.contactLinkDampingApplications =
                        counters.contactLinkDampingApplications + 1
                    counters.maxContactLinkDamping = math.max(
                        counters.maxContactLinkDamping,
                        math.min(MAX_ABS_COORDINATE, adjustment_length)
                    )
                end
            end
        end
    end
end

local function solveConstraints(chain, anchors, collision, counters,
                                iteration_count, advance_sweep)
    local link_count = #chain._restLengths
    iteration_count = iteration_count or chain._constraintIterations
    for iteration = 1, iteration_count do
        local forward = iteration % 2 == 1
            and chain._sweepForward
            or not chain._sweepForward
        if forward then
            for index = 1, link_count do
                solveConstraint(chain, index, counters)
            end
        else
            for index = link_count, 1, -1 do
                solveConstraint(chain, index, counters)
            end
        end
        restorePins(chain, anchors)
        routes.reconcileSides(chain)
        routes.projectContacts(chain, counters)
        if collision.contactCacheSteps > 0 then
            -- World queries remain in the final collision pass. These cheap
            -- half-space projections only reuse recently verified planes so
            -- link corrections cannot immediately pull a point back through
            -- the same surface.
            projectCachedCollisionContacts(chain, counters)
        end
    end
    -- Reverse the first-sweep direction on the next fixed step as well as
    -- within this solve, preventing an even iteration count from always
    -- ending on and slowly favoring the same endpoint.
    if advance_sweep ~= false then
        chain._sweepForward = not chain._sweepForward
    end
end

local function ageCollisionContacts(chain, maximum_steps)
    if maximum_steps <= 0 then
        if next(chain._collisionContacts) ~= nil then
            chain._collisionContacts = {}
        end
        return
    end
    for index = 1, #chain._particles do
        local manifold = chain._collisionContacts[index]
        if manifold ~= nil then
            for plane_index = #manifold.planes, 1, -1 do
                local contact = manifold.planes[plane_index]
                contact.remainingSteps = math.min(
                    contact.remainingSteps - 1,
                    maximum_steps
                )
                if contact.remainingSteps <= 0 then
                    table.remove(manifold.planes, plane_index)
                end
            end
            if #manifold.planes == 0 then
                chain._collisionContacts[index] = nil
            end
        end
    end
end

local function collisionContactCount(chain)
    local count = 0
    for index = 1, #chain._particles do
        if chain._collisionContacts[index] ~= nil then
            count = count + 1
        end
    end
    return count
end

local function collisionContactPlaneCount(chain)
    local count = 0
    for _, manifold in next, chain._collisionContacts do
        count = count + #manifold.planes
    end
    return count
end

local function collisionReconciliationIterations(chain)
    return math.min(
        MAX_COLLISION_RECONCILIATION_ITERATIONS,
        math.max(
            MIN_COLLISION_RECONCILIATION_ITERATIONS,
            math.ceil(
                #chain._restLengths
                    / COLLISION_RECONCILIATION_LINKS_PER_ITERATION
            )
        )
    )
end

local function validatedCollisionOptions(chain, options)
    options = options or {}
    if type(options) ~= "table" or firstUnknownKey(options, UPDATE_KEYS) ~= nil then
        return nil, "invalid_options"
    end
    local callback = rawget(options, "projectCollision")
    if callback ~= nil and type(callback) ~= "function" then
        return nil, "invalid_options"
    end
    local link_callback = rawget(options, "projectLinkCollision")
    local link_contact_callback = rawget(options, "projectLinkContact")
    if link_contact_callback ~= nil then
        if type(link_contact_callback) ~= "function" or link_callback ~= nil then
            return nil, "invalid_options"
        end
        link_callback = link_contact_callback
    end
    if link_callback ~= nil and type(link_callback) ~= "function" then
        return nil, "invalid_options"
    end
    local passes = rawget(options, "collisionPasses")
    if passes == nil then
        passes = 0
    end
    if not boundedInteger(passes, 0, MAX_COLLISION_PASSES)
        or (passes > 0 and callback == nil)
    then
        return nil, "invalid_options"
    end
    local outer_maximum = rawget(options, "maxCollisionTests")
    local step_maximum = rawget(options, "maxCollisionTestsPerStep")
    if outer_maximum ~= nil and step_maximum ~= nil then
        return nil, "invalid_options"
    end
    local per_step = step_maximum ~= nil
    local maximum = per_step and step_maximum or outer_maximum
    if maximum == nil then
        maximum = math.min(16, #chain._particles)
    end
    if not boundedInteger(maximum, 0, MAX_COLLISION_TESTS) then
        return nil, "invalid_options"
    end
    local link_maximum = rawget(options, "maxLinkCollisionTestsPerStep")
    if link_callback == nil then
        if link_maximum ~= nil then
            return nil, "invalid_options"
        end
        link_maximum = 0
    elseif link_maximum == nil then
        link_maximum = math.min(16, #chain._restLengths)
    end
    if not boundedInteger(link_maximum, 0, MAX_COLLISION_TESTS) then
        return nil, "invalid_options"
    end
    local radius = rawget(options, "collisionRadius")
    if radius == nil then
        radius = 0
    end
    if not boundedNumber(radius) or radius < 0 then
        return nil, "invalid_options"
    end
    local response = rawget(options, "collisionResponse")
    if response == nil then
        response = "project"
    end
    if response ~= "project" and response ~= "slide" then
        return nil, "invalid_options"
    end
    local contact_cache_steps = rawget(
        options,
        "collisionContactCacheSteps"
    )
    if contact_cache_steps == nil then
        contact_cache_steps = 0
    end
    if not boundedInteger(
        contact_cache_steps,
        0,
        MAX_COLLISION_CONTACT_CACHE_STEPS
    ) or (contact_cache_steps > 0
        and (response ~= "slide"
            or ((callback == nil or passes <= 0)
                and (link_callback == nil or link_maximum <= 0))))
    then
        return nil, "invalid_options"
    end
    local contact_tangential_damping_rate = rawget(
        options,
        "collisionContactTangentialDampingRate"
    )
    if contact_tangential_damping_rate == nil then
        contact_tangential_damping_rate = 0
    end
    if not boundedNumber(contact_tangential_damping_rate)
        or contact_tangential_damping_rate < 0
        or contact_tangential_damping_rate
            > MAX_COLLISION_CONTACT_TANGENTIAL_DAMPING_RATE
        or (contact_tangential_damping_rate > 0
            and contact_cache_steps <= 0)
    then
        return nil, "invalid_options"
    end
    local contact_link_damping_rate = rawget(
        options,
        "collisionContactLinkDampingRate"
    )
    if contact_link_damping_rate == nil then
        contact_link_damping_rate = 0
    end
    if not boundedNumber(contact_link_damping_rate)
        or contact_link_damping_rate < 0
        or contact_link_damping_rate
            > MAX_COLLISION_CONTACT_LINK_DAMPING_RATE
        or (contact_link_damping_rate > 0
            and contact_cache_steps <= 0)
    then
        return nil, "invalid_options"
    end
    return {
        callback = callback,
        linkCallback = link_callback,
        barycentric = link_contact_callback ~= nil,
        passes = passes,
        maximum = maximum,
        perStep = per_step,
        radius = radius,
        response = response,
        contactCacheSteps = contact_cache_steps,
        contactTangentialDampingRate = contact_tangential_damping_rate,
        contactLinkDampingRate = contact_link_damping_rate,
        linkMaximum = link_maximum,
    }
end

local function validProjectContact(contact)
    if contact == nil then
        return true, false
    end
    if type(contact) ~= "table" then
        return false, false
    end
    local normal = rawget(contact, "normal")
    if normal == nil then
        return true, false
    end
    local copied = vector(normal)
    return copied ~= nil, copied == nil
end

local function slideContactNormal(contact)
    if contact == nil then
        return nil, "missing"
    end
    if type(contact) ~= "table" then
        return nil, "malformed"
    end
    local supplied = rawget(contact, "normal")
    if supplied == nil then
        return nil, "missing"
    end
    local normal = vector(supplied)
    if normal == nil then
        return nil, "invalid"
    end
    normal = normalized(normal)
    if normal == nil then
        return nil, "invalid"
    end
    return normal
end

local function remainingEligible(chain, start_index, count)
    local particle_count = #chain._particles
    for offset = 0, count - 1 do
        local index = (start_index + offset - 1) % particle_count + 1
        local particle = chain._particles[index]
        if not particle.pinned and particle.inverseMass > 0 then
            return true
        end
    end
    return false
end

local function recordCollisionException(counters, operation, index, failure)
    counters.failures = counters.failures + 1
    counters.exceptions = counters.exceptions + 1
    -- Retain one bounded string, never an arbitrary object thrown by plugin
    -- code. Formatting such an object could itself invoke a failing metamethod.
    local message = type(failure) == "string" and failure:sub(1, 1024)
        or ("non-string error (" .. type(failure) .. ")")
    counters.lastException = operation .. " at " .. tostring(index) .. ": " .. message
end

local function collisionPass(chain, collision, counters, budget)
    local count = #chain._particles
    local scanned = 0
    while scanned < count and budget.tests < budget.maximum do
        local index = chain._collisionCursor
        chain._collisionCursor = index % count + 1
        scanned = scanned + 1
        local particle = chain._particles[index]
        if not particle.pinned and particle.inverseMass > 0 then
            counters.tests = counters.tests + 1
            budget.tests = budget.tests + 1
            local ok, corrected, contact = pcall(
                collision.callback,
                index,
                copyVector(particle.previous),
                copyVector(particle.position),
                collision.radius
            )
            if not ok then
                recordCollisionException(counters, "projectCollision", index, corrected)
            elseif corrected ~= nil then
                corrected = vector(corrected)
                if corrected == nil then
                    counters.failures = counters.failures + 1
                    counters.malformed = counters.malformed + 1
                else
                    local normal
                    local contact_valid = true
                    if collision.response == "slide" then
                        local normal_error
                        normal, normal_error = slideContactNormal(contact)
                        if normal_error == "missing" then
                            counters.withoutNormal = counters.withoutNormal + 1
                        elseif normal_error ~= nil then
                            contact_valid = false
                            counters.failures = counters.failures + 1
                            counters.malformed = counters.malformed + 1
                            if normal_error == "invalid" then
                                counters.invalidNormals = counters.invalidNormals + 1
                            end
                        end
                    else
                        local invalid_normal
                        contact_valid, invalid_normal = validProjectContact(contact)
                        if not contact_valid then
                            counters.failures = counters.failures + 1
                            counters.malformed = counters.malformed + 1
                            if invalid_normal then
                                counters.invalidNormals = counters.invalidNormals + 1
                            end
                        end
                    end

                    if contact_valid then
                        -- Project mode is the 1.0 response. Slide mode begins
                        -- with that same translation, then removes only inward
                        -- displacement along a normalized surface normal.
                        local projection = subtract(corrected, particle.position)
                        local translated_previous = add(
                            particle.previous,
                            projection
                        )
                        local next_previous = translated_previous
                        if normal ~= nil then
                            local displacement = subtract(
                                corrected,
                                translated_previous
                            )
                            local normal_component = dot(displacement, normal)
                            if normal_component < 0 then
                                displacement = subtract(
                                    displacement,
                                    scale(normal, normal_component)
                                )
                            end
                            next_previous = subtract(corrected, displacement)
                        end
                        if vectorIsFinite(translated_previous)
                            and vectorIsFinite(next_previous)
                        then
                            particle.position = corrected
                            particle.previous = next_previous
                            if collision.contactCacheSteps > 0 then
                                if normal ~= nil then
                                    rememberCollisionContact(
                                        chain,
                                        index,
                                        corrected,
                                        normal,
                                        collision.contactCacheSteps
                                    )
                                else
                                    -- A correction without a usable normal
                                    -- cannot safely refresh a contact plane.
                                end
                            end
                            counters.hits = counters.hits + 1
                            counters.maxProjection = math.max(
                                counters.maxProjection,
                                math.min(
                                    MAX_ABS_COORDINATE,
                                    length(projection)
                                )
                            )
                        else
                            counters.failures = counters.failures + 1
                            counters.malformed = counters.malformed + 1
                        end
                    end
                end
            elseif contact ~= nil then
                counters.failures = counters.failures + 1
                counters.malformed = counters.malformed + 1
            end
        end
    end
    if scanned >= count then
        return true
    end
    return not remainingEligible(
        chain,
        chain._collisionCursor,
        count - scanned
    )
end

local function linkCollisionTarget(chain, link_index)
    local left = chain._particles[link_index]
    local right = chain._particles[link_index + 1]
    if not right.pinned and right.inverseMass > 0 then
        return link_index + 1, left, right
    end
    if not left.pinned and left.inverseMass > 0 then
        return link_index, right, left
    end
    return nil
end

local function testLinkCollision(chain, collision, counters, budget, link_index)
    if collision.barycentric then
        local left, right = routes.queryLeg(chain, link_index)
        counters.linkTests = counters.linkTests + 1
        budget.tests = budget.tests + 1
        local ok, contact = pcall(collision.linkCallback, link_index,
            copyVector(left.position), copyVector(right.position),
            collision.radius, chain._restLengths[link_index])
        if not ok then
            recordCollisionException(counters, "projectLinkContact", link_index, contact)
        elseif contact ~= nil then
            local point = type(contact) == "table" and vector(contact.point)
            local normal = type(contact) == "table" and vector(contact.normal)
            normal = normal and normalized(normal)
            local fraction = type(contact) == "table" and contact.fraction
            if point == nil or normal == nil or not finiteNumber(fraction)
                or fraction < 0 or fraction > 1 then
                counters.failures = counters.failures + 1
                counters.malformed = counters.malformed + 1
            else
                routes.rememberContact(chain, link_index, left, right,
                    point, normal, fraction, collision.radius, collision.contactCacheSteps)
                routes.projectContacts(chain, counters)
                counters.linkHits = counters.linkHits + 1
            end
        end
        return
    end
    local particle_index, start_particle, target_particle =
        linkCollisionTarget(chain, link_index)
    if particle_index == nil then
        return
    end
    -- linkCollisionTarget returns both particles whenever it returns an index.
    ---@cast start_particle -nil
    ---@cast target_particle -nil
    counters.linkTests = counters.linkTests + 1
    budget.tests = budget.tests + 1
    local ok, corrected, contact = pcall(
        collision.linkCallback,
        link_index,
        particle_index,
        copyVector(start_particle.position),
        copyVector(target_particle.position),
        collision.radius,
        chain._restLengths[link_index]
    )
    if not ok then
        recordCollisionException(counters, "projectLinkCollision", link_index, corrected)
    elseif corrected ~= nil then
        corrected = vector(corrected)
        if corrected == nil then
            counters.failures = counters.failures + 1
            counters.malformed = counters.malformed + 1
        else
            local normal
            local contact_valid = true
            if collision.response == "slide" then
                local normal_error
                normal, normal_error = slideContactNormal(contact)
                if normal_error == "missing" then
                    counters.withoutNormal = counters.withoutNormal + 1
                elseif normal_error ~= nil then
                    contact_valid = false
                    counters.failures = counters.failures + 1
                    counters.malformed = counters.malformed + 1
                    if normal_error == "invalid" then
                        counters.invalidNormals = counters.invalidNormals + 1
                    end
                end
            else
                local invalid_normal
                contact_valid, invalid_normal = validProjectContact(contact)
                if not contact_valid then
                    counters.failures = counters.failures + 1
                    counters.malformed = counters.malformed + 1
                    if invalid_normal then
                        counters.invalidNormals = counters.invalidNormals + 1
                    end
                end
            end

            if contact_valid then
                local projection = subtract(corrected, target_particle.position)
                local translated_previous = add(
                    target_particle.previous,
                    projection
                )
                local next_previous = translated_previous
                if normal ~= nil then
                    local displacement = subtract(
                        corrected,
                        translated_previous
                    )
                    local normal_component = dot(displacement, normal)
                    if normal_component < 0 then
                        displacement = subtract(
                            displacement,
                            scale(normal, normal_component)
                        )
                    end
                    next_previous = subtract(corrected, displacement)
                end
                if vectorIsFinite(translated_previous)
                    and vectorIsFinite(next_previous)
                then
                    target_particle.position = corrected
                    target_particle.previous = next_previous
                    if collision.contactCacheSteps > 0 then
                        if normal ~= nil then
                            rememberCollisionContact(
                                chain,
                                particle_index,
                                corrected,
                                normal,
                                collision.contactCacheSteps
                            )
                        else
                            -- Keep any recently verified manifold; a response
                            -- without a normal cannot safely replace it.
                        end
                    end
                    counters.linkHits = counters.linkHits + 1
                    counters.maxLinkProjection = math.max(
                        counters.maxLinkProjection,
                        math.min(MAX_ABS_COORDINATE, length(projection))
                    )
                else
                    counters.failures = counters.failures + 1
                    counters.malformed = counters.malformed + 1
                end
            end
        end
    elseif contact ~= nil then
        counters.failures = counters.failures + 1
        counters.malformed = counters.malformed + 1
    end
end

local function prioritizedContactLinks(chain)
    local result = {}
    local link_count = #chain._restLengths
    for index in pairs(chain._routes.contacts) do result[index] = true end
    for _, guide in ipairs(chain._routes.guides) do result[guide.linkIndex] = true end
    for particle_index in next, chain._collisionContacts do
        if particle_index > 1 then
            result[particle_index - 1] = true
        end
        if particle_index <= link_count then
            result[particle_index] = true
        end
    end
    return result
end

local function linkCollisionPass(chain, collision, counters, budget)
    local count = #chain._restLengths
    local tested = {}
    local prioritized = prioritizedContactLinks(chain)
    local priority_start = chain._linkCollisionPriorityCursor
    local priority_maximum = math.floor(budget.maximum / 2)

    -- Reserve at least half the budget for an independent coverage cursor.
    -- Contacts must not starve untouched spans. A one-query budget uses only
    -- coverage; larger budgets service contacts first in their own rotation.
    for offset = 0, count - 1 do
        if budget.tests >= priority_maximum then
            break
        end
        local link_index = (priority_start + offset - 1) % count + 1
        if prioritized[link_index] then
            tested[link_index] = true
            chain._linkCollisionPriorityCursor = link_index % count + 1
            testLinkCollision(chain, collision, counters, budget, link_index)
        end
    end

    local scanned = 0
    while scanned < count and budget.tests < budget.maximum do
        local link_index = chain._linkCollisionCursor
        chain._linkCollisionCursor = link_index % count + 1
        scanned = scanned + 1
        if not tested[link_index] then
            tested[link_index] = true
            testLinkCollision(chain, collision, counters, budget, link_index)
        end
    end

    for link_index = 1, count do
        if not tested[link_index]
            and linkCollisionTarget(chain, link_index) ~= nil
        then
            return false
        end
    end
    return true
end

local function emptyCollisionCounters()
    return {
        tests = 0,
        hits = 0,
        failures = 0,
        exceptions = 0,
        malformed = 0,
        withoutNormal = 0,
        invalidNormals = 0,
        budgetExhaustedSteps = 0,
        maxProjection = 0,
        cachedProjections = 0,
        maxCachedProjection = 0,
        contactConstraintApplications = 0,
        maxContactConstraintRestriction = 0,
        predictiveContactConstraintApplications = 0,
        maxPredictiveContactDistance = 0,
        contactDampingApplications = 0,
        maxContactDamping = 0,
        contactLinkDampingApplications = 0,
        maxContactLinkDamping = 0,
        linkTests = 0,
        linkHits = 0,
        linkBudgetExhaustedSteps = 0,
        maxLinkProjection = 0,
    }
end

local function commitCollisionDiagnostics(chain, counters)
    local diagnostics = chain._diagnostics
    diagnostics.collisionTests = counters.tests
    diagnostics.totalCollisionTests = saturatingAdd(
        diagnostics.totalCollisionTests,
        counters.tests
    )
    diagnostics.collisionHits = counters.hits
    diagnostics.totalCollisionHits = saturatingAdd(
        diagnostics.totalCollisionHits,
        counters.hits
    )
    diagnostics.lastCallbackFailures = counters.failures
    diagnostics.callbackFailures = saturatingAdd(
        diagnostics.callbackFailures,
        counters.failures
    )
    diagnostics.lastCallbackExceptions = counters.exceptions
    if counters.lastException ~= nil then
        diagnostics.lastCallbackError = counters.lastException
    end
    diagnostics.callbackExceptions = saturatingAdd(
        diagnostics.callbackExceptions,
        counters.exceptions
    )
    diagnostics.lastMalformedCorrections = counters.malformed
    diagnostics.malformedCorrections = saturatingAdd(
        diagnostics.malformedCorrections,
        counters.malformed
    )
    diagnostics.contactsWithoutNormal = counters.withoutNormal
    diagnostics.totalContactsWithoutNormal = saturatingAdd(
        diagnostics.totalContactsWithoutNormal,
        counters.withoutNormal
    )
    diagnostics.invalidCollisionNormals = counters.invalidNormals
    diagnostics.totalInvalidCollisionNormals = saturatingAdd(
        diagnostics.totalInvalidCollisionNormals,
        counters.invalidNormals
    )
    diagnostics.collisionBudgetExhaustedSteps = counters.budgetExhaustedSteps
    diagnostics.totalCollisionBudgetExhaustedSteps = saturatingAdd(
        diagnostics.totalCollisionBudgetExhaustedSteps,
        counters.budgetExhaustedSteps
    )
    diagnostics.lastMaxCollisionProjection = counters.maxProjection
    diagnostics.maxCollisionProjection = math.max(
        diagnostics.maxCollisionProjection,
        counters.maxProjection
    )
    diagnostics.cachedCollisionProjections = counters.cachedProjections
    diagnostics.totalCachedCollisionProjections = saturatingAdd(
        diagnostics.totalCachedCollisionProjections,
        counters.cachedProjections
    )
    diagnostics.lastMaxCachedCollisionProjection =
        counters.maxCachedProjection
    diagnostics.maxCachedCollisionProjection = math.max(
        diagnostics.maxCachedCollisionProjection,
        counters.maxCachedProjection
    )
    diagnostics.contactConstraintApplications =
        counters.contactConstraintApplications
    diagnostics.totalContactConstraintApplications = saturatingAdd(
        diagnostics.totalContactConstraintApplications,
        counters.contactConstraintApplications
    )
    diagnostics.lastMaxContactConstraintRestriction =
        counters.maxContactConstraintRestriction
    diagnostics.maxContactConstraintRestriction = math.max(
        diagnostics.maxContactConstraintRestriction,
        counters.maxContactConstraintRestriction
    )
    diagnostics.predictiveContactConstraintApplications =
        counters.predictiveContactConstraintApplications
    diagnostics.totalPredictiveContactConstraintApplications = saturatingAdd(
        diagnostics.totalPredictiveContactConstraintApplications,
        counters.predictiveContactConstraintApplications
    )
    diagnostics.lastMaxPredictiveContactDistance =
        counters.maxPredictiveContactDistance
    diagnostics.maxPredictiveContactDistance = math.max(
        diagnostics.maxPredictiveContactDistance,
        counters.maxPredictiveContactDistance
    )
    diagnostics.contactDampingApplications =
        counters.contactDampingApplications
    diagnostics.totalContactDampingApplications = saturatingAdd(
        diagnostics.totalContactDampingApplications,
        counters.contactDampingApplications
    )
    diagnostics.lastMaxContactDamping = counters.maxContactDamping
    diagnostics.maxContactDamping = math.max(
        diagnostics.maxContactDamping,
        counters.maxContactDamping
    )
    diagnostics.contactLinkDampingApplications =
        counters.contactLinkDampingApplications
    diagnostics.totalContactLinkDampingApplications = saturatingAdd(
        diagnostics.totalContactLinkDampingApplications,
        counters.contactLinkDampingApplications
    )
    diagnostics.lastMaxContactLinkDamping =
        counters.maxContactLinkDamping
    diagnostics.maxContactLinkDamping = math.max(
        diagnostics.maxContactLinkDamping,
        counters.maxContactLinkDamping
    )
    diagnostics.linkCollisionTests = counters.linkTests
    diagnostics.totalLinkCollisionTests = saturatingAdd(
        diagnostics.totalLinkCollisionTests,
        counters.linkTests
    )
    diagnostics.linkCollisionHits = counters.linkHits
    diagnostics.totalLinkCollisionHits = saturatingAdd(
        diagnostics.totalLinkCollisionHits,
        counters.linkHits
    )
    diagnostics.linkCollisionBudgetExhaustedSteps =
        counters.linkBudgetExhaustedSteps
    diagnostics.totalLinkCollisionBudgetExhaustedSteps = saturatingAdd(
        diagnostics.totalLinkCollisionBudgetExhaustedSteps,
        counters.linkBudgetExhaustedSteps
    )
    diagnostics.lastMaxLinkCollisionProjection =
        counters.maxLinkProjection
    diagnostics.maxLinkCollisionProjection = math.max(
        diagnostics.maxLinkCollisionProjection,
        counters.maxLinkProjection
    )
end

local function advancePins(chain, fraction)
    local anchors = {}
    for index, particle in ipairs(chain._particles) do
        if particle.pinned then
            local from = particle.previousPinTarget or particle.position
            local target = particle.pinTarget or from
            local anchor = lerp(from, target, fraction)
            local old = particle.position
            particle.previous = copyVector(old)
            particle.position = anchor
            particle.pinVelocity = scale(
                subtract(anchor, old),
                1 / chain._fixedStep
            )
            anchors[index] = copyVector(anchor)
        end
    end
    return anchors
end

local function integrate(chain)
    local acceleration_step = scale(
        chain._acceleration,
        chain._fixedStep * chain._fixedStep
    )
    for _, particle in ipairs(chain._particles) do
        particle.renderPrevious = copyVector(particle.position)
        if not particle.pinned then
            if particle.inverseMass > 0 then
                local current = particle.position
                local implicit_velocity = scale(
                    subtract(current, particle.previous),
                    chain._dragRetention
                )
                particle.position = add(
                    add(current, implicit_velocity),
                    acceleration_step
                )
                particle.previous = current
            else
                particle.previous = copyVector(particle.position)
            end
        end
    end
end

local function consumePinTargets(chain)
    for _, particle in ipairs(chain._particles) do
        if particle.pinned then
            particle.previousPinTarget = copyVector(
                particle.pinTarget or particle.position
            )
        end
    end
end

function verlet.newChain(spec)
    if type(spec) ~= "table" or firstUnknownKey(spec, CONSTRUCTOR_KEYS) ~= nil then
        return nil, "invalid_spec"
    end

    local start_position = vector(rawget(spec, "startPos"))
    local end_position = vector(rawget(spec, "endPos"))
    local segment_count = rawget(spec, "segmentCount")
    if segment_count == nil then
        segment_count = DEFAULT_SEGMENTS
    end
    if start_position == nil
        or end_position == nil
        or not boundedInteger(segment_count, 1, verlet.MAX_SEGMENTS)
    then
        return nil, "invalid_spec"
    end

    local fixed_step = rawget(spec, "fixedStep")
    if fixed_step == nil then
        fixed_step = DEFAULT_FIXED_STEP
    end
    local max_substeps = rawget(spec, "maxSubsteps")
    if max_substeps == nil then
        max_substeps = DEFAULT_MAX_SUBSTEPS
    end
    local iterations = rawget(spec, "constraintIterations")
    if iterations == nil then
        iterations = DEFAULT_CONSTRAINT_ITERATIONS
    end
    local acceleration = rawget(spec, "acceleration")
    acceleration = acceleration == nil and zeroVector() or vector(acceleration)
    local drag = rawget(spec, "drag")
    if drag == nil then
        drag = DEFAULT_DRAG
    end
    if not finiteNumber(fixed_step)
        or fixed_step < MIN_FIXED_STEP
        or fixed_step > MAX_FIXED_STEP
        or not boundedInteger(max_substeps, 1, MAX_SUBSTEPS)
        or not boundedInteger(iterations, 1, MAX_CONSTRAINT_ITERATIONS)
        or acceleration == nil
        or not finiteNumber(drag)
        or drag < 0
    then
        return nil, "invalid_spec"
    end
    local retention = math.exp(-drag * fixed_step)
    if not finiteNumber(retention) or retention < MIN_DRAG_RETENTION then
        return nil, "invalid_spec"
    end

    local chord = subtract(end_position, start_position)
    local chord_length = length(chord)
    local explicit_length = rawget(spec, "totalRestLength")
    local supplied_slack = rawget(spec, "slack")
    if explicit_length ~= nil and supplied_slack ~= nil then
        return nil, "invalid_spec"
    end
    local total_length
    if explicit_length ~= nil then
        if not boundedNumber(explicit_length)
            or explicit_length <= 0
            or explicit_length < chord_length
        then
            return nil, "invalid_spec"
        end
        total_length = explicit_length
    else
        local slack = supplied_slack
        if slack == nil then
            slack = 1
        end
        if not finiteNumber(slack) or slack < 1 then
            return nil, "invalid_spec"
        end
        total_length = chord_length * slack
    end
    if not boundedNumber(total_length) or total_length <= 0 then
        return nil, "invalid_spec"
    end

    local preferred_direction = rawget(spec, "initialDirection")
    if preferred_direction ~= nil then
        preferred_direction = vector(preferred_direction)
        if preferred_direction == nil or normalized(preferred_direction) == nil then
            return nil, "invalid_spec"
        end
    end
    if chord_length <= EPSILON
        and (explicit_length == nil or preferred_direction == nil)
    then
        return nil, "invalid_spec"
    end

    local initial_velocity = rawget(spec, "initialVelocity")
    local initial_velocities = rawget(spec, "initialVelocities")
    local velocities = velocityArray(
        initial_velocity,
        initial_velocities,
        segment_count + 1
    )
    if velocities == nil then
        return nil, "invalid_spec"
    end

    local initial_points
    local rest_direction
    if chord_length <= EPSILON then
        rest_direction = normalized(preferred_direction)
        initial_points = coincidentPoints(
            start_position,
            segment_count,
            total_length,
            rest_direction
        )
    else
        local chord_direction = scale(chord, 1 / chord_length)
        local sag_direction = deterministicPerpendicular(
            chord_direction,
            preferred_direction,
            acceleration
        )
        initial_points = saggedPoints(
            start_position,
            end_position,
            segment_count,
            total_length,
            sag_direction
        )
        rest_direction = chord_direction
    end

    local chain = setmetatable({
        _fixedStep = fixed_step,
        _maxSubsteps = max_substeps,
        _constraintIterations = iterations,
        _acceleration = acceleration,
        _dragRate = drag,
        _dragRetention = retention,
        _totalRestLength = total_length,
        _accumulator = 0,
        _particles = {},
        _restLengths = {},
        _restDirections = {},
        _lastDirections = {},
        _updating = false,
        _collisionCursor = 1,
        _linkCollisionCursor = 1,
        _linkCollisionPriorityCursor = 1,
        _collisionContacts = {},
        _routes = routes.new(),
        _sweepForward = true,
        _diagnostics = {
            accumulator = 0,
            lastSubsteps = 0,
            droppedTime = 0,
            constraintError = 0,
            maxConstraintError = 0,
            overstretched = false,
            spanError = 0,
            collisionTests = 0,
            totalCollisionTests = 0,
            collisionHits = 0,
            totalCollisionHits = 0,
            callbackFailures = 0,
            lastCallbackFailures = 0,
            callbackExceptions = 0,
            lastCallbackExceptions = 0,
            malformedCorrections = 0,
            lastMalformedCorrections = 0,
            contactsWithoutNormal = 0,
            totalContactsWithoutNormal = 0,
            invalidCollisionNormals = 0,
            totalInvalidCollisionNormals = 0,
            collisionBudgetExhaustedSteps = 0,
            totalCollisionBudgetExhaustedSteps = 0,
            lastMaxCollisionProjection = 0,
            maxCollisionProjection = 0,
            cachedCollisionProjections = 0,
            totalCachedCollisionProjections = 0,
            lastMaxCachedCollisionProjection = 0,
            maxCachedCollisionProjection = 0,
            contactConstraintApplications = 0,
            totalContactConstraintApplications = 0,
            lastMaxContactConstraintRestriction = 0,
            maxContactConstraintRestriction = 0,
            predictiveContactConstraintApplications = 0,
            totalPredictiveContactConstraintApplications = 0,
            lastMaxPredictiveContactDistance = 0,
            maxPredictiveContactDistance = 0,
            contactDampingApplications = 0,
            totalContactDampingApplications = 0,
            lastMaxContactDamping = 0,
            maxContactDamping = 0,
            contactLinkDampingApplications = 0,
            totalContactLinkDampingApplications = 0,
            lastMaxContactLinkDamping = 0,
            maxContactLinkDamping = 0,
            linkCollisionTests = 0,
            totalLinkCollisionTests = 0,
            linkCollisionHits = 0,
            totalLinkCollisionHits = 0,
            linkCollisionBudgetExhaustedSteps = 0,
            totalLinkCollisionBudgetExhaustedSteps = 0,
            lastMaxLinkCollisionProjection = 0,
            maxLinkCollisionProjection = 0,
            lastError = nil,
        },
    }, Chain)

    local link_rest_length = total_length / segment_count
    for index = 1, segment_count do
        chain._restLengths[index] = link_rest_length
        local direction = normalized(subtract(
            initial_points[index + 1],
            initial_points[index]
        )) or rest_direction
        chain._restDirections[index] = copyVector(direction)
        chain._lastDirections[index] = copyVector(direction)
    end
    for index, position in ipairs(initial_points) do
        if not vectorIsFinite(position) then
            return nil, "invalid_spec"
        end
        local previous = initialPrevious(
            position,
            velocities[index],
            acceleration,
            fixed_step,
            retention
        )
        if not vectorIsFinite(previous) then
            return nil, "invalid_spec"
        end
        chain._particles[index] = {
            position = copyVector(position),
            previous = previous,
            renderPrevious = copyVector(position),
            inverseMass = 1,
            pinned = false,
            previousPinTarget = nil,
            pinTarget = nil,
            pinVelocity = zeroVector(),
        }
    end
    refreshDiagnostics(chain, true)
    return chain
end

function Chain:pointCount()
    return #self._particles
end

function Chain:segmentCount()
    return #self._restLengths
end

function Chain:restLengths()
    local result = {}
    for index, rest_length in ipairs(self._restLengths) do
        result[index] = rest_length
    end
    return result
end

function Chain:addGuide(id, link_index, position, options)
    local ok, err = mutationAllowed(self)
    if not ok then return nil, err end
    position = vector(position)
    options = options or {}
    if type(options) ~= "table" then return nil, "invalid_spec" end
    local static = options.staticFriction == nil and 0 or options.staticFriction
    local dynamic = options.dynamicFriction == nil and 0 or options.dynamicFriction
    if type(id) ~= "string" or #id < 1 or #id > 96
        or not boundedInteger(link_index, 1, #self._restLengths)
        or position == nil or not finiteNumber(static) or static < 0 or static > 2
        or not finiteNumber(dynamic) or dynamic < 0 or dynamic > static
        or firstUnknownKey(options, {staticFriction=true,dynamicFriction=true}) then
        return nil, "invalid_spec"
    end
    return routes.add(self, id, link_index, position, static, dynamic)
end

function Chain:removeGuide(id)
    local ok, err = mutationAllowed(self)
    if not ok then return nil, err end
    return routes.remove(self, id)
end

function Chain:guides()
    return routes.copy(self._routes.guides)
end

function Chain:routedPoints()
    return routes.points(self, self:points())
end

function Chain:velocities()
    local result = {}
    for i, particle in ipairs(self._particles) do
        result[i] = scale(subtract(particle.position, particle.previous), 1 / self._fixedStep)
    end
    return result
end

-- Defensive, offset contact planes for consumers that revalidate static
-- support while suspending a resting visual chain. At most two per node/link.
function Chain:contactPlanes()
    local result = {}
    for i = 1, #self._particles do
        for _, plane in ipairs((self._collisionContacts[i] or {}).planes or {}) do
            result[#result + 1] = {position=copyVector(plane.point), normal=copyVector(plane.normal)}
        end
        for _, contact in ipairs(self._routes.contacts[i] or {}) do
            result[#result + 1] = {position=copyVector(contact.point), normal=copyVector(contact.normal)}
        end
    end
    return result
end

function Chain:setRestLengths(rest_lengths)
    local ok, err = mutationAllowed(self)
    if not ok then
        return nil, err
    end
    local validated, total = validateRestLengthArray(
        rest_lengths,
        #self._restLengths
    )
    if validated == nil then
        return nil, "invalid_spec"
    end

    self._restLengths = validated
    self._totalRestLength = total
    refreshDiagnostics(self, true)
    return true
end

function Chain:pin(index, position)
    local ok, err = mutationAllowed(self)
    if not ok then
        return nil, err
    end
    position = vector(position)
    if not validIndex(self, index) or position == nil then
        return nil, "invalid_spec"
    end
    local particle = self._particles[index]
    particle.position = copyVector(position)
    particle.previous = copyVector(position)
    particle.renderPrevious = copyVector(position)
    particle.pinned = true
    particle.previousPinTarget = copyVector(position)
    particle.pinTarget = copyVector(position)
    particle.pinVelocity = zeroVector()
    self._collisionContacts[index] = nil
    refreshDiagnostics(self, true)
    return true
end

function Chain:setPinTarget(index, position)
    local ok, err = mutationAllowed(self)
    if not ok then
        return nil, err
    end
    position = vector(position)
    if not validIndex(self, index) or position == nil then
        return nil, "invalid_spec"
    end
    local particle = self._particles[index]
    if not particle.pinned then
        return nil, "not_pinned"
    end
    particle.pinTarget = position
    return true
end

function Chain:unpin(index, options)
    local ok, err = mutationAllowed(self)
    if not ok then
        return nil, err
    end
    options = options or {}
    if not validIndex(self, index)
        or type(options) ~= "table"
        or firstUnknownKey(options, UNPIN_KEYS) ~= nil
        or (rawget(options, "inheritVelocity") ~= nil
            and type(rawget(options, "inheritVelocity")) ~= "boolean")
    then
        return nil, "invalid_spec"
    end
    local particle = self._particles[index]
    if not particle.pinned then
        return nil, "not_pinned"
    end
    local velocity = rawget(options, "inheritVelocity") == true
        and particle.pinVelocity or zeroVector()
    local previous = initialPrevious(
        particle.position,
        velocity,
        self._acceleration,
        self._fixedStep,
        self._dragRetention
    )
    if not vectorIsFinite(previous) then
        return nil, "invalid_state"
    end
    particle.previous = previous
    particle.renderPrevious = copyVector(particle.position)
    particle.pinned = false
    particle.previousPinTarget = nil
    particle.pinTarget = nil
    particle.pinVelocity = zeroVector()
    self._collisionContacts[index] = nil
    refreshDiagnostics(self, true)
    return true
end

function Chain:setInverseMass(index, inverse_mass)
    local ok, err = mutationAllowed(self)
    if not ok then
        return nil, err
    end
    if not validIndex(self, index)
        or not finiteNumber(inverse_mass)
        or inverse_mass < 0
        or inverse_mass > MAX_ABS_COORDINATE
    then
        return nil, "invalid_spec"
    end
    self._particles[index].inverseMass = inverse_mass
    self._collisionContacts[index] = nil
    return true
end

function Chain:addVelocity(index, delta_velocity)
    local ok, err = mutationAllowed(self)
    if not ok then
        return nil, err
    end
    delta_velocity = vector(delta_velocity)
    if not validIndex(self, index) or delta_velocity == nil then
        return nil, "invalid_spec"
    end
    local particle = self._particles[index]
    if particle.pinned then
        return true
    end
    local previous = subtract(
        particle.previous,
        scale(delta_velocity, self._fixedStep)
    )
    if not vectorIsFinite(previous) then
        return nil, "invalid_state"
    end
    particle.previous = previous
    return true
end

function Chain:resetState(points, options)
    local ok, err = mutationAllowed(self)
    if not ok then
        return nil, err
    end
    local copied_points = validatePointArray(points, #self._particles)
    options = options or {}
    if copied_points == nil
        or type(options) ~= "table"
        or firstUnknownKey(options, RESET_KEYS) ~= nil
    then
        return nil, "invalid_spec"
    end
    local velocities = velocityArray(
        rawget(options, "velocity"),
        rawget(options, "velocities"),
        #self._particles
    )
    if velocities == nil then
        return nil, "invalid_spec"
    end
    local previous = {}
    for index, position in ipairs(copied_points) do
        if self._particles[index].pinned then
            previous[index] = copyVector(position)
        else
            previous[index] = initialPrevious(
                position,
                velocities[index],
                self._acceleration,
                self._fixedStep,
                self._dragRetention
            )
        end
        if not vectorIsFinite(previous[index]) then
            return nil, "invalid_state"
        end
    end

    for index, particle in ipairs(self._particles) do
        particle.position = copied_points[index]
        particle.previous = previous[index]
        particle.renderPrevious = copyVector(copied_points[index])
        particle.pinVelocity = zeroVector()
        if particle.pinned then
            particle.previousPinTarget = copyVector(copied_points[index])
            particle.pinTarget = copyVector(copied_points[index])
        end
    end
    for index = 1, #self._restLengths do
        self._lastDirections[index] = normalized(subtract(
            copied_points[index + 1], copied_points[index]
        )) or copyVector(self._restDirections[index])
    end
    self._accumulator = 0
    self._collisionCursor = 1
    self._linkCollisionCursor = 1
    self._linkCollisionPriorityCursor = 1
    self._collisionContacts = {}
    self._routes = routes.new()
    self._sweepForward = true
    self._diagnostics.accumulator = 0
    self._diagnostics.lastSubsteps = 0
    self._diagnostics.lastError = nil
    self._diagnostics.lastCallbackError = nil
    refreshDiagnostics(self, true)
    return true
end

function Chain:teleport(offset)
    local ok, err = mutationAllowed(self)
    if not ok then
        return nil, err
    end
    offset = vector(offset)
    if offset == nil then
        return nil, "invalid_spec"
    end
    local translated = {}
    for index, particle in ipairs(self._particles) do
        translated[index] = {
            position = add(particle.position, offset),
            previous = add(particle.previous, offset),
            renderPrevious = add(particle.renderPrevious, offset),
            previousPinTarget = particle.previousPinTarget
                and add(particle.previousPinTarget, offset) or nil,
            pinTarget = particle.pinTarget
                and add(particle.pinTarget, offset) or nil,
        }
        local value = translated[index]
        if not vectorIsFinite(value.position)
            or not vectorIsFinite(value.previous)
            or not vectorIsFinite(value.renderPrevious)
            or (value.previousPinTarget ~= nil
                and not vectorIsFinite(value.previousPinTarget))
            or (value.pinTarget ~= nil and not vectorIsFinite(value.pinTarget))
        then
            return nil, "invalid_state"
        end
    end
    for index, particle in ipairs(self._particles) do
        local value = translated[index]
        particle.position = value.position
        particle.previous = value.previous
        particle.renderPrevious = value.renderPrevious
        particle.previousPinTarget = value.previousPinTarget
        particle.pinTarget = value.pinTarget
    end
    self._collisionContacts = {}
    self._routes = routes.new()
    refreshDiagnostics(self, true)
    return true
end

function Chain:update(dt, options)
    if self._updating then
        return nil, "reentrant_update"
    end
    if not finiteNumber(dt) or dt < 0 then
        self._diagnostics.lastError = "invalid_dt"
        return nil, "invalid_dt"
    end
    local collision, err = validatedCollisionOptions(self, options)
    if collision == nil then
        self._diagnostics.lastError = err
        return nil, err
    end
    local safe_dt = math.min(dt, MAX_SAFE_UPDATE_TIME)
    local dropped_this_update = dt > safe_dt and (dt - safe_dt) or 0
    local accumulated = self._accumulator + safe_dt
    if not finiteNumber(accumulated) then
        self._diagnostics.lastError = "invalid_dt"
        return nil, "invalid_dt"
    end
    local available = math.floor(
        (accumulated + self._fixedStep * 1e-10) / self._fixedStep
    )
    local substeps = math.min(available, self._maxSubsteps)
    local dropped_steps = math.max(0, available - substeps)
    dropped_this_update = saturatingAdd(
        dropped_this_update,
        dropped_steps * self._fixedStep
    )
    local remainder = accumulated - available * self._fixedStep
    if remainder < 0 and remainder > -self._fixedStep * 1e-8 then
        remainder = 0
    end
    if not finiteNumber(remainder) or remainder < 0 then
        self._diagnostics.lastError = "invalid_dt"
        return nil, "invalid_dt"
    end
    -- No integration means no particle, pin target, contact or route mutation.
    -- Save the pre-update accumulator only when rollback can be needed.
    local saved = substeps > 0 and checkpoint(self) or nil
    self._accumulator = math.min(remainder, self._fixedStep * (1 - 1e-12))

    if substeps == 0 then
        self._diagnostics.accumulator = self._accumulator
        self._diagnostics.droppedTime = saturatingAdd(
            self._diagnostics.droppedTime, dropped_this_update
        )
        self._diagnostics.lastSubsteps = 0
        local counters = emptyCollisionCounters()
        commitCollisionDiagnostics(self, counters)
        self._diagnostics.lastError = nil
        return {
            substeps = 0,
            droppedTime = dropped_this_update,
            accumulator = self._accumulator,
            collisionTests = 0,
            collisionHits = 0,
            callbackFailures = 0,
            callbackExceptions = 0,
            malformedCorrections = 0,
            contactsWithoutNormal = 0,
            invalidCollisionNormals = 0,
            collisionBudgetExhaustedSteps = 0,
            maxCollisionProjection = 0,
            cachedCollisionProjections = 0,
            maxCachedCollisionProjection = 0,
            contactConstraintApplications = 0,
            maxContactConstraintRestriction = 0,
            predictiveContactConstraintApplications = 0,
            maxPredictiveContactDistance = 0,
            contactDampingApplications = 0,
            maxContactDamping = 0,
            contactLinkDampingApplications = 0,
            maxContactLinkDamping = 0,
            linkCollisionTests = 0,
            linkCollisionHits = 0,
            linkCollisionBudgetExhaustedSteps = 0,
            maxLinkCollisionProjection = 0,
            activeCollisionContacts = collisionContactCount(self),
            activeCollisionContactPlanes = collisionContactPlaneCount(self),
            collisionReconciliationIterations =
                collisionReconciliationIterations(self),
            overstretched = self._diagnostics.overstretched,
            spanError = self._diagnostics.spanError,
        }
    end

    local counters = emptyCollisionCounters()
    local outer_budget = {
        tests = 0,
        maximum = collision.maximum,
    }
    self._updating = true
    local succeeded, failure = xpcall(function()
        for substep = 1, substeps do
            integrate(self)
            routes.afterIntegrate(self)
            local anchors = advancePins(self, substep / substeps)
            measureConstraintError(self, true)
            solveConstraints(self, anchors, collision, counters)
            local budget = outer_budget
            if collision.perStep then
                budget = {
                    tests = 0,
                    maximum = collision.maximum,
                }
            end
            local budget_exhausted = false
            local collision_hits_before = counters.hits + counters.linkHits
            for _ = 1, collision.passes do
                if not collisionPass(self, collision, counters, budget) then
                    budget_exhausted = true
                    break
                end
            end
            if budget_exhausted then
                counters.budgetExhaustedSteps =
                    counters.budgetExhaustedSteps + 1
            end
            if collision.linkCallback ~= nil then
                local link_budget = {
                    tests = 0,
                    maximum = collision.linkMaximum,
                }
                if not linkCollisionPass(
                    self,
                    collision,
                    counters,
                    link_budget
                ) then
                    counters.linkBudgetExhaustedSteps =
                        counters.linkBudgetExhaustedSteps + 1
                end
            end
            if collision.contactCacheSteps > 0
                and (collisionContactCount(self) > 0
                    or next(self._routes.contacts) ~= nil)
                and counters.hits + counters.linkHits
                    > collision_hits_before
            then
                -- Fresh contact corrections can disturb neighboring distance
                -- constraints. Reconcile both systems before the next Verlet
                -- integration step so they cannot trade the same error back
                -- and forth at a sharp edge.
                solveConstraints(
                    self,
                    anchors,
                    collision,
                    counters,
                    collisionReconciliationIterations(self),
                    false
                )
            end
            dampCollisionContactTangents(
                self,
                collision.contactTangentialDampingRate,
                counters
            )
            dampCollisionContactLinks(
                self,
                collision.contactLinkDampingRate,
                counters
            )
            ageCollisionContacts(self, collision.contactCacheSteps)
            routes.finishStep(self)
            if not allStateFinite(self) or not routeStateFinite(self) then
                error("non_finite_state")
            end
        end
    end, traceback)
    self._updating = false
    if not succeeded then
        restoreCheckpoint(self, saved)
        self._diagnostics.lastSubsteps = 0
        commitCollisionDiagnostics(self, counters)
        self._diagnostics.lastError = "solver_failure"
        refreshDiagnostics(self, false)
        return nil, "solver_failure", tostring(failure)
    end

    if substeps > 0 then
        consumePinTargets(self)
    end
    self._diagnostics.accumulator = self._accumulator
    self._diagnostics.lastSubsteps = substeps
    self._diagnostics.droppedTime = saturatingAdd(
        self._diagnostics.droppedTime,
        dropped_this_update
    )
    commitCollisionDiagnostics(self, counters)
    self._diagnostics.lastError = nil
    refreshDiagnostics(self, true)
    return {
        substeps = substeps,
        droppedTime = dropped_this_update,
        accumulator = self._accumulator,
        collisionTests = counters.tests,
        collisionHits = counters.hits,
        callbackFailures = counters.failures,
        callbackExceptions = counters.exceptions,
        malformedCorrections = counters.malformed,
        contactsWithoutNormal = counters.withoutNormal,
        invalidCollisionNormals = counters.invalidNormals,
        collisionBudgetExhaustedSteps = counters.budgetExhaustedSteps,
        maxCollisionProjection = counters.maxProjection,
        cachedCollisionProjections = counters.cachedProjections,
        maxCachedCollisionProjection = counters.maxCachedProjection,
        contactConstraintApplications =
            counters.contactConstraintApplications,
        maxContactConstraintRestriction =
            counters.maxContactConstraintRestriction,
        predictiveContactConstraintApplications =
            counters.predictiveContactConstraintApplications,
        maxPredictiveContactDistance =
            counters.maxPredictiveContactDistance,
        contactDampingApplications = counters.contactDampingApplications,
        maxContactDamping = counters.maxContactDamping,
        contactLinkDampingApplications =
            counters.contactLinkDampingApplications,
        maxContactLinkDamping = counters.maxContactLinkDamping,
        linkCollisionTests = counters.linkTests,
        linkCollisionHits = counters.linkHits,
        linkCollisionBudgetExhaustedSteps =
            counters.linkBudgetExhaustedSteps,
        maxLinkCollisionProjection = counters.maxLinkProjection,
        activeCollisionContacts = collisionContactCount(self),
        activeCollisionContactPlanes = collisionContactPlaneCount(self),
        collisionReconciliationIterations =
            collisionReconciliationIterations(self),
        overstretched = self._diagnostics.overstretched,
        spanError = self._diagnostics.spanError,
    }
end

function Chain:points()
    local result = {}
    for index, particle in ipairs(self._particles) do
        result[index] = copyVector(particle.position)
    end
    return result
end

local function validatePinOverrides(chain, overrides)
    if overrides == nil then
        return {}
    end
    if type(overrides) ~= "table" then
        return nil
    end
    local result = {}
    local count = 0
    for index, position in next, overrides do
        count = count + 1
        if count > #chain._particles
            or not validIndex(chain, index)
            or not chain._particles[index].pinned
        then
            return nil
        end
        result[index] = vector(position)
        if result[index] == nil then
            return nil
        end
    end
    return result
end

function Chain:samplePoints(alpha, pin_overrides)
    if alpha == nil then
        alpha = self._accumulator / self._fixedStep
    end
    if not finiteNumber(alpha) or alpha < 0 or alpha > 1 then
        return nil, "invalid_options"
    end
    local overrides = validatePinOverrides(self, pin_overrides)
    if overrides == nil then
        return nil, "invalid_options"
    end
    local result = {}
    for index, particle in ipairs(self._particles) do
        if overrides[index] ~= nil then
            result[index] = copyVector(overrides[index])
        elseif particle.pinned then
            -- Pinned endpoints remain attached to the latest consumed anchor;
            -- only interior particles pay the one-step interpolation delay.
            result[index] = copyVector(particle.position)
        else
            result[index] = lerp(
                particle.renderPrevious,
                particle.position,
                alpha
            )
        end
    end
    return result
end

function Chain:segments(segment_defaults, options)
    local defaults = copySegmentDefaults(segment_defaults)
    if defaults == nil then
        return nil, "invalid_segment_defaults"
    end
    options = options or {}
    if type(options) ~= "table" or firstUnknownKey(options, SAMPLE_KEYS) ~= nil then
        return nil, "invalid_options"
    end
    local interpolated = rawget(options, "interpolated")
    if interpolated == nil then
        interpolated = false
    end
    if type(interpolated) ~= "boolean"
        or (not interpolated
            and (rawget(options, "alpha") ~= nil
                or rawget(options, "pinOverrides") ~= nil))
    then
        return nil, "invalid_options"
    end
    local points
    if interpolated then
        points = self:samplePoints(
            rawget(options, "alpha"),
            rawget(options, "pinOverrides")
        )
        if points == nil then
            return nil, "invalid_options"
        end
    else
        points = self:points()
    end

    local lengths = {}
    local total_length = 0
    for index = 1, #points - 1 do
        lengths[index] = distance(points[index], points[index + 1])
        if not finiteNumber(lengths[index])
            or lengths[index] > MAX_ABS_COORDINATE
        then
            return nil, "invalid_state"
        end
        total_length = total_length + lengths[index]
        if not finiteNumber(total_length)
            or total_length > MAX_ABS_COORDINATE
        then
            return nil, "invalid_state"
        end
    end

    local origin_glow = rawget(defaults, "originGlow") == true
    local supplied_seed = rawget(defaults, "seed")
    if supplied_seed ~= nil
        and not boundedInteger(supplied_seed, 0, 15)
    then
        return nil, "invalid_segment_defaults"
    end
    if origin_glow and supplied_seed ~= nil and supplied_seed ~= 0 then
        return nil, "invalid_segment_defaults"
    end

    local result = {}
    local cumulative = 0
    for index = 1, #points - 1 do
        local segment = copySegmentDefaults(defaults)
        if segment == nil then
            return nil, "invalid_segment_defaults"
        end
        segment.startPos = copyVector(points[index])
        segment.endPos = copyVector(points[index + 1])
        if origin_glow then
            segment.seed = 0
        elseif supplied_seed == nil then
            segment.seed = ((index - 1) % 15) + 1
        end

        local longitudinal = segment.longitudinal
        if longitudinal == nil then
            longitudinal = { mode = "solid" }
        elseif type(longitudinal) ~= "table" then
            return nil, "invalid_segment_defaults"
        end
        local base_offset = rawget(longitudinal, "pathOffset")
        if base_offset == nil then
            base_offset = 0
        end
        if not finiteNumber(base_offset)
            or math.abs(base_offset + cumulative) > MAX_ABS_COORDINATE
        then
            return nil, "invalid_segment_defaults"
        end
        longitudinal.pathOffset = base_offset + cumulative
        if longitudinal.mode == "travel"
            and longitudinal.loop == true
            and rawget(longitudinal, "loopLength") == nil
        then
            longitudinal.loopLength = total_length
        end
        segment.longitudinal = longitudinal
        result[index] = segment
        cumulative = cumulative + lengths[index]
    end
    return result
end

function Chain:diagnostics()
    local source = self._diagnostics
    return {
        activeRouteGuides = #self._routes.guides,
        guideMigrations = self._routes.migrations,
        guideFrictionApplications = self._routes.frictionApplications,
        linkContactClamps = self._routes.contactClamps,
        totalGuideMaterialTravel = self._routes.totalMaterialTravel,
        maxGuideMaterialTravel = self._routes.maxMaterialTravel,
        accumulator = self._accumulator,
        lastSubsteps = source.lastSubsteps,
        substeps = source.lastSubsteps,
        substepsExecuted = source.lastSubsteps,
        droppedTime = source.droppedTime,
        constraintError = source.constraintError,
        currentConstraintError = source.constraintError,
        maxConstraintError = source.maxConstraintError,
        maximumConstraintError = source.maxConstraintError,
        overstretched = source.overstretched,
        spanError = source.spanError,
        collisionTests = source.collisionTests,
        totalCollisionTests = source.totalCollisionTests,
        collisionHits = source.collisionHits,
        totalCollisionHits = source.totalCollisionHits,
        callbackFailures = source.callbackFailures,
        lastCallbackFailures = source.lastCallbackFailures,
        callbackExceptions = source.callbackExceptions,
        lastCallbackExceptions = source.lastCallbackExceptions,
        lastCallbackError = source.lastCallbackError,
        malformedCorrections = source.malformedCorrections,
        lastMalformedCorrections = source.lastMalformedCorrections,
        contactsWithoutNormal = source.contactsWithoutNormal,
        totalContactsWithoutNormal = source.totalContactsWithoutNormal,
        invalidCollisionNormals = source.invalidCollisionNormals,
        totalInvalidCollisionNormals = source.totalInvalidCollisionNormals,
        collisionBudgetExhaustedSteps = source.collisionBudgetExhaustedSteps,
        totalCollisionBudgetExhaustedSteps =
            source.totalCollisionBudgetExhaustedSteps,
        lastMaxCollisionProjection = source.lastMaxCollisionProjection,
        maxCollisionProjection = source.maxCollisionProjection,
        cachedCollisionProjections = source.cachedCollisionProjections,
        totalCachedCollisionProjections =
            source.totalCachedCollisionProjections,
        lastMaxCachedCollisionProjection =
            source.lastMaxCachedCollisionProjection,
        maxCachedCollisionProjection =
            source.maxCachedCollisionProjection,
        contactConstraintApplications =
            source.contactConstraintApplications,
        totalContactConstraintApplications =
            source.totalContactConstraintApplications,
        lastMaxContactConstraintRestriction =
            source.lastMaxContactConstraintRestriction,
        maxContactConstraintRestriction =
            source.maxContactConstraintRestriction,
        predictiveContactConstraintApplications =
            source.predictiveContactConstraintApplications,
        totalPredictiveContactConstraintApplications =
            source.totalPredictiveContactConstraintApplications,
        lastMaxPredictiveContactDistance =
            source.lastMaxPredictiveContactDistance,
        maxPredictiveContactDistance =
            source.maxPredictiveContactDistance,
        contactDampingApplications = source.contactDampingApplications,
        totalContactDampingApplications =
            source.totalContactDampingApplications,
        lastMaxContactDamping = source.lastMaxContactDamping,
        maxContactDamping = source.maxContactDamping,
        contactLinkDampingApplications =
            source.contactLinkDampingApplications,
        totalContactLinkDampingApplications =
            source.totalContactLinkDampingApplications,
        lastMaxContactLinkDamping =
            source.lastMaxContactLinkDamping,
        maxContactLinkDamping = source.maxContactLinkDamping,
        linkCollisionTests = source.linkCollisionTests,
        totalLinkCollisionTests = source.totalLinkCollisionTests,
        linkCollisionHits = source.linkCollisionHits,
        totalLinkCollisionHits = source.totalLinkCollisionHits,
        linkCollisionBudgetExhaustedSteps =
            source.linkCollisionBudgetExhaustedSteps,
        totalLinkCollisionBudgetExhaustedSteps =
            source.totalLinkCollisionBudgetExhaustedSteps,
        lastMaxLinkCollisionProjection =
            source.lastMaxLinkCollisionProjection,
        maxLinkCollisionProjection = source.maxLinkCollisionProjection,
        activeCollisionContacts = collisionContactCount(self),
        activeCollisionContactPlanes = collisionContactPlaneCount(self),
        collisionReconciliationIterations =
            collisionReconciliationIterations(self),
        lastError = source.lastError,
        lastErrorCode = source.lastError,
    }
end

return verlet
