---@omw-context global

-- Optional visual-only fixture for testing the shared Verlet module in an
-- OpenMW session. It draws a sagging tether in front of the first player and
-- deliberately owns no gameplay, collision, or saved state.

local core = require("openmw.core")
local I = require("openmw.interfaces")
local world = require("openmw.world")

local verlet = require("scripts.beamfx.shared.verlet")

local PRODUCER_ID = "beamfx.example.verlet_tether"
local BEAM_ID = "player_fixture"
local SEGMENT_COUNT = 16
local TELEPORT_DISTANCE = 512

local appearance = {
    preset = "fishing_line",
    radius = 0.8,
}

local state = {
    producer = nil,
    providerEpoch = nil,
    chain = nil,
    spaceKey = nil,
    published = false,
    lastStart = nil,
    warned = false,
}

local function point(value)
    if value == nil then
        return nil
    end
    local x = tonumber(value.x)
    local y = tonumber(value.y)
    local z = tonumber(value.z)
    if x == nil or y == nil or z == nil
        or x ~= x or y ~= y or z ~= z
    then
        return nil
    end
    return { x = x, y = y, z = z }
end

local function offset(value, x, y, z)
    return {
        x = value.x + x,
        y = value.y + y,
        z = value.z + z,
    }
end

local function distance(left, right)
    local x = right.x - left.x
    local y = right.y - left.y
    local z = right.z - left.z
    return math.sqrt(x * x + y * y + z * z)
end

local function reset()
    state.producer = nil
    state.providerEpoch = nil
    state.chain = nil
    state.spaceKey = nil
    state.published = false
    state.lastStart = nil
    state.warned = false
end

local function warnOnce(message)
    if not state.warned then
        state.warned = true
        print("[BeamFX Verlet fixture] " .. tostring(message))
    end
end

local function apiAndEpoch()
    local api = I.BeamFX
    if api == nil
        or api.apiMajor ~= 1
        or (tonumber(api.apiMinor) or -1) < 9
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

local function acquireProducer(api, epoch)
    if state.providerEpoch ~= epoch then
        -- Retain the finite solver across provider resets; only the ephemeral
        -- BeamFX generation must be reconstructed.
        state.producer = nil
        state.providerEpoch = epoch
        state.published = false
    end
    if state.producer ~= nil then
        return true
    end
    local producer, err = api.registerProducer({
        id = PRODUCER_ID,
        displayName = "BeamFX Verlet tether fixture",
        apiMajor = 1,
        apiMinor = 9,
    })
    if producer == nil then
        warnOnce(err)
        return false
    end
    state.producer = producer
    state.warned = false
    return true
end

local function anchors(player)
    local position = point(player.position)
    if position == nil then
        return nil
    end
    local yaw = 0
    if player.rotation ~= nil then
        local ok, value = pcall(function()
            return player.rotation:getYaw()
        end)
        if ok and type(value) == "number" then
            yaw = value
        end
    end
    local simulation_time = 0
    local ok_time, value = pcall(core.getSimulationTime)
    if ok_time and type(value) == "number" then
        simulation_time = value
    end
    local forward_x = math.sin(yaw)
    local forward_y = math.cos(yaw)
    local side_x = math.cos(yaw)
    local side_y = -math.sin(yaw)
    local start_position = offset(position, 0, 0, 125)
    local sway = math.sin(simulation_time * 0.8) * 55
    local end_position = offset(
        start_position,
        forward_x * 600 + side_x * sway,
        forward_y * 600 + side_y * sway,
        80 + math.sin(simulation_time * 1.1) * 35
    )
    return start_position, end_position
end

local function createChain(start_position, end_position)
    local chain, err = verlet.newChain({
        startPos = start_position,
        endPos = end_position,
        segmentCount = SEGMENT_COUNT,
        slack = 1.12,
        fixedStep = 1 / 60,
        maxSubsteps = 4,
        constraintIterations = 6,
        acceleration = { x = 0, y = 0, z = -300 },
        drag = 1.5,
    })
    if chain == nil then
        return nil, err
    end
    assert(chain:pin(1, start_position))
    assert(chain:pin(chain:pointCount(), end_position))
    return chain
end

local function removeGeneration(reason)
    if state.producer ~= nil and state.published then
        pcall(state.producer.remove, state.producer, BEAM_ID, reason)
    end
    state.published = false
end

local function publish()
    local points, err = state.chain:samplePoints()
    if points == nil then
        return nil, err
    end
    local result
    if not state.published then
        result, err = state.producer:upsertPath(BEAM_ID, {
            spaceKey = state.spaceKey,
            lifecycle = { mode = "persistent" },
            maxSegments = state.chain:segmentCount(),
            points = points,
            segmentDefaults = appearance,
        })
    else
        result, err = state.producer:replacePathPoints(BEAM_ID, points)
    end
    if result == nil then
        if err == "stale_producer" or err == "provider_reset" then
            state.producer = nil
            state.published = false
        end
        return nil, err
    end
    state.published = true
    return true
end

local function onUpdate(dt)
    local api, epoch = apiAndEpoch()
    local player = world.players[1]
    if api == nil or player == nil or player.cell == nil then
        return
    end
    if not acquireProducer(api, epoch) then
        return
    end
    local space_key = api.spaceKeyForCell(player.cell)
    local start_position, end_position = anchors(player)
    if space_key == nil or start_position == nil or end_position == nil then
        return
    end

    if state.spaceKey ~= nil and state.spaceKey ~= space_key then
        removeGeneration("fixture_space_changed")
        state.chain = nil
        state.lastStart = nil
    end
    state.spaceKey = space_key

    if state.chain == nil then
        local err
        state.chain, err = createChain(start_position, end_position)
        if state.chain == nil then
            warnOnce(err)
            return
        end
    elseif state.lastStart ~= nil
        and distance(state.lastStart, start_position) > TELEPORT_DISTANCE
    then
        local translated, err = state.chain:teleport({
            x = start_position.x - state.lastStart.x,
            y = start_position.y - state.lastStart.y,
            z = start_position.z - state.lastStart.z,
        })
        if translated == nil then
            state.chain, err = createChain(start_position, end_position)
            if state.chain == nil then
                warnOnce(err)
                return
            end
        end
    end
    state.lastStart = start_position

    assert(state.chain:setPinTarget(1, start_position))
    assert(state.chain:setPinTarget(state.chain:pointCount(), end_position))
    local stepped, err = state.chain:update(dt)
    if stepped == nil then
        warnOnce(err)
        state.chain = nil
        removeGeneration("fixture_solver_reset")
        return
    end
    local published
    published, err = publish()
    if published == nil then
        warnOnce(err)
    else
        state.warned = false
    end
end

return {
    engineHandlers = {
        onUpdate = onUpdate,
        onLoad = reset,
        onNewGame = reset,
    },
}
