---@omw-context global

-- GLOBAL treats PLAYER samples as untrusted visual requests. It validates the
-- current player, sequence/generation, space, rate, freshness, and point
-- envelope before publishing fixed-policy BeamFX geometry.

local core = require("openmw.core")
local I = require("openmw.interfaces")
local types = require("openmw.types")
local world = require("openmw.world")

local space = require("scripts.beamfx.shared.space")
local shared = require("examples.verlet_collision.shared")

local PRODUCER_ID = "beamfx.example.verlet_collision"
local BEAM_ID = "player_collision_fixture"
local ENVELOPE_LINK_PROBE_LIMIT = 8

local state = {
    producer = nil,
    providerEpoch = nil,
    published = false,
    beamGeneration = nil,
    currentSpaceKey = nil,
    lastGeneration = nil,
    lastSequence = 0,
    pendingSample = nil,
    latestPublished = nil,
    rateTokens = shared.EVENT_BURST,
    lastRateAt = nil,
    warned = false,
    diagnostics = {
        eventsReceived = 0,
        eventsAccepted = 0,
        malformedEvents = 0,
        wrongSourceEvents = 0,
        wrongSpaceEvents = 0,
        outOfEnvelopeEvents = 0,
        outOfEnvelopeStartAnchorEvents = 0,
        outOfEnvelopeEndpointSpanEvents = 0,
        outOfEnvelopePlayerDistanceEvents = 0,
        outOfEnvelopeLinkLengthEvents = 0,
        outOfEnvelopeFirstLinkEvents = 0,
        outOfEnvelopeLastLinkEvents = 0,
        outOfEnvelopeInteriorLinkEvents = 0,
        lastOutOfEnvelopeLinkIndex = 0,
        lastOutOfEnvelopeLinkLength = 0,
        maxOutOfEnvelopeLinkLength = 0,
        envelopeLinkProbeSamples = 0,
        outOfEnvelopePathLengthEvents = 0,
        outOfEnvelopeUnknownEvents = 0,
        staleEvents = 0,
        rateLimitedEvents = 0,
        coalescedSamples = 0,
        publishedUpdates = 0,
        removedGenerations = 0,
        producerReacquisitions = 0,
        publicationFailures = 0,
        lastAcceptedSequence = 0,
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

local function simulationTime()
    local ok, value = pcall(core.getSimulationTime)
    if ok and finiteNumber(value) then
        return value
    end
    return 0
end

local function warnOnce(message)
    if state.warned then
        return
    end
    state.warned = true
    print("[BeamFX Verlet collision GLOBAL] " .. tostring(message))
end

local function apiAndEpoch()
    local api = I.BeamFX
    if api == nil
        or api.apiMajor ~= 1
        or (tonumber(api.apiMinor) or -1) < 7
        or type(api.providerEpoch) ~= "function"
    then
        return nil
    end
    local ok, epoch = pcall(api.providerEpoch)
    if not ok or type(epoch) ~= "string" or epoch == "" then
        return nil
    end
    return api, epoch
end

local function removeGeneration(reason)
    if state.producer ~= nil and state.published then
        local ok, result, err = pcall(
            state.producer.remove,
            state.producer,
            BEAM_ID,
            reason
        )
        if not ok or result == nil then
            if err == "stale_producer" or err == "provider_reset" then
                state.producer = nil
            end
        else
            bump("removedGenerations")
        end
    end
    state.published = false
    state.beamGeneration = nil
end

local function acquireProducer(api, epoch)
    if state.providerEpoch ~= epoch then
        state.producer = nil
        state.providerEpoch = epoch
        state.published = false
        state.beamGeneration = nil
    end
    if state.producer ~= nil then
        return true
    end
    local producer, err = api.registerProducer({
        id = PRODUCER_ID,
        displayName = "BeamFX Verlet collision fixture",
        apiMajor = 1,
        apiMinor = 8,
    })
    if producer == nil then
        warnOnce(err)
        return false
    end
    state.producer = producer
    state.warned = false
    bump("producerReacquisitions")
    return true
end

local function authoritativeContext()
    local player = world.players[1]
    if player == nil then
        return nil
    end
    local ok, position, cell = pcall(function()
        return player.position, player.cell
    end)
    position = ok and shared.plainPoint(position) or nil
    if position == nil or cell == nil then
        return nil
    end
    local space_key = space.spaceKeyForCell(cell)
    if space_key == nil then
        return nil
    end
    return {
        player = player,
        position = position,
        cell = cell,
        spaceKey = space_key,
    }
end

local function currentPlayerSource(source, player)
    if source == nil or source ~= player then
        return false
    end
    local valid_ok, valid = pcall(function()
        return source:isValid()
    end)
    if not valid_ok or valid ~= true then
        return false
    end
    local type_ok, is_player = pcall(types.Player.objectIsInstance, source)
    return type_ok and is_player == true
end

local function consumeRateToken(now)
    if state.lastRateAt == nil then
        state.lastRateAt = now
    else
        local elapsed = math.max(0, now - state.lastRateAt)
        state.rateTokens = math.min(
            shared.EVENT_BURST,
            state.rateTokens + elapsed * shared.MAX_EVENT_RATE
        )
        state.lastRateAt = now
    end
    if state.rateTokens < 1 then
        return false
    end
    state.rateTokens = state.rateTokens - 1
    return true
end

local function recordRejection(err, envelope_reason, envelope_detail)
    if err == "wrong_source" then
        bump("wrongSourceEvents")
    elseif err == "wrong_space" then
        bump("wrongSpaceEvents")
    elseif err == "out_of_envelope" then
        bump("outOfEnvelopeEvents")
        local counter = ({
            start_anchor = "outOfEnvelopeStartAnchorEvents",
            endpoint_span = "outOfEnvelopeEndpointSpanEvents",
            player_distance = "outOfEnvelopePlayerDistanceEvents",
            link_length = "outOfEnvelopeLinkLengthEvents",
            path_length = "outOfEnvelopePathLengthEvents",
        })[envelope_reason] or "outOfEnvelopeUnknownEvents"
        bump(counter)
        if envelope_reason == "link_length"
            and type(envelope_detail) == "table"
        then
            local link_index = rawget(envelope_detail, "linkIndex")
            local link_length = rawget(envelope_detail, "length")
            if finiteNumber(link_index) and finiteNumber(link_length) then
                state.diagnostics.lastOutOfEnvelopeLinkIndex = link_index
                state.diagnostics.lastOutOfEnvelopeLinkLength = link_length
                state.diagnostics.maxOutOfEnvelopeLinkLength = math.max(
                    state.diagnostics.maxOutOfEnvelopeLinkLength,
                    link_length
                )
                if link_index == 1 then
                    bump("outOfEnvelopeFirstLinkEvents")
                elseif link_index == shared.SEGMENT_COUNT then
                    bump("outOfEnvelopeLastLinkEvents")
                else
                    bump("outOfEnvelopeInteriorLinkEvents")
                end
                if state.diagnostics.envelopeLinkProbeSamples
                    < ENVELOPE_LINK_PROBE_LIMIT
                then
                    local start_position = rawget(envelope_detail, "startPos")
                    local end_position = rawget(envelope_detail, "endPos")
                    if type(start_position) == "table"
                        and type(end_position) == "table"
                    then
                        bump("envelopeLinkProbeSamples")
                        print(string.format(
                            "[BeamFX Verlet envelope rejected link] "
                                .. "link=%d length=%.6f "
                                .. "start=(%.4f,%.4f,%.4f) "
                                .. "end=(%.4f,%.4f,%.4f)",
                            link_index,
                            link_length,
                            start_position.x,
                            start_position.y,
                            start_position.z,
                            end_position.x,
                            end_position.y,
                            end_position.z
                        ))
                    end
                end
            end
        end
    elseif err == "stale_generation" or err == "stale_sequence" then
        bump("staleEvents")
    else
        bump("malformedEvents")
    end
end

local function validationPolicy(context)
    return {
        expectedSource = context.player,
        playerPosition = context.position,
        currentSpaceKey = context.spaceKey,
        lastGeneration = state.lastGeneration,
        lastSequence = state.lastSequence,
    }
end

local function acceptSequence(message)
    if state.lastGeneration == nil
        or message.solverGeneration > state.lastGeneration
    then
        removeGeneration("fixture_solver_generation_changed")
        state.pendingSample = nil
        state.latestPublished = nil
    end
    state.lastGeneration = message.solverGeneration
    state.lastSequence = message.sequence
    state.diagnostics.lastAcceptedSequence = message.sequence
    bump("eventsAccepted")
end

local function onSample(payload)
    bump("eventsReceived")
    local context = authoritativeContext()
    local source = type(payload) == "table"
        and rawget(payload, "source") or nil
    if context == nil or not currentPlayerSource(source, context.player) then
        recordRejection("wrong_source")
        return
    end
    local message, err, envelope_reason, envelope_detail = shared.validateSample(
        payload,
        validationPolicy(context)
    )
    if message == nil then
        recordRejection(err, envelope_reason, envelope_detail)
        return
    end
    local now = simulationTime()
    if not consumeRateToken(now) then
        bump("rateLimitedEvents")
        return
    end
    acceptSequence(message)
    if state.pendingSample ~= nil then
        bump("coalescedSamples")
    end
    state.pendingSample = {
        solverGeneration = message.solverGeneration,
        sequence = message.sequence,
        proposedSpaceKey = message.proposedSpaceKey,
        points = message.points,
        receivedAt = now,
    }
end

local function onInactive(payload)
    bump("eventsReceived")
    local context = authoritativeContext()
    local source = type(payload) == "table"
        and rawget(payload, "source") or nil
    if context == nil or not currentPlayerSource(source, context.player) then
        recordRejection("wrong_source")
        return
    end
    local message, err = shared.validateInactive(
        payload,
        validationPolicy(context)
    )
    if message == nil then
        recordRejection(err)
        return
    end
    local now = simulationTime()
    if not consumeRateToken(now) then
        bump("rateLimitedEvents")
        return
    end
    acceptSequence(message)
    state.pendingSample = nil
    state.latestPublished = nil
    removeGeneration("fixture_player_inactive")
end

local function candidateStillValid(candidate, context, now)
    if candidate == nil
        or now - candidate.receivedAt > shared.SAMPLE_TTL
    then
        return nil, "stale"
    end
    if candidate.proposedSpaceKey ~= context.spaceKey then
        return nil, "wrong_space"
    end
    local points, err = shared.validatePointEnvelope(
        candidate.points,
        context.position
    )
    if points == nil then
        return nil, err
    end
    return {
        solverGeneration = candidate.solverGeneration,
        sequence = candidate.sequence,
        proposedSpaceKey = candidate.proposedSpaceKey,
        points = points,
        receivedAt = candidate.receivedAt,
    }
end

local function publishCandidate(candidate, context)
    local segments, err = shared.pointsToSegments(candidate.points)
    if segments == nil then
        return nil, err
    end
    local result
    if not state.published then
        result, err = state.producer:upsert(BEAM_ID, {
            spaceKey = context.spaceKey,
            lifecycle = {
                mode = "persistent",
                leaseSeconds = shared.LEASE_SECONDS,
            },
            maxSegments = shared.SEGMENT_COUNT,
            segments = segments,
        })
    else
        result, err = state.producer:replaceSegments(BEAM_ID, segments)
    end
    if result == nil then
        if err == "stale_producer" or err == "provider_reset" then
            state.producer = nil
            state.published = false
            state.beamGeneration = nil
        end
        bump("publicationFailures")
        return nil, err
    end
    state.published = true
    state.beamGeneration = result.beamGeneration
    state.latestPublished = candidate
    bump("publishedUpdates")
    state.warned = false
    return true
end

local function onUpdate()
    local now = simulationTime()
    local context = authoritativeContext()
    if context == nil then
        removeGeneration("fixture_player_unavailable")
        state.pendingSample = nil
        state.latestPublished = nil
        state.currentSpaceKey = nil
        return
    end
    if state.currentSpaceKey ~= nil
        and state.currentSpaceKey ~= context.spaceKey
    then
        removeGeneration("fixture_space_changed")
        state.pendingSample = nil
        state.latestPublished = nil
    end
    state.currentSpaceKey = context.spaceKey

    if state.latestPublished ~= nil
        and now - state.latestPublished.receivedAt > shared.SAMPLE_TTL
    then
        removeGeneration("fixture_sample_expired")
        state.latestPublished = nil
    end
    if state.pendingSample ~= nil
        and now - state.pendingSample.receivedAt > shared.SAMPLE_TTL
    then
        state.pendingSample = nil
        bump("staleEvents")
    end

    local api, epoch = apiAndEpoch()
    if api == nil then
        return
    end
    if state.providerEpoch ~= epoch then
        state.producer = nil
        state.providerEpoch = epoch
        state.published = false
        state.beamGeneration = nil
    end
    local needs_reconstruction = not state.published
        and state.latestPublished ~= nil
    local candidate_is_pending = state.pendingSample ~= nil
    local candidate = state.pendingSample
    if candidate == nil and needs_reconstruction then
        candidate = state.latestPublished
    end
    if candidate == nil then
        return
    end
    local validation_error
    candidate, validation_error = candidateStillValid(candidate, context, now)
    if candidate == nil then
        if candidate_is_pending then
            state.pendingSample = nil
        else
            state.latestPublished = nil
        end
        if validation_error == "stale" then
            bump("staleEvents")
        else
            recordRejection(validation_error)
        end
        return
    end
    if not acquireProducer(api, epoch) then
        return
    end
    local published, err = publishCandidate(candidate, context)
    if published == nil then
        warnOnce(err)
        return
    end
    if state.pendingSample ~= nil
        and state.pendingSample.sequence == candidate.sequence
        and state.pendingSample.solverGeneration == candidate.solverGeneration
    then
        state.pendingSample = nil
    end
end

local function reset()
    state.producer = nil
    state.providerEpoch = nil
    state.published = false
    state.beamGeneration = nil
    state.currentSpaceKey = nil
    state.lastGeneration = nil
    state.lastSequence = 0
    state.pendingSample = nil
    state.latestPublished = nil
    state.rateTokens = shared.EVENT_BURST
    state.lastRateAt = nil
    state.warned = false
end

local diagnostics_interface = {}

function diagnostics_interface.status()
    local result = {
        published = state.published,
        providerEpoch = state.providerEpoch,
        currentSpaceKey = state.currentSpaceKey,
        solverGeneration = state.lastGeneration,
        lastSequence = state.lastSequence,
        beamGeneration = state.beamGeneration,
        pendingSample = state.pendingSample ~= nil,
        latestSampleFresh = state.latestPublished ~= nil,
        rateTokens = state.rateTokens,
    }
    for key, value in pairs(state.diagnostics) do
        result[key] = value
    end
    return result
end

return {
    interfaceName = "BeamFXVerletCollisionGlobal",
    interface = diagnostics_interface,
    engineHandlers = {
        onUpdate = onUpdate,
        onLoad = reset,
        onNewGame = reset,
    },
    eventHandlers = {
        [shared.SAMPLE_EVENT] = onSample,
        [shared.STATE_EVENT] = onInactive,
    },
}
