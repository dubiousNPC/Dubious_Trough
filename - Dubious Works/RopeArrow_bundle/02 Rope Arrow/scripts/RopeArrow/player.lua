---@omw-context player
local errors = require("scripts.RopeArrow.shared.errors").new()

-- PLAYER owns Rope Arrow simulation and static collision because
-- openmw.nearby is unavailable to GLOBAL scripts. Only bounded plain point
-- samples cross back to authoritative publication.

local async = require("openmw.async")
local core = require("openmw.core")
local I = require("openmw.interfaces")
local nearby = require("openmw.nearby")
local self = require("openmw.self")
local storage = require("openmw.storage")
local types = require("openmw.types")
local util = require("openmw.util")
local vfs = require("openmw.vfs")

local activeArea = require("scripts.RopeArrow.shared.activeArea")
local configuration = require("scripts.RopeArrow.shared.configuration")
local constants = require("scripts.RopeArrow.shared.constants")
local contracts = require("scripts.RopeArrow.shared.contracts")
local discovery = require("scripts.RopeArrow.shared.discovery")
local physics = require("scripts.RopeArrow.shared.ropePhysics")
local ropePresence = require("scripts.RopeArrow.shared.ropePresence")
local RopeDeployment = require("scripts.RopeArrow.shared.ropeDeployment")
local RopeGuides = require("scripts.RopeArrow.shared.ropeGuides")
local Performance = require("scripts.RopeArrow.shared.performance")
local RopePublication = require("scripts.RopeArrow.shared.ropePublication")
local RenderContacts = require("scripts.RopeArrow.shared.renderContacts")
local ReactionObservation = require("scripts.RopeArrow.player.reactionObservation")
local ClimbAnimation = require("scripts.RopeArrow.player.climbAnimation")
local RopeLog = require("scripts.RopeArrow.shared.ropeLog")
local anchorProvider = require("scripts.ArrowStick.anchorProvider")
-- The rope needs Verlet 1.11 (guides, routed points, link contacts). BeamFX
-- alpha.15 moved it to verlet_advanced and left shared.verlet as the 1.2.0
-- default solver; alpha.14 and older ship 1.11 as shared.verlet.
local verlet = require(vfs.fileExists("scripts/beamfx/shared/verlet_advanced.lua")
    and "scripts.beamfx.shared.verlet_advanced"
    or "scripts.beamfx.shared.verlet")

local STATIC_COLLISION_MASK = util.bitOr(
    util.bitOr(nearby.COLLISION_TYPE.World, nearby.COLLISION_TYPE.Door),
    nearby.COLLISION_TYPE.HeightMap
)
local TERRAIN_COLLISION_MASK = nearby.COLLISION_TYPE.HeightMap
local settingsSections = configuration.openSections(storage)
local settings, choices, clearanceSettings = configuration.readSections(settingsSections)
local MAX_COLLISION_TESTS_PER_STEP = settings.linkCount
local MAX_LINK_COLLISION_TESTS_PER_STEP = math.ceil(settings.linkCount / 2)
local BUILD_RETRY_INTERVAL = 0.25
local SAMPLE_CLOCK_EPSILON = 1e-7
-- A restored rope's constructor end, as a fraction of its rest length from the
-- knot, when the saved free end lies beyond it (restoreChain). Below 1 so that
-- rounding cannot put it past the rest length.
local RESTORE_SEED_REACH = 0.99
-- Temporary open-span contact experiment. The interface can restore baseline
-- or isolate automatic sleeping with "awake" during the same play session.
local DEFAULT_CONTACT_MODE = "collision_only"
local performance = Performance.new(core.getRealTime)

local registration = {
    attempted = false,
    registered = false,
    error = nil,
}
-- What the log has said about the descriptor's rope (B28, #49).
local ropeLog = RopeLog.new()
local mounted
-- The physics proof of a sleeping rope's grab (F15), defined after the
-- operation boundary it ends at.
local proveSleepingGrab
local renderContacts
local state = {
    engineActive = false,
    -- False until this script instance's first onActive (persistence design
    -- E21, 8.2); onLoad clears it again.
    activatedSinceLoad = false,
    renderContactsEnabled = false,
    certifiedMaterialPoints = nil,
    sampleCertifiedAt = nil,
    anchorStamp = nil,
    contactMode = DEFAULT_CONTACT_MODE,
    -- F15's switch (R2.9): sleep in the modes that allow it. A load turns it on.
    sleepEnabled = true,
    -- F15: each sleep's number, bumped when it ends, so nothing sent for one
    -- sleep matches another (R2.8). Kept by a reset, restarted by a load.
    sleepCounter = 0,
    lastWake = nil,
    descriptor = nil,
    -- The descriptor's knot and its liveness from the player (design 10.2).
    ropeKnot = nil,
    ropeLive = false,
    -- Where the current rope operation's queries are judged from: the player's
    -- position and whether its space is an exterior. Set by updateRope and
    -- runCombinedFrame before any rope query, cleared after onUpdate and onFrame.
    queryOrigin = nil,
    queryExterior = false,
    -- A rope query refused outside the active area latches its operation's
    -- failure here until the outer boundary (design 10.2, T2).
    queryFailure = nil,
    chain = nil,
    spaceKey = nil,
    solverGeneration = 1,
    sequence = 0,
    lastSampleAt = -math.huge,
    lastSampleAttemptAt = -math.huge,
    nextSampleAt = nil,
    samplePoseAt = nil,
    sampleFallbackActive = false,
    sampleMotionAt = nil,
    samplePartialActive = false,
    sampleAdvancedPoints = 0,
    sampleMaterialTopology = false,
    lastSampleDeferral = nil,
    lastSampleFallbackRejectionReason = nil,
    lastBuildAttemptAt = -math.huge,
    -- The last build's seed (renderContacts lastSeed), for its log lines.
    buildSeed = nil,
    -- The last refused build's record: its stage and cause (buildRefusal).
    lastBuildRecord = nil,
    -- B28's C. The contact mode asked for (the menu's choice when applied, or
    -- the console's), and the menu's choice last applied. renderContactsEnabled
    -- is the selected rope's mode, which a fallback sets to physics rays.
    requestedRenderContacts = nil,
    appliedRayChoice = nil,
    -- The selected rope's fallback to physics rays, and the wait for one.
    contactFallback = nil,
    ---@type table|nil
    fallbackWait = nil,
    -- The rope whose first sample was sent (validated and queued), which no
    -- reset clears; the last deferred sample's record; and whether rendering
    -- simulation ran this engine frame before a switch (B28's C, O6 and C3).
    firstSampleSent = nil,
    lastSampleRecord = nil,
    renderFrameConsumed = false,
    resetRequested = false,
    latestSample = nil,
    activeLinkCount = nil,
    activeRopeLength = nil,
    groundDistance = nil,
    groundLimited = false,
    ropeAttachmentPosition = nil,
    initialExpulsionDirection = nil,
    initialExpulsionFreePoints = 0,
    lastContactActivity = nil,
    bendPins = {}, -- Compatibility alias for controller.entries; no particle pins.
    lastBendCandidate = nil,
    lastBendRejectionReason = nil,
    lastBendReleaseReason = nil,
    diagnostics = {
        descriptorEvents = 0,
        descriptorsAccepted = 0,
        descriptorsRejected = 0,
        chainBuilds = 0,
        chainBuildFailures = 0,
        chainResets = 0,
        initialExpulsionsApplied = 0,
        initialWorldQueries = 0,
        worldQueries = 0,
        queryExceptions = 0,
        rawHits = 0,
        acceptedHits = 0,
        invalidResults = 0,
        suspiciousCorrections = 0,
        linkWorldQueries = 0,
        linkRawHits = 0,
        linkAcceptedHits = 0,
        linkInvalidResults = 0,
        linkSuspiciousCorrections = 0,
        bendCandidates = 0,
        bendProbeQueries = 0,
        bendProbeFailures = 0,
        bendInsertionRejections = 0,
        bendInsertions = 0,
        bendRestLengthRedistributions = 0,
        maxBendRestLengthShift = 0,
        bendRestLengthTransferSteps = 0,
        totalBendRestLengthTransferred = 0,
        maxBendRestLengthTransferStep = 0,
        bendRestLengthTransferFailures = 0,
        bendGuidesDiscardedByReset = 0,
        bendReleaseQueries = 0,
        bendSupportRevalidationQueries = 0,
        bendReleasePlaneHeld = 0,
        bendReleaseLostSupportChecks = 0,
        bendReleaseBlocked = 0,
        bendReleaseClearChecks = 0,
        bendReleases = 0,
        bendReleasesEndReached = 0,
        samplesSent = 0,
        sendFailures = 0,
        teleports = 0,
        expectedMountTeleports = 0,
        mountAttempts = 0,
        mountCandidates = 0,
        mountRequestsSent = 0,
        mountRequestFailures = 0,
        mountResultsAccepted = 0,
        mountResultsRejected = 0,
        mountResultsIgnored = 0,
        mountsCompleted = 0,
        mountPlacementFailures = 0,
        detaches = 0,
        failedDistanceChecks = 0,
        failedLineOfSightChecks = 0,
        failedClearanceChecks = 0,
        failedMountStateChecks = 0,
        mountWorldQueries = 0,
        mountQueryExceptions = 0,
        controlAcquireFailures = 0,
        controlRestoreFailures = 0,
        reloadRestores = 0,
        stabilizedFrames = 0,
        mountedRecertifications = 0,
        climbInputFrames = 0,
        inputReadFailures = 0,
        climbCorrectionsSent = 0,
        climbCorrectionFailures = 0,
        climbCorrectionsConfirmed = 0,
        climbClearanceFailures = 0,
        climbClearancePlans = 0,
        climbClearanceAdjustments = 0,
        climbClearanceFrames = 0,
        clearanceTeleportsSent = 0,
        clearanceTeleportsConfirmed = 0,
        realignmentTeleportsSent = 0,
        climbClearanceStalls = 0,
        climbClearanceCancellations = 0,
        nativeRealignmentFrames = 0,
        climbObservationClamps = 0,
        climbProgressLimitHolds = 0,
        expectedClimbTeleports = 0,
        topDismountAttempts = 0,
        topDismountRequestsSent = 0,
        topDismountFailures = 0,
        topClearanceFailures = 0,
        topDismountsCompleted = 0,
        bottomReleases = 0,
        freeReleases = 0,
        driftCorrectionsSent = 0,
        nativeTraversalFrames = 0,
        nativeTraversalAlignmentFailures = 0,
        nativeSpeedReadFailures = 0,
        nativeOrbitFrames = 0,
        nativeOrbitFacingFailures = 0,
        orbitProgressConfirmed = 0,
        climbProgressSent = 0,
        climbProgressSendFailures = 0,
        climbProgressConfirmed = 0,
        climbProgressRejected = 0,
        climbProgressResultsIgnored = 0,
        climbProgressTimeouts = 0,
        climbProgressRetriesSent = 0,
        climbProgressRetriesAccepted = 0,
        climbProgressRetriesExpired = 0,
        movementRejectionsReceived = 0,
        movementRejectionsHandled = 0,
        movementRejectionsIgnored = 0,
        movementRejectionsUnidentified = 0,
        movementRejectionReplyFailures = 0,
        clearanceRejectionHolds = 0,
        gravitySuppressionsApplied = 0,
        gravitySuppressionAcquireFailures = 0,
        gravitySuppressionsReleased = 0,
        gravitySuppressionReleaseFailures = 0,
        cameraProxyStarts = 0,
        cameraProxyFrames = 0,
        cameraProxyAcquireFailures = 0,
        cameraProxyUpdateFailures = 0,
        cameraProxyRestoreFailures = 0,
        cameraCollisionHits = 0,
        cameraReleaseStarts = 0,
        cameraReleaseCompletions = 0,
        cameraReleaseAborts = 0,
        cameraReleaseTimeouts = 0,
        ropeLivenessExits = 0,
        droppedDescriptors = 0,
        queriesOutOfExtent = 0,
        failedRopeOperations = 0,
        controllerRaysOutOfExtent = 0,
    },
}

local function bump(name)
    local value = state.diagnostics[name] or 0
    state.diagnostics[name] = math.min(
        anchorProvider.MAX_SAFE_INTEGER,
        value + 1
    )
end

local function addDiagnostic(name, amount)
    local value = state.diagnostics[name] or 0
    state.diagnostics[name] = math.min(
        anchorProvider.MAX_SAFE_INTEGER,
        value + amount
    )
end

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function simulationTime()
    local value = core.getSimulationTime()
    assert(finiteNumber(value), "OpenMW returned invalid simulation time")
    return value
end

local function worldPaused()
    return core.isWorldPaused()
end

local function validObject(object)
    if object == nil then
        return false
    end
    -- Removed references can still resolve; isValid alone does not imply a
    -- live world object. Keep the descriptor so transient absence can retry.
    return object:isValid() == true and object.count ~= 0
end

local function objectIsInstance(type_api, object)
    return type_api.objectIsInstance(object) == true
end

local function anchorPresent(descriptor)
    local present, absence = ropePresence.anchorPresent(descriptor, types.Weapon)
    if not present then
        state.lastAnchorAbsence = absence
    end
    return present
end

-- Judged from the player's actual position, before any read of the anchor
-- (design 10.2).
local function refreshRopeLiveness(position, space_key)
    local descriptor = state.descriptor
    local live, reason, reach, radius = false, nil, nil, nil
    if descriptor ~= nil then
        live, reason, reach, radius = activeArea.ropeLive(state.ropeLive, position, space_key,
            descriptor.spaceKey, state.ropeKnot)
        live = live == true
    end
    if state.ropeLive and not live then
        bump("ropeLivenessExits")
    end
    state.ropeLive = live
    -- Until the rope's first build only: GLOBAL logs its liveness for good.
    if descriptor ~= nil and not ropeLog:happened("built") then
        if live then
            if ropeLog:succeeded("range") > 0 then RopeLog.line("rope %s is live in PLAYER.", descriptor.ropeId) end
        else
            ropeLog:failed("range", reason, "rope %s waits in PLAYER: %s.", descriptor.ropeId,
                activeArea.notLiveText(reason, reach, radius, space_key, descriptor.spaceKey))
        end
    end
    return live
end

local function setQueryOrigin(position, space_key)
    state.queryOrigin = position
    state.queryExterior = activeArea.exteriorSpace(space_key)
end

local function registerProjectile()
    registration.attempted = true
    local provider = I.ArrowStickAnchorProvider_v1
    local result, err
    if provider == nil or type(provider.registerProjectile) ~= "function" then
        err = "anchor_provider_unavailable"
    else
        result, err = provider.registerProjectile(constants.registrationPolicy())
    end
    if result == nil then
        registration.error = err or "registration_rejected"
        RopeLog.line("could not register the rope arrow with Arrow Stick in PLAYER (%s); "
            .. "Arrow Stick sticks its shots as ordinary arrows, without a rope.", registration.error)
        return
    end
    registration.registered = true
    registration.error = nil
end

local function advanceGeneration()
    if state.solverGeneration >= anchorProvider.MAX_SAFE_INTEGER then
        return false
    end
    state.solverGeneration = state.solverGeneration + 1
    state.sequence = 0
    return true
end

-- The one owner of per-chain state. Callers own diagnostics, generation and
-- lastBuildFailure, which describes the latest build attempt rather than a chain.
local function clearChainFields()
    state.certifiedMaterialPoints = nil
    state.sampleCertifiedAt = nil
    state.pendingMount = nil
    state.chain = nil
    state.guideController = nil
    -- The sleeping rope's record (F15): present only while it sleeps.
    state.sleep = nil
    state.routedSample = nil
    state.samplePoseAt = nil
    state.sampleFallbackActive = false
    state.sampleMotionAt = nil
    state.samplePartialActive = false
    state.sampleAdvancedPoints = 0
    state.sampleMaterialTopology = false
    state.lastSampleDeferral = nil
    state.lastSampleRecord = nil
    state.lastSampleFallbackRejectionReason = nil
    state.spaceKey = nil
    state.lastSampleAt = -math.huge
    state.lastSampleAttemptAt = -math.huge
    state.nextSampleAt = nil
    state.lastBuildAttemptAt = -math.huge
    state.resetRequested = false
    state.latestSample = nil
    state.activeLinkCount = nil
    state.activeRopeLength = nil
    state.groundDistance = nil
    state.groundLimited = false
    state.deployment = nil
    state.ropeAttachmentPosition = nil
    state.initialExpulsionDirection = nil
    state.initialExpulsionFreePoints = 0
    state.lastContactActivity = nil
    state.bendPins = {}
    state.lastBendCandidate = nil
    state.lastBendRejectionReason = nil
    state.lastBendReleaseReason = nil
    state.queryFailure = nil
    -- A rope restored after a load (design 6): how it resumes when let go, and
    -- the route identity the re-attachment request used.
    state.resumeClass = nil
    state.restoredRope = nil
end

-- A sleep's identity in its messages (F15, R2.7, R3.4, R3.7): every
-- receiver matches it exactly.
local function sleepIdentity(sleep)
    return { schemaVersion = constants.SLEEP_SCHEMA_VERSION, source = self.object, ropeId = sleep.ropeId,
        solverGeneration = sleep.solverGeneration, proposedSpaceKey = sleep.spaceKey, sleepCounter = sleep.counter,
        session = sleep.session }
end

-- Ends the rope's sleep (F15, R2.8 as revised by R3.2 and R3.7). The
-- particles, the rest lengths, the guides, the certified material points
-- (the rendering solver's sweep origins), the drawn route and the contact
-- service's supports stay, so an ordinary wake resumes from the sleeping
-- pose; BeamFX's contact memory ages out in its two steps. The proof's
-- freshness goes, but not a grab's new proof (keepProof), and the 30 Hz
-- slots start at once.
local function endSleep(reason, object, keepProof)
    local sleep = state.sleep
    if sleep == nil then return end
    state.sleep = nil
    if state.guideController ~= nil and state.guideController.sleeping then state.guideController:wake(reason) end
    if not keepProof then state.sampleCertifiedAt = nil end
    state.nextSampleAt = nil
    state.pendingWake = nil
    -- GLOBAL's registration ends with the sleep; a cancel for one it has
    -- already cleared, or never got, matches nothing there.
    if sleep.notified then core.sendGlobalEvent(constants.SLEEP_CANCEL_EVENT, sleepIdentity(sleep)) end
    state.sleepCounter = state.sleepCounter + 1
    local asleepFor = math.max(0, simulationTime() - sleep.since)
    state.lastWake = { reason = reason, object = object, asleepFor = asleepFor }
    bump("ropeWakes")
    RopeLog.line("rope %s wakes (sleep %d) after %.1f s asleep: %s%s.", sleep.ropeId, sleep.counter, asleepFor,
        tostring(reason), object ~= nil and string.format(" (%s)", tostring(object)) or "")
end

local function resetChain(advance)
    -- A reset ends a sleep: the rope is rebuilt (R3.2's table).
    endSleep("reset")
    renderContacts:reset()
    local discarded_guides = 0
    for _ in pairs(state.bendPins) do
        discarded_guides = discarded_guides + 1
    end
    if discarded_guides > 0 then
        addDiagnostic("bendGuidesDiscardedByReset", discarded_guides)
    end
    if state.chain ~= nil then
        bump("chainResets")
    end
    clearChainFields()
    if advance then
        advanceGeneration()
    end
end

local function rememberContactActivity(step, now)
    if step == nil or (step.substeps or 0) <= 0 then
        return
    end
    if (step.collisionHits or 0) <= 0
        and (step.cachedCollisionProjections or 0) <= 0
        and (step.contactConstraintApplications or 0) <= 0
        and (step.contactLinkDampingApplications or 0) <= 0
        and (step.linkCollisionHits or 0) <= 0
    then
        return
    end
    state.lastContactActivity = {
        at = now,
        substeps = step.substeps,
        activeCollisionContactPlanes =
            step.activeCollisionContactPlanes or 0,
        collisionHits = step.collisionHits or 0,
        maxCollisionProjection = step.maxCollisionProjection or 0,
        cachedCollisionProjections =
            step.cachedCollisionProjections or 0,
        contactConstraintApplications =
            step.contactConstraintApplications or 0,
        maxContactConstraintRestriction =
            step.maxContactConstraintRestriction or 0,
        predictiveContactConstraintApplications =
            step.predictiveContactConstraintApplications or 0,
        maxPredictiveContactDistance =
            step.maxPredictiveContactDistance or 0,
        contactLinkDampingApplications =
            step.contactLinkDampingApplications or 0,
        maxContactLinkDamping = step.maxContactLinkDamping or 0,
        linkCollisionHits = step.linkCollisionHits or 0,
        maxLinkCollisionProjection =
            step.maxLinkCollisionProjection or 0,
        collisionReconciliationIterations =
            step.collisionReconciliationIterations or 0,
    }
end

local function vector3(value)
    return util.vector3(value.x, value.y, value.z)
end

-- Native RayCastingResult and vectors cross into pure helpers only here.
-- Explicit misses stay cheap; malformed responses remain unknown. Physical
-- results set neither normalOriented nor blockingResolved (see renderContacts).
local function plainRay(result)
    if type(result) ~= "table" and type(result) ~= "userdata" then return nil end
    local hit = result.hit
    if type(hit) ~= "boolean" then return nil end
    if not hit then return { hit = false } end
    return { hit = true, hitPos = anchorProvider.plainVector(result.hitPos),
        hitNormal = anchorProvider.plainVector(result.hitNormal), hitObject = result.hitObject }
end

-- Every rope query keeps both endpoints, padded by its resolved radius,
-- inside the active area around the player (design 10.2, S3). A query outside
-- it latches a failure for its whole operation (T2): no later rope query
-- reaches the engine or a cached result, nothing is committed, and the
-- operation's owner releases and resets at its outer boundary
-- (finishFailedRopeOperation).
local function admitRopeQuery(from, to, radius)
    if state.queryFailure ~= nil then
        return false, state.queryFailure
    end
    assert(state.queryOrigin, "rope query outside a rope operation")
    if activeArea.queryInside(state.queryOrigin, state.queryExterior, from, to, radius) then
        return true
    end
    state.queryFailure = "query_out_of_extent"
    state.lastQueryOutOfExtent = { from = discovery.copyPoint(from), to = discovery.copyPoint(to),
        radius = radius, origin = discovery.copyPoint(state.queryOrigin) }
    bump("queriesOutOfExtent")
    return false, state.queryFailure
end

local function castPhysical(start_position, end_position, radius)
    radius = finiteNumber(radius) and radius or physics.COLLISION_RADIUS
    local admitted, refusal = admitRopeQuery(start_position, end_position, radius)
    if not admitted then
        return nil, refusal
    end
    local profile_started = performance.enabled and performance:start()
    bump("worldQueries")
    local ok, result = errors:attempt("player.castStatic",
        nearby.castRay,
        vector3(start_position),
        vector3(end_position),
        {
            collisionType = STATIC_COLLISION_MASK,
            radius = radius,
        }
    )
    if performance.enabled then performance:finish("worldQueries", profile_started) end
    if not ok then
        bump("queryExceptions")
        return nil, "query_failed"
    end
    local normalized = plainRay(result)
    return normalized, normalized == nil and "malformed_query" or nil
end

local function castPhysicalTerrain(start_position, end_position, radius)
    radius = radius or physics.COLLISION_RADIUS
    local admitted, refusal = admitRopeQuery(start_position, end_position, radius)
    if not admitted then
        return nil, refusal
    end
    local profile_started = performance.enabled and performance:start()
    bump("initialWorldQueries")
    local ok, result = errors:attempt("player.castTerrainBelow",
        nearby.castRay,
        vector3(start_position),
        vector3(end_position),
        {
            collisionType = TERRAIN_COLLISION_MASK,
            radius = radius,
        }
    )
    if performance.enabled then performance:finish("worldQueries", profile_started) end
    if not ok then
        bump("queryExceptions")
        return nil, "query_failed"
    end
    return plainRay(result)
end

-- An observation of a usable support: enabled, present and in a known
-- space. Anything else has no stamp, so it never becomes a support, and a
-- support that turns into it invalidates: disabling keeps the transform
-- (B28, revision 4's R4.3). Harvesting and animated children change neither,
-- which is why containers and activators are never supports.
local function supportStamp(object)
    local started = performance:start()
    local space_key = validObject(object) and object.enabled ~= false
        and anchorProvider.spaceKeyForCell(object.cell)
    if not space_key then
        performance:finish("supportChecks", started)
        return nil
    end
    local position = object.position
    local x, y, z = object.rotation:getAnglesZYX()
    local stamp = table.concat({ space_key, position.x, position.y, position.z, x, y, z, object.scale }, ":")
    performance:finish("supportChecks", started)
    return stamp
end

renderContacts = RenderContacts.new({
    -- Judged before the query's cached result, with the radius each domain
    -- resolves for an omitted one.
    admit = function(kind, from, to, radius)
        if radius == nil then
            radius = kind == "render" and 0 or physics.COLLISION_RADIUS
        end
        return admitRopeQuery(from, to, radius)
    end,
    -- The same area test, without latching a refusal: the seed skips an
    -- arrow's route outside the area instead of failing the build.
    inside = function(from, to, radius)
        return state.queryFailure == nil and state.queryOrigin ~= nil
            and activeArea.queryInside(state.queryOrigin, state.queryExterior, from, to, radius)
    end,
    physical = castPhysical,
    terrain = castPhysicalTerrain,
    render = function(from, to)
        local started = performance:start()
        -- Only the frame owner opens this service. Do not wrap a wrong-phase
        -- rendering call in a physical-only recovery path.
        local result = nearby.castRenderingRay(vector3(from), vector3(to),
            { ignore = { self.object, state.descriptor.anchor } })
        performance:finish("renderQueries", started)
        return plainRay(result)
    end,
    static = function(object)
        return validObject(object) and objectIsInstance(types.Static, object)
    end,
    -- Containers and activators stay where they are, though harvesting and
    -- animation change them in place (B28, revision 4's R4.3).
    fixed = function(object)
        return validObject(object)
            and (objectIsInstance(types.Container, object) or objectIsInstance(types.Activator, object))
    end,
    stamp = supportStamp,
})

local function castStatic(from, to, radius)
    if state.renderContactsEnabled then return renderContacts:cast(from, to, radius) end
    return castPhysical(from, to, radius)
end

-- For callers that reduce the result to blocked or clear.
local function castStaticChord(from, to, radius)
    if state.renderContactsEnabled then return renderContacts:cast(from, to, radius, nil, true) end
    return castPhysical(from, to, radius)
end

local function castTerrainBelow(from, to, radius)
    if state.renderContactsEnabled then
        return renderContacts:query("terrain", from, to, radius or physics.COLLISION_RADIUS)
    end
    return castPhysicalTerrain(from, to, radius)
end

-- One support witness in one domain (F15, R3.1, R3.7), for the guide
-- controller. With rendering rays the contact service's query, then its
-- classification, so the answer carries the classified evidence (identity,
-- provenance, epoch) and a refused classification stays a refusal. With
-- physics rays castPhysical, its hit object's identity as the evidence.
local function castWitness(domain, from, to, radius)
    if not state.renderContactsEnabled then
        if domain ~= "physical" then return nil, "no_rendering_domain" end
        local result, reason = castPhysical(from, to, radius)
        if result == nil or not result.hit then return result, reason end
        result.evidence = { identity = result.hitObject and result.hitObject.id or nil, provenance = "physical",
            epoch = renderContacts.epoch }
        return result
    end
    local raw, reason, detail = renderContacts:query(domain, from, to, radius)
    if not raw then return nil, reason, detail end
    local contact, contactReason, contactDetail = renderContacts:contact(raw, domain, from, to, radius)
    if contact == nil then return nil, contactReason, contactDetail end
    if not contact then return { hit = false } end
    return { hit = true, hitPos = contact.position, hitNormal = contact.normal, hitObject = contact.object,
        evidence = contact, normalOriented = true }
end

-- The guide controller of a new or restored chain.
local function newGuideController(chain)
    local controller = RopeGuides.new(chain, castStatic, state.contactMode,
        { witness = castWitness, rendering = state.renderContactsEnabled })
    controller:setSleepEnabled(state.sleepEnabled)
    return controller
end

-- A refused build's record (B28, revision 3's R3.3): the refusing stage and
-- the cause its step reported. A physics-ray query reports a reason only: a
-- refused area is an unknown, anything else a fault, as is a step that cannot
-- be uncertain.
local function buildRefusal(stage, reason, detail, cause)
    local record = {}
    for key, value in pairs(detail or {}) do record[key] = value end
    if record.kind == nil then
        record.kind = (cause or reason) == "query_out_of_extent" and "unknown" or "fault"
    end
    record.stage = record.stage or stage
    record.cause = record.cause or cause
    return nil, reason, record
end

-- A hit that refuses a build step: what, where, and which ray saw it.
local function blockedRecord(ray)
    local evidence = ray.evidence
    return { kind = "blocked", domain = evidence and evidence.provenance or "physical",
        object = ray.hitObject, position = ray.hitPos }
end

-- Whether the rope's arrow is unusable or changed (B28's C, review C2 and C3):
-- a disabled or vanished arrow has no stamp and is never built on. A
-- rendering admission records the first stamp and keeps it, so a wait across
-- frames never adopts a change; the fallback's physics build or restore only
-- compares with it.
local function anchorRefusal(descriptor, admission)
    local stamp = supportStamp(descriptor.anchor)
    if stamp == nil then return true, "anchor_unusable" end
    if admission then
        local position = anchorProvider.plainVector(descriptor.anchor.position)
        if not position or physics.distance(position, descriptor.anchorPosition) > 1 then
            return true, "anchor_transform_changed"
        end
    end
    if state.anchorStamp ~= nil and state.anchorStamp ~= stamp then return true, "anchor_transform_changed" end
    if not admission and state.anchorStamp == nil then return true, "anchor_transform_changed" end
    state.anchorStamp = stamp
    return false
end

local function buildChain(now)
    state.lastBuildAttemptAt = now
    state.buildSeed = nil
    local descriptor = assert(state.descriptor) -- buildChain is entered only with a descriptor.
    -- GLOBAL fixed it when it accepted the anchor (descriptor schema 2), so a
    -- menu change reaches only ropes shot afterwards.
    local rope_length = descriptor.ropeLength
    local attachment_position, attachment_err =
        physics.ropeAttachmentPosition(
            descriptor.anchorPosition,
            descriptor.shotDirection
        )
    if attachment_position == nil then
        return buildRefusal("attachment", attachment_err)
    end
    if state.renderContactsEnabled then
        local refused, refusal = anchorRefusal(descriptor, true)
        if refused then return buildRefusal("anchor", refusal) end
        local seeded, reason, detail = renderContacts:seed(descriptor, attachment_position)
        state.buildSeed = renderContacts.lastSeed
        if not seeded then return buildRefusal("seed", reason, detail) end
    elseif state.contactFallback ~= nil then
        -- The arrow may have changed since rendering rays refused the rope.
        local refused, refusal = anchorRefusal(descriptor, false)
        if refused then return buildRefusal("anchor", refusal) end
    end
    local origin, target = physics.initialSweep(
        attachment_position,
        descriptor.anchorNormal,
        rope_length
    )
    if origin == nil then
        return buildRefusal("origin", target)
    end
    local result, query_err, query_detail = castTerrainBelow(origin, target)
    if result == nil then
        return buildRefusal("terrain", query_err, query_detail)
    end
    local endpoint, endpoint_err = physics.limitInitialSweep(
        origin,
        target,
        result,
        rope_length + physics.COLLISION_RADIUS
    )
    if endpoint == nil then
        return buildRefusal("terrain", endpoint_err)
    end
    -- Reject a blocked attachment before spending the optional search budget.
    local clearance, clearance_err, clearance_detail = castStatic(attachment_position, origin)
    if not clearance then
        return buildRefusal("origin", "blocked_initial_origin", clearance_detail, clearance_err)
    end
    if clearance.hit ~= false then
        return buildRefusal("origin", "blocked_initial_origin", blockedRecord(clearance))
    end
    local selection = RopeDeployment.select({
        anchor = attachment_position, origin = origin, initialEndpoint = endpoint,
        initialHit = result, maximumLength = rope_length,
        hitCategory = descriptor.hitCategory, firingPosition = descriptor.firingPosition,
        waterLevel = self.cell and self.cell.waterLevel,
        castTerrain = castTerrainBelow, castStatic = castStatic,
    })
    local layout, layout_err = physics.layoutForLength(
        selection.ropeLength,
        rope_length,
        settings.linkCount,
        constants.MIN_ACTIVE_LINK_COUNT
    )
    if layout == nil then
        return buildRefusal("layout", layout_err)
    end
    -- A searched endpoint may be across a terrain bend. The independent world
    -- sweep below truncates its seed chord without truncating material length.
    endpoint = selection.endpoint or endpoint
    -- Terrain chooses how much rope to deploy. World geometry independently
    -- limits its starting chord, including floors in cells with no terrain.
    local seed_hit, seed_query_err, seed_query_detail = castStatic(origin, endpoint)
    if seed_hit == nil then
        return buildRefusal("seed_chord", seed_query_err, seed_query_detail)
    end
    local seed_endpoint, seed_err = physics.limitInitialSweep(
        origin,
        endpoint,
        seed_hit,
        rope_length + physics.COLLISION_RADIUS
    )
    if seed_endpoint == nil then
        return buildRefusal("seed_chord", seed_err)
    end
    local initial_points, points_err = physics.safeInitialPoints(
        attachment_position,
        origin,
        seed_endpoint,
        layout.pointCount
    )
    if initial_points == nil then
        return buildRefusal("starting_route", points_err)
    end
    if state.renderContactsEnabled then
        -- A combined-only gate: the physics build runs no such check (O14).
        for index = 1, #initial_points - 1 do
            local ray, route_err, route_detail = castStatic(initial_points[index], initial_points[index + 1])
            if not ray or ray.hit then
                local record = ray and blockedRecord(ray) or route_detail
                record.link, record.gate = index, true
                return buildRefusal("starting_route", "uncertain_initial_route", record, route_err)
            end
        end
        state.certifiedMaterialPoints = assert(discovery.copyPoints(initial_points))
    end
    local expulsion, expulsion_err = physics.initialExpulsion(
        descriptor.shotDirection,
        descriptor.anchorNormal,
        layout.pointCount
    )
    if expulsion == nil then
        return buildRefusal("chain", expulsion_err)
    end
    local chain, chain_err = verlet.newChain({
        startPos = attachment_position,
        endPos = seed_endpoint,
        segmentCount = layout.linkCount,
        totalRestLength = layout.ropeLength,
        fixedStep = physics.FIXED_STEP,
        maxSubsteps = physics.MAX_SUBSTEPS,
        constraintIterations = physics.CONSTRAINT_ITERATIONS,
        acceleration = {
            x = 0,
            y = 0,
            z = physics.GRAVITY_ACCELERATION,
        },
        drag = physics.DRAG_RATE,
    })
    if chain == nil then
        return buildRefusal("chain", chain_err)
    end
    if state.queryFailure ~= nil then
        return buildRefusal("query", state.queryFailure)
    end
    local reset_ok, reset_err = chain:resetState(initial_points, {
        velocities = expulsion.velocities,
    })
    if not reset_ok then
        return buildRefusal("chain", reset_err)
    end
    local pin_ok, pin_err = chain:pin(1, attachment_position)
    if not pin_ok then
        return buildRefusal("chain", pin_err)
    end
    state.chain = chain
    state.guideController = newGuideController(chain)
    state.bendPins = state.guideController.entries
    state.routedSample = nil
    state.spaceKey = descriptor.spaceKey
    state.activeLinkCount = layout.linkCount
    state.activeRopeLength = layout.ropeLength
    state.groundDistance = physics.downwardHitDistance(
        attachment_position,
        result
    )
    state.groundLimited = selection.policy ~= "full_length_fallback"
        and state.groundDistance ~= nil and layout.shortened
    state.deployment = selection
    state.ropeAttachmentPosition = attachment_position
    state.initialExpulsionDirection = expulsion.direction
    state.initialExpulsionFreePoints = expulsion.influencedPointCount
    state.lastSampleAt = -math.huge
    state.lastSampleAttemptAt = -math.huge
    state.nextSampleAt = nil
    bump("chainBuilds")
    bump("initialExpulsionsApplied")
    return true
end

local function projectEnvironmentCollision(index, previous, predicted, radius)
    if state.renderContactsEnabled then
        local exterior = state.certifiedMaterialPoints and state.certifiedMaterialPoints[index]
        local corrected, contact = renderContacts:motion(exterior, predicted, radius)
        if not corrected then return nil end
        if contact then bump("acceptedHits"); return corrected, contact end
        return nil
    end
    local dx = predicted.x - previous.x
    local dy = predicted.y - previous.y
    local dz = predicted.z - previous.z
    if dx * dx + dy * dy + dz * dz
        <= physics.MIN_SWEEP_LENGTH_SQUARED
    then
        return nil
    end
    local result, queryError = castStatic(previous, predicted, radius + physics.COLLISION_SKIN)
    if result == nil then
        if queryError == "malformed_query" then bump("invalidResults") end
        return nil
    end
    local hit = result and (type(result) == "table" or type(result) == "userdata") and result.hit
    local hit_ok = type(hit) == "boolean"
    -- Most falling-rope sweeps miss. The solver already owns finite endpoints;
    -- skip contact geometry conversion when the engine explicitly reports no hit.
    if hit_ok and hit == false then return nil end
    if hit_ok and hit == true then
        bump("rawHits")
    end
    local corrected, contact_or_err = physics.resolveCollision(
        previous,
        predicted,
        result,
        radius
    )
    if corrected == nil then
        if contact_or_err == "suspicious_correction" then
            bump("suspiciousCorrections")
            state.resetRequested = true
        elseif contact_or_err ~= "no_hit" and contact_or_err ~= "no_sweep" then
            bump("invalidResults")
        end
        return nil
    end
    bump("acceptedHits")
    return corrected, contact_or_err
end

local function projectEnvironmentLinkContact(link_index, start_position,
                                             end_position, radius)
    bump("linkWorldQueries")
    if state.renderContactsEnabled then
        local exterior = state.certifiedMaterialPoints and state.certifiedMaterialPoints[link_index]
        if renderContacts:clearMotion(exterior, start_position, radius) ~= true then return nil end
    end
    local result, queryError = castStatic(start_position, end_position, radius + physics.COLLISION_SKIN)
    if result == nil then
        if queryError == "malformed_query" then bump("linkInvalidResults") end
        return nil
    end
    local hit = result and (type(result) == "table" or type(result) == "userdata") and result.hit
    local hit_ok = type(hit) == "boolean"
    if hit_ok and hit == false then return nil end
    local contact, err = physics.resolveLinkContact(start_position, end_position,
        result, radius, state.descriptor.anchorNormal)
    if contact == nil then
        if err ~= "no_hit" and err ~= "no_sweep" then bump("linkInvalidResults") end
        return nil
    end
    bump("rawHits"); bump("linkRawHits")
    bump("acceptedHits"); bump("linkAcceptedHits")
    if state.renderContactsEnabled then renderContacts:setPurpose("guides") end
    local queued = state.guideController:queue(link_index, start_position, end_position, contact)
    if state.renderContactsEnabled then renderContacts:setPurpose("solve") end
    if queued then return nil end
    return contact
end

local function activeBendCount()
    local count = 0
    for _ in pairs(state.bendPins) do count = count + 1 end
    return count
end

local function collectGuideDiagnostics()
    local controller = state.guideController
    for key, value in pairs(controller.diagnostics) do
        addDiagnostic(key, value)
    end
    controller.diagnostics = {}
end

local function updateBends(now)
    if state.renderContactsEnabled then renderContacts:setPurpose("guides") end
    local controller = state.guideController
    controller:update(now)
    collectGuideDiagnostics()
    state.lastBendCandidate = controller.lastCandidate
    state.lastBendRejectionReason = controller.lastRejection
    state.lastBendReleaseReason = controller.lastRelease
end

local function checkSampleChord(from, to, fallback)
    bump("sampleClearanceQueries")
    if fallback then bump("sampleFallbackQueries") end
    local ray, query_err, detail = castStaticChord(from, to, physics.ROUTE_PROOF_RADIUS)
    local blocked
    if ray ~= nil then
        blocked = physics.bendChordBlocked(from, to, ray, physics.ROUTE_PROOF_RADIUS)
    end
    -- The record says which ray blocked and on what, or the query's own cause
    -- (B28's C). A physics-ray query reports its failure by reason only: a
    -- refused area is an unknown, any other failure a fault.
    if blocked == true then
        local evidence = ray and ray.evidence
        return nil, "sample_route_blocked", { kind = "blocked",
            domain = evidence and evidence.provenance or "physical", object = ray and ray.hitObject,
            position = ray and ray.hitPos }
    end
    if blocked ~= false then
        local record = { kind = "unknown" }
        if detail then
            for key, value in pairs(detail) do record[key] = value end
        elseif ray == nil and query_err ~= nil then
            record.domain = "physical"
            record.kind = query_err == "query_out_of_extent" and "unknown" or "fault"
        end
        record.cause = query_err
        return nil, "sample_query_uncertain", record
    end
    return true
end

-- How decisive a sample's refusal is (R4.5, R3.3): a fault, then a
-- physical blocker, which physics publication meets too (a Container or
-- Activator among them), then any other block, then an unknown. The
-- first-sample fallback never follows the first two.
local function sampleRefusalRank(record)
    if record.kind == "fault" then return 3 end
    if record.domain == "physical" and (record.kind == "blocked" or record.fixed) then return 2 end
    if record.kind == "blocked" then return 1 end
    return 0
end

local function checkSampleClearance(points, fallback, checked)
    for index = 1, #points - 1 do
        local clear, err, record = checkSampleChord(points[index], points[index + 1], fallback)
        if checked then checked[index] = clear == true end
        if not clear then return nil, err, index, record end
    end
    return true
end

local function takeSampleSlot(now)
    local due = state.nextSampleAt or now
    if now + SAMPLE_CLOCK_EPSILON < due then return false end
    local interval = 1 / settings.sampleRate
    -- Keep the scheduled phase when delivery is one frame late. Timing from
    -- the actual last attempt both drifts under jitter and loses entire frames
    -- when a nominal interval rounds down. Skip missed slots after a stall;
    -- never queue a burst of old samples or retry failed queries every frame.
    local skipped = math.max(0, math.floor((now - due + SAMPLE_CLOCK_EPSILON) / interval))
    state.nextSampleAt = due + (skipped + 1) * interval
    state.lastSampleAttemptAt = now
    bump("sampleAttempts")
    return true
end

local function sampleRoutedChainUnprofiled(now)
    if state.renderContactsEnabled then renderContacts:setPurpose("publication") end
    state.sampleFallbackActive = false
    state.samplePartialActive = false
    state.sampleAdvancedPoints = 0
    local points, protected = state.chain:routedPoints()
    local sampled, err, queries, simplification = physics.simplifyRoutedPath(points, protected,
        constants.MAX_POINT_COUNT, castStatic)
    -- A deferral's cause (B28's C): simplification's own result (a fault, or
    -- no clear shortcut), then material motion's. Across the whole sample a
    -- later answer replaces an earlier one only if it is more decisive, and a
    -- fault ends the sample (R4.5; Astra's re-review, RR1).
    local record = sampled == nil and (simplification or { kind = "unknown" }) or nil
    if state.renderContactsEnabled and not (record and record.kind == "fault") then
        local material = state.chain:points()
        for index = 2, #material do
            local moved, _, motion = renderContacts:clearMotion(state.certifiedMaterialPoints[index],
                material[index], physics.COLLISION_RADIUS)
            if moved ~= true then
                motion = motion or { kind = "unknown" }
                if record == nil or sampleRefusalRank(motion) > sampleRefusalRank(record) then
                    record, err = motion, "uncertain_material_motion"
                end
                sampled = nil
                break
            end
        end
        if sampled and state.queryFailure == nil then
            state.certifiedMaterialPoints = assert(discovery.copyPoints(material))
        end
    end
    addDiagnostic("sampleClearanceQueries", queries or 0)
    local clear, blocked_link, checked, clearance_record = nil, nil, {}, nil
    if sampled ~= nil then
        clear, err, blocked_link, clearance_record = checkSampleClearance(sampled, false, checked)
        record = clearance_record
    end
    if state.queryFailure ~= nil then
        state.lastSampleRecord = { kind = "unknown", reason = state.queryFailure, stage = "first_sample" }
        return nil, state.queryFailure
    end
    if clear then
        state.lastSampleRecord = nil
        state.sampleCertifiedAt = now
        state.routedSample = sampled
        state.samplePoseAt = now
        state.sampleMotionAt = now
        state.sampleMaterialTopology = state.contactMode == "collision_only"
            and #sampled == state.activeLinkCount + 1
        return sampled
    end

    -- Unscheduled crossings can outlast GLOBAL's sample TTL while the solver
    -- keeps working. Revalidate the last clear pose instead of letting that
    -- safe visual expire. Never renew it on an old clearance result alone.
    bump("sampleClearanceDeferrals")
    state.lastSampleDeferral = { at = now, reason = err, link = blocked_link }
    record = record or { kind = "unknown" }
    record.reason, record.stage, record.link = err, "first_sample", blocked_link
    state.lastSampleRecord = record
    if state.routedSample ~= nil then
        local fallback_clear, fallback_err = checkSampleClearance(state.routedSample, true)
        if fallback_clear then
            state.sampleCertifiedAt = now
            state.sampleFallbackActive = true
            bump("sampleFallbacks")
            -- Fixed material indices let unobstructed sections follow physics
            -- without forcing every node to wait for one blocked chord. A
            -- guide/simplification topology cannot safely share these indices.
            if sampled and state.contactMode == "collision_only"
                and state.sampleMaterialTopology and #sampled == state.activeLinkCount + 1 then
                local advanced, moved = RopePublication.advance(sampled, state.routedSample, checked,
                    function(a, b)
                        bump("samplePartialQueries")
                        return checkSampleChord(a, b, true)
                    end, state.ropeAttachmentPosition)
                if advanced then
                    state.routedSample = advanced
                    state.samplePartialActive = true
                    state.sampleAdvancedPoints = moved
                    state.sampleMotionAt = now
                    bump("samplePartialUpdates")
                end
            end
            return state.routedSample
        end
        bump("sampleFallbackFailures")
        state.lastSampleFallbackRejectionReason = fallback_err
    end
    state.sampleCertifiedAt = nil
    return nil, err
end

local function sampleRoutedChain(now)
    if not performance.enabled then return sampleRoutedChainUnprofiled(now) end
    local started = performance:start()
    local points, err = sampleRoutedChainUnprofiled(now)
    performance:finish("publication", started)
    return points, err
end

-- L5b's passes on a line from the feet (B28, revision 6, R6.4), or "".
local function passText(passes)
    if not passes or #passes == 0 then return "" end
    return string.format(" after %d near-feet back-face pass%s (%s, %.2f from the feet)", #passes,
        #passes == 1 and "" or "es", passes[1].name, passes[1].distance)
end

-- How a proved seed was proved, for the log: along the arrow's route, and
-- any of L5b's passes near the feet; "" for the feet's line alone.
local function seedProofText(seed)
    if not seed or not seed.proved then return "" end
    local arrow = seed.proved == "arrow"
    local passes = arrow and seed.arrow.transfer.passes or seed.feet.passes
    if not passes or #passes == 0 then return arrow and "; open air proved along the arrow's route" or "" end
    return string.format("; open air proved %s%s", arrow and "along the arrow's route" or "from the feet",
        passText(passes))
end

-- Persistence design 6: the rope held when saving comes back from its saved
-- route and particles, at rest, with an empty guide controller. Nothing is
-- integrated while it is held. The checks come first; with rendering rays the
-- route is certified as buildChain certifies a new rope, so this runs only in
-- onFrame. resume says how the solver continues once the player lets go.
local function restoreChain(record, now)
    local descriptor = assert(state.descriptor) -- restored only for a matching descriptor
    local knot = assert(state.ropeKnot)
    local route = record.route
    local points = record.chain.points
    local resume = record.resume
    -- Each attempt's seed, kept for the log whatever follows, as a build's
    -- is (R6.4; review 08, C4-2).
    state.buildSeed = nil
    if physics.distance(route[1], knot) > 1 or physics.distance(points[1], knot) > 1 then
        return buildRefusal("restore", "restore_knot")
    end
    if record.chain.ropeLength > descriptor.ropeLength then
        return buildRefusal("restore", "restore_length")
    end
    for _, point in ipairs(points) do
        if physics.distance(point, knot) > constants.MAX_POINT_ANCHOR_DISTANCE then
            return buildRefusal("restore", "restore_envelope")
        end
    end
    if contracts.validateSample({
        schemaVersion = constants.SAMPLE_SCHEMA_VERSION, source = self.object,
        ropeId = descriptor.ropeId, solverGeneration = state.solverGeneration, sequence = 1,
        proposedSpaceKey = descriptor.spaceKey, sampledAt = now, points = route,
    }, {
        expectedSource = self.object, expectedRopeId = descriptor.ropeId,
        currentSpaceKey = descriptor.spaceKey, anchorPosition = knot, now = now,
    }) == nil then
        return buildRefusal("restore", "restore_route")
    end
    if state.renderContactsEnabled then
        local refused, refusal = anchorRefusal(descriptor, true)
        if refused then return buildRefusal("anchor", refusal) end
        local seeded, reason, detail = renderContacts:seed(descriptor, knot)
        state.buildSeed = renderContacts.lastSeed
        if not seeded then return buildRefusal("seed", reason, detail) end
        local clear, route_err, _, route_record = checkSampleClearance(route, true)
        if not clear then
            -- A combined check: the physics restore checks the route again,
            -- against physical geometry, so a blocked route may fall back. A
            -- fault stays a fault.
            local record = route_record or { kind = "unknown" }
            record.gate = true
            return buildRefusal("restored_route", "uncertified_restored_route", record, route_err)
        end
    elseif state.contactFallback ~= nil then
        -- B28's C (revision 4's R4.4): restored with physics rays after
        -- rendering rays refused it. The arrow is checked again, then the
        -- saved route and particles against physical geometry: a held rope
        -- stays held only on a route that physics rays find clear.
        local refused, refusal = anchorRefusal(descriptor, false)
        if refused then return buildRefusal("anchor", refusal) end
        local clear, route_err, _, route_record = checkSampleClearance(route, true)
        if not clear then
            return buildRefusal("restored_route", "uncertified_restored_route",
                route_record or { kind = "unknown" }, route_err)
        end
        if resume == "particles" then
            local particles_clear, particles_err, _, particles_record = checkSampleClearance(points, true)
            particles_record = particles_record or { kind = "unknown" }
            -- Blocked particles are not resumed: the rope is rebuilt once the
            -- player lets go, from the checked route they hold. An unknown
            -- waits and a fault is a fault, never a silent rebuild.
            if not particles_clear and particles_record.kind ~= "blocked" then
                return buildRefusal("restored_particles", "uncertified_restored_particles", particles_record,
                    particles_err)
            end
            if not particles_clear then resume = "rebuild" end
        end
    end
    if state.queryFailure ~= nil then
        return buildRefusal("query", state.queryFailure)
    end
    -- A settled rope hangs slightly stretched under gravity, so its free end can
    -- lie farther from the knot than its rest length (live check 1, 2026-10-06:
    -- by 0.04 and 1.86 units), and newChain refuses that. The constructor's end
    -- only seeds a layout that resetState replaces at once with the saved
    -- particles, so seed it on the same line, inside the rest length.
    local rope_length = record.chain.ropeLength
    local free_end = points[#points]
    local reach = physics.distance(knot, free_end)
    local seed_end = free_end
    if reach >= rope_length then
        local fraction = RESTORE_SEED_REACH * rope_length / reach
        seed_end = { x = knot.x + (free_end.x - knot.x) * fraction,
            y = knot.y + (free_end.y - knot.y) * fraction,
            z = knot.z + (free_end.z - knot.z) * fraction }
    end
    local chain, chain_err = verlet.newChain({
        startPos = knot,
        endPos = seed_end,
        segmentCount = #points - 1,
        totalRestLength = rope_length,
        fixedStep = physics.FIXED_STEP,
        maxSubsteps = physics.MAX_SUBSTEPS,
        constraintIterations = physics.CONSTRAINT_ITERATIONS,
        acceleration = { x = 0, y = 0, z = physics.GRAVITY_ACCELERATION },
        drag = physics.DRAG_RATE,
    })
    if chain == nil then
        return buildRefusal("chain", chain_err)
    end
    local reset_ok, reset_err = chain:resetState(points)
    if not reset_ok then
        return buildRefusal("chain", reset_err)
    end
    local pin_ok, pin_err = chain:pin(1, knot)
    if not pin_ok then
        return buildRefusal("chain", pin_err)
    end
    state.chain = chain
    state.guideController = newGuideController(chain)
    state.bendPins = state.guideController.entries
    state.routedSample = assert(discovery.copyPoints(route))
    state.spaceKey = descriptor.spaceKey
    state.activeLinkCount = #points - 1
    state.activeRopeLength = record.chain.ropeLength
    state.ropeAttachmentPosition = knot
    if state.renderContactsEnabled then
        state.certifiedMaterialPoints = assert(discovery.copyPoints(points))
        state.sampleCertifiedAt = now
    end
    state.lastSampleAt = -math.huge
    state.lastSampleAttemptAt = -math.huge
    state.nextSampleAt = nil
    -- A saved rebuild stays a rebuild; only blocked particles demote one.
    if resume ~= record.resume then mounted.setReattachResume(resume) end
    state.resumeClass = resume
    state.restoredRope = { ropeId = descriptor.ropeId, generation = descriptor.generation,
        solverGeneration = state.solverGeneration }
    bump("chainRestores")
    -- Built, for the rope-creation log: the re-attachment logs itself, and a
    -- restore whose seed passed near the feet says so once (L5b, R6.4).
    ropeLog:first("built")
    ropeLog:succeeded("restore")
    local proof = seedProofText(state.buildSeed)
    if proof:find("near-feet", 1, true) then
        RopeLog.line("restored rope %s: %s.", descriptor.ropeId, proof:sub(3))
    end
    return true
end

local function setContactMode(mode)
    if not RopeGuides.validMode(mode) then return nil, "invalid_contact_mode" end
    -- Changing the simulated route while occupied would invalidate the stable
    -- climb path. Detach first; no controls or authoritative samples are reset.
    if mounted.phase() ~= "idle" then return nil, "mounted" end
    if mode == state.contactMode then return true end
    if state.guideController ~= nil then
        endSleep("contact_mode_changed")
        local ok, err = state.guideController:setMode(mode)
        if not ok then return nil, err end
        state.lastBendCandidate = nil
        state.lastBendRejectionReason = nil
        state.lastBendReleaseReason = state.guideController.lastRelease
    end
    state.contactMode = mode
    if state.renderContactsEnabled then resetChain(true) end
    state.sampleMaterialTopology = false
    state.samplePartialActive = false
    state.sampleAdvancedPoints = 0
    bump("contactModeChanges")
    return true
end

-- F15's switch (R2.9, O1), for comparisons in the default mode: off wakes a
-- sleeping rope and keeps every rope awake until it is on again or a load.
local function setRopeSleep(enabled)
    if type(enabled) ~= "boolean" then return nil, "invalid_sleep_state" end
    state.sleepEnabled = enabled
    if not enabled then endSleep("sleep_disabled") end
    if state.guideController ~= nil then state.guideController:setSleepEnabled(enabled) end
    return true
end

-- The selected rope's contact mode. A capture holds one scope: endFrame
-- compares frames by that scope's phase. If the clock cannot start a fresh
-- capture, stop instead of mixing scopes.
local function setRopeMode(rendering)
    state.renderContactsEnabled = rendering
    performance.scope = rendering and "frame" or "update"
    if performance.enabled and not performance:setEnabled(true) then performance:setEnabled(false) end
end

local function setRenderContactPrototype(enabled)
    if type(enabled) ~= "boolean" then return nil, "invalid_prototype_state" end
    if mounted.phase() ~= "idle" then return nil, "mounted" end
    -- An explicit request ends a rope's fallback (B28's C).
    state.requestedRenderContacts = enabled
    state.contactFallback, state.fallbackWait = nil, nil
    if enabled == state.renderContactsEnabled and not state.renderContactFailure then return true end
    setRopeMode(enabled)
    state.renderContactFailure = nil
    resetChain(true)
    return true
end

local function nextSequence()
    if state.sequence >= anchorProvider.MAX_SAFE_INTEGER then
        return nil
    end
    state.sequence = state.sequence + 1
    return state.sequence
end

local function sendSampleContents(points, space_key, now)
    local sequence = nextSequence()
    if sequence == nil then
        return false
    end
    local sample, sample_err, sample_detail = contracts.validateSample({
        schemaVersion = constants.SAMPLE_SCHEMA_VERSION,
        source = self.object,
        ropeId = state.descriptor.ropeId,
        solverGeneration = state.solverGeneration,
        sequence = sequence,
        proposedSpaceKey = space_key,
        sampledAt = now,
        points = points,
    }, {
        expectedSource = self.object,
        expectedRopeId = state.descriptor.ropeId,
        currentSpaceKey = space_key,
        anchorPosition = state.ropeAttachmentPosition,
        now = now,
    })
    if sample == nil then
        local reason = tostring(sample_err) .. (sample_detail and " " .. tostring(sample_detail) or "")
        ropeLog:failed("sampleCheck", reason, "a sample of rope %s failed its own check (%s); the rope is rebuilt.",
            state.descriptor.ropeId, reason)
        resetChain(true)
        return false
    end
    -- OpenMW serializes and queues the payload inside sendGlobalEvent. Separate
    -- that boundary from Lua validation/copying; receiver work runs later in-game.
    local event_started = performance.enabled and performance:start()
    local ok = errors:attempt("player.sendSampleContents", core.sendGlobalEvent, constants.SAMPLE_EVENT, sample)
    if performance.enabled then performance:finish("sampleEvent", event_started) end
    if not ok then
        bump("sendFailures")
        if state.renderContactsEnabled then state.sampleCertifiedAt = nil end
        ropeLog:failed("send", errors:snapshot().message, "could not send a sample of rope %s: %s.",
            state.descriptor.ropeId, errors:snapshot().message)
        return false
    end
    state.firstSampleSent = { ropeId = sample.ropeId, generation = state.descriptor.generation }
    if ropeLog:first("sampled") then
        local age = ropeLog:age(now)
        RopeLog.line("sent rope %s's first sample (%d points)%s.", sample.ropeId, #sample.points,
            age and string.format(", %.2f s after it was received", age) or "")
    end
    state.latestSample = {
        ropeId = sample.ropeId,
        solverGeneration = sample.solverGeneration,
        sequence = sample.sequence,
        proposedSpaceKey = sample.proposedSpaceKey,
        sampledAt = sample.sampledAt,
        points = assert(discovery.copyPoints(sample.points)),
    }
    state.lastSampleAt = now
    bump("samplesSent")
    return true
end

local function sendSample(points, space_key, now)
    if not performance.enabled then return sendSampleContents(points, space_key, now) end
    local started = performance:start()
    local sent = sendSampleContents(points, space_key, now)
    performance:finish("send", started)
    return sent
end

-- One combat-reaction observation per mounted frame, for the controller's
-- stall window and the animation presenter (F2, PROPOSAL R4.4, R5.3).
local reactions = ReactionObservation.new()
-- The climbing animation (F2): fed and released by the controller.
local presentation = ClimbAnimation.new({
    reactions = reactions, bump = bump, finiteNumber = finiteNumber,
    -- The "Animation profile" choice, read at each grab.
    selectedProfile = function() return choices.animationProfile end,
    selectedAscent = function() return choices.ascentAnimation end,
    -- The climb keeps a first-person view (2026-12-17); its clips have no root motion.
    firstPerson = (function()
        local camera = require("openmw.camera")
        return function() return camera.getMode() == camera.MODE.FirstPerson end
    end)(),
    attachedGeneration = function() return mounted.attachedGeneration() end,
})
mounted = require("scripts.RopeArrow.player.mountedController").new({
    reactions = reactions,
    presentation = presentation,
    observe = {
        descriptor = function() return state.descriptor end,
        sample = function()
            if state.renderContactsEnabled and (not state.sampleCertifiedAt
                or simulationTime() - state.sampleCertifiedAt > RenderContacts.MAX_CERTIFICATION_AGE) then
                return nil
            end
            return state.latestSample
        end,
        active = function() return state.engineActive end,
        chainReady = function() return state.chain ~= nil end,
        -- Check ropeLive before anchorPresent: no distant anchor is read.
        ropeLive = function()
            return refreshRopeLiveness(anchorProvider.plainVector(self.position),
                anchorProvider.spaceKeyForCell(self.cell))
        end,
        anchorPresent = function()
            return state.descriptor ~= nil and anchorPresent(state.descriptor)
        end,
        -- The restored rope's identity while it is held (design 8.4).
        restoredRope = function() return state.restoredRope end,
        -- Copies of the held rope for the save (design 5.3).
        ropeSnapshot = function()
            if state.chain == nil or state.routedSample == nil then return nil end
            return {
                route = assert(discovery.copyPoints(state.routedSample)),
                ropeLength = state.activeRopeLength,
                points = assert(discovery.copyPoints(state.chain:points())),
                activeGuides = #state.chain:guides(),
            }
        end,
    },
    -- The controller's own rays get the active-area check without the rope
    -- latch; each caller treats a refusal as an unknown result (design 10.2, U2).
    -- Read per ray: the controller also casts from input callbacks.
    queryInside = function(from, to, radius)
        local cell = self.cell
        local inside = cell ~= nil and activeArea.queryInside(anchorProvider.plainVector(self.position),
            cell.isExterior == true, from, to, radius)
        if not inside then
            bump("controllerRaysOutOfExtent")
        end
        return inside
    end,
    errors = errors, settings = settings, choices = choices, clearanceSettings = clearanceSettings, bump = bump,
    metric = function(name) return state.diagnostics[name] or 0 end,
    finiteNumber = finiteNumber, now = simulationTime, paused = worldPaused,
    vector = vector3, plainRay = plainRay,
    collisionMask = STATIC_COLLISION_MASK,
    resetRope = function() resetChain(true) end,
    deferMount = function()
        if not state.renderContactsEnabled then
            -- A sleeping rope's grab is proven first (F15, R2.6); an awake
            -- rope's is unchanged.
            if state.sleep == nil then return false end
            proveSleepingGrab()
            return true
        end
        state.pendingMount = state.pendingMount == nil and {
            epoch=renderContacts.epoch, requestedAt=simulationTime(),
        } or nil
        return true
    end,
    cancelDeferredMount = function() state.pendingMount = nil end,
})

-- Menu choices for the rendering-ray prototypes. Both are runtime opt-ins that
-- loading clears, so they are applied at startup, after a load, and when the
-- menu changes them.
local function applyArrowImpactChoice()
    local provider = I.ArrowStickAnchorProvider_v1
    local rendering = choices.arrowImpactRays == "rendering"
    if provider == nil or type(provider.setRenderImpactPrototype) ~= "function" then
        if rendering then
            print("Rope Arrow: rendering rays for the arrow impact need the included Arrow Stick build.")
        end
        return
    end
    if not provider.setRenderImpactPrototype(constants.ROPE_ARROW_RECORD_ID, rendering) and rendering then
        print("Rope Arrow: rendering rays for the arrow impact need the rope arrow registered with Arrow Stick.")
    end
end

-- Changing the rope policy rebuilds the chain, so it is only called while no
-- rope is held, when the setter cannot refuse. An unchanged choice leaves a
-- prototype halted by a scene-query failure halted until the next load.
local function applyRayChoices()
    local rendering = choices.ropeContactRays == "rendering"
    -- Only a changed choice applies: settings applied again keep a rope's
    -- fallback (B28's C).
    if rendering ~= state.appliedRayChoice then
        state.appliedRayChoice = rendering
        assert(setRenderContactPrototype(rendering))
    end
    applyArrowImpactChoice()
end

-- The controller keeps these tables for a whole attachment, matching the
-- speeds GLOBAL recorded when it accepted the mount. Apply changes only while
-- idle.
local settingsPending = false
-- A settings change made while holding a rope is logged once, then applied
-- (and logged by key) after letting go.
local settingsWaitLogged = false

local function settingChanges(changes, current, incoming)
    for key, value in pairs(incoming) do
        if current[key] ~= value then
            changes[#changes + 1] = string.format("%s %s -> %s", key, tostring(current[key]), tostring(value))
        end
    end
end

local function applyPendingSettings()
    if not settingsPending or mounted.phase() ~= "idle" then return end
    settingsPending = false
    settingsWaitLogged = false
    local values, new_choices, clearance = configuration.readSections(settingsSections)
    local changes = {}
    settingChanges(changes, settings, values)
    settingChanges(changes, choices, new_choices)
    settingChanges(changes, clearanceSettings, clearance)
    if #changes > 0 then
        table.sort(changes)
        print("Rope Arrow: settings applied: " .. table.concat(changes, ", ") .. ".")
    end
    -- Only a change of the selected profile clears the Full-body fallback's
    -- latch (PROPOSAL R4.1): the comparison skips a replayed callback, a
    -- script start and the fallback's own Hybrid.
    if new_choices.animationProfile ~= choices.animationProfile then presentation.clearLatch() end
    configuration.copyInto(settings, values)
    configuration.copyInto(choices, new_choices)
    configuration.copyInto(clearanceSettings, clearance)
    applyRayChoices()
end

-- PLAYER uses no appearance value (F17): GLOBAL publishes it at once, so that
-- section is not subscribed here. Skipping the whole section also covers a
-- reset, whose key is nil, and an edit of both kinds defers only the rest.
local function onSettingsChanged()
    settingsPending = true
    applyPendingSettings()
    if settingsPending and not settingsWaitLogged then
        settingsWaitLogged = true
        print(string.format("Rope Arrow: a settings change waits until you let go of the rope (now %s).",
            tostring(mounted.phase())))
    end
end

for group_key, section in pairs(settingsSections) do
    if group_key ~= configuration.APPEARANCE_GROUP then
        section:subscribe(async:callback(onSettingsChanged))
    end
end

-- The rope's id, for the log, from a payload not yet validated.
local function ropeName(payload)
    local id = type(payload) == "table" and rawget(payload, "ropeId") or nil
    return type(id) == "string" and id or "(no id)"
end

-- Where the shot came from. With rendering rope contacts the seed's approach
-- runs from the firing position, the player's feet, to the knot, or along the
-- arrow's route from the camera its rays left from (renderContacts seed).
local function firingText()
    local firing = state.descriptor and state.descriptor.firingPosition
    local distance = firing and physics.distance(firing, state.ropeKnot)
    if not distance then return "fired from an unknown position" end
    local origin = state.descriptor.rayOrigin
    return string.format("fired from %s, %.0f from the knot%s", RopeLog.point(firing), distance,
        origin and ", the arrow's rays from " .. RopeLog.point(origin) or "")
end

-- One line of the seed's proof, for the log: what blocked it, where, and any
-- passes near the feet before it (R6.4).
local function proofLineText(line, knot)
    if line.result == "clear" then return "is clear" end
    local passes = passText(line.passes)
    if passes ~= "" then
        local stripped = { result = line.result, reason = line.reason, position = line.position, object = line.object }
        return proofLineText(stripped, knot) .. "," .. passes
    end
    if line.result == "unknown" then return "is unknown (" .. tostring(line.reason) .. ")" end
    if line.result == "fault" then return "failed (" .. tostring(line.reason) .. ")" end
    if not line.position then return "is refused (" .. tostring(line.reason) .. ")" end
    local blocker = line.object ~= nil and tostring(line.object) or "terrain"
    if not knot then return string.format("is blocked by %s at %s", blocker, RopeLog.point(line.position)) end
    return string.format("is blocked by %s at %s, %.0f before the knot", blocker, RopeLog.point(line.position),
        physics.distance(line.position, knot))
end

local SKIPPED_ROUTE_TEXT = {
    no_ray_origin = "the arrow's route is unknown (no ray origin: shot before Arrow Stick sent it)",
    ray_origin_off_line = "the arrow's route from %s is skipped: the origin is off the shot line",
    arrow_route_outside_area = "the arrow's route from %s is skipped: it leaves the query area",
}

-- Each line of a failed seed (renderContacts lastSeed): the feet's, then the
-- arrow's route.
local function seedText(seed, knot)
    local feet = seed.feet
    local text = string.format("the feet's line from %s, %.0f long, %s", RopeLog.point(feet.from),
        physics.distance(feet.from, knot), proofLineText(feet, knot))
    local arrow = seed.arrow
    if not arrow then return text end
    local origin = RopeLog.point(arrow.origin)
    if arrow.result == "skipped" then
        return text .. "; " .. string.format(SKIPPED_ROUTE_TEXT[arrow.reason] or tostring(arrow.reason), origin)
    end
    if arrow.transfer.result ~= "clear" then
        return string.format("%s; the arrow's route from %s: the line up from the feet %s", text, origin,
            proofLineText(arrow.transfer))
    end
    return string.format("%s; the arrow's route from %s%s, %.0f long, %s", text, origin,
        passText(arrow.transfer.passes), physics.distance(arrow.origin, knot), proofLineText(arrow.approach, knot))
end

local function acceptDescriptor(payload)
    bump("descriptorEvents")
    local descriptor, descriptor_err = contracts.validateDescriptor(payload, {
        expectedOwner = self.object,
        validateAnchor = function(anchor)
            return validObject(anchor)
                and objectIsInstance(types.Weapon, anchor)
                and anchorProvider.normalizedRecordId(anchor.recordId)
                    == constants.ROPE_ARROW_RECORD_ID
        end,
    })
    if descriptor == nil then
        bump("descriptorsRejected")
        RopeLog.line("refused rope %s from GLOBAL: %s.", ropeName(payload), tostring(descriptor_err))
        return
    end
    if state.descriptor ~= nil
        and state.descriptor.ropeId == descriptor.ropeId
        and state.descriptor.generation == descriptor.generation
    then
        return
    end
    local record = mounted.reattachRecord()
    if record == nil then
        mounted.detach("descriptor_changed")
    elseif descriptor.ropeId ~= record.ropeId or descriptor.generation ~= record.generation then
        mounted.detach("reattach_rope_mismatch")
    end
    resetChain(false)
    -- A new rope is built with the requested contacts again (B28's C).
    if state.contactFallback ~= nil then
        state.contactFallback = nil
        setRopeMode(state.requestedRenderContacts == true)
    end
    state.fallbackWait = nil
    state.descriptor = descriptor
    state.ropeKnot = physics.ropeAttachmentPosition(descriptor.anchorPosition,
        descriptor.shotDirection)
    state.ropeLive = false
    state.anchorStamp = nil
    state.lastBuildFailure = nil
    state.lastBuildRecord = nil
    state.solverGeneration = 1
    state.sequence = 0
    bump("descriptorsAccepted")
    ropeLog:begin(descriptor.ropeId, simulationTime())
    RopeLog.line("received rope %s: its knot at %s, %s; rope contacts: %s rays.", descriptor.ropeId,
        RopeLog.point(state.ropeKnot), firingText(), state.renderContactsEnabled and "rendering" or "physical")
end

local STAGE_TEXT = {
    first_sample = "the first sample", attachment = "the knot", anchor = "the arrow", seed = "the proof of open air", witness = "the impact witness",
    restore = "the saved rope", restored_route = "the saved route", restored_particles = "the saved particles",
    origin = "the step out from the knot", terrain = "the ground below", layout = "the layout",
    seed_chord = "the starting chord", starting_route = "the starting rope", chain = "the chain",
    query = "a query",
}
local DOMAIN_TEXT = {
    physical = "physics ray", render = "rendering ray", render_terrain = "rendering ray on terrain",
    terrain = "terrain ray",
}

-- Where a build after the seed's lines refused, and on what (its record).
local function stageText(record)
    local text = "at " .. (STAGE_TEXT[record.stage] or tostring(record.stage))
    if record.link then text = string.format("%s, link %d", text, record.link) end
    if record.cause then text = text .. ", " .. tostring(record.cause) end
    if record.object ~= nil or record.position then
        text = string.format("%s: %s at %s", text, record.object ~= nil and tostring(record.object) or "terrain",
            RopeLog.point(record.position))
    end
    if record.domain then text = text .. ", " .. (DOMAIN_TEXT[record.domain] or tostring(record.domain)) end
    return text
end

-- Where a rendering build or restore was refused (state.buildSeed): the
-- seed's lines when it was not proved, else the refusing stage with the
-- seed's passes beside it (R6.4). The build's own reason can hide its cause
-- (blocked_initial_origin).
local function refusalText(record)
    local seed = state.buildSeed
    if seed and not seed.proved then return seedText(seed, state.ropeKnot) end
    if record and record.stage then return stageText(record) .. seedProofText(seed) .. "; " .. firingText() end
    return firingText()
end

-- A refused rendering restore of a held rope, once per cause, with the seed's
-- passes and the later cause (review 08, C4-2).
local function logRestoreFailure(reason, record)
    local descriptor = assert(state.descriptor) -- A restore runs only with a descriptor.
    local key = string.format("%s:%s:%s", tostring(reason), tostring(record and record.stage),
        tostring(record and record.cause))
    ropeLog:failed("restore", key, "could not restore rope %s with rendering rays: %s (%s).", descriptor.ropeId,
        tostring(reason), refusalText(record))
end

local function logBuildFailure(reason, record)
    local descriptor = assert(state.descriptor) -- Builds run only with a descriptor.
    local detail, key = "", tostring(reason)
    if state.renderContactsEnabled then
        local seed = state.buildSeed
        if not (seed and not seed.proved) and record and record.stage then
            key = string.format("%s:%s:%s", key, tostring(record.stage), tostring(record.cause))
        end
        detail = string.format(" (rendering contacts; %s)", refusalText(record))
    end
    ropeLog:failed("build", key, "could not build rope %s: %s%s; it retries every %.2f s.", descriptor.ropeId,
        tostring(reason), detail, BUILD_RETRY_INTERVAL)
end

-- B28's C (revision 3's R3.3, revision 4's R4.5): what a refused rendering
-- build's record allows. "now" for a definite refusal that rendering rays
-- alone make: at an optional gate (the seed, its witness, the starting
-- rope), or a rendering-only hit elsewhere. "wait" for an unknown a retry may
-- answer. nil for a fault, and for a physical hit at the origin step, which
-- the physics build meets too.
local function fallbackDisposition(record)
    if record == nil or record.kind == "fault" then return nil end
    local physicalOrigin = record.domain == "physical" and record.stage == "origin"
    if record.kind == "blocked" then
        if record.gate then return "now" end
        if physicalOrigin then return nil end
        return "now"
    end
    -- A Container or Activator is definite only at a gate (L1); elsewhere it
    -- waits like any unknown, and at the origin step physics rays meet it too.
    if record.fixed and record.gate then return "now" end
    if record.fixed and physicalOrigin then return nil end
    return "wait"
end

-- The rope's first sample was sent: no fallback for this rope any more
-- (O6, R4.5), whatever later resets did (B28, review C6).
local function sampledBefore()
    local descriptor, sent = state.descriptor, state.firstSampleSent
    return descriptor ~= nil and sent ~= nil and sent.ropeId == descriptor.ropeId
        and sent.generation == descriptor.generation
end

-- Chosen at the outer boundary of a refused build: no chain, the player not
-- on the rope. The next onUpdate builds with physics rays; a refused build
-- has integrated nothing, so that can be in this frame.
local function fallBackToPhysics(reason, record, now)
    local descriptor = assert(state.descriptor) -- A build refusal has a descriptor.
    state.contactFallback = { ropeId = descriptor.ropeId, generation = descriptor.generation,
        reason = reason, stage = record.stage, cause = record.cause, kind = record.kind, at = now }
    state.fallbackWait = nil
    setRopeMode(false)
    resetChain(true)
    state.lastBuildAttemptAt = -math.huge
    bump("contactFallbacks")
    RopeLog.line("rope %s uses physics-ray contacts: rendering rays refused it (%s, %s).", descriptor.ropeId,
        tostring(reason), stageText(record))
end

-- The eligible time this rope's rendering rays have answered only unknowns.
-- Builds retry every BUILD_RETRY_INTERVAL and restores every frame while the
-- rope is live and the game runs, so a longer gap is time it was not.
local function waitElapsed(reason, now)
    local descriptor = assert(state.descriptor) -- A refusal has a descriptor.
    local wait = state.fallbackWait
    if wait == nil or wait.ropeId ~= descriptor.ropeId or wait.generation ~= descriptor.generation then
        wait = { ropeId = descriptor.ropeId, generation = descriptor.generation, elapsed = 0, lastAt = now }
        state.fallbackWait = wait
        RopeLog.line("rope %s waits for rendering rays (%s); it uses physics-ray contacts after %.1f s.",
            descriptor.ropeId, tostring(reason), constants.CONTACT_FALLBACK_WAIT)
    else
        -- Eligible retries follow within 2 * BUILD_RETRY_INTERVAL; a longer gap,
        -- or one the rope was ineligible across (breakFallbackWait), adds
        -- nothing (B28, review C7).
        local gap = wait.lastAt and now - wait.lastAt or 0
        if gap > 0 and gap <= 2 * BUILD_RETRY_INTERVAL then wait.elapsed = wait.elapsed + gap end
        wait.lastAt = now
    end
    wait.reason = reason
    return wait.elapsed
end

-- The rope is not eligible now (not live, its arrow absent): the next
-- attempt adds no time for the gap.
local function breakFallbackWait()
    if state.fallbackWait ~= nil then state.fallbackWait.lastAt = nil end
end

local function considerFallback(reason, record, now)
    if not state.renderContactsEnabled or state.renderContactFailure ~= nil
        or state.chain ~= nil or sampledBefore() then
        return
    end
    local disposition = mounted.phase() == "idle" and fallbackDisposition(record) or nil
    if disposition == "now" then return fallBackToPhysics(reason, record, now) end
    -- Held, a fault, or a physical block at the origin step: no fallback,
    -- and no eligible time until the next unknown (Astra's re-review, RR3).
    if disposition ~= "wait" then return breakFallbackWait() end
    if waitElapsed(reason, now) >= constants.CONTACT_FALLBACK_WAIT then fallBackToPhysics(reason, record, now) end
end

-- B28's C for a rendering rope built but never drawn (O6, O15, revision 4's
-- R4.5): after the first-sample grace of eligible time with no first sample
-- sent, the unpublished chain is discarded and the rope is built with
-- physics rays. Never once this rope's first sample was sent, and never on a
-- physical blocker or a fault, which physics publication meets too. Rendering
-- simulation has run this frame, so that frame's onUpdate does neither.
local function considerFirstSampleFallback(now)
    local descriptor = state.descriptor
    if not state.renderContactsEnabled or state.renderContactFailure ~= nil or state.chain == nil
        or descriptor == nil or sampledBefore() then
        return
    end
    -- Held, no deferral, a fault, or a physical blocker, which physics
    -- publication meets too (B28, review C5): no fallback, and no eligible
    -- time (RR3).
    local record = state.lastSampleRecord
    if mounted.phase() ~= "idle" or record == nil or sampleRefusalRank(record) >= 2 then
        breakFallbackWait()
        return
    end
    if waitElapsed(record.reason, now) < constants.CONTACT_FALLBACK_WAIT then return end
    fallBackToPhysics(record.reason, record, now)
    state.renderFrameConsumed = true
end

-- B28's C for a rope held at a save, whose restore rendering rays refused:
-- "switch" to physics rays, "wait" for a retry, or nil for today's protected
-- release. Chosen before any cleanup; the controller keeps the record, its
-- protection and its deadline, which the wait does not restart (R3.3, R4.4).
local function restoreChoice(reason, record, now)
    if not state.renderContactsEnabled or state.renderContactFailure ~= nil or state.chain ~= nil
        or mounted.reattachRecord() == nil or mounted.reattachRequestOutstanding() or sampledBefore() then
        return nil
    end
    local disposition = fallbackDisposition(record)
    if disposition == "now" then return "switch" end
    if disposition ~= "wait" then return nil end
    if waitElapsed(reason, now) >= constants.CONTACT_FALLBACK_WAIT then return "switch" end
    return "wait"
end

local function logBuilt(now)
    local failures = ropeLog:succeeded("build")
    ropeLog:succeeded("operation")
    if ropeLog:first("built") or failures > 0 then
        local age = ropeLog:age(now)
        RopeLog.line("built rope %s: %d links, %.0f long (%s%s)%s%s.", state.descriptor.ropeId,
            state.activeLinkCount, state.activeRopeLength, state.deployment and state.deployment.policy or "unknown",
            seedProofText(state.buildSeed),
            failures > 0 and string.format(", after %d failed attempts", failures) or "",
            age and string.format(", %.2f s after it was received", age) or "")
    end
end

-- Until the rope's first sample only: once it is drawn, GLOBAL logs a loss.
local function logSampleDeferral(reason)
    if ropeLog:happened("sampled") or state.descriptor == nil then return end
    local deferral = state.lastSampleDeferral
    ropeLog:failed("sample", reason, "rope %s's first sample waits: %s%s.", state.descriptor.ropeId, tostring(reason),
        deferral and deferral.reason == reason and deferral.link and string.format(" (link %d)", deferral.link) or "")
end

-- The outer boundary of a rope operation whose query was refused (T2): a held
-- rope is released, then the chain is discarded, which clears the latch.
-- Never called from inside a solver callback.
local function finishFailedRopeOperation(now)
    local reason = state.queryFailure
    if reason == nil then
        return false
    end
    if mounted.phase() ~= "idle" then
        mounted.detach(reason)
    end
    resetChain(true)
    -- Keep the build retry interval: a rope whose build is refused retries
    -- without engine calls, not every frame.
    state.lastBuildAttemptAt = now
    state.lastRopeOperationFailure = reason
    bump("failedRopeOperations")
    local query = state.lastQueryOutOfExtent
    if state.descriptor ~= nil then
        ropeLog:failed("operation", reason, "a query for rope %s%s left the active area; the rope is reset.",
            state.descriptor.ropeId, query and string.format(", from %s to %s with the player at %s",
                RopeLog.point(query.from), RopeLog.point(query.to), RopeLog.point(query.origin)) or "")
    end
    return true
end

-- The three results of a sleeping rope's grab after a passing proof (F15,
-- R3.4): a mount wakes the rope ("grab") and keeps the grab's new proof for
-- the held controller; a local failure (too far, no clear place) leaves it
-- asleep, its full proof renewed. A refused proof wakes it ("route_changed").
local function settleSleepingGrab(grabbed, now)
    if state.sleep == nil then return end
    if grabbed then
        endSleep("grab", nil, true)
    else
        state.sleep.provenAt = now
    end
end

-- The grab of a sleeping rope with physics rays (F15, R2.6, R3.4): the exact
-- sample attemptMount then uses is proven chord by chord with physics sweeps
-- at the rope's radius, the check made at sleep. Physics sweeps run in any
-- phase (only rendering rays are limited to input and onFrame), so this runs
-- where the grab is asked for: Activate's input callback or the arrow menu's
-- climb.
proveSleepingGrab = function()
    assert(state.queryOrigin == nil, "a grab is never asked for inside a rope operation")
    local now = simulationTime()
    setQueryOrigin(anchorProvider.plainVector(self.position), anchorProvider.spaceKeyForCell(self.cell))
    local sample = state.latestSample
    local proven = sample ~= nil and checkSampleClearance(sample.points) == true
    local failed = finishFailedRopeOperation(now)
    state.queryOrigin = nil
    if failed then return end
    if not proven then
        endSleep("route_changed")
        return
    end
    settleSleepingGrab(mounted.attemptMount(), now)
end

-- Liveness from the player's actual position comes first, before any read of
-- the anchor (design 10.2), then the anchor's presence (10.1). Out of range
-- keeps the descriptor for when the player returns; an absent anchor ends the
-- rope, as GLOBAL does.
local function ropeAvailable(position, space_key)
    if not refreshRopeLiveness(position, space_key) then
        breakFallbackWait()
        if mounted.phase() ~= "idle" then
            mounted.detach("rope_not_live")
        end
        if state.chain ~= nil then
            resetChain(true)
        end
        return false
    end
    if not anchorPresent(state.descriptor) then
        breakFallbackWait()
        mounted.detach("invalid_anchor")
        resetChain(true)
        state.descriptor = nil
        state.ropeKnot = nil
        state.ropeLive = false
        bump("droppedDescriptors")
        return false
    end
    return true
end

-- The wake box (R2.7): the sleeping route's and the particles' bounds,
-- padded by the rope's clearance and SLEEP_WAKE_MARGIN.
local function wakeBox(route, particles)
    local minimum = { x = math.huge, y = math.huge, z = math.huge }
    local maximum = { x = -math.huge, y = -math.huge, z = -math.huge }
    for _, points in ipairs({ route, particles }) do
        for _, point in ipairs(points) do
            for _, axis in ipairs({ "x", "y", "z" }) do
                minimum[axis] = math.min(minimum[axis], point[axis])
                maximum[axis] = math.max(maximum[axis], point[axis])
            end
        end
    end
    local pad = physics.COLLISION_RADIUS + physics.COLLISION_SKIN + constants.SLEEP_WAKE_MARGIN
    for _, axis in ipairs({ "x", "y", "z" }) do
        minimum[axis], maximum[axis] = minimum[axis] - pad, maximum[axis] + pad
    end
    return { min = minimum, max = maximum }
end

-- Whether an object's world box (getBoundingBox, missing from Cod3x's
-- annotations: tools/luals_meta) meets the box. An empty, invalid or
-- non-finite one counts as meeting it.
local function boundsMeet(object, box)
    local bounds = object:getBoundingBox()
    local centre, half = bounds and bounds.center, bounds and bounds.halfSize
    for _, axis in ipairs({ "x", "y", "z" }) do
        local c, s = centre and centre[axis], half and half[axis]
        if not finiteNumber(c) or not finiteNumber(s) or s < 0 then return true end
        if c + s < box.min[axis] or c - s > box.max[axis] then return false end
    end
    return true
end

-- What the audit compares for a watched object: its support stamp (enabled,
-- space, position, rotation, scale) and a door's state.
local function watchStamp(object)
    local stamp = supportStamp(object)
    if stamp ~= nil and objectIsInstance(types.Door, object) then
        stamp = stamp .. ":" .. tostring(types.Door.getDoorState(object))
    end
    return stamp
end

-- The doors, activators and containers whose box met the wake box at sleep
-- (R2.7, O6), each an audit task with no query: a changed stamp wakes the
-- rope. Statics the rope does not touch, fixed Lights and objects outside
-- the box are left to the audit's chords. The record id is taken while the
-- object is valid: an unavailable one's recordId throws (F15-C1-1).
local function watchTasks(box)
    local tasks = {}
    for _, list in ipairs({ nearby.doors, nearby.activators, nearby.containers }) do
        for _, object in ipairs(list) do
            if validObject(object) and boundsMeet(object, box) then
                local stamp, recordId = watchStamp(object), object.recordId
                tasks[#tasks + 1] = { kind = "stamp", cost = 0, check = function()
                    if watchStamp(object) == stamp then return true end
                    return false, "stamp_changed", recordId
                end }
            end
        end
    end
    return tasks
end

-- F15's commit (R2.4, R3.3, R3.7): only on the candidate's own sample, which
-- the sampler proved in its clear branch (no older route, no partly advanced
-- one), sent, and with no failed operation since. The history write in the
-- sampler is no permission. The particles, the certified material points and
-- the drawn route stay three copies; the sleep keeps its own of the route.
local function commitSleep(candidate, sent, now)
    local controller = state.guideController
    if controller == nil or state.chain == nil then return end
    if not sent or state.sampleFallbackActive or state.samplePartialActive then
        controller:refuseRest(not sent and "sample_not_sent" or "sample_not_current")
        return
    end
    local box = wakeBox(state.routedSample, state.chain:points())
    local watched = watchTasks(box)
    local awakeFor = controller:restAwakeTime()
    state.sleep = {
        ropeId = state.descriptor.ropeId, solverGeneration = state.solverGeneration, spaceKey = state.spaceKey,
        counter = state.sleepCounter, session = state.sleepSession, box = box, watched = #watched,
        -- The three ages (R2.5): the pose's, the last full proof's and the
        -- last sample's. A sample renews the drawing, never the proof.
        since = now, provenAt = now, sampledAt = now,
        nextHeartbeatAt = now + physics.ROPE_SLEEP_HEARTBEAT,
        points = assert(discovery.copyPoints(state.routedSample)),
    }
    controller:commitRest(candidate, { route = state.sleep.points, now = now, tasks = watched })
    collectGuideDiagnostics()
    local notice = sleepIdentity(state.sleep)
    notice.box = box
    core.sendGlobalEvent(constants.SLEEP_EVENT, notice)
    state.sleep.notified = true
    -- The awake time is reliable sleep's clock (R7.2): the owner's measure of
    -- "within 15 s" of time awake and not held.
    RopeLog.line("rope %s sleeps (sleep %d) after %.1f s awake, by %s: %d support witnesses, %d watched objects.",
        state.sleep.ropeId, state.sleep.counter, awakeFor, candidate.qualifiedBy == "trend" and "its trend" or "rule C",
        #candidate.witnesses, #watched)
end

-- GLOBAL's wake (F15, R2.7, R3.4): only for this exact sleep, and handled in
-- PLAYER's next frame, never here: no rendering ray runs in an event
-- handler.
local function acceptWake(payload)
    local sleep = state.sleep
    local wake = contracts.validateSleepWake(payload, { expectedSource = self.object })
    if wake == nil or sleep == nil or not contracts.sameSleep(wake, sleepIdentity(sleep)) then
        bump("staleWakes")
        return
    end
    bump("wakesReceived")
    state.pendingWake = { counter = sleep.counter, reason = wake.reason, object = wake.object }
end

-- Asleep, the unchanged sample goes out on its own deadline (F15, R2.5, O4),
-- apart from the 30 Hz slots: a missed one is skipped, never sent in a burst.
local function takeHeartbeat(now)
    local sleep = state.sleep
    if now + SAMPLE_CLOCK_EPSILON < sleep.nextHeartbeatAt then return false end
    local interval = physics.ROPE_SLEEP_HEARTBEAT
    local skipped = math.max(0, math.floor((now - sleep.nextHeartbeatAt + SAMPLE_CLOCK_EPSILON) / interval))
    sleep.nextHeartbeatAt = sleep.nextHeartbeatAt + (skipped + 1) * interval
    return true
end

local function updateRope(dt)
    local now = simulationTime()
    mounted.validate(now)
    if not state.engineActive
        or state.descriptor == nil
        or not finiteNumber(dt)
        or dt <= 0
        or worldPaused()
    then
        return
    end
    local space_key = anchorProvider.spaceKeyForCell(self.cell)
    local position = anchorProvider.plainVector(self.position)
    setQueryOrigin(position, space_key)
    if not ropeAvailable(position, space_key) then
        return
    end
    local record = mounted.reattachRecord()
    if record ~= nil and state.chain == nil then
        -- A rope being re-attached is restored, never built anew (design 8.4);
        -- with rendering rays only in onFrame (runCombinedFrame).
        if state.renderContactsEnabled then return end
        local restored, reason, refusal = restoreChain(record, now)
        if not restored and state.contactFallback ~= nil and refusal ~= nil and refusal.kind == "unknown" then
            -- B28's C: an unknown physical check retries within the controller's
            -- reattach deadline, never with a rendering contact frame.
            state.queryFailure = nil
            state.lastBuildFailure, state.lastBuildRecord = reason, refusal
            return
        end
        if finishFailedRopeOperation(now) then return end
        if not restored then
            state.lastBuildFailure, state.lastBuildRecord = reason, refusal
            print("Rope Arrow: the saved rope could not be rebuilt: " .. tostring(reason) .. ".")
            mounted.detach("reattach_restore_failed")
            resetChain(true)
            return
        end
    end
    if state.resumeClass ~= nil and mounted.phase() == "idle" then
        -- Let go of a restored rope (design 6, T1): it resumes from its saved
        -- particles only if they were its whole material state.
        local resume = state.resumeClass
        state.resumeClass, state.restoredRope = nil, nil
        if resume == "rebuild" then
            resetChain(true)
            return
        end
    end
    if state.chain == nil then
        if now - state.lastBuildAttemptAt < BUILD_RETRY_INTERVAL then
            return
        end
        local started = performance:start()
        if state.renderContactsEnabled then renderContacts:setPurpose("build") end
        local built, buildReason, buildRecord = buildChain(now)
        performance:finish("build", started)
        if finishFailedRopeOperation(now) then
            state.lastBuildFailure = "query_out_of_extent"
            state.lastBuildRecord = { kind = "unknown", stage = "query" }
            bump("chainBuildFailures")
            logBuildFailure(state.lastBuildFailure, state.lastBuildRecord)
            considerFallback(state.lastBuildFailure, state.lastBuildRecord, now)
            return
        end
        if not built then
            state.lastBuildFailure = buildReason
            state.lastBuildRecord = buildRecord
            bump("chainBuildFailures")
            logBuildFailure(buildReason, buildRecord)
            considerFallback(buildReason, buildRecord, now)
            return
        end
        state.lastBuildFailure = nil
        state.lastBuildRecord = nil
        state.fallbackWait = nil
        logBuilt(now)
    end

    if mounted.phase() ~= "idle" then
        bump("stabilizedFrames")
        if state.renderContactsEnabled then
            renderContacts:setPurpose("publication")
            -- The mounted route is frozen and runCombinedFrame stamps supports and
            -- the anchor every frame, so the route is recertified on a deadline.
            -- This frame's time decides it before mounted.onFrame runs, which keeps
            -- the controller's observed age below the interval even after a hitch.
            local due = not state.sampleCertifiedAt or now - state.sampleCertifiedAt
                >= RenderContacts.MOUNTED_RECERTIFICATION_INTERVAL - SAMPLE_CLOCK_EPSILON
            if not state.routedSample or (due and not checkSampleClearance(state.routedSample, true)) then
                if finishFailedRopeOperation(now) then return end
                state.sampleCertifiedAt = nil
                mounted.detach("uncertified_stabilized_rope")
                resetChain(true)
                return
            end
            if due then
                state.sampleCertifiedAt = now
                bump("mountedRecertifications")
            end
        end
        if takeSampleSlot(now) then
            local stabilized_points = state.routedSample or sampleRoutedChain(now)
            if finishFailedRopeOperation(now) then return end
            if stabilized_points == nil then
                mounted.detach("invalid_stabilized_rope")
                resetChain(true)
                return
            end
            sendSample(stabilized_points, space_key, now)
        end
        return
    end

    if state.guideController.sleeping and state.pendingWake ~= nil then
        local wake = state.pendingWake
        if wake.counter == state.sleep.counter then endSleep(wake.reason, wake.object) end
        state.pendingWake = nil
    end
    if state.guideController.sleeping then
        -- Asleep (F15, R2.5): no solver, no guide maintenance and no proof per
        -- sample; the audit watches the route, and the heartbeat keeps the
        -- drawing. A finding wakes the rope, which then runs this frame.
        local started = performance:start()
        if state.renderContactsEnabled then renderContacts:setPurpose("rest") end
        local asleep, reason, object = state.guideController:audit(dt, now)
        collectGuideDiagnostics()
        performance:finish("guidesRest", started)
        if finishFailedRopeOperation(now) then return end
        if asleep then
            local sleep = state.sleep
            if takeHeartbeat(now) and sendSample(sleep.points, space_key, now) then sleep.sampledAt = now end
            return
        end
        endSleep(reason, object)
    end
    state.chain:setPinTarget(1, state.ropeAttachmentPosition)
    if state.renderContactsEnabled then renderContacts:setPurpose("solve") end
    local started = performance:start()
    local stepped = state.chain:update(dt, {
        projectCollision = projectEnvironmentCollision,
        projectLinkContact = projectEnvironmentLinkContact,
        collisionPasses = 1,
        maxCollisionTestsPerStep = MAX_COLLISION_TESTS_PER_STEP,
        collisionRadius = physics.COLLISION_RADIUS,
        collisionResponse = "slide",
        collisionContactCacheSteps = physics.COLLISION_CONTACT_CACHE_STEPS,
        collisionContactTangentialDampingRate =
            physics.COLLISION_CONTACT_TANGENTIAL_DAMPING_RATE,
        collisionContactLinkDampingRate =
            physics.COLLISION_CONTACT_LINK_DAMPING_RATE,
        maxLinkCollisionTestsPerStep =
            MAX_LINK_COLLISION_TESTS_PER_STEP,
    })
    performance:finish("solver", started)
    performance:solverWork(stepped)
    if state.renderContactsEnabled and stepped and (stepped.callbackExceptions or 0) > 0 then
        error("combined contact callback failed: " .. tostring(state.chain:diagnostics().lastCallbackError))
    end
    if finishFailedRopeOperation(now) then return end
    if stepped == nil or state.resetRequested then
        resetChain(true)
        return
    end
    started = performance:start()
    updateBends(now)
    -- A sleep candidate only on a frame whose sample slot is due (F15, R3.3).
    local due = stepped.substeps > 0 and takeSampleSlot(now)
    if state.renderContactsEnabled then renderContacts:setPurpose("rest") end
    local candidate = state.guideController:considerRest(stepped.substeps * physics.FIXED_STEP, due)
    collectGuideDiagnostics()
    performance:finish("guidesRest", started)
    if finishFailedRopeOperation(now) then return end
    rememberContactActivity(stepped, now)
    if not due then
        return
    end
    local points, sample_err = sampleRoutedChain(now)
    if finishFailedRopeOperation(now) then return end
    if points == nil then
        if candidate then state.guideController:refuseRest("sample_refused") end
        logSampleDeferral(sample_err)
        return
    end
    local sent = sendSample(points, space_key, now)
    if candidate then commitSleep(candidate, sent, now) end
end

local function finishRopeFrame()
    local now = simulationTime()
    performance:endFrame({
        contactMode = state.contactMode,
        ropeId = state.descriptor and state.descriptor.ropeId or nil,
        solverGeneration = state.solverGeneration,
        mountPhase = mounted.phase(),
        sleeping = state.guideController and state.guideController.sleeping or false,
        fallbackActive = mounted.phase() == "idle" and state.sampleFallbackActive,
        partialActive = state.samplePartialActive,
        advancedPoints = state.sampleAdvancedPoints,
        holdAge = state.sampleMotionAt and math.max(0, now - state.sampleMotionAt) or nil,
        poseAge = state.samplePoseAt and math.max(0, now - state.samplePoseAt) or nil,
        certificationAge = state.sampleCertifiedAt and math.max(0, now - state.sampleCertifiedAt) or nil,
        renderContacts = state.renderContactsEnabled and renderContacts:snapshot() or nil,
        sampleAge = state.latestSample and math.max(0, now - state.latestSample.sampledAt) or nil,
        deferralReason = state.lastSampleDeferral and state.lastSampleDeferral.reason or nil,
        deferralLink = state.lastSampleDeferral and state.lastSampleDeferral.link or nil,
    })
end

local function onUpdate(dt)
    if state.renderContactsEnabled then return end
    -- This engine frame's rendering simulation ran before the switch (C3):
    -- the physics rope starts on the next update.
    if state.renderFrameConsumed then
        state.renderFrameConsumed = false
        return
    end
    if not performance.enabled or not state.engineActive
        or not finiteNumber(dt) or dt <= 0 or worldPaused() then
        updateRope(dt)
    else
        performance:beginFrame(dt)
        updateRope(dt)
        finishRopeFrame()
    end
    state.queryOrigin = nil
end

local function runCombinedFrame(dt)
    if performance.enabled and state.engineActive and finiteNumber(dt) and dt > 0 and not worldPaused() then
        performance:beginFrame(dt)
    end
    local space_key = anchorProvider.spaceKeyForCell(self.cell)
    local position = anchorProvider.plainVector(self.position)
    setQueryOrigin(position, space_key)
    -- Liveness before the support and anchor reads below (design 10.2, S3).
    if state.descriptor ~= nil and not refreshRopeLiveness(position, space_key) then
        breakFallbackWait()
        if mounted.phase() ~= "idle" then
            mounted.detach("rope_not_live")
        end
        if state.chain ~= nil then
            resetChain(true)
        end
    else
        if not renderContacts:validSupports() then
            mounted.detach("render_support_changed")
            resetChain(true)
        end
        if state.chain and state.anchorStamp ~= supportStamp(state.descriptor.anchor) then
            mounted.detach("anchor_transform_changed")
            resetChain(true)
        end
        -- With rendering rays a held rope is restored here, after the liveness
        -- gate and before any generic build (design 7, S6).
        local record = mounted.reattachRecord()
        if record ~= nil and state.chain == nil and state.descriptor ~= nil and state.engineActive
            and finiteNumber(dt) and dt > 0 and not worldPaused() and anchorPresent(state.descriptor)
        then
            local now = simulationTime()
            renderContacts:setPurpose("build")
            local restored, reason, refusal = restoreChain(record, now)
            if not restored then logRestoreFailure(reason, refusal) end
            local choice = not restored and restoreChoice(reason, refusal, now) or nil
            if choice ~= nil then
                state.lastBuildFailure, state.lastBuildRecord = reason, refusal
                if choice == "switch" then
                    -- The next onUpdate restores with physics rays; this
                    -- frame has integrated nothing.
                    fallBackToPhysics(reason, refusal, now)
                else
                    -- A fresh attempt next frame: clear only this one's latch.
                    state.queryFailure = nil
                end
                -- No generic build or mount this frame: end it here.
                if performance.frame then finishRopeFrame() end
                return
            end
            if not finishFailedRopeOperation(now) and not restored then
                state.lastBuildFailure, state.lastBuildRecord = reason, refusal
                print("Rope Arrow: the saved rope could not be rebuilt: " .. tostring(reason) .. ".")
                mounted.detach("reattach_restore_failed")
                resetChain(true)
            end
        end
    end
    updateRope(dt)
    considerFirstSampleFallback(simulationTime())
    local request = state.pendingMount
    if request and finiteNumber(dt) and dt > 0 and not worldPaused() then
        state.pendingMount = nil
        local now = simulationTime()
        if request.epoch == renderContacts.epoch and state.latestSample
            and now - request.requestedAt <= RenderContacts.MAX_CERTIFICATION_AGE then
            renderContacts:setPurpose("publication")
            local certified = checkSampleClearance(state.latestSample.points, true)
            if not finishFailedRopeOperation(now) then
                if certified then
                    state.sampleCertifiedAt = now
                    settleSleepingGrab(mounted.attemptMount(), now)
                else
                    state.sampleCertifiedAt = nil
                    endSleep("route_changed")
                end
            end
        end
    end
    if performance.frame then finishRopeFrame() end
end

local function onFrame(dt)
    -- Before the combined-mode frame, which can start a deferred mount.
    applyPendingSettings()
    if state.renderContactsEnabled and not state.renderContactFailure then
        renderContacts:beginFrame()
        -- Cleanup/rethrow boundary: a failed scene query must close the frame,
        -- discard uncertified geometry, and release owned movement/camera state.
        local ok, failure = errors:attempt("player.renderContactFrame", runCombinedFrame, dt)
        renderContacts:endFrame()
        state.queryOrigin = nil
        if not ok then
            state.renderContactFailure = errors:snapshot().message
            performance:setEnabled(false)
            mounted.detach("render_contact_failure")
            resetChain(true)
            error(failure, 0)
        end
    end
    -- New samples precede movement requests referring to them. The controller
    -- retains its own movement-before-camera ordering and teleport handshake.
    mounted.onFrame(dt)
end

local function onActive()
    state.engineActive = true
    state.activatedSinceLoad = true
    -- Rebuilds are seen by the presenter's own playBlended handler
    -- (climbAnimation.watchRebuilds); registered once, since handlers cannot
    -- be removed.
    presentation.watchRebuilds()
end

-- OpenMW 0.51 sends a loaded player's scripts onInactive, then onActive, in
-- the load frame's Lua update (worldimp.cpp World::setupPlayer; persistence
-- design E21). Before the first onActive it is part of the load, not a loss of
-- the scene: a wait (design 8.2). Only an onInactive after onActive releases.
local function onInactive()
    state.engineActive = false
    -- No eligible time while PLAYER is inactive; the time counted is kept (RR3).
    breakFallbackWait()
    if not state.activatedSinceLoad then
        bump("inactiveBeforeActiveIgnored")
        return
    end
    mounted.onInactive()
    resetChain(true)
end

-- F15 (R3.7): this script instance's session for its sleep messages, set
-- when it starts and when it loads, so nothing from before a load matches.
-- OpenMW seeds math.random from the wall clock once per Lua state, which
-- loads keep (components/lua/luastate.cpp 200), and no real-time clock is
-- read outside profiling.
local function newSleepSession()
    return string.format("%d/%d", os.time(), math.random(0, 2147483646))
end

local function onLoad(data)
    renderContacts:reset()
    state.renderContactsEnabled = false
    state.renderContactFailure = nil
    performance.scope = "update"
    state.anchorStamp = nil
    performance:setEnabled(false)
    mounted.onLoad(data)
    -- Load discards the chain without a reset: no reset diagnostics are counted.
    clearChainFields()
    state.engineActive = false
    state.activatedSinceLoad = false
    state.descriptor = nil
    state.ropeKnot = nil
    state.ropeLive = false
    state.queryOrigin = nil
    state.contactMode = DEFAULT_CONTACT_MODE
    state.sleepEnabled = true
    state.sleepCounter, state.lastWake, state.pendingWake = 0, nil, nil
    state.sleepSession = newSleepSession()
    state.solverGeneration = 1
    state.sequence = 0
    state.lastBuildFailure = nil
    state.lastBuildRecord = nil
    ropeLog:begin(nil)
    -- Loading clears both prototypes; the menu choices restore them. The chain
    -- is already discarded, so the rope policy needs no rebuild.
    state.renderContactsEnabled = choices.ropeContactRays == "rendering"
    state.requestedRenderContacts = state.renderContactsEnabled
    state.appliedRayChoice = state.renderContactsEnabled
    state.contactFallback, state.fallbackWait = nil, nil
    state.firstSampleSent, state.renderFrameConsumed = nil, false
    performance.scope = state.renderContactsEnabled and "frame" or "update"
    applyArrowImpactChoice()
end

state.sleepSession = newSleepSession()
registerProjectile()
applyRayChoices()

local interface = {
    lastError = function() return errors:snapshot() end,
    apiVersion = constants.CONTRACT_VERSION,
    milestone = constants.MILESTONE,
    sampleEventName = constants.SAMPLE_EVENT,
    correctionEventName = constants.CORRECTION_EVENT,
    mountResultEventName = constants.MOUNT_RESULT_EVENT,
    climbProgressEventName = constants.CLIMB_PROGRESS_EVENT,
    climbProgressResultEventName = constants.CLIMB_PROGRESS_RESULT_EVENT,
    movementRejectedEventName = constants.MOVEMENT_REJECTED_EVENT,
    mantleResultEventName = constants.MANTLE_RESULT_EVENT,
    recordId = constants.ROPE_ARROW_RECORD_ID,
    setContactMode = setContactMode,
    setRopeSleep = setRopeSleep,
    setRenderContactPrototype = setRenderContactPrototype,
    renderContacts = function() return renderContacts:snapshot() end,
    setProfilingEnabled = function(enabled) return performance:setEnabled(enabled) end,
    performance = function() return performance:snapshot() end,
    latestSample = function()
        local sample = state.latestSample
        if sample == nil then
            return nil
        end
        return {
            ropeId = sample.ropeId,
            solverGeneration = sample.solverGeneration,
            sequence = sample.sequence,
            proposedSpaceKey = sample.proposedSpaceKey,
            sampledAt = sample.sampledAt,
            points = assert(discovery.copyPoints(sample.points)),
        }
    end,
    status = function()
        local contact_activity = state.lastContactActivity
        local contact_activity_age = nil
        if contact_activity ~= nil then
            contact_activity_age = math.max(
                0,
                simulationTime() - contact_activity.at
            )
        end
        local result = {
            attempted = registration.attempted,
            registered = registration.registered,
            registrationError = registration.error,
            engineActive = state.engineActive,
            renderContactPrototype = state.renderContactsEnabled,
            renderContactFailure = state.renderContactFailure,
            simulationOwner = state.renderContactsEnabled and "onFrame" or "onUpdate",
            sampleCertificationAge = state.sampleCertifiedAt
                and math.max(0, simulationTime() - state.sampleCertifiedAt) or nil,
            mountedRecertificationInterval = RenderContacts.MOUNTED_RECERTIFICATION_INTERVAL,
            lastBuildFailure = state.lastBuildFailure,
            lastBuildStage = state.lastBuildRecord and state.lastBuildRecord.stage or nil,
            lastBuildKind = state.lastBuildRecord and state.lastBuildRecord.kind or nil,
            lastBuildCause = state.lastBuildRecord and state.lastBuildRecord.cause or nil,
            requestedRenderContacts = state.requestedRenderContacts,
            contactFallback = state.contactFallback and {
                ropeId = state.contactFallback.ropeId, reason = state.contactFallback.reason,
                stage = state.contactFallback.stage, cause = state.contactFallback.cause,
                kind = state.contactFallback.kind,
            } or nil,
            fallbackWait = state.fallbackWait and {
                ropeId = state.fallbackWait.ropeId, reason = state.fallbackWait.reason,
                elapsed = state.fallbackWait.elapsed,
            } or nil,
            ropeLive = state.ropeLive,
            lastAnchorAbsence = state.lastAnchorAbsence,
            lastRopeOperationFailure = state.lastRopeOperationFailure,
            lastQueryOutOfExtent = state.lastQueryOutOfExtent,
            active = state.chain ~= nil,
            ropeId = state.descriptor and state.descriptor.ropeId or nil,
            spaceKey = state.spaceKey,
            solverGeneration = state.solverGeneration,
            sequence = state.sequence,
            linkCount = state.activeLinkCount or settings.linkCount,
            materialLinkCount = state.activeLinkCount or settings.linkCount,
            publishedLinkCount = state.routedSample and #state.routedSample - 1 or 0,
            samplePublicationPolicy = state.contactMode == "collision_only"
                and "advance_clear_sections" or "revalidate_last_clear",
            sampleSchedulePolicy = "fixed_deadline",
            sampleFallbackActive = state.sampleFallbackActive,
            samplePartialActive = state.samplePartialActive,
            sampleAdvancedPoints = state.sampleAdvancedPoints,
            sampleHoldAge = state.sampleMotionAt
                and math.max(0, simulationTime() - state.sampleMotionAt) or nil,
            samplePoseAge = state.samplePoseAt
                and math.max(0, simulationTime() - state.samplePoseAt) or nil,
            latestSampleAge = state.latestSample
                and math.max(0, simulationTime() - state.latestSample.sampledAt) or nil,
            lastSampleDeferralReason = state.lastSampleDeferral
                and state.lastSampleDeferral.reason or nil,
            lastSampleDeferralLink = state.lastSampleDeferral
                and state.lastSampleDeferral.link or nil,
            lastSampleDeferralAge = state.lastSampleDeferral
                and math.max(0, simulationTime() - state.lastSampleDeferral.at) or nil,
            lastSampleFallbackRejectionReason = state.lastSampleFallbackRejectionReason,
            configuredLinkCount = settings.linkCount,
            activeRopeLength = state.activeRopeLength,
            configuredRopeLength = settings.ropeLength,
            deployedRopeLength = state.descriptor and state.descriptor.ropeLength or nil,
            groundDistance = state.groundDistance,
            groundLimited = state.groundLimited,
            deploymentPolicy = state.deployment and state.deployment.policy,
            deploymentReason = state.deployment and state.deployment.reason,
            deploymentQueries = state.deployment and state.deployment.queries or 0,
            deploymentColumns = state.deployment and state.deployment.columns or 0,
            deploymentQueryBudget = RopeDeployment.MAX_QUERIES,
            deploymentEndpoint = state.deployment
                and anchorProvider.plainVector(state.deployment.endpoint),
            firingPosition = state.descriptor
                and anchorProvider.plainVector(state.descriptor.firingPosition),
            impactPosition = state.descriptor and {
                x = state.descriptor.anchorPosition.x,
                y = state.descriptor.anchorPosition.y,
                z = state.descriptor.anchorPosition.z,
            } or nil,
            ropeAttachmentPosition = state.ropeAttachmentPosition and {
                x = state.ropeAttachmentPosition.x,
                y = state.ropeAttachmentPosition.y,
                z = state.ropeAttachmentPosition.z,
            } or nil,
            ropeAttachmentOffset = physics.ARROW_SHAFT_ATTACHMENT_OFFSET,
            verletVersion = verlet.VERSION,
            ropeGravityAcceleration = physics.GRAVITY_ACCELERATION,
            ropeDragRate = physics.DRAG_RATE,
            initialExpulsionDirection = state.initialExpulsionDirection
                and {
                    x = state.initialExpulsionDirection.x,
                    y = state.initialExpulsionDirection.y,
                    z = state.initialExpulsionDirection.z,
                } or nil,
            initialExpulsionSpeed = physics.INITIAL_EXPULSION_SPEED,
            initialExpulsionFreePoints = state.initialExpulsionFreePoints,
            groundCollisionMask = TERRAIN_COLLISION_MASK,
            collisionMask = STATIC_COLLISION_MASK,
            collisionRadius = physics.COLLISION_RADIUS,
            collisionSkin = physics.COLLISION_SKIN,
            collisionTestsPerStep = MAX_COLLISION_TESTS_PER_STEP,
            linkCollisionTestsPerStep =
                MAX_LINK_COLLISION_TESTS_PER_STEP,
            collisionContactCacheSteps =
                physics.COLLISION_CONTACT_CACHE_STEPS,
            collisionContactTangentialDampingRate =
                physics.COLLISION_CONTACT_TANGENTIAL_DAMPING_RATE,
            collisionContactLinkDampingRate =
                physics.COLLISION_CONTACT_LINK_DAMPING_RATE,
            activeBendPins = activeBendCount(),
            bendRestLengthTransferRate = 0, -- Retired fixed-rate policy.
            bendRestLengthTransferRemaining = 0,
            maximumBendProbeQueriesPerUpdate = physics.MAX_BEND_QUERIES_PER_UPDATE,
            contactMode = state.contactMode,
            performanceProfilingEnabled = performance.enabled,
            defaultContactMode = DEFAULT_CONTACT_MODE,
            geometryGuidesEnabled = state.contactMode ~= "collision_only",
            automaticRestEnabled = RopeGuides.sleepAllowed(state.contactMode) and state.sleepEnabled,
            ropeSleepEnabled = state.sleepEnabled,
            bendPolicy = state.contactMode == "collision_only"
                and "collision_only" or "sliding_material",
            ropeSleeping = state.guideController and state.guideController.sleeping or false,
            lastRestRejectionReason = state.guideController and state.guideController.lastRestRejection or nil,
            -- Rule C's window (F15, R2.2): this frame's pose qualified, and
            -- how long the window has held in simulated seconds.
            restReady = state.guideController and state.guideController.restReady or false,
            restStillTime = state.guideController and state.guideController:restStillTime() or 0,
            restLargestDrift = state.guideController and state.guideController:restLargestDrift() or 0,
            -- Reliable sleep (R7.8): the test that qualified this frame, or the
            -- sleeping rope's ("trend" or "rule_c"); the time awake and not
            -- held; the trend's last evaluation and its streak in seconds.
            restQualifiedBy = state.guideController and state.guideController.restQualifiedBy or nil,
            restAwakeTime = state.guideController and state.guideController:restAwakeTime() or 0,
            restTrendTravel = state.guideController and state.guideController:restTrendTravel() or nil,
            restTrendJitter = state.guideController and state.guideController:restTrendJitter() or nil,
            restTrendHeld = state.guideController and state.guideController:restTrendHeld() or 0,
            -- Survey 2's diagnostic: the route proof's last refused chord (its
            -- hit, or why it has none) and the distinct contact planes at the
            -- last admission, all of them when the support limit refused.
            restRouteRefusal = state.guideController and state.guideController.lastRouteRefusal or nil,
            restSupportCount = state.guideController and state.guideController.lastSupportCount or nil,
            -- How many support witnesses the sleeping rope has (R2.3).
            restSupportWitnesses = state.guideController and state.guideController.restSupports
                and #state.guideController.restSupports or 0,
            -- A copy of the sleeping rope's drawn route.
            sleepingRoute = state.sleep and assert(discovery.copyPoints(state.sleep.points)) or nil,
            -- The sleeping rope's three ages (R2.5) and its audit (R3.4).
            sleepPoseAge = state.sleep and math.max(0, simulationTime() - state.sleep.since) or nil,
            sleepProofAge = state.sleep and math.max(0, simulationTime() - state.sleep.provenAt) or nil,
            sleepSampleAge = state.sleep and math.max(0, simulationTime() - state.sleep.sampledAt) or nil,
            sleepCounter = state.sleepCounter,
            sleepWatchedObjects = state.sleep and state.sleep.watched or nil,
            sleepWakePending = state.pendingWake ~= nil,
            lastWakeReason = state.lastWake and state.lastWake.reason or nil,
            lastWakeObject = state.lastWake and state.lastWake.object ~= nil and tostring(state.lastWake.object) or nil,
            lastWakeAsleepFor = state.lastWake and state.lastWake.asleepFor or nil,
            maximumSampleClearanceQueries = physics.MAX_SAMPLE_SIMPLIFICATION_QUERIES
                + (state.contactMode == "collision_only" and 4 or 2) * (constants.MAX_POINT_COUNT - 1),
            maximumSleepingQueriesPerUpdate = RopeGuides.sleepAllowed(state.contactMode) and state.sleepEnabled
                and physics.ROPE_REST_QUERY_BUDGET or 0,
            bendStaticFriction = physics.BEND_STATIC_FRICTION,
            bendDynamicFriction = physics.BEND_DYNAMIC_FRICTION,
            maximumBendReleaseQueriesPerSecond =
                physics.MAX_BEND_PINS * 3
                    / physics.BEND_RELEASE_INTERVAL,
            lastBendRejectionReason = state.lastBendRejectionReason,
            lastBendReleaseReason = state.lastBendReleaseReason,
            lastBendCandidateIndex = state.lastBendCandidate
                and state.lastBendCandidate.particleIndex or nil,
            lastBendCandidatePosition = state.lastBendCandidate and {
                x = state.lastBendCandidate.pinPosition.x,
                y = state.lastBendCandidate.pinPosition.y,
                z = state.lastBendCandidate.pinPosition.z,
            } or nil,
            lastBendCandidateNormal = state.lastBendCandidate and {
                x = state.lastBendCandidate.normal.x,
                y = state.lastBendCandidate.normal.y,
                z = state.lastBendCandidate.normal.z,
            } or nil,
            lastBendCandidateTangent = state.lastBendCandidate and {
                x = state.lastBendCandidate.tangent.x,
                y = state.lastBendCandidate.tangent.y,
                z = state.lastBendCandidate.tangent.z,
            } or nil,
            maximumBendPins = physics.MAX_BEND_PINS,
            bendReleaseInterval = physics.BEND_RELEASE_INTERVAL,
            bendReleaseClearChecks =
                physics.BEND_RELEASE_CLEAR_CHECKS,
            bendReinsertCooldown = physics.BEND_REINSERT_COOLDOWN,
            lastContactActivityAt = contact_activity
                and contact_activity.at or nil,
            lastContactActivityAge = contact_activity_age,
            lastContactActivitySubsteps = contact_activity
                and contact_activity.substeps or nil,
            lastContactActivityPlanes = contact_activity
                and contact_activity.activeCollisionContactPlanes or nil,
            lastContactActivityCollisionHits = contact_activity
                and contact_activity.collisionHits or nil,
            lastContactActivityMaxCollisionProjection = contact_activity
                and contact_activity.maxCollisionProjection or nil,
            lastContactActivityCachedProjections = contact_activity
                and contact_activity.cachedCollisionProjections or nil,
            lastContactActivityConstraintApplications = contact_activity
                and contact_activity.contactConstraintApplications or nil,
            lastContactActivityMaxRestriction = contact_activity
                and contact_activity.maxContactConstraintRestriction or nil,
            lastContactActivityPredictiveApplications = contact_activity
                and contact_activity.predictiveContactConstraintApplications
                or nil,
            lastContactActivityMaxPredictiveDistance = contact_activity
                and contact_activity.maxPredictiveContactDistance or nil,
            lastContactActivityLinkDampingApplications = contact_activity
                and contact_activity.contactLinkDampingApplications or nil,
            lastContactActivityMaxLinkDamping = contact_activity
                and contact_activity.maxContactLinkDamping or nil,
            lastContactActivityLinkHits = contact_activity
                and contact_activity.linkCollisionHits or nil,
            lastContactActivityMaxLinkProjection = contact_activity
                and contact_activity.maxLinkCollisionProjection or nil,
            lastContactActivityReconciliationIterations = contact_activity
                and contact_activity.collisionReconciliationIterations or nil,
        }
        -- The sleeping audit's freshness (R3.4): its tasks, the oldest task's
        -- age, the overdue count, one cycle's cost, the most a frame spent.
        local audit = state.guideController and state.guideController:auditStatus(simulationTime())
        if audit then
            result.auditTasks, result.auditOldestAge, result.auditOverdue = audit.tasks, audit.oldestAge, audit.overdue
            result.auditCycleCost, result.auditMaximumFrameCost = audit.cycleCost, audit.maximumFrameCost
        end
        for key, value in pairs(mounted.interface.status()) do result[key] = value end
        for key, value in pairs(state.diagnostics) do
            result[key] = value
        end
        if state.chain ~= nil then
            local solver = state.chain:diagnostics()
            result.guideMigrations = solver.guideMigrations
            result.guideFrictionApplications = solver.guideFrictionApplications
            result.totalGuideMaterialTravel = solver.totalGuideMaterialTravel
            result.maxGuideMaterialTravel = solver.maxGuideMaterialTravel
            result.guides = state.chain:guides()
            result.collisionTests = solver.collisionTests
            result.totalCollisionTests = solver.totalCollisionTests
            result.collisionHits = solver.collisionHits
            result.totalCollisionHits = solver.totalCollisionHits
            result.collisionBudgetExhaustedSteps =
                solver.collisionBudgetExhaustedSteps
            result.totalCollisionBudgetExhaustedSteps =
                solver.totalCollisionBudgetExhaustedSteps
            result.lastMaxCollisionProjection =
                solver.lastMaxCollisionProjection
            result.maxCollisionProjection = solver.maxCollisionProjection
            result.linkCollisionTests = solver.linkCollisionTests
            result.totalLinkCollisionTests =
                solver.totalLinkCollisionTests
            result.linkCollisionHits = solver.linkCollisionHits
            result.totalLinkCollisionHits = solver.totalLinkCollisionHits
            result.linkCollisionBudgetExhaustedSteps =
                solver.linkCollisionBudgetExhaustedSteps
            result.totalLinkCollisionBudgetExhaustedSteps =
                solver.totalLinkCollisionBudgetExhaustedSteps
            result.lastMaxLinkCollisionProjection =
                solver.lastMaxLinkCollisionProjection
            result.maxLinkCollisionProjection =
                solver.maxLinkCollisionProjection
            result.cachedCollisionProjections =
                solver.cachedCollisionProjections
            result.totalCachedCollisionProjections =
                solver.totalCachedCollisionProjections
            result.lastMaxCachedCollisionProjection =
                solver.lastMaxCachedCollisionProjection
            result.maxCachedCollisionProjection =
                solver.maxCachedCollisionProjection
            result.contactConstraintApplications =
                solver.contactConstraintApplications
            result.totalContactConstraintApplications =
                solver.totalContactConstraintApplications
            result.lastMaxContactConstraintRestriction =
                solver.lastMaxContactConstraintRestriction
            result.maxContactConstraintRestriction =
                solver.maxContactConstraintRestriction
            result.predictiveContactConstraintApplications =
                solver.predictiveContactConstraintApplications
            result.totalPredictiveContactConstraintApplications =
                solver.totalPredictiveContactConstraintApplications
            result.lastMaxPredictiveContactDistance =
                solver.lastMaxPredictiveContactDistance
            result.maxPredictiveContactDistance =
                solver.maxPredictiveContactDistance
            result.contactDampingApplications =
                solver.contactDampingApplications
            result.totalContactDampingApplications =
                solver.totalContactDampingApplications
            result.lastMaxContactDamping = solver.lastMaxContactDamping
            result.maxContactDamping = solver.maxContactDamping
            result.contactLinkDampingApplications =
                solver.contactLinkDampingApplications
            result.totalContactLinkDampingApplications =
                solver.totalContactLinkDampingApplications
            result.lastMaxContactLinkDamping =
                solver.lastMaxContactLinkDamping
            result.maxContactLinkDamping =
                solver.maxContactLinkDamping
            result.linkContactClamps = solver.linkContactClamps
            result.activeCollisionContacts = solver.activeCollisionContacts
            result.activeCollisionContactPlanes =
                solver.activeCollisionContactPlanes
            result.collisionReconciliationIterations =
                solver.collisionReconciliationIterations
            result.lastSolverError = solver.lastError
        end
        return result
    end,
}

for name, callback in pairs(mounted.interface) do
    if name ~= "status" then interface[name] = callback end
end

return {
    interfaceName = constants.PLAYER_INTERFACE,
    interface = interface,
    engineHandlers = {
        onFrame = onFrame,
        onUpdate = onUpdate,
        onActive = onActive,
        onInactive = onInactive,
        onTeleported = mounted.onTeleported,
        onSave = mounted.onSave,
        onLoad = onLoad,
    },
    eventHandlers = {
        [constants.DESCRIPTOR_EVENT] = acceptDescriptor,
        [constants.WAKE_EVENT] = acceptWake,
        [constants.MOUNT_RESULT_EVENT] = mounted.acceptMountResult,
        [constants.CLIMB_PROGRESS_RESULT_EVENT] =
            mounted.acceptClimbProgressResult,
        [constants.MOVEMENT_REJECTED_EVENT] = mounted.acceptMovementRejection,
        [constants.MANTLE_RESULT_EVENT] = mounted.acceptMantleResult,
        [constants.ARROW_CHOICE_EVENT] = mounted.onArrowChoice,
        -- Sent by OpenMW's UI script; this handler never stops it.
        UiModeChanged = mounted.onUiModeChanged,
    },
}
