---@omw-context player

-- PLAYER owns the collision simulation because openmw.nearby is unavailable
-- in GLOBAL context. Only bounded plain point samples cross the event bridge.

local core = require("openmw.core")
local nearby = require("openmw.nearby")
local self = require("openmw.self")
local util = require("openmw.util")

local space = require("scripts.beamfx.shared.space")
local verlet = require("scripts.beamfx.shared.verlet")
local shared = require("examples.verlet_collision.shared")

local STATIC_COLLISION_MASK = util.bitOr(
    nearby.COLLISION_TYPE.World,
    nearby.COLLISION_TYPE.Door,
    nearby.COLLISION_TYPE.HeightMap
)

local ACCEPTED_PROBE_LIMIT = 8
local REJECTED_PROBE_LIMIT = 8
local MIN_SWEEP_LENGTH_SQUARED = 1e-8

local state = {
    active = false,
    rebuildPending = true,
    chain = nil,
    spaceKey = nil,
    lastStart = nil,
    lastEnd = nil,
    lastLimitedEnd = nil,
    pendingBuildDt = 0,
    anchorLimited = false,
    lastAnchorDetail = nil,
    lastAnchorHitObjectLabel = nil,
    generation = 1,
    sequence = 0,
    lastSampleAt = -math.huge,
    resetRequested = false,
    warned = false,
    diagnostics = {
        worldQueries = 0,
        queryExceptions = 0,
        invalidResults = 0,
        rawHits = 0,
        acceptedHits = 0,
        suspiciousCorrections = 0,
        solverResets = 0,
        collisionResets = 0,
        teleports = 0,
        samplesSent = 0,
        inactiveSent = 0,
        sendFailures = 0,
        probeSamples = 0,
        rejectedProbeSamples = 0,
        particleNormalFlips = 0,
        anchorWorldQueries = 0,
        anchorQueryExceptions = 0,
        anchorInvalidResults = 0,
        anchorRawHits = 0,
        anchorAcceptedHits = 0,
        anchorSuspiciousCorrections = 0,
        anchorCollisionResets = 0,
        anchorLimitedUpdates = 0,
        anchorSafeRebuilds = 0,
        anchorDiscontinuityRebuilds = 0,
        anchorNormalFlips = 0,
        anchorLastStepDistance = 0,
        anchorMaxStepDistance = 0,
        anchorLastCorrectionDistance = 0,
        anchorMaxCorrectionDistance = 0,
    },
}

local function bump(name, amount)
    state.diagnostics[name] = shared.saturatingAdd(
        state.diagnostics[name],
        amount or 1
    )
end

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function point(value)
    return shared.plainPoint(value)
end

local function offset(value, x, y, z)
    return {
        x = value.x + x,
        y = value.y + y,
        z = value.z + z,
    }
end

local function simulationTime()
    local ok, value = pcall(core.getSimulationTime)
    if ok and finiteNumber(value) then
        return value
    end
    return 0
end

local function worldPaused()
    if type(core.isWorldPaused) ~= "function" then
        return false
    end
    local ok, value = pcall(core.isWorldPaused)
    return ok and value == true
end

local function warnOnce(message)
    if state.warned then
        return
    end
    state.warned = true
    print("[BeamFX Verlet collision PLAYER] " .. tostring(message))
end

local function sendGlobal(event_name, payload)
    local ok, err = pcall(core.sendGlobalEvent, event_name, payload)
    if not ok then
        bump("sendFailures")
        warnOnce(err)
        return false
    end
    return true
end

local function nextSequence()
    if state.sequence >= shared.MAX_SAFE_INTEGER then
        return nil
    end
    state.sequence = state.sequence + 1
    return state.sequence
end

local function advanceGeneration()
    if state.generation >= shared.MAX_SAFE_INTEGER then
        return false
    end
    state.generation = state.generation + 1
    state.sequence = 0
    return true
end

local function sendInactive()
    local sequence = nextSequence()
    if sequence == nil then
        return false
    end
    local sent = sendGlobal(shared.STATE_EVENT, {
        schemaVersion = shared.SCHEMA_VERSION,
        source = self.object,
        solverGeneration = state.generation,
        sequence = sequence,
        state = "inactive",
    })
    if sent then
        bump("inactiveSent")
    end
    return sent
end

local function scheduleReset(send_inactive, collision_failure)
    if not advanceGeneration() then
        warnOnce("solver generation exhausted")
        state.active = false
        return false
    end
    state.chain = nil
    state.spaceKey = nil
    state.lastStart = nil
    state.lastEnd = nil
    state.lastLimitedEnd = nil
    state.pendingBuildDt = 0
    state.anchorLimited = false
    state.lastAnchorDetail = nil
    state.lastAnchorHitObjectLabel = nil
    state.lastSampleAt = -math.huge
    state.rebuildPending = true
    state.resetRequested = false
    bump("solverResets")
    if collision_failure then
        bump("collisionResets")
    end
    if send_inactive then
        sendInactive()
    end
    return true
end

local function objectSnapshot()
    local object = self.object
    if object == nil then
        return nil
    end
    local ok, position, rotation, cell = pcall(function()
        return object.position, object.rotation, object.cell
    end)
    position = ok and point(position) or nil
    if position == nil or cell == nil then
        return nil
    end
    return {
        position = position,
        rotation = rotation,
        cell = cell,
    }
end

local function anchors(snapshot, now)
    local yaw = 0
    if snapshot.rotation ~= nil then
        local ok, value = pcall(function()
            return snapshot.rotation:getYaw()
        end)
        if ok and finiteNumber(value) then
            yaw = value
        end
    end
    local forward_x = math.sin(yaw)
    local forward_y = math.cos(yaw)
    local side_x = math.cos(yaw)
    local side_y = -math.sin(yaw)
    local start_position = offset(
        snapshot.position,
        0,
        0,
        shared.START_HEIGHT
    )
    local sway = math.sin(now * 0.8) * 55
    local end_position = offset(
        start_position,
        forward_x * 600 + side_x * sway,
        forward_y * 600 + side_y * sway,
        80 + math.sin(now * 1.1) * 35
    )
    return start_position, end_position
end

local function createChain(start_position, desired_end_position,
                           initial_end_position)
    initial_end_position = initial_end_position or desired_end_position
    local desired_span = shared.distance(start_position, desired_end_position)
    local initial_span = shared.distance(start_position, initial_end_position)
    if desired_span == nil or initial_span == nil then
        return nil, "invalid_anchor"
    end
    local total_rest_length = math.max(desired_span, initial_span) * 1.12
    local chain, err = verlet.newChain({
        startPos = start_position,
        endPos = initial_end_position,
        segmentCount = shared.SEGMENT_COUNT,
        totalRestLength = total_rest_length,
        fixedStep = shared.FIXED_STEP,
        maxSubsteps = 4,
        constraintIterations = shared.CONSTRAINT_ITERATIONS,
        acceleration = { x = 0, y = 0, z = -300 },
        drag = 1.5,
    })
    if chain == nil then
        return nil, err
    end

    -- The anchor query has already sphere-swept this chord. Seed on that
    -- verified path rather than newChain's downward slack sag, which can begin
    -- inside rising terrain or clutter even when the chord itself is clear.
    -- The longer rest lengths remain configured and settle outward over later
    -- collision-tested fixed steps.
    local initial_points, initial_err =
        shared.sweepSafeInitialPoints(
            start_position,
            initial_end_position
        )
    if initial_points == nil then
        return nil, initial_err
    end
    local reset_ok, reset_err = chain:resetState(initial_points)
    if not reset_ok then
        return nil, reset_err
    end
    assert(chain:pin(1, start_position))
    assert(chain:pin(chain:pointCount(), initial_end_position))
    return chain
end

local function vector3(value)
    return util.vector3(value.x, value.y, value.z)
end

local function resultHitObjectLabel(result)
    local object_ok, hit_object = pcall(function()
        return result ~= nil and result.hitObject
    end)
    if object_ok and hit_object ~= nil then
        local label_ok, label = pcall(tostring, hit_object)
        return label_ok and label or "unprintable"
    end
    return "nil"
end

local function limitForwardAnchor(start_position, desired_end_position,
                                  budget)
    if budget.tests >= budget.maximum then
        return point(desired_end_position), nil
    end
    budget.tests = budget.tests + 1
    state.anchorLimited = false
    state.lastAnchorDetail = nil
    state.lastAnchorHitObjectLabel = nil
    bump("anchorWorldQueries")
    local ok, result = pcall(
        nearby.castRay,
        vector3(start_position),
        vector3(desired_end_position),
        {
            collisionType = STATIC_COLLISION_MASK,
            radius = shared.COLLISION_RADIUS,
        }
    )
    if not ok then
        bump("anchorQueryExceptions")
        return point(desired_end_position), nil
    end
    local hit_ok, hit = pcall(function()
        return result ~= nil and result.hit
    end)
    if hit_ok and hit == true then
        bump("anchorRawHits")
    end

    local limited, contact, detail = shared.limitDesiredAnchor(
        start_position,
        desired_end_position,
        result,
        shared.COLLISION_RADIUS,
        shared.COLLISION_SKIN,
        shared.HIT_POSITION_ADDS_RADIUS,
        shared.MAX_ANCHOR_CORRECTION_DISTANCE
    )
    if limited == nil then
        if contact == "suspicious_correction" then
            bump("anchorSuspiciousCorrections")
            bump("anchorCollisionResets")
            state.resetRequested = true
        else
            bump("anchorInvalidResults")
        end
        return point(desired_end_position), nil
    end
    state.diagnostics.anchorLastCorrectionDistance =
        detail.correctionDistance
    state.diagnostics.anchorMaxCorrectionDistance = math.max(
        state.diagnostics.anchorMaxCorrectionDistance,
        detail.correctionDistance
    )
    if detail.hit then
        bump("anchorAcceptedHits")
        bump("anchorLimitedUpdates")
        if detail.normalFlipped then
            bump("anchorNormalFlips")
        end
        state.anchorLimited = true
    end
    state.lastAnchorDetail = detail
    state.lastAnchorHitObjectLabel = resultHitObjectLabel(result)
    return limited, detail
end

local function probeContact(index, previous, predicted, detail, corrected,
                            hit_object_label)
    if state.diagnostics.probeSamples >= ACCEPTED_PROBE_LIMIT then
        return
    end
    bump("probeSamples")
    print(string.format(
        "[BeamFX Verlet collision probe] particle=%d "
            .. "from=(%.4f,%.4f,%.4f) to=(%.4f,%.4f,%.4f) "
            .. "hitPos=(%.4f,%.4f,%.4f) normal=(%.5f,%.5f,%.5f) "
            .. "corrected=(%.4f,%.4f,%.4f) radius=%.3f skin=%.3f "
            .. "radiusOffset=%s hitObject=%s",
        index,
        previous.x, previous.y, previous.z,
        predicted.x, predicted.y, predicted.z,
        detail.hitPos.x, detail.hitPos.y, detail.hitPos.z,
        detail.normal.x, detail.normal.y, detail.normal.z,
        corrected.x, corrected.y, corrected.z,
        shared.COLLISION_RADIUS,
        shared.COLLISION_SKIN,
        tostring(shared.HIT_POSITION_ADDS_RADIUS),
        tostring(hit_object_label)
    ))
end

local function probeRejectedContact(index, previous, predicted, detail,
                                    corrected, correction_distance,
                                    sweep_distance,
                                    maximum_correction_distance,
                                    hit_object_label)
    if state.diagnostics.rejectedProbeSamples >= REJECTED_PROBE_LIMIT then
        return
    end
    local diagnostic = shared.rejectedCorrectionDiagnostic(
        index,
        previous,
        predicted,
        detail,
        corrected,
        correction_distance,
        sweep_distance,
        maximum_correction_distance,
        state.lastEnd,
        state.lastLimitedEnd,
        hit_object_label,
        state.lastAnchorDetail,
        state.lastAnchorHitObjectLabel
    )
    if diagnostic == nil then
        return
    end
    bump("rejectedProbeSamples")
    print(string.format(
        "[BeamFX Verlet collision rejected probe] particle=%d "
            .. "previous=(%.4f,%.4f,%.4f) "
            .. "predicted=(%.4f,%.4f,%.4f) "
            .. "hitPos=(%.4f,%.4f,%.4f) "
            .. "normal=(%.5f,%.5f,%.5f) "
            .. "proposedCorrected=(%.4f,%.4f,%.4f) "
            .. "correctionDistance=%.6f sweepDistance=%.6f "
            .. "maximumCorrectionDistance=%.6f "
            .. "desiredForwardAnchor=(%.4f,%.4f,%.4f) "
            .. "limitedForwardAnchor=(%.4f,%.4f,%.4f) hitObject=%s",
        diagnostic.particleIndex,
        diagnostic.previous.x,
        diagnostic.previous.y,
        diagnostic.previous.z,
        diagnostic.predicted.x,
        diagnostic.predicted.y,
        diagnostic.predicted.z,
        diagnostic.hitPos.x,
        diagnostic.hitPos.y,
        diagnostic.hitPos.z,
        diagnostic.normal.x,
        diagnostic.normal.y,
        diagnostic.normal.z,
        diagnostic.proposedCorrected.x,
        diagnostic.proposedCorrected.y,
        diagnostic.proposedCorrected.z,
        diagnostic.correctionDistance,
        diagnostic.sweepDistance,
        diagnostic.maximumCorrectionDistance,
        diagnostic.desiredForwardAnchor.x,
        diagnostic.desiredForwardAnchor.y,
        diagnostic.desiredForwardAnchor.z,
        diagnostic.limitedForwardAnchor.x,
        diagnostic.limitedForwardAnchor.y,
        diagnostic.limitedForwardAnchor.z,
        diagnostic.hitObjectLabel
    ))
    if diagnostic.anchorHit then
        print(string.format(
            "[BeamFX Verlet collision rejected anchor] "
                .. "hitPos=(%.4f,%.4f,%.4f) "
                .. "normal=(%.5f,%.5f,%.5f) "
                .. "correctionDistance=%.6f hitObject=%s",
            diagnostic.anchorHitPos.x,
            diagnostic.anchorHitPos.y,
            diagnostic.anchorHitPos.z,
            diagnostic.anchorNormal.x,
            diagnostic.anchorNormal.y,
            diagnostic.anchorNormal.z,
            diagnostic.anchorCorrectionDistance,
            diagnostic.anchorHitObjectLabel
        ))
    end
end

local function projectEnvironmentCollision(index, previous, predicted, radius)
    local dx = predicted.x - previous.x
    local dy = predicted.y - previous.y
    local dz = predicted.z - previous.z
    if dx * dx + dy * dy + dz * dz <= MIN_SWEEP_LENGTH_SQUARED then
        return nil
    end

    bump("worldQueries")
    local ok, result = pcall(
        nearby.castRay,
        vector3(previous),
        vector3(predicted),
        {
            collisionType = STATIC_COLLISION_MASK,
            radius = radius,
        }
    )
    if not ok then
        bump("queryExceptions")
        return nil
    end
    local hit_ok, hit = pcall(function()
        return result ~= nil and result.hit
    end)
    if hit_ok and hit == true then
        bump("rawHits")
    end
    local hit_object_label = "nil"
    local object_ok, hit_object = pcall(function()
        return result ~= nil and result.hitObject or nil
    end)
    if object_ok and hit_object ~= nil then
        local label_ok, label = pcall(tostring, hit_object)
        hit_object_label = label_ok and label or "unprintable"
    end

    local corrected, contact, detail = shared.correctionFromRayResult(
        result,
        radius,
        shared.COLLISION_SKIN,
        shared.HIT_POSITION_ADDS_RADIUS
    )
    if corrected == nil then
        if contact ~= "no_hit" then
            bump("invalidResults")
        end
        return nil
    end
    corrected, contact, detail = shared.orientSweepContact(
        previous,
        predicted,
        detail
    )
    if corrected == nil then
        bump("invalidResults")
        return nil
    end
    if detail.normalFlipped then
        bump("particleNormalFlips")
    end
    local correction_envelope = shared.correctionEnvelope(
        previous,
        predicted,
        corrected,
        radius,
        shared.COLLISION_SKIN,
        shared.MAX_CORRECTION_DISTANCE
    )
    if correction_envelope == nil then
        bump("invalidResults")
        return nil
    end
    if not correction_envelope.accepted then
        bump("suspiciousCorrections")
        probeRejectedContact(
            index,
            previous,
            predicted,
            detail,
            corrected,
            correction_envelope.correctionDistance,
            correction_envelope.sweepDistance,
            correction_envelope.maximumCorrectionDistance,
            hit_object_label
        )
        state.resetRequested = true
        return nil
    end
    bump("acceptedHits")
    probeContact(
        index,
        previous,
        predicted,
        detail,
        corrected,
        hit_object_label
    )
    return corrected, contact
end

local function sendSample(points, space_key, now)
    local sequence = nextSequence()
    if sequence == nil then
        return false
    end
    local sent = sendGlobal(shared.SAMPLE_EVENT, {
        schemaVersion = shared.SCHEMA_VERSION,
        source = self.object,
        solverGeneration = state.generation,
        sequence = sequence,
        proposedSpaceKey = space_key,
        points = points,
    })
    if sent then
        state.lastSampleAt = now
        bump("samplesSent")
        state.warned = false
    end
    return sent
end

local function onUpdate(dt)
    if not state.active
        or not finiteNumber(dt)
        or dt <= 0
        or worldPaused()
    then
        return
    end
    local snapshot = objectSnapshot()
    if snapshot == nil then
        return
    end
    local now = simulationTime()
    local space_key = space.spaceKeyForCell(snapshot.cell)
    local start_position, desired_end_position = anchors(snapshot, now)
    if space_key == nil then
        return
    end

    if state.spaceKey ~= nil and state.spaceKey ~= space_key then
        if not scheduleReset(true) then
            return
        end
    elseif state.lastStart ~= nil
        and (shared.distance(state.lastStart, start_position)
                > shared.TELEPORT_DISTANCE
            or shared.distance(state.lastEnd, desired_end_position)
                > shared.TELEPORT_DISTANCE)
    then
        if not scheduleReset(true) then
            return
        end
    end
    state.spaceKey = space_key

    local update_dt = dt
    local end_position = state.lastLimitedEnd or desired_end_position
    local anchor_detail
    if state.chain == nil then
        state.pendingBuildDt = math.min(
            1000000,
            state.pendingBuildDt + dt
        )
        local can_build = shared.fixedStepWillBeConsumed(
            0,
            state.pendingBuildDt,
            shared.FIXED_STEP
        )
        state.lastStart = start_position
        state.lastEnd = desired_end_position
        if not can_build then
            return
        end
        update_dt = state.pendingBuildDt
        state.pendingBuildDt = 0
        local anchor_budget = {
            tests = 0,
            maximum = shared.ANCHOR_COLLISION_TEST_BUDGET,
        }
        end_position, anchor_detail = limitForwardAnchor(
            start_position,
            desired_end_position,
            anchor_budget
        )
        if state.resetRequested then
            scheduleReset(true, true)
            return
        end
        local err
        state.chain, err = createChain(
            start_position,
            desired_end_position,
            end_position
        )
        if state.chain == nil then
            warnOnce(err)
            return
        end
        if type(anchor_detail) == "table" and anchor_detail.hit == true then
            bump("anchorSafeRebuilds")
        end
        state.rebuildPending = false
    else
        local solver_diagnostics = state.chain:diagnostics()
        local consumes_step = shared.fixedStepWillBeConsumed(
            solver_diagnostics.accumulator,
            dt,
            shared.FIXED_STEP
        )
        if consumes_step then
            local previous_limited_end = state.lastLimitedEnd
            local anchor_budget = {
                tests = 0,
                maximum = shared.ANCHOR_COLLISION_TEST_BUDGET,
            }
            end_position, anchor_detail = limitForwardAnchor(
                start_position,
                desired_end_position,
                anchor_budget
            )
            if state.resetRequested then
                scheduleReset(true, true)
                return
            end
            local anchor_step_distance = shared.distance(
                previous_limited_end,
                end_position
            )
            if anchor_step_distance ~= nil then
                state.diagnostics.anchorLastStepDistance =
                    anchor_step_distance
                state.diagnostics.anchorMaxStepDistance = math.max(
                    state.diagnostics.anchorMaxStepDistance,
                    anchor_step_distance
                )
            end
            if anchor_step_distance ~= nil
                and anchor_step_distance
                    > shared.MAX_LIMITED_ANCHOR_STEP
            then
                local rebuilt, rebuild_err = createChain(
                    start_position,
                    desired_end_position,
                    end_position
                )
                if rebuilt == nil then
                    warnOnce(rebuild_err)
                    scheduleReset(true, true)
                    return
                end
                if not advanceGeneration() then
                    warnOnce("solver generation exhausted")
                    state.active = false
                    return
                end
                state.chain = rebuilt
                update_dt = solver_diagnostics.accumulator + dt
                state.lastSampleAt = -math.huge
                bump("solverResets")
                bump("anchorDiscontinuityRebuilds")
                if type(anchor_detail) == "table"
                    and anchor_detail.hit == true
                then
                    bump("anchorSafeRebuilds")
                end
            end
        end
    end

    state.lastStart = start_position
    state.lastEnd = desired_end_position
    state.lastLimitedEnd = end_position
    assert(state.chain:setPinTarget(1, start_position))
    assert(state.chain:setPinTarget(
        state.chain:pointCount(),
        end_position
    ))
    local stepped, err = state.chain:update(update_dt, {
        projectCollision = projectEnvironmentCollision,
        collisionPasses = 1,
        maxCollisionTestsPerStep = 15,
        collisionRadius = shared.COLLISION_RADIUS,
        collisionResponse = "slide",
        collisionContactCacheSteps =
            shared.COLLISION_CONTACT_CACHE_STEPS,
    })
    if stepped == nil then
        warnOnce(err)
        scheduleReset(true, true)
        return
    end
    if state.resetRequested then
        scheduleReset(true, true)
        return
    end
    if stepped.substeps == 0
        or now - state.lastSampleAt < shared.PUBLICATION_INTERVAL
    then
        return
    end
    -- Publish one coherent fixed-step state. The default interpolated sample
    -- keeps pins current while interiors lag toward renderPrevious; a large
    -- anchor-limit change can therefore manufacture an oversized final link.
    local points = state.chain:samplePoints(1)
    if points == nil then
        scheduleReset(true)
        return
    end
    sendSample(points, space_key, now)
end

local function onActive()
    state.active = true
    state.rebuildPending = true
end

local function onInactive()
    if state.active then
        scheduleReset(true)
    end
    state.active = false
end

local function onTeleported()
    bump("teleports")
    scheduleReset(true)
end

local function onLoad()
    state.active = false
    state.rebuildPending = true
    state.chain = nil
    state.spaceKey = nil
    state.lastStart = nil
    state.lastEnd = nil
    state.lastLimitedEnd = nil
    state.pendingBuildDt = 0
    state.anchorLimited = false
    state.lastAnchorDetail = nil
    state.lastAnchorHitObjectLabel = nil
    state.lastSampleAt = -math.huge
    state.resetRequested = false
end

local diagnostics_interface = {}

function diagnostics_interface.status()
    local result = {
        active = state.active,
        rebuildPending = state.rebuildPending,
        solverGeneration = state.generation,
        sequence = state.sequence,
        spaceKey = state.spaceKey,
        collisionMask = STATIC_COLLISION_MASK,
        collisionRadius = shared.COLLISION_RADIUS,
        collisionSkin = shared.COLLISION_SKIN,
        constraintIterations = shared.CONSTRAINT_ITERATIONS,
        collisionContactCacheSteps =
            shared.COLLISION_CONTACT_CACHE_STEPS,
        hitPositionAddsRadius = shared.HIT_POSITION_ADDS_RADIUS,
        acceptedProbeLimit = ACCEPTED_PROBE_LIMIT,
        rejectedProbeLimit = REJECTED_PROBE_LIMIT,
        anchorCollisionTestBudget =
            shared.ANCHOR_COLLISION_TEST_BUDGET,
        maxAnchorCorrectionDistance =
            shared.MAX_ANCHOR_CORRECTION_DISTANCE,
        maxLimitedAnchorStep = shared.MAX_LIMITED_ANCHOR_STEP,
        forwardAnchorLimited = state.anchorLimited,
    }
    for key, value in pairs(state.diagnostics) do
        result[key] = value
    end
    result.totalWorldQueries = shared.saturatingAdd(
        result.worldQueries,
        result.anchorWorldQueries
    )
    if state.chain ~= nil then
        local solver = state.chain:diagnostics()
        result.collisionTests = solver.collisionTests
        result.totalCollisionTests = solver.totalCollisionTests
        result.collisionHits = solver.collisionHits
        result.totalCollisionHits = solver.totalCollisionHits
        result.collisionBudgetExhaustedSteps =
            solver.collisionBudgetExhaustedSteps
        result.cachedCollisionProjections =
            solver.cachedCollisionProjections
        result.totalCachedCollisionProjections =
            solver.totalCachedCollisionProjections
        result.maxCachedCollisionProjection =
            solver.maxCachedCollisionProjection
        result.activeCollisionContacts =
            solver.activeCollisionContacts
        result.lastSolverError = solver.lastError
    end
    return result
end

return {
    interfaceName = "BeamFXVerletCollisionPlayer",
    interface = diagnostics_interface,
    engineHandlers = {
        onUpdate = onUpdate,
        onLoad = onLoad,
        onActive = onActive,
        onInactive = onInactive,
        onTeleported = onTeleported,
    },
}
