---@omw-context global
local errors = require("scripts.RopeArrow.shared.errors").new()

-- GLOBAL owns authoritative anchor descriptors, validates untrusted PLAYER
-- samples, and publishes one selected visual rope through BeamFX.

local async = require("openmw.async")
local core = require("openmw.core")
local I = require("openmw.interfaces")
local storage = require("openmw.storage")
local types = require("openmw.types")
local util = require("openmw.util")
local world = require("openmw.world")

local activeArea = require("scripts.RopeArrow.shared.activeArea")
local configuration = require("scripts.RopeArrow.shared.configuration")
local constants = require("scripts.RopeArrow.shared.constants")
local climbing = require("scripts.RopeArrow.shared.climbing")
local contracts = require("scripts.RopeArrow.shared.contracts")
local discovery = require("scripts.RopeArrow.shared.discovery")
local mantle = require("scripts.RopeArrow.shared.mantle")
local physics = require("scripts.RopeArrow.shared.ropePhysics")
local ropePresence = require("scripts.RopeArrow.shared.ropePresence")
local RopeLog = require("scripts.RopeArrow.shared.ropeLog")
local visualPublication = require("scripts.RopeArrow.shared.visualPublication")
local anchorProvider = require("scripts.ArrowStick.anchorProvider")

local Performance = require("scripts.RopeArrow.shared.performance")
local captures = {
    update = Performance.new(core.getRealTime),
    sample = Performance.new(core.getRealTime, "sample"),
    progress = Performance.new(core.getRealTime, "progress"),
}
local function measured(scope, handler)
    local capture = captures[scope]
    return function(payload)
        if not capture.enabled then return handler(payload) end
        capture:beginFrame(0)
        handler(payload)
        capture:endFrame({})
    end
end

local PRODUCER_ID = "ropearrow.visuals"
-- D2's rule: the BeamFX API minor the visuals need. 1.11 brought the rope's
-- surface (F16), 1.12 its shading (F17, Rope Arrow #41).
local BEAMFX_API_MINOR = 12
-- Current values judge new mounts. An accepted climb keeps the speeds recorded
-- in its authority, and the mount result gives PLAYER those same speeds for the
-- whole attachment. Of the choices, GLOBAL reads only arrowActivation. The
-- rope's appearance (F17) applies at once: the next accepted sample publishes
-- it, on a still rope as well.
local settingsSections = configuration.openSections(storage)
local settings, choices, _, appearance = configuration.readSections(settingsSections)

-- F17 (the F17 proposal's section 6, O3): the two numbers shape only the
-- fixed light, so the menu disables them while Lighting is not Fixed.
local function updateAppearanceArguments()
    for _, update in ipairs(configuration.appearanceArguments(appearance)) do
        I.Settings.updateRendererArgument(update.groupKey, update.settingKey, update.argument)
    end
end
updateAppearanceArguments()

for group_key, section in pairs(settingsSections) do
    section:subscribe(async:callback(function()
        local values, new_choices, _, new_appearance = configuration.readSections(settingsSections)
        configuration.copyInto(settings, values)
        configuration.copyInto(choices, new_choices)
        configuration.copyInto(appearance, new_appearance)
        if group_key == configuration.APPEARANCE_GROUP then
            updateAppearanceArguments()
        end
    end))
end

local function climbLimits()
    return { climbSpeed = settings.climbSpeed, descentSpeed = settings.descentSpeed,
        mantleRopeGap = settings.mantleRopeGap, mantleReach = settings.mantleReach }
end

-- A mount result's copy of an authority's limits.
local function limitsCopy(limits)
    return { climbSpeed = limits.climbSpeed, descentSpeed = limits.descentSpeed,
        mantleRopeGap = limits.mantleRopeGap, mantleReach = limits.mantleReach }
end

local registration = {
    attempted = false,
    registered = false,
    error = nil,
}
local descriptors = {}
local descriptorOrder = {}
-- After a load, the first onUpdate audits every restored anchor (design 5.2):
-- the world is restored by then.
local anchorAuditPending = false
-- The re-attachment window (design 8.4): opened by that first onUpdate when a
-- selection survived the load; closed after GLOBAL_REATTACH_WINDOW, by one
-- accepted re-attachment, or by any accepted mount.
local reattachWindowOpenedAt = nil
local visual = {
    selectedRopeId = nil,
    -- The selected rope's knot, its liveness (design 10.2), and whether its
    -- descriptor still waits to be sent to PLAYER.
    knot = nil,
    ropeLive = false,
    descriptorDeliveryPending = false,
    producer = nil,
    providerEpoch = nil,
    published = false,
    beamGeneration = nil,
    -- F17: a copy of the shading the published segments carry (false for an
    -- unlit rope), never the appearance table updated in place; nil while
    -- nothing is published. A differing appearance replaces a still rope.
    publishedShading = nil,
    pendingSample = nil,
    latestSample = nil,
    latestAccepted = nil,
    lastGeneration = nil,
    lastSequence = 0,
    rateTokens = constants.SAMPLE_EVENT_BURST,
    lastRateAt = nil,
    lastCorrectionGeneration = nil,
    lastCorrectionSequence = 0,
    climbAuthority = nil,
    -- Step 7 (mantle design section 6): while a mantle runs, its accepted
    -- start, with the ordinary authority set aside. climbAuthority is nil
    -- meanwhile, so progress reports and corrections are refused.
    mantleMode = nil,
}
-- What the log has said about the selected rope (B28, #49).
local ropeLog = RopeLog.new()
-- F15 (#28, PROPOSAL R2.7, R3.4, R3.7): the selected rope's sleep, from
-- PLAYER's notice: its identity and its wake box. Runtime state, never saved;
-- cleared by a wake, its cancel, a new rope, inactivity and a load.
local sleepRegistration = nil
local diagnostics = {
    received = 0,
    accepted = 0,
    rejected = 0,
    duplicates = 0,
    descriptorEventsSent = 0,
    descriptorSendFailures = 0,
    sampleEventsReceived = 0,
    sampleEventsAccepted = 0,
    malformedSamples = 0,
    wrongSourceSamples = 0,
    wrongSpaceSamples = 0,
    unknownRopeSamples = 0,
    notLiveSamples = 0,
    ropeLivenessExits = 0,
    droppedRopes = 0,
    restoredRopes = 0,
    malformedSavedRopes = 0,
    reattachRequestsReceived = 0,
    reattachRequestsAccepted = 0,
    reattachRequestsRejected = 0,
    staleSamples = 0,
    rateLimitedSamples = 0,
    coalescedSamples = 0,
    publishedUpdates = 0,
    geometryPublications = 0,
    unchangedPoseRenewals = 0,
    renewalFailures = 0,
    removedVisuals = 0,
    producerReacquisitions = 0,
    publicationFailures = 0,
    correctionEventsReceived = 0,
    correctionEventsAccepted = 0,
    correctionEventsRejected = 0,
    malformedCorrections = 0,
    staleCorrections = 0,
    correctionTargetMismatches = 0,
    correctionTeleportFailures = 0,
    mountResultsSent = 0,
    mountResultsQueued = 0,
    mountResultFailures = 0,
    climbCorrectionsAccepted = 0,
    climbCorrectionsRejected = 0,
    climbProgressEventsReceived = 0,
    climbProgressEventsAccepted = 0,
    climbProgressEventsRejected = 0,
    climbProgressResultsQueued = 0,
    climbProgressResultsSent = 0,
    climbProgressResultFailures = 0,
    dismountCorrectionsAccepted = 0,
    dismountCorrectionsRejected = 0,
    climbAuthorityMismatches = 0,
    movementRejectionsSent = 0,
    movementRejectionsUnanswered = 0,
    forcedRejections = 0,
    climbSpeedRejections = 0,
    orbitSpeedRejections = 0,
    clearanceSpeedRejections = 0,
    mantleRequestsReceived = 0,
    mantlesAccepted = 0,
    mantlesRejected = 0,
    mantleCancels = 0,
    mantleFinishesAccepted = 0,
    mantleAbortsAccepted = 0,
    mantleReleases = 0,
    mantleExpiries = 0,
}

local function bump(name)
    local value = diagnostics[name] or 0
    diagnostics[name] = math.min(
        anchorProvider.MAX_SAFE_INTEGER,
        value + 1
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

local function validObject(object)
    if object == nil then
        return false
    end
    -- Removed references can still resolve until engine cleanup completes.
    return object:isValid() == true and object.count ~= 0
end

local function objectIsInstance(type_api, object)
    if type_api == nil or object == nil then
        return false
    end
    return type_api.objectIsInstance(object) == true
end

local function anchorPresent(descriptor)
    local present, absence = ropePresence.anchorPresent(descriptor, types.Weapon)
    if not present then
        diagnostics.lastAnchorAbsence = absence
    end
    return present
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
        RopeLog.line("could not register the rope arrow with Arrow Stick in GLOBAL (%s); its shots make no rope.",
            registration.error)
        return
    end
    registration.registered = true
    registration.error = nil
end

local function currentContext()
    local player = world.players[1]
    if player == nil
        or not validObject(player)
        or not objectIsInstance(types.Player, player)
    then
        return nil
    end
    local position = anchorProvider.plainVector(player.position)
    local space_key = anchorProvider.spaceKeyForCell(player.cell)
    if position == nil or space_key == nil then
        return nil
    end
    return {
        player = player,
        position = position,
        spaceKey = space_key,
    }
end

local function selectedDescriptor()
    return visual.selectedRopeId ~= nil
        and descriptors[visual.selectedRopeId] or nil
end

local function beamId(rope_id)
    return "rope_" .. rope_id
end

local function removeVisual(reason)
    if visual.published then
        visual.lastRemovalReason = reason
        visual.lastRemovalAt = simulationTime()
    end
    if visual.producer ~= nil and visual.published
        and visual.selectedRopeId ~= nil
    then
        local ok, result, err = errors:attempt("global.removeVisual",
            visual.producer.remove,
            visual.producer,
            beamId(visual.selectedRopeId),
            reason
        )
        if ok and result ~= nil then
            bump("removedVisuals")
        elseif err == "stale_producer" or err == "provider_reset" then
            visual.producer = nil
        end
    end
    visual.published = false
    visual.beamGeneration = nil
    visual.publishedShading = nil
end

local function resetSampleState()
    sleepRegistration = nil
    visual.pendingSample = nil
    visual.latestSample = nil
    visual.latestAccepted = nil
    visual.lastGeneration = nil
    visual.lastSequence = 0
    visual.rateTokens = constants.SAMPLE_EVENT_BURST
    visual.lastRateAt = nil
    visual.lastCorrectionGeneration = nil
    visual.lastCorrectionSequence = 0
    visual.climbAuthority = nil
    visual.mantleMode = nil
end

local function sendDescriptor(player, descriptor)
    local ok = errors:attempt("global.sendDescriptor", function()
        player:sendEvent(constants.DESCRIPTOR_EVENT, descriptor)
    end)
    if ok then
        bump("descriptorEventsSent")
        RopeLog.line("sent rope %s to PLAYER.", descriptor.ropeId)
    else
        bump("descriptorSendFailures")
        RopeLog.line("could not send rope %s to PLAYER (%s); it is not delivered again.", descriptor.ropeId,
            errors:snapshot().message)
    end
end

-- A rope that is not live is logged once per reason, and again once it is.
local function logLiveness(context, descriptor, live, reason, reach, radius)
    if live then
        if ropeLog:succeeded("range") > 0 then
            RopeLog.line("rope %s is live.", descriptor.ropeId)
        end
        return
    end
    ropeLog:failed("range", reason, "rope %s is not live: %s.", descriptor.ropeId,
        activeArea.notLiveText(reason, reach, radius, context and context.spaceKey, descriptor.spaceKey))
end

-- Judged from the player's actual position before any anchor or geometry
-- state, by every request handler and by publication (design 10.2). Leaving
-- range clears the samples and the movement authority.
local function refreshLiveness(context, descriptor)
    local live, reason, reach, radius = false, nil, nil, nil
    if context ~= nil and descriptor ~= nil then
        live, reason, reach, radius = activeArea.ropeLive(visual.ropeLive, context.position, context.spaceKey,
            descriptor.spaceKey, visual.knot)
        live = live == true
    end
    if visual.ropeLive and not live then
        removeVisual("ropearrow_not_live")
        resetSampleState()
        bump("ropeLivenessExits")
    end
    if descriptor ~= nil then
        logLiveness(context, descriptor, live, reason, reach, radius)
    end
    visual.ropeLive = live
    return live
end

-- The selected descriptor goes to PLAYER once, when the rope is live and its
-- anchor present.
local function deliverDescriptor(context)
    local descriptor = selectedDescriptor()
    if not visual.descriptorDeliveryPending or descriptor == nil
        or not refreshLiveness(context, descriptor) or not anchorPresent(descriptor)
    then
        return
    end
    visual.descriptorDeliveryPending = false
    -- A restored descriptor has no owner: the mod serves the current player.
    descriptor.owner = context.player
    sendDescriptor(context.player, descriptor)
end

local function selectDescriptor(context, descriptor)
    if visual.selectedRopeId ~= descriptor.ropeId then
        removeVisual("ropearrow_anchor_replaced")
        resetSampleState()
        visual.selectedRopeId = descriptor.ropeId
        visual.knot = physics.ropeAttachmentPosition(descriptor.anchorPosition,
            descriptor.shotDirection)
        visual.ropeLive = false
        ropeLog:begin(descriptor.ropeId)
    end
    visual.descriptorDeliveryPending = true
    deliverDescriptor(context)
end

-- The selected rope's anchor is gone (design 10.1): its visual, descriptor and
-- selection go once, here. The arrow itself is left alone.
local function dropSelectedRope()
    local rope_id = assert(visual.selectedRopeId, "dropping a rope needs a selection")
    removeVisual("ropearrow_anchor_gone")
    resetSampleState()
    descriptors[rope_id] = nil
    for index = #descriptorOrder, 1, -1 do
        if descriptorOrder[index] == rope_id then
            table.remove(descriptorOrder, index)
        end
    end
    visual.selectedRopeId = nil
    visual.knot = nil
    visual.ropeLive = false
    visual.descriptorDeliveryPending = false
    ropeLog:begin(nil)
    bump("droppedRopes")
end

-- The shot's token, for the log, from a payload not yet validated.
local function shotName(payload)
    local token = type(payload) == "table" and rawget(payload, "shotToken") or nil
    return type(token) == "string" and token or "(no token)"
end

local function rejectAnchor(payload, reason)
    bump("rejected")
    RopeLog.line("refused shot %s: %s.", shotName(payload), reason)
end

local function anchorPlaced(payload)
    bump("received")
    if not registration.registered then
        rejectAnchor(payload, string.format("the rope arrow is not registered with Arrow Stick (%s)",
            tostring(registration.error)))
        return
    end
    local context = currentContext()
    if context == nil then
        rejectAnchor(payload, "the player is not available")
        return
    end
    local now = simulationTime()
    local anchor, anchor_err = contracts.validateAnchorPlacement(payload, {
        expectedSource = context.player,
        expectedRecordId = constants.ROPE_ARROW_RECORD_ID,
        currentSpaceKey = context.spaceKey,
        now = now,
        validateItem = function(item)
            return validObject(item)
                and objectIsInstance(types.Weapon, item)
                and anchorProvider.normalizedRecordId(item.recordId)
                    == constants.ROPE_ARROW_RECORD_ID
        end,
    })
    if anchor == nil then
        rejectAnchor(payload, "its anchor event is refused: " .. tostring(anchor_err))
        return
    end
    if descriptors[anchor.shotToken] ~= nil then
        bump("duplicates")
        RopeLog.line("ignored shot %s: it already has a rope.", anchor.shotToken)
        return
    end
    local descriptor, descriptor_err = contracts.descriptorFromAnchor(anchor, 1, {
        ropeLength = settings.ropeLength,
        expectedSource = context.player,
        expectedRecordId = constants.ROPE_ARROW_RECORD_ID,
        currentSpaceKey = context.spaceKey,
        now = now,
        validateItem = function(item)
            return item == anchor.item and validObject(item)
        end,
    })
    if descriptor == nil then
        rejectAnchor(payload, "its rope is refused: " .. tostring(descriptor_err))
        return
    end

    descriptors[descriptor.ropeId] = descriptor
    descriptorOrder[#descriptorOrder + 1] = descriptor.ropeId
    bump("accepted")
    RopeLog.line("accepted shot %s as a rope: %s at %s, %.0f long, %s%s.", descriptor.ropeId,
        descriptor.hitCategory, RopeLog.point(descriptor.anchorPosition), descriptor.ropeLength,
        descriptor.firingPosition and "fired from " .. RopeLog.point(descriptor.firingPosition)
            or "fired from an unknown position",
        visual.selectedRopeId ~= nil and "; it replaces rope " .. visual.selectedRopeId or "")
    if #descriptorOrder > constants.MAX_DEPLOYED_ROPES then
        local oldest_id = descriptorOrder[1]
        local oldest = descriptors[oldest_id]
        if oldest ~= nil and validObject(oldest.anchor) then
            oldest.anchor:remove()
        end
        table.remove(descriptorOrder, 1)
        descriptors[oldest_id] = nil
        RopeLog.line("removed the oldest rope, %s, and its arrow: at most %d ropes are kept.", oldest_id,
            constants.MAX_DEPLOYED_ROPES)
    end
    selectDescriptor(context, descriptor)
end

-- Design 6.6, the anchor contract. Another mod that has planted something
-- (Hookshot's dart) asks for a rope from that point. The request carries the
-- anchor's shape: position, normal, the direction it came from, the surface,
-- and where it was fired from. It costs one rope arrow from the player's
-- inventory, which becomes the anchor item, placed and oriented as Arrow
-- Stick places a shot, so every rule for a rope (records, saves, pick-up,
-- re-attachment) is the one a shot already follows. The answer goes back to
-- the requesting player as LEAVE_ROPE_RESULT_EVENT { ok, reason, ropeId }.
local leaveRopeCount = 0
local pendingLeaves = {}   -- token -> { arrow, source, answer }

local function leaveRope(data)
    local context = currentContext()
    local source = type(data) == "table" and data.source or nil
    local function answer(ok, reason, rope_id)
        if source ~= nil and validObject(source) then
            source:sendEvent(constants.LEAVE_ROPE_RESULT_EVENT, { ok = ok, reason = reason, ropeId = rope_id })
        end
        if not ok then
            bump("leftRopesRefused")
            RopeLog.line("refused a left rope: %s.", tostring(reason))
        end
    end
    if context == nil or source ~= context.player then
        answer(false, "wrong_source")
        return
    end
    local position = anchorProvider.plainVector(data.position)
    local normal = anchorProvider.plainVector(data.normal)
    local direction = anchorProvider.plainVector(data.direction)
    local firing = data.firingPosition ~= nil and anchorProvider.plainVector(data.firingPosition) or nil
    if position == nil or normal == nil or direction == nil
        or (data.firingPosition ~= nil and firing == nil)
    then
        answer(false, "malformed")
        return
    end
    local category = data.hitCategory
    if category ~= "terrain" and category ~= "static" then
        answer(false, "unsupported_surface")
        return
    end
    local inventory = types.Actor.inventory(context.player)
    local stack = inventory:find(constants.ROPE_ARROW_RECORD_ID)
    if stack == nil or stack.count < 1 then
        answer(false, "no_rope_arrow")
        return
    end
    -- Oriented as Arrow Stick orients a stuck shot: yaw, then pitch, along
    -- the direction it came from (camera.createRotation(x, 0, z)).
    local length = math.sqrt(direction.x ^ 2 + direction.y ^ 2 + direction.z ^ 2)
    if length < 1e-6 then
        answer(false, "malformed")
        return
    end
    local dx, dy, dz = direction.x / length, direction.y / length, direction.z / length
    local rotation = util.transform.rotateZ(math.atan2(dx, dy))
        * util.transform.rotateX(-math.asin(math.max(-1, math.min(1, dz))))
    local arrow = world.createObject(constants.ROPE_ARROW_RECORD_ID)
    arrow:teleport(context.player.cell, util.vector3(position.x, position.y, position.z), rotation)
    stack:remove(1)
    leaveRopeCount = leaveRopeCount + 1
    local token = string.format("left.%d.%d", math.floor(simulationTime() * 1000), leaveRopeCount)
    -- Delivered as Arrow Stick delivers a shot: an event, a frame later, once
    -- the new arrow's teleport has placed it (until then it is not a valid
    -- weapon in the world, and the anchor is refused as invalid_item).
    pendingLeaves[token] = { arrow = arrow, source = source, answer = answer }
    core.sendGlobalEvent(constants.ANCHOR_EVENT, {
        schemaVersion = anchorProvider.ANCHOR_SCHEMA_VERSION,
        shotToken = token,
        source = context.player,
        item = arrow,
        recordId = constants.ROPE_ARROW_RECORD_ID,
        position = position,
        normal = normal,
        direction = { x = dx, y = dy, z = dz },
        firingPosition = firing,
        proposedSpaceKey = context.spaceKey,
        hitCategory = category,
        estimatedFlightTime = 0,
        placedAt = simulationTime(),
    })
end

-- The anchor event: a shot's, or a left rope's coming back round. A left
-- rope that was refused returns its arrow to the inventory.
local function anchorEvent(payload)
    anchorPlaced(payload)
    local token = type(payload) == "table" and rawget(payload, "shotToken") or nil
    local pending = token ~= nil and pendingLeaves[token] or nil
    if pending == nil then return end
    pendingLeaves[token] = nil
    if descriptors[token] == nil then
        local context = currentContext()
        if validObject(pending.arrow) then pending.arrow:remove() end
        if context ~= nil then
            world.createObject(constants.ROPE_ARROW_RECORD_ID, 1):moveInto(types.Actor.inventory(context.player))
        end
        pending.answer(false, "refused")
        return
    end
    bump("leftRopes")
    RopeLog.line("left rope %s for another mod's anchor.", token)
    pending.answer(true, nil, token)
end

local function consumeRateToken(now)
    if visual.lastRateAt == nil then
        visual.lastRateAt = now
    else
        local elapsed = math.max(0, now - visual.lastRateAt)
        visual.rateTokens = math.min(
            constants.SAMPLE_EVENT_BURST,
            visual.rateTokens
                + elapsed * constants.MAX_SAMPLE_EVENT_RATE
        )
        visual.lastRateAt = now
    end
    if visual.rateTokens < 1 then
        return false
    end
    visual.rateTokens = visual.rateTokens - 1
    return true
end

local function rejectSample(err)
    if err == "wrong_source" then
        bump("wrongSourceSamples")
    elseif err == "wrong_space" then
        bump("wrongSpaceSamples")
    elseif err == "unknown_rope" then
        bump("unknownRopeSamples")
    elseif err == "not_live" then
        bump("notLiveSamples")
    elseif err == "stale" or err == "stale_generation"
        or err == "stale_sequence"
    then
        bump("staleSamples")
    else
        bump("malformedSamples")
    end
    -- Logged until the rope is first drawn; afterwards the counters keep them.
    local descriptor = selectedDescriptor()
    if descriptor ~= nil and not ropeLog:happened("drawn") then
        ropeLog:failed("sample", err, "refused a sample while rope %s is selected: %s.", descriptor.ropeId,
            tostring(err))
    end
end

-- PLAYER's sleep notice: registered only for the selected, live rope in its
-- own space and in the solver generation of the samples GLOBAL accepts, so
-- a notice from before a load (no sample yet) or for an older rope is
-- dropped. A newer notice replaces an older one.
local function onRopeSleep(payload)
    bump("sleepNoticesReceived")
    local context, descriptor = currentContext(), selectedDescriptor()
    local notice = context ~= nil and contracts.validateSleepNotice(payload,
        { expectedSource = context.player, currentSpaceKey = context.spaceKey }) or nil
    if notice == nil or descriptor == nil or notice.ropeId ~= descriptor.ropeId
        or notice.proposedSpaceKey ~= descriptor.spaceKey or not visual.ropeLive
        or notice.solverGeneration ~= visual.lastGeneration
    then
        bump("sleepNoticesRefused")
        return
    end
    sleepRegistration = notice
    bump("sleepNoticesAccepted")
end

-- A cancel clears only the exact sleep it names: a stale one never clears a
-- newer registration.
local function onRopeSleepCancel(payload)
    local cancel = contracts.validateSleepCancel(payload, {})
    if cancel == nil or sleepRegistration == nil or not contracts.sameSleep(cancel, sleepRegistration) then
        bump("sleepCancelsIgnored")
        return
    end
    sleepRegistration = nil
    bump("sleepCancels")
end

-- GLOBAL only says that something may have changed the rope; PLAYER checks
-- and wakes it. The registration ends here, so a cell load's burst does no
-- further work.
local function wakeSleepingRope(reason, object)
    local registration = assert(sleepRegistration)
    sleepRegistration = nil
    registration.source:sendEvent(constants.WAKE_EVENT, { schemaVersion = constants.SLEEP_SCHEMA_VERSION,
        source = registration.source, ropeId = registration.ropeId,
        solverGeneration = registration.solverGeneration, proposedSpaceKey = registration.proposedSpaceKey,
        sleepCounter = registration.sleepCounter, session = registration.session, reason = reason,
        object = type(object.recordId) == "string" and object.recordId or nil })
    bump("sleepWakesSent")
end

-- Whether an object in the sleeping rope's space has a world box
-- (getBoundingBox: the rendered bound, an engine traversal) that meets the
-- wake box. An empty, invalid or non-finite box counts as meeting it.
local function inWakeBox(object)
    local registration = sleepRegistration
    if registration == nil or anchorProvider.spaceKeyForCell(object.cell) ~= registration.proposedSpaceKey then
        return false
    end
    bump("sleepBoxChecks")
    local bounds = object:getBoundingBox()
    local centre, half, box = bounds and bounds.center, bounds and bounds.halfSize, registration.box
    for _, axis in ipairs({ "x", "y", "z" }) do
        local c, s = centre and centre[axis], half and half[axis]
        if not finiteNumber(c) or not finiteNumber(s) or s < 0 then return true end
        if c + s < box.min[axis] or c - s > box.max[axis] then return false end
    end
    return true
end

-- An object entering the scene near a sleeping rope (R2.7): placed, dropped,
-- enabled, moved in from an inactive cell, a cell loaded. Actors and items
-- that can be carried never move the rope (O5); a Light that cannot be
-- carried is a fixed part of the world. A levelled-creature list has no mesh
-- and spawns an actor (F15 live test 1).
local function onObjectActive(object)
    if sleepRegistration == nil or objectIsInstance(types.Actor, object)
        or objectIsInstance(types.LevelledCreature, object)
        or objectIsInstance(types.Item, object) and types.Item.isCarriable(object)
    then
        return
    end
    if inWakeBox(object) then wakeSleepingRope("object_entered", object) end
end

-- A door, an activator or a container used in the box: an attempt, not
-- proof that anything moved.
local function onActivate(object)
    if sleepRegistration == nil or not (objectIsInstance(types.Door, object)
        or objectIsInstance(types.Activator, object) or objectIsInstance(types.Container, object))
    then
        return
    end
    if inWakeBox(object) then wakeSleepingRope("object_used", object) end
end

local function onSample(payload)
    bump("sampleEventsReceived")
    local context = currentContext()
    local descriptor = selectedDescriptor()
    if context == nil or descriptor == nil then
        rejectSample("unknown_rope")
        return
    end
    if not refreshLiveness(context, descriptor) then
        rejectSample("not_live")
        return
    end
    local now = simulationTime()
    local attachment_position = physics.ropeAttachmentPosition(
        descriptor.anchorPosition,
        descriptor.shotDirection
    )
    if attachment_position == nil then
        rejectSample("malformed")
        return
    end
    local sample, err = contracts.validateSample(payload, {
        expectedSource = context.player,
        expectedRopeId = descriptor.ropeId,
        currentSpaceKey = context.spaceKey,
        anchorPosition = attachment_position,
        lastGeneration = visual.lastGeneration,
        lastSequence = visual.lastSequence,
        now = now,
    })
    if sample == nil then
        rejectSample(err)
        return
    end
    if not consumeRateToken(now) then
        bump("rateLimitedSamples")
        return
    end
    visual.lastGeneration = sample.solverGeneration
    visual.lastSequence = sample.sequence
    if visual.pendingSample ~= nil then
        bump("coalescedSamples")
    end
    visual.pendingSample = {
        source = sample.source,
        ropeId = sample.ropeId,
        solverGeneration = sample.solverGeneration,
        sequence = sample.sequence,
        proposedSpaceKey = sample.proposedSpaceKey,
        sampledAt = sample.sampledAt,
        points = sample.points,
        receivedAt = now,
    }
    visual.latestAccepted = visual.pendingSample
    bump("sampleEventsAccepted")
end

local movementRequest = {}
local function rememberMovementRequest(kind, payload)
    local function number(key)
        local value=type(payload)=="table" and rawget(payload,key)
        return finiteNumber(value) and math.abs(value)<=constants.MAX_SAFE_INTEGER and value or nil
    end
    movementRequest={kind=kind, sequence=number("sequence"),
        generation=number("climbGeneration"), requestedAt=number("requestedAt")}
end

local function rememberMovementRejection(err, detail)
    diagnostics.lastMovementRejectionReason = err
    diagnostics.lastMovementRejectionDetail = detail
    diagnostics.lastMovementRejectionAt = simulationTime()
    diagnostics.lastMovementRejectionKind = movementRequest.kind
    diagnostics.lastMovementRejectionSequence = movementRequest.sequence
    diagnostics.lastMovementRejectionGeneration = movementRequest.generation
    diagnostics.lastMovementRejectionRequestedAt = movementRequest.requestedAt
end

-- Movement needs the selected rope live and published and a fresh accepted
-- sample in the player's space. Every failure is the code `stale_sample`; the
-- returned name says which check failed. Liveness covers the rope's space.
local function movementStateFailure(context, descriptor, sample, now)
    if context == nil then return "no_player" end
    if descriptor == nil then return "no_descriptor" end
    if not refreshLiveness(context, descriptor) then return "not_live" end
    if sample == nil then return "no_sample" end
    if not visual.published then return "unpublished" end
    if not anchorPresent(descriptor) then return "invalid_anchor" end
    if sample.ropeId ~= descriptor.ropeId then return "sample_rope" end
    if sample.proposedSpaceKey ~= context.spaceKey then return "sample_space" end
    if now - sample.sampledAt > constants.SAMPLE_TTL then return "sample_expired" end
    return nil
end

-- A reply goes only to the current player, and only for a request whose
-- identity header validated; anything else is recorded, never answered.
local function movementReply(context, payload, event)
    if context == nil then
        return nil
    end
    local header = contracts.validateMovementHeader(payload, {
        expectedSource = context.player,
        event = event,
    })
    return header and { player = context.player, header = header } or nil
end

-- Live-check aid (forceNextRejection): one request of the chosen kind is
-- rejected with the chosen reason before it is judged.
local forcedRejection = nil
local function takeForcedRejection(reply)
    if forcedRejection == nil or reply == nil
        or reply.header.request ~= forcedRejection.request
    then
        return nil
    end
    local reason = forcedRejection.reason
    forcedRejection = nil
    bump("forcedRejections")
    return reason
end

-- The payload repeats values GLOBAL already validated, so a failure to build or
-- send it is a programming error and is not caught (Cod3x error policy).
local function replyToRejection(reply, err, detail)
    if reply == nil or not validObject(reply.player) then
        diagnostics.lastMovementRejectionReplied = false
        bump("movementRejectionsUnanswered")
        return
    end
    local header = reply.header
    local rejection, rejection_err = contracts.validateMovementRejection({
        schemaVersion = constants.MOVEMENT_REJECTION_SCHEMA_VERSION,
        ropeId = header.ropeId,
        climbGeneration = header.climbGeneration,
        sequence = header.sequence,
        request = header.request,
        reason = err,
        detail = detail,
    })
    if rejection == nil then
        error(string.format("RopeArrow: cannot reply to %s rejection %s (%s): %s",
            header.request, tostring(err), tostring(detail), tostring(rejection_err)))
    end
    reply.player:sendEvent(constants.MOVEMENT_REJECTED_EVENT, rejection)
    diagnostics.lastMovementRejectionReplied = true
    bump("movementRejectionsSent")
end

local function rejectCorrection(reply, err, detail)
    rememberMovementRejection(err, detail)
    bump("correctionEventsRejected")
    if err == "stale" or err == "stale_generation"
        or err == "stale_sequence" or err == "stale_sample"
    then
        bump("staleCorrections")
    elseif err == "wrong_target" then
        bump("correctionTargetMismatches")
    else
        bump("malformedCorrections")
    end
    replyToRejection(reply, err, detail)
end

local function rejectMovementCorrection(reply, reason, err)
    if reason == "climb" or reason == "clearance" then
        bump("climbCorrectionsRejected")
    elseif reason == "dismount" then
        bump("dismountCorrectionsRejected")
    end
    if err == "wrong_authority" or err == "wrong_position" then
        bump("climbAuthorityMismatches")
    elseif err == "speed" then
        bump("climbSpeedRejections")
    elseif err == "orbit_speed" then
        bump("orbitSpeedRejections")
    end
    rejectCorrection(reply, err)
end

-- limits are the speeds recorded in the new authority; PLAYER climbs by them.
local function queueMountResult(player, correction, limits)
    local result = contracts.validateMountResult({
        schemaVersion = constants.MOUNT_RESULT_SCHEMA_VERSION,
        ropeId = correction.ropeId,
        climbGeneration = correction.climbGeneration,
        sequence = correction.sequence,
        accepted = true,
        targetPosition = correction.targetPosition,
        limits = limitsCopy(limits),
    }, {
        expectedRopeId = correction.ropeId,
        climbGeneration = correction.climbGeneration,
        sequence = correction.sequence,
        targetPosition = correction.targetPosition,
    })
    if result == nil then
        bump("mountResultFailures")
        return false
    end
    local queued = errors:attempt("global.queueMountResult", function()
        async:newUnsavableSimulationTimer(0, function()
            if not validObject(player) then
                bump("mountResultFailures")
                return
            end
            local sent = errors:attempt("global.queueMountResult", function()
                player:sendEvent(constants.MOUNT_RESULT_EVENT, result)
            end)
            if not sent then
                bump("mountResultFailures")
                return
            end
            bump("mountResultsSent")
        end)
    end)
    if not queued then
        bump("mountResultFailures")
        return false
    end
    bump("mountResultsQueued")
    return true
end

local function queueClimbProgressResult(player, progress)
    local result = contracts.validateClimbProgressResult({
        schemaVersion = constants.MOUNT_RESULT_SCHEMA_VERSION,
        ropeId = progress.ropeId,
        climbGeneration = progress.climbGeneration,
        sequence = progress.sequence,
        accepted = true,
        targetPosition = progress.targetPosition,
    }, {
        expectedRopeId = progress.ropeId,
        climbGeneration = progress.climbGeneration,
        sequence = progress.sequence,
        targetPosition = progress.targetPosition,
    })
    if result == nil then
        bump("climbProgressResultFailures")
        return false
    end
    -- This acknowledgement does not wait for an engine action. A timer here
    -- adds another event batch while the player continues moving.
    local sent = validObject(player) and errors:attempt("global.queueClimbProgressResult",
        player.sendEvent, player, constants.CLIMB_PROGRESS_RESULT_EVENT, result
    )
    if not sent then
        bump("climbProgressResultFailures")
        return false
    end
    bump("climbProgressResultsQueued")
    bump("climbProgressResultsSent")
    return true
end

local function rejectClimbProgress(reply, err, detail)
    rememberMovementRejection(err, detail)
    bump("climbProgressEventsRejected")
    if err == "wrong_authority" or err == "wrong_position" then
        bump("climbAuthorityMismatches")
    elseif err == "speed" then
        bump("climbSpeedRejections")
    elseif err == "orbit_speed" then
        bump("orbitSpeedRejections")
    end
    replyToRejection(reply, err, detail)
end

local function onClimbProgress(payload)
    rememberMovementRequest("progress",payload)
    bump("climbProgressEventsReceived")
    local context = currentContext()
    local reply = movementReply(context, payload, "progress")
    local forced = takeForcedRejection(reply)
    if forced ~= nil then
        rejectClimbProgress(reply, forced)
        return
    end
    local descriptor = selectedDescriptor()
    local sample = visual.latestAccepted
    local now = simulationTime()
    local state_failure = movementStateFailure(context, descriptor, sample, now)
    if state_failure ~= nil then
        rejectClimbProgress(reply, "stale_sample", state_failure)
        return
    end
    assert(context ~= nil and descriptor ~= nil and sample ~= nil) -- movementStateFailure checked them.
    local progress, progress_err = contracts.validateCorrection(payload, {
        expectedSource = context.player,
        expectedRopeId = descriptor.ropeId,
        currentSpaceKey = context.spaceKey,
        playerPosition = context.position,
        sampleGeneration = sample.solverGeneration,
        sampleSequence = sample.sequence,
        lastGeneration = visual.lastCorrectionGeneration,
        lastSequence = visual.lastCorrectionSequence,
        now = now,
    })
    if progress == nil or progress.reason ~= "climb" then
        local err = progress_err or "malformed"
        rejectClimbProgress(reply, err, err == "stale_sample" and "sample_identity" or nil)
        return
    end
    local authority = visual.climbAuthority
    if authority == nil
        or authority.ropeId ~= progress.ropeId
        or authority.climbGeneration ~= progress.climbGeneration
    then
        rejectClimbProgress(reply, "wrong_authority")
        return
    end
    local elapsed = progress.requestedAt - authority.lastAcceptedAt
    -- Both inverse searches retain their distinct authority checks, sharing only
    -- this handler's validated geometry. Nothing is cached across sample events.
    local geometry, geometry_err = climbing.preparePath(sample.points)
    if geometry == nil then
        rejectClimbProgress(reply, geometry_err)
        return
    end
    local candidate, candidate_err = climbing.findOrbitTargetArclength(
        geometry,
        progress.targetPosition,
        authority.preferredOutward,
        climbing.recoveryPolicy(authority.arclength, authority.preferredOutward,
            elapsed, progress.bodyOffset, authority.limits)
    )
    if candidate == nil then
        rejectClimbProgress(reply, candidate_err)
        return
    end
    local receipt_elapsed = math.min(constants.CLIMB_MAX_AUTHORITY_ELAPSED,
        math.max(0, now-progress.requestedAt) + constants.CLIMB_MAX_ENGINE_FRAME_DT)
    if not climbing.progressPositionAllowed(geometry, context.position,
        candidate, receipt_elapsed, authority.limits) then
        rejectClimbProgress(reply, "wrong_position")
        return
    end
    if not climbing.bodyOffsetAllowed(authority.bodyOffset, progress.bodyOffset, elapsed) then
        bump("clearanceSpeedRejections")
        rejectClimbProgress(reply, "clearance_speed")
        return
    end
    if not climbing.arclengthAllowed(
        authority.arclength,
        candidate.arclength,
        elapsed,
        authority.limits
    ) then
        rejectClimbProgress(reply, "speed")
        return
    end
    if not climbing.orbitAllowed(
        authority.preferredOutward,
        candidate.outward,
        elapsed
    ) then
        rejectClimbProgress(reply, "orbit_speed")
        return
    end
    visual.lastCorrectionGeneration = progress.climbGeneration
    visual.lastCorrectionSequence = progress.sequence
    visual.climbAuthority = {
        ropeId = authority.ropeId,
        climbGeneration = authority.climbGeneration,
        arclength = candidate.arclength,
        preferredOutward = discovery.copyPoint(candidate.outward),
        targetPosition = discovery.copyPoint(candidate.targetPosition),
        lastAcceptedAt = progress.requestedAt,
        bodyOffset = candidate.bodyOffset,
        limits = authority.limits,
    }
    bump("climbProgressEventsAccepted")
    queueClimbProgressResult(context.player, progress)
end

-- Re-attach refusals go to openmw.log for live diagnosis; a transient refusal
-- repeats every retry, so only a change of reason is printed.
local lastReattachRefusal = nil

local function rejectReattach(reply, err, detail)
    rememberMovementRejection(err, detail)
    bump("reattachRequestsRejected")
    local refusal = tostring(err) .. " " .. tostring(detail)
    if refusal ~= lastReattachRefusal then
        lastReattachRefusal = refusal
        print("Rope Arrow: refused a re-attach request: " .. refusal .. ".")
    end
    replyToRejection(reply, err, detail)
end

-- RopeArrow_Reattach_v1 (design 8.4). PLAYER proposes the pose it was saved
-- at; GLOBAL checks it forward on the published route with the same smoothed
-- curve as climbing, admits the player within REATTACH_ADMISSION_DISTANCE of
-- it, and commits exactly that pose with no teleport. The reply is the mount
-- result, echoing the requested target.
local function onReattach(payload)
    rememberMovementRequest("reattach", payload)
    bump("reattachRequestsReceived")
    local context = currentContext()
    local reply = movementReply(context, payload, "reattach")
    local forced = takeForcedRejection(reply)
    if forced ~= nil then
        rejectReattach(reply, forced)
        return
    end
    local descriptor = selectedDescriptor()
    local sample = visual.latestAccepted
    local now = simulationTime()
    local state_failure = movementStateFailure(context, descriptor, sample, now)
    if state_failure ~= nil then
        rejectReattach(reply, "stale_sample", state_failure)
        return
    end
    assert(context ~= nil and descriptor ~= nil and sample ~= nil) -- movementStateFailure checked them.
    local request, request_err = contracts.validateReattachRequest(payload, {
        expectedSource = context.player,
        expectedRopeId = descriptor.ropeId,
        currentSpaceKey = context.spaceKey,
        sampleGeneration = sample.solverGeneration,
        sampleSequence = sample.sequence,
        lastGeneration = visual.lastCorrectionGeneration,
        lastSequence = visual.lastCorrectionSequence,
        now = now,
    })
    if request == nil then
        rejectReattach(reply, request_err, request_err == "stale_sample" and "sample_identity" or nil)
        return
    end
    if reattachWindowOpenedAt == nil or now - reattachWindowOpenedAt > constants.GLOBAL_REATTACH_WINDOW
        or visual.climbAuthority ~= nil or visual.mantleMode ~= nil
    then
        rejectReattach(reply, "wrong_authority")
        return
    end
    -- The policy must be named: the array form silently uses the default offset.
    local expected, expected_err = climbing.orbitTargetAt(sample.points, request.arclength,
        request.outward, { bodyOffset = request.bodyOffset })
    if expected == nil then
        rejectReattach(reply, expected_err or "degenerate_rope")
        return
    end
    if request.arclength > expected.totalLength then
        rejectReattach(reply, "malformed_arclength")
        return
    end
    if discovery.distance(expected.targetPosition, request.targetPosition)
        > constants.MOUNT_GEOMETRY_TOLERANCE
    then
        rejectReattach(reply, "wrong_target")
        return
    end
    if discovery.distance(context.position, request.targetPosition)
        > constants.REATTACH_ADMISSION_DISTANCE
    then
        rejectReattach(reply, "too_far")
        return
    end
    local limits = climbLimits()
    visual.lastCorrectionGeneration = request.climbGeneration
    visual.lastCorrectionSequence = request.sequence
    visual.climbAuthority = {
        ropeId = request.ropeId,
        climbGeneration = request.climbGeneration,
        arclength = request.arclength,
        preferredOutward = discovery.copyPoint(request.outward),
        targetPosition = discovery.copyPoint(request.targetPosition),
        lastAcceptedAt = request.requestedAt,
        bodyOffset = request.bodyOffset,
        limits = limits,
    }
    reattachWindowOpenedAt = nil
    lastReattachRefusal = nil
    bump("reattachRequestsAccepted")
    print("Rope Arrow: accepted re-attaching to " .. request.ropeId .. ".")
    -- Built from values validated above: a failure is a programming error.
    local result = assert(contracts.validateMountResult({
        schemaVersion = constants.MOUNT_RESULT_SCHEMA_VERSION,
        ropeId = request.ropeId,
        climbGeneration = request.climbGeneration,
        sequence = request.sequence,
        accepted = true,
        targetPosition = request.targetPosition,
        limits = limitsCopy(limits),
    }, {
        expectedRopeId = request.ropeId,
        climbGeneration = request.climbGeneration,
        sequence = request.sequence,
        targetPosition = request.targetPosition,
    }))
    context.player:sendEvent(constants.MOUNT_RESULT_EVENT, result)
    bump("mountResultsSent")
end

local function rejectMantle(reply, err, detail)
    rememberMovementRejection(err, detail)
    bump("mantlesRejected")
    print("Rope Arrow: refused a mantle request: " .. tostring(err) .. " " .. tostring(detail) .. ".")
    replyToRejection(reply, err, detail)
end

-- At expiry the mode and its authority are cleared together: the player may
-- have moved, so no ordinary authority is restored (mantle design section 6).
local function expireMantle(now)
    local mode = visual.mantleMode
    if mode ~= nil and now > mode.expiresAt then
        visual.mantleMode = nil
        visual.climbAuthority = nil
        bump("mantleExpiries")
        print("Rope Arrow: the mantle for " .. mode.ropeId .. " expired.")
    end
end

-- Built from values validated in the handler: a failure is a programming error.
local function sendMantleResult(player, request, outcome)
    local result = assert(contracts.validateMantleResult({
        schemaVersion = constants.MANTLE_RESULT_SCHEMA_VERSION,
        ropeId = request.ropeId,
        climbGeneration = request.climbGeneration,
        sequence = request.sequence,
        outcome = outcome,
    }))
    player:sendEvent(constants.MANTLE_RESULT_EVENT, result)
end

-- A finish or an abort commits an ordinary authority at exactly the named
-- pose, with the attachment's own limits, and answers with the mount result.
local function commitMantlePose(context, request, limits)
    visual.climbAuthority = {
        ropeId = request.ropeId,
        climbGeneration = request.climbGeneration,
        arclength = request.arclength,
        preferredOutward = discovery.copyPoint(request.outward),
        targetPosition = discovery.copyPoint(request.targetPosition),
        lastAcceptedAt = request.requestedAt,
        bodyOffset = request.bodyOffset,
        limits = limits,
    }
    visual.mantleMode = nil
    local result = assert(contracts.validateMountResult({
        schemaVersion = constants.MOUNT_RESULT_SCHEMA_VERSION,
        ropeId = request.ropeId,
        climbGeneration = request.climbGeneration,
        sequence = request.sequence,
        accepted = true,
        targetPosition = request.targetPosition,
        limits = limitsCopy(limits),
    }, {
        expectedRopeId = request.ropeId,
        climbGeneration = request.climbGeneration,
        sequence = request.sequence,
        targetPosition = request.targetPosition,
    }))
    context.player:sendEvent(constants.MOUNT_RESULT_EVENT, result)
    bump("mountResultsSent")
end

-- RopeArrow_Mantle_v1 (mantle design section 6). GLOBAL casts no rays: it
-- checks identity and authority, and the plan's geometry against the
-- published rope with the same shared function PLAYER planned with. It never
-- teleports. Neither side changes authority alone: a start enters the mode, a
-- cancel restores what the mode set aside, a finish or an abort commits a
-- pose, a release or the expiry clears it.
local function onMantle(payload)
    rememberMovementRequest("mantle", payload)
    bump("mantleRequestsReceived")
    local context = currentContext()
    local reply = movementReply(context, payload, "mantle")
    local forced = takeForcedRejection(reply)
    if forced ~= nil then
        rejectMantle(reply, forced)
        return
    end
    local now = simulationTime()
    expireMantle(now)
    local descriptor = selectedDescriptor()
    local sample = visual.latestAccepted
    local kind = reply and rawget(payload, "kind")
    -- A cancel and a release only give authority back; they need no fresh
    -- sample, and must still be answered after the rope moved on.
    local state_failure = movementStateFailure(context, descriptor, sample, now)
    if state_failure ~= nil and (kind ~= "cancel" and kind ~= "released"
        or context == nil or descriptor == nil)
    then
        rejectMantle(reply, "stale_sample", state_failure)
        return
    end
    assert(context ~= nil and descriptor ~= nil)
    local request, request_err = contracts.validateMantleRequest(payload, {
        expectedSource = context.player,
        expectedRopeId = descriptor.ropeId,
        currentSpaceKey = context.spaceKey,
        sampleGeneration = sample and sample.solverGeneration,
        sampleSequence = sample and sample.sequence,
        lastGeneration = visual.lastCorrectionGeneration,
        lastSequence = visual.lastCorrectionSequence,
        now = now,
    })
    if request == nil then
        rejectMantle(reply, request_err, request_err == "stale_sample" and "sample_identity" or nil)
        return
    end
    local mode = visual.mantleMode
    if mode ~= nil and mode.climbGeneration ~= request.climbGeneration then
        mode = nil
    end
    if request.kind == "released" then
        visual.lastCorrectionGeneration = request.climbGeneration
        visual.lastCorrectionSequence = request.sequence
        local authority = visual.climbAuthority
        if mode ~= nil then visual.mantleMode = nil end
        if authority ~= nil and authority.climbGeneration == request.climbGeneration then
            visual.climbAuthority = nil
        end
        bump("mantleReleases")
        return
    end
    if request.kind == "cancel" then
        visual.lastCorrectionGeneration = request.climbGeneration
        visual.lastCorrectionSequence = request.sequence
        if mode ~= nil and mode.startSequence == request.cancelsSequence then
            -- The player has not moved: the authority it held is exact again.
            visual.climbAuthority = mode.kept
            visual.mantleMode = nil
            bump("mantleCancels")
        end
        sendMantleResult(context.player, request, "cancelled")
        return
    end
    assert(sample ~= nil) -- movementStateFailure checked it.
    if request.kind == "start" then
        local authority = visual.climbAuthority
        if visual.mantleMode ~= nil or authority == nil or authority.ropeId ~= request.ropeId
            or authority.climbGeneration ~= request.climbGeneration
        then
            rejectMantle(reply, "wrong_authority")
            return
        end
        local plan = request.plan
        if not discovery.targetMatches(context.position, authority.targetPosition,
                constants.CLIMB_AUTHORITY_POSITION_TOLERANCE)
            or discovery.distance(context.position, plan.feetPosition) > constants.MOUNT_PLAYER_LATENCY_TOLERANCE
        then
            rejectMantle(reply, "too_far")
            return
        end
        if plan.finish == "rope" then
            -- The policy must be named: the array form silently uses the default offset.
            local pose = climbing.orbitTargetAt(sample.points, request.arclength, request.outward,
                { bodyOffset = request.bodyOffset })
            if pose == nil or request.arclength > pose.totalLength
                or math.abs(pose.targetPosition.z - plan.risePosition.z) > constants.MANTLE_ROUTE_TOLERANCE
            then
                rejectMantle(reply, "wrong_target")
                return
            end
            plan.finishPosition = pose.targetPosition
        end
        local ok, err = mantle.checkPlan(plan, { points = sample.points, gripArclength = authority.arclength,
            ropeGap = authority.limits.mantleRopeGap, reach = authority.limits.mantleReach,
            climbSpeed = authority.limits.climbSpeed })
        if not ok then
            rejectMantle(reply, err)
            return
        end
        local _, _, expiry = mantle.durations(mantle.routeLength(plan), plan)
        visual.lastCorrectionGeneration = request.climbGeneration
        visual.lastCorrectionSequence = request.sequence
        visual.mantleMode = {
            ropeId = request.ropeId,
            climbGeneration = request.climbGeneration,
            startSequence = request.sequence,
            requestedAt = request.requestedAt,
            expiresAt = request.requestedAt + expiry,
            plan = plan,
            finishPose = plan.finish == "rope" and { arclength = request.arclength,
                outward = request.outward, bodyOffset = request.bodyOffset } or nil,
            kept = authority,
        }
        visual.climbAuthority = nil
        bump("mantlesAccepted")
        print(string.format("Rope Arrow: accepted a mantle on %s (%s finish, %.1f units, %.1f s allowed).",
            request.ropeId, plan.finish, mantle.routeLength(plan), expiry))
        sendMantleResult(context.player, request, "accepted")
        return
    end
    -- A finish or an abort.
    if mode == nil then
        rejectMantle(reply, "wrong_authority")
        return
    end
    local pose = climbing.orbitTargetAt(sample.points, request.arclength, request.outward,
        { bodyOffset = request.bodyOffset })
    if pose == nil or request.arclength > pose.totalLength
        or discovery.distance(pose.targetPosition, request.targetPosition) > constants.MOUNT_GEOMETRY_TOLERANCE
    then
        rejectMantle(reply, "wrong_target")
        return
    end
    if request.kind == "finish" then
        local planned = mode.finishPose
        if planned == nil or math.abs(planned.arclength - request.arclength) > 1e-6
            or math.abs(planned.bodyOffset - request.bodyOffset) > 1e-6
            or math.abs(planned.outward.x - request.outward.x) > 1e-6
            or math.abs(planned.outward.y - request.outward.y) > 1e-6
        then
            rejectMantle(reply, "wrong_target")
            return
        end
    else
        local total = mantle.ropeLength(sample.points)
        local low, high = mantle.localInterval(total or 0, mode.kept.arclength)
        if total == nil or request.arclength < low or request.arclength > high then
            rejectMantle(reply, "wrong_target")
            return
        end
    end
    if discovery.distance(context.position, request.targetPosition) > constants.REATTACH_ADMISSION_DISTANCE then
        rejectMantle(reply, "too_far")
        return
    end
    visual.lastCorrectionGeneration = request.climbGeneration
    visual.lastCorrectionSequence = request.sequence
    bump(request.kind == "finish" and "mantleFinishesAccepted" or "mantleAbortsAccepted")
    print(string.format("Rope Arrow: accepted the mantle's %s on %s at arclength %.1f.", request.kind,
        request.ropeId, request.arclength))
    commitMantlePose(context, request, mode.kept.limits)
end

local function onCorrection(payload)
    rememberMovementRequest("correction",payload)
    bump("correctionEventsReceived")
    local context = currentContext()
    local reply = movementReply(context, payload, "correction")
    local forced = takeForcedRejection(reply)
    if forced ~= nil then
        rejectCorrection(reply, forced)
        return
    end
    local descriptor = selectedDescriptor()
    local sample = visual.latestAccepted
    local now = simulationTime()
    local state_failure = movementStateFailure(context, descriptor, sample, now)
    if state_failure ~= nil then
        rejectCorrection(reply, "stale_sample", state_failure)
        return
    end
    assert(context ~= nil and descriptor ~= nil and sample ~= nil) -- movementStateFailure checked them.
    local correction, correction_err = contracts.validateCorrection(
        payload,
        {
            expectedSource = context.player,
            expectedRopeId = descriptor.ropeId,
            currentSpaceKey = context.spaceKey,
            playerPosition = context.position,
            sampleGeneration = sample.solverGeneration,
            sampleSequence = sample.sequence,
            lastGeneration = visual.lastCorrectionGeneration,
            lastSequence = visual.lastCorrectionSequence,
            now = now,
        }
    )
    if correction == nil then
        rejectCorrection(reply, correction_err,
            correction_err == "stale_sample" and "sample_identity" or nil)
        return
    end
    local target = correction.targetPosition
    local next_authority = nil
    if correction.reason == "mount" then
        local candidate, candidate_err = discovery.recoverMount(
            sample.points,
            target,
            context.position,
            {
                grabRadius = settings.grabRadius,
                bodyOffset = correction.bodyOffset,
            }
        )
        if candidate == nil then
            rejectCorrection(reply, candidate_err)
            return
        end
        next_authority = {
            ropeId = correction.ropeId,
            climbGeneration = correction.climbGeneration,
            arclength = candidate.arclength,
            preferredOutward = discovery.copyPoint(candidate.outward),
            targetPosition = discovery.copyPoint(target),
            lastAcceptedAt = correction.requestedAt,
            bodyOffset = candidate.bodyOffset,
            limits = climbLimits(),
        }
    else
        local authority = visual.climbAuthority
        if authority == nil
            or authority.ropeId ~= correction.ropeId
            or authority.climbGeneration ~= correction.climbGeneration
        then
            rejectMovementCorrection(reply, correction.reason, "wrong_authority")
            return
        end
        if not discovery.targetMatches(
            context.position,
            authority.targetPosition,
            constants.CLIMB_AUTHORITY_POSITION_TOLERANCE
        ) then
            rejectMovementCorrection(reply, correction.reason, "wrong_position")
            return
        end
        if correction.reason == "climb" or correction.reason == "clearance" then
            local elapsed = correction.requestedAt - authority.lastAcceptedAt
            local candidate, candidate_err =
                climbing.findOrbitTargetArclength(
                sample.points,
                target,
                authority.preferredOutward,
                climbing.recoveryPolicy(authority.arclength, authority.preferredOutward,
                    elapsed, correction.bodyOffset, authority.limits)
            )
            if candidate == nil then
                rejectMovementCorrection(reply, "climb", candidate_err)
                return
            end
            local radius_allowed = climbing.bodyOffsetAllowed(authority.bodyOffset, correction.bodyOffset, elapsed)
            if correction.reason == "clearance" then
                radius_allowed = climbing.clearanceBodyOffsetAllowed(authority.bodyOffset, correction.bodyOffset)
            end
            if not radius_allowed then
                bump("clearanceSpeedRejections")
                rejectMovementCorrection(reply, "climb", "clearance_speed")
                return
            end
            if not climbing.arclengthAllowed(
                authority.arclength,
                candidate.arclength,
                elapsed,
                authority.limits
            ) then
                rejectMovementCorrection(reply, "climb", "speed")
                return
            end
            if not climbing.orbitAllowed(
                authority.preferredOutward,
                candidate.outward,
                elapsed
            ) then
                rejectMovementCorrection(reply, "climb", "orbit_speed")
                return
            end
            next_authority = {
                ropeId = authority.ropeId,
                climbGeneration = authority.climbGeneration,
                arclength = candidate.arclength,
                preferredOutward = discovery.copyPoint(candidate.outward),
                targetPosition = discovery.copyPoint(target),
                lastAcceptedAt = correction.requestedAt,
                bodyOffset = candidate.bodyOffset,
                limits = authority.limits,
            }
        elseif correction.reason == "dismount" then
            if authority.arclength
                    > constants.TOP_DISMOUNT_TRIGGER_DISTANCE
                or not climbing.matchesTopLanding(
                    descriptor.anchorPosition,
                    descriptor.anchorNormal,
                    authority.preferredOutward,
                    target
                )
            then
                rejectMovementCorrection(reply, "dismount", "wrong_target")
                return
            end
        else
            rejectCorrection(reply, "malformed")
            return
        end
    end

    local teleported = errors:attempt("global.onCorrection", function()
        context.player:teleport(
            context.player.cell,
            util.vector3(target.x, target.y, target.z)
        )
    end)
    if not teleported then
        bump("correctionTeleportFailures")
        if correction.reason == "mount" then
            rejectCorrection(reply, "teleport_failed")
        else
            rejectMovementCorrection(reply, correction.reason, "teleport_failed")
        end
        return
    end
    visual.lastCorrectionGeneration = correction.climbGeneration
    visual.lastCorrectionSequence = correction.sequence
    visual.climbAuthority = next_authority
    bump("correctionEventsAccepted")
    if correction.reason == "mount" then
        -- A new grab ends any mantle mode the player left behind.
        visual.mantleMode = nil
        reattachWindowOpenedAt = nil
        queueMountResult(context.player, correction,
            assert(next_authority, "an accepted mount sets the new authority").limits)
    elseif correction.reason == "climb" or correction.reason == "clearance" then
        bump("climbCorrectionsAccepted")
    else
        bump("dismountCorrectionsAccepted")
    end
end

-- Why BeamFX cannot take the visuals, or nil when it can. An older or missing
-- BeamFX drew no rope without a word until the owner's choice (2026-10-14,
-- #41): the reason is logged once, and again only when it changes. Nothing is
-- then published, so movement is refused too (B12, #9).
local function beamfxRefusal(api)
    if api == nil then
        return "BeamFX is not loaded"
    end
    if api.apiMajor ~= 1 then
        return string.format("BeamFX API %s.%s is not the 1.x this Rope Arrow needs (1.%d or newer)",
            tostring(api.apiMajor), tostring(api.apiMinor), BEAMFX_API_MINOR)
    end
    if (tonumber(api.apiMinor) or -1) < BEAMFX_API_MINOR then
        return string.format("BeamFX API 1.%s is older than the 1.%d this Rope Arrow needs",
            tostring(api.apiMinor), BEAMFX_API_MINOR)
    end
    if type(api.providerEpoch) ~= "function" then
        return string.format("BeamFX API 1.%s has no providerEpoch", tostring(api.apiMinor))
    end
    return nil
end

local loggedBeamfxRefusal = nil

-- A provider without an epoch is not ready yet (it resets at every load), so
-- that refusal is not logged.
local function apiAndEpoch()
    local api = I.BeamFX
    local refusal = beamfxRefusal(api)
    if refusal ~= nil then
        if refusal ~= loggedBeamfxRefusal then
            loggedBeamfxRefusal = refusal
            print("Rope Arrow: " .. refusal .. "; the rope is not drawn and cannot be climbed.")
        end
        return nil
    end
    loggedBeamfxRefusal = nil
    assert(api ~= nil) -- beamfxRefusal checked it.
    local epoch = api.providerEpoch()
    if type(epoch) ~= "string" or epoch == "" then
        return nil
    end
    return api, epoch
end

local function acquireProducer(api, epoch)
    if visual.providerEpoch ~= epoch then
        visual.producer = nil
        visual.providerEpoch = epoch
        visual.published = false
        visual.beamGeneration = nil
        visual.publishedShading = nil
    end
    if visual.producer ~= nil then
        return true
    end
    local producer = api.registerProducer({
        id = PRODUCER_ID,
        displayName = "Rope Arrow",
        apiMajor = 1,
        apiMinor = BEAMFX_API_MINOR,
    })
    if producer == nil then
        bump("publicationFailures")
        return false
    end
    visual.producer = producer
    bump("producerReacquisitions")
    return true
end

local function freshCandidate(candidate, descriptor, context, now)
    if candidate == nil
        or candidate.ropeId ~= descriptor.ropeId
        or now - candidate.sampledAt > constants.SAMPLE_TTL
        or candidate.proposedSpaceKey ~= context.spaceKey
        or descriptor.spaceKey ~= context.spaceKey
    then
        return nil
    end
    return candidate
end

-- record: visual.publishedShading; shading: an effectiveShading result or nil.
local function sameShading(record, shading)
    if shading == nil or record == nil or record == false then
        return shading == nil and record == false
    end
    return record.shadingStrength == shading.shadingStrength
        and record.highlightWidth == shading.highlightWidth
        and record.sceneLight == shading.sceneLight
end

local function shadingRecord(shading)
    if shading == nil then
        return false
    end
    return { shadingStrength = shading.shadingStrength, highlightWidth = shading.highlightWidth,
        sceneLight = shading.sceneLight }
end

local function samePublishedPose(candidate, shading)
    local previous = visual.latestSample
    if not visual.published or not visual.beamGeneration or not previous
        or not sameShading(visual.publishedShading, shading)
        or previous.ropeId ~= candidate.ropeId
        or previous.proposedSpaceKey ~= candidate.proposedSpaceKey
        or previous.solverGeneration ~= candidate.solverGeneration
        or #previous.points ~= #candidate.points then return false end
    for index, point in ipairs(candidate.points) do
        local before = previous.points[index]
        if point.x ~= before.x or point.y ~= before.y or point.z ~= before.z then return false end
    end
    return true
end

local function publicationFailed(err)
    diagnostics.lastPublicationError = err
    if err == "stale_producer" or err == "provider_reset" then
        visual.producer = nil
        visual.published = false
        visual.beamGeneration = nil
        visual.publishedShading = nil
    elseif err == "beam_not_found" then
        visual.published = false
        visual.beamGeneration = nil
        visual.publishedShading = nil
    end
    bump("publicationFailures")
    return false, err
end

local function publish(candidate, context)
    local id = beamId(candidate.ropeId)
    local shading = visualPublication.effectiveShading(appearance)
    if samePublishedPose(candidate, shading) then
        local renewed, err = visual.producer:renew(id, constants.SAMPLE_LEASE_SECONDS)
        if renewed then
            visual.latestSample = candidate
            visual.beamGeneration = renewed.beamGeneration
            diagnostics.lastPublicationError = nil
            bump("unchangedPoseRenewals")
            bump("publishedUpdates") -- Successful freshness updates, including renewal.
            return true
        end
        bump("renewalFailures")
        publicationFailed(err)
        -- Missing visuals can be rebuilt once from this still-fresh candidate.
        -- Provider resets are reacquired by the next update, never in a loop.
        if err ~= "beam_not_found" then return false, err end
    end
    local segments = visualPublication.pointsToSegments(
        candidate.points,
        #candidate.points,
        shading
    )
    if segments == nil then
        bump("publicationFailures")
        return false, "invalid_segments"
    end
    local result, err
    if not visual.published then
        result, err = visual.producer:upsert(id, {
            spaceKey = context.spaceKey,
            lifecycle = {
                mode = "persistent",
                leaseSeconds = constants.SAMPLE_LEASE_SECONDS,
            },
            maxSegments = settings.linkCount,
            segments = segments,
        })
    else
        result, err = visual.producer:replaceSegments(id, segments)
    end
    if result == nil then
        return publicationFailed(err)
    end
    visual.published = true
    visual.beamGeneration = result.beamGeneration
    visual.publishedShading = shadingRecord(shading)
    visual.latestSample = candidate
    diagnostics.lastPublicationError = nil
    bump("geometryPublications")
    bump("publishedUpdates")
    return true
end

-- The first drawing of the selected rope is logged, and a drawing after a
-- logged refusal or loss.
local function logDrawn(descriptor, candidate)
    local refusals = ropeLog:succeeded("publication")
    local losses = ropeLog:succeeded("visual")
    if ropeLog:first("drawn") then
        RopeLog.line("drew rope %s (%d points)%s.", descriptor.ropeId, #candidate.points,
            refusals > 0 and string.format(", after %d refusals", refusals) or "")
    elseif refusals > 0 or losses > 0 then
        RopeLog.line("drew rope %s again.", descriptor.ropeId)
    end
end

-- The first onUpdate after a load: every restored rope whose anchor is not
-- present is dropped, the selected one with its visual (design 5.2, 10.1).
local function auditRestoredAnchors()
    anchorAuditPending = false
    for index = #descriptorOrder, 1, -1 do
        local rope_id = descriptorOrder[index]
        if not anchorPresent(descriptors[rope_id]) then
            print(string.format("Rope Arrow: dropped restored rope %s (arrow: %s).", rope_id,
                tostring(diagnostics.lastAnchorAbsence)))
            if rope_id == visual.selectedRopeId then
                dropSelectedRope()
            else
                descriptors[rope_id] = nil
                table.remove(descriptorOrder, index)
                bump("droppedRopes")
            end
        end
    end
    if visual.selectedRopeId ~= nil then
        reattachWindowOpenedAt = simulationTime()
    end
end

local function onUpdate()
    if anchorAuditPending then
        auditRestoredAnchors()
    end
    local now = simulationTime()
    expireMantle(now)
    local context = currentContext()
    local descriptor = selectedDescriptor()
    if descriptor ~= nil and not anchorPresent(descriptor) then
        RopeLog.line("dropped rope %s (arrow: %s).", descriptor.ropeId, tostring(diagnostics.lastAnchorAbsence))
        dropSelectedRope()
        descriptor = nil
    end
    if not refreshLiveness(context, descriptor) then
        removeVisual("ropearrow_context_inactive")
        visual.pendingSample = nil
        visual.latestSample = nil
        visual.latestAccepted = nil
        return
    end
    assert(context ~= nil and descriptor ~= nil) -- refreshLiveness checked them.
    deliverDescriptor(context)
    if visual.latestSample ~= nil
        and now - visual.latestSample.sampledAt > constants.SAMPLE_TTL
    then
        bump("sampleExpirations")
        ropeLog:failed("visual", "sample_expired", "rope %s is no longer drawn: no sample for %.2f s.",
            descriptor.ropeId, now - visual.latestSample.sampledAt)
        removeVisual("ropearrow_sample_expired")
        visual.latestSample = nil
    end
    if visual.pendingSample ~= nil
        and now - visual.pendingSample.sampledAt > constants.SAMPLE_TTL
    then
        visual.pendingSample = nil
        bump("staleSamples")
    end

    local api, epoch = apiAndEpoch()
    if api == nil then
        return
    end
    if visual.providerEpoch ~= epoch then
        visual.producer = nil
        visual.providerEpoch = epoch
        visual.published = false
        visual.beamGeneration = nil
        visual.publishedShading = nil
    end
    local candidate = visual.pendingSample
    if candidate == nil and not visual.published then
        candidate = visual.latestSample
    end
    candidate = freshCandidate(candidate, descriptor, context, now)
    if candidate == nil then
        return
    end
    if not acquireProducer(api, epoch) then
        ropeLog:failed("publication", "no_producer", "BeamFX did not draw rope %s: it registered no producer.",
            descriptor.ropeId)
        return
    end
    local published, publication_err = publish(candidate, context)
    if not published then
        ropeLog:failed("publication", publication_err, "BeamFX did not draw rope %s: %s.", descriptor.ropeId,
            tostring(publication_err))
        return
    end
    logDrawn(descriptor, candidate)
    if visual.pendingSample ~= nil
        and visual.pendingSample.sequence == candidate.sequence
        and visual.pendingSample.solverGeneration
            == candidate.solverGeneration
    then
        visual.pendingSample = nil
    end
end

-- Activate on the rope's own arrow with arrowActivation "ask" (owner decision
-- 2026-10-03): OpenMW's pick-up is held and PLAYER asks. Picking it up comes
-- back here and activates the arrow again, let through once.
local heldArrowActivation = nil
local arrowPickUpPermit = nil

local function onWeaponActivated(object, actor)
    if arrowPickUpPermit ~= nil and object == arrowPickUpPermit then
        arrowPickUpPermit = nil
        return
    end
    local descriptor = selectedDescriptor()
    if choices.arrowActivation ~= "ask" or descriptor == nil
        or object ~= descriptor.anchor or not objectIsInstance(types.Player, actor)
        or not visual.ropeLive or not anchorPresent(descriptor)
    then
        return
    end
    heldArrowActivation = { ropeId = descriptor.ropeId, generation = descriptor.generation }
    bump("heldArrowActivations")
    actor:sendEvent(constants.ARROW_CHOICE_EVENT,
        { ropeId = descriptor.ropeId, generation = descriptor.generation })
    -- Stops OpenMW's own pick-up (Activation interface).
    return false
end

local function onArrowPickUp(payload)
    local request = contracts.validateArrowChoice(payload)
    local held = heldArrowActivation
    heldArrowActivation = nil
    local descriptor = selectedDescriptor()
    local context = currentContext()
    if request == nil or held == nil or descriptor == nil or context == nil
        or request.ropeId ~= held.ropeId or request.generation ~= held.generation
        or descriptor.ropeId ~= held.ropeId or descriptor.generation ~= held.generation
        or not anchorPresent(descriptor)
    then
        bump("arrowPickUpsRefused")
        return
    end
    arrowPickUpPermit = descriptor.anchor
    descriptor.anchor:activateBy(context.player)
    bump("arrowPickUps")
end

I.Activation.addHandlerForType(types.Weapon, onWeaponActivated)

local function resetRuntime()
    for _, capture in pairs(captures) do capture:setEnabled(false) end
    removeVisual("ropearrow_runtime_reset")
    descriptors = {}
    descriptorOrder = {}
    visual.selectedRopeId = nil
    visual.knot = nil
    visual.ropeLive = false
    visual.descriptorDeliveryPending = false
    visual.producer = nil
    visual.providerEpoch = nil
    forcedRejection = nil
    heldArrowActivation = nil
    arrowPickUpPermit = nil
    anchorAuditPending = false
    reattachWindowOpenedAt = nil
    lastReattachRefusal = nil
    ropeLog:begin(nil)
    resetSampleState()
end

-- GLOBAL save schema 1 (design 5.2): the rope registry, oldest first, without
-- ropes whose anchor is gone, and the selection if its rope is saved. Samples,
-- the visual and the movement authority are runtime state. anchorPresent reads
-- an object only after isValid: an onSave that raises saves nothing.
local function onSave()
    local ropes, selected = {}, nil
    for _, rope_id in ipairs(descriptorOrder) do
        local descriptor = descriptors[rope_id]
        if anchorPresent(descriptor) then
            ropes[#ropes + 1] = contracts.savedRope(descriptor)
            if rope_id == visual.selectedRopeId then
                selected = rope_id
            end
        end
    end
    return {
        schemaVersion = constants.GLOBAL_SAVE_SCHEMA_VERSION,
        ropes = ropes,
        selectedRopeId = selected,
    }
end

local function ignoreSavedRope(where, reason)
    bump("malformedSavedRopes")
    print(string.format("Rope Arrow: ignoring saved rope %s (%s).", tostring(where), reason))
end

-- Each saved rope is checked on its own, by shape only; anchors are audited
-- in the first onUpdate. Saves from before step 10 have no data: no ropes.
local function onLoad(data)
    resetRuntime()
    anchorAuditPending = true
    if data == nil then
        return
    end
    if type(data) ~= "table" or rawget(data, "schemaVersion") ~= constants.GLOBAL_SAVE_SCHEMA_VERSION
        or type(rawget(data, "ropes")) ~= "table"
    then
        print(string.format("Rope Arrow: ignoring saved ropes with an unsupported schema (%s).",
            tostring(type(data) == "table" and rawget(data, "schemaVersion") or type(data))))
        return
    end
    for index, entry in ipairs(rawget(data, "ropes")) do
        local descriptor, err = contracts.validateSavedRope(entry)
        if descriptor == nil then
            ignoreSavedRope(index, err or "malformed")
        elseif descriptors[descriptor.ropeId] ~= nil then
            ignoreSavedRope(descriptor.ropeId, "duplicate")
        else
            descriptors[descriptor.ropeId] = descriptor
            descriptorOrder[#descriptorOrder + 1] = descriptor.ropeId
            bump("restoredRopes")
        end
    end
    while #descriptorOrder > constants.MAX_DEPLOYED_ROPES do
        local oldest = table.remove(descriptorOrder, 1)
        descriptors[oldest] = nil
        ignoreSavedRope(oldest, "over the rope limit")
    end
    local selected = rawget(data, "selectedRopeId")
    local descriptor = selected ~= nil and descriptors[selected] or nil
    if descriptor ~= nil then
        visual.selectedRopeId = selected
        visual.knot = physics.ropeAttachmentPosition(descriptor.anchorPosition,
            descriptor.shotDirection)
        visual.ropeLive = false
        visual.descriptorDeliveryPending = true
        ropeLog:begin(selected)
    end
    print(string.format("Rope Arrow: restored %d saved ropes; selected %s.", #descriptorOrder,
        tostring(visual.selectedRopeId)))
end

registerProjectile()

local interface = {
    lastError = function() return errors:snapshot() end,
    setProfilingEnabled = function(scope, enabled)
        if not captures[scope] then return nil, "invalid_profiling_scope" end
        return captures[scope]:setEnabled(enabled)
    end,
    performance = function(scope)
        if not captures[scope] then return nil, "invalid_profiling_scope" end
        return captures[scope]:snapshot()
    end,
    apiVersion = constants.CONTRACT_VERSION,
    milestone = constants.MILESTONE,
    anchorEventName = constants.ANCHOR_EVENT,
    leaveRopeEventName = constants.LEAVE_ROPE_EVENT,
    leaveRopeResultEventName = constants.LEAVE_ROPE_RESULT_EVENT,
    descriptorEventName = constants.DESCRIPTOR_EVENT,
    sampleEventName = constants.SAMPLE_EVENT,
    correctionEventName = constants.CORRECTION_EVENT,
    mountResultEventName = constants.MOUNT_RESULT_EVENT,
    climbProgressEventName = constants.CLIMB_PROGRESS_EVENT,
    climbProgressResultEventName = constants.CLIMB_PROGRESS_RESULT_EVENT,
    movementRejectedEventName = constants.MOVEMENT_REJECTED_EVENT,
    reattachEventName = constants.REATTACH_EVENT,
    mantleEventName = constants.MANTLE_EVENT,
    mantleResultEventName = constants.MANTLE_RESULT_EVENT,
    recordId = constants.ROPE_ARROW_RECORD_ID,
    rejectionTraceText = function()
        return string.format("reason=%s detail=%s kind=%s generation=%s sequence=%s at=%s requestedAt=%s replied=%s",
            tostring(diagnostics.lastMovementRejectionReason),tostring(diagnostics.lastMovementRejectionDetail),
            tostring(diagnostics.lastMovementRejectionKind),
            tostring(diagnostics.lastMovementRejectionGeneration),tostring(diagnostics.lastMovementRejectionSequence),
            tostring(diagnostics.lastMovementRejectionAt),tostring(diagnostics.lastMovementRejectionRequestedAt),
            tostring(diagnostics.lastMovementRejectionReplied))
    end,
    -- Live-check aid: the next request of this kind ("mount", "progress",
    -- "clearance", "dismount", "mantle") is rejected with this reason and answered as
    -- any rejection is. Session-only; a load clears it.
    forceNextRejection = function(request, reason)
        if contracts.rejectionClass(request, reason) == nil then
            return false, "unknown_request_or_reason"
        end
        forcedRejection = { request = request, reason = reason }
        return true
    end,
    status = function()
        local descriptor = selectedDescriptor()
        local attachment_position = descriptor
            and physics.ropeAttachmentPosition(
                descriptor.anchorPosition,
                descriptor.shotDirection
            ) or nil
        local result = {
            attempted = registration.attempted,
            registered = registration.registered,
            registrationError = registration.error,
            deployedAnchors = #descriptorOrder,
            selectedRopeId = visual.selectedRopeId,
            ropeLive = visual.ropeLive,
            descriptorDeliveryPending = visual.descriptorDeliveryPending,
            anchorAuditPending = anchorAuditPending,
            reattachWindowOpen = reattachWindowOpenedAt ~= nil
                and simulationTime() - reattachWindowOpenedAt <= constants.GLOBAL_REATTACH_WINDOW,
            published = visual.published,
            -- A copy, so a caller cannot change the record.
            publishedShading = visual.publishedShading and shadingRecord(visual.publishedShading)
                or visual.publishedShading,
            appearance = contracts.validateAppearance(appearance),
            providerEpoch = visual.providerEpoch,
            beamGeneration = visual.beamGeneration,
            pendingSample = visual.pendingSample ~= nil,
            latestSampleFresh = visual.latestSample ~= nil
                and simulationTime() - visual.latestSample.sampledAt <= constants.SAMPLE_TTL,
            latestSampleAge = visual.latestSample
                and math.max(0, simulationTime() - visual.latestSample.sampledAt) or nil,
            lastVisualRemovalReason = visual.lastRemovalReason,
            lastVisualRemovalAge = visual.lastRemovalAt
                and math.max(0, simulationTime() - visual.lastRemovalAt) or nil,
            lastSolverGeneration = visual.lastGeneration,
            lastSequence = visual.lastSequence,
            lastCorrectionGeneration = visual.lastCorrectionGeneration,
            lastCorrectionSequence = visual.lastCorrectionSequence,
            climbAuthorityActive = visual.climbAuthority ~= nil,
            mantleMode = visual.mantleMode ~= nil,
            mantleModeExpiresIn = visual.mantleMode
                and math.max(0, visual.mantleMode.expiresAt - simulationTime()) or nil,
            climbAuthorityBodyOffset = visual.climbAuthority and visual.climbAuthority.bodyOffset,
            climbAuthorityArclength = visual.climbAuthority
                and visual.climbAuthority.arclength or nil,
            climbAuthorityOutward = visual.climbAuthority
                and discovery.copyPoint(
                    visual.climbAuthority.preferredOutward
                ) or nil,
            rateTokens = visual.rateTokens,
            -- A copy of the sleep registration, without its source.
            sleepRegistration = sleepRegistration and {
                ropeId = sleepRegistration.ropeId, solverGeneration = sleepRegistration.solverGeneration,
                proposedSpaceKey = sleepRegistration.proposedSpaceKey,
                sleepCounter = sleepRegistration.sleepCounter, session = sleepRegistration.session,
                box = { min = discovery.copyPoint(sleepRegistration.box.min),
                    max = discovery.copyPoint(sleepRegistration.box.max) },
            } or nil,
            receivedAnchors = diagnostics.received,
            acceptedAnchors = diagnostics.accepted,
            rejectedAnchors = diagnostics.rejected,
            duplicateAnchors = diagnostics.duplicates,
            impactPosition = descriptor
                and discovery.copyPoint(descriptor.anchorPosition) or nil,
            ropeAttachmentPosition = attachment_position,
            ropeAttachmentOffset = physics.ARROW_SHAFT_ATTACHMENT_OFFSET,
        }
        for key, value in pairs(diagnostics) do
            result[key] = value
        end
        return result
    end,
}

return {
    interfaceName = constants.GLOBAL_INTERFACE,
    interface = interface,
    engineHandlers = {
        onUpdate = measured("update", onUpdate),
        onSave = onSave,
        onLoad = onLoad,
        onNewGame = resetRuntime,
        onObjectActive = onObjectActive,
        onActivate = onActivate,
    },
    eventHandlers = {
        [constants.ANCHOR_EVENT] = anchorEvent,
        [constants.LEAVE_ROPE_EVENT] = leaveRope,
        [constants.SAMPLE_EVENT] = measured("sample", onSample),
        [constants.CORRECTION_EVENT] = onCorrection,
        [constants.CLIMB_PROGRESS_EVENT] = measured("progress", onClimbProgress),
        [constants.ARROW_PICK_UP_EVENT] = onArrowPickUp,
        [constants.REATTACH_EVENT] = onReattach,
        [constants.MANTLE_EVENT] = onMantle,
        [constants.SLEEP_EVENT] = onRopeSleep,
        [constants.SLEEP_CANCEL_EVENT] = onRopeSleepCancel,
    },
}
