---@omw-context local
--[[
    whywalk_mount.lua -- the mount controller

    PER-FRAME COST

    One `onUpdate`, attached only while this creature is ridden, whose first
    statement returns when it is not. While riding it performs five field
    assignments and no allocation, no API calls, no queries. The controls have
    to be restated each frame -- that is how the engine consumes them -- and
    this is the floor for a driven actor. It replaces: nine raycasts, two
    teleports, a heightmap query and a hand-integrated gravity step, per frame.

    ATTACHMENT

    Registered CUSTOM, attached with addScript on mount and removed on
    dismount, so an unridden creature carries no code at all.
]]

local self   = require('openmw.self')
local core   = require('openmw.core')
local types  = require('openmw.types')
local shared = require('scripts.WhyWalk.whywalk_shared')

local STATE = shared.STATE

local SUPPRESS_AI = shared.TUNING.suppressMountAI ~= false

local EV_START   = 'WhyWalk_MountStart'
local EV_STOP    = 'WhyWalk_MountStop'
local EV_CONTROL = 'WhyWalk_MountControl'

local EV_ANIM_STATE = 'WhyWalk_AnimState'

local mounted  = false
local throttle = 0        -- -1..1, forward positive
local steer    = 0        -- -1..1, right positive
local gallop   = false
local turnRate = 2.6      -- radians/sec at full steer, from the mount profile

local jumpPending = false

-- FLIERS (2026-11-15), after p37z: altitude by pitching the flier, which the
-- engine then flies along. climb is -1 (descend), 0, 1 (climb), from the
-- rider's keys. With no throttle a climb or descent still moves the flier
-- slowly forward, so it can rise and sink in place-ish.
local flies = false
local climb = 0
local CLIMB_PITCH = math.rad(35)     -- nose up/down while climbing/descending under way
local HOVER_PITCH = math.rad(70)     -- ...and with no throttle: mostly straight up/down
local PITCH_RATE  = math.rad(90)     -- per second toward the target pitch
local HOVER_DRIVE = 1.0              -- movement while climbing with no throttle
-- The engine's pitch sign for an actor: measured (see the report), positive
-- pitches the nose DOWN, as for the player camera.
local PITCH_SIGN = -1

local rider = nil
local lastState = nil

local function clearControls()
    local c = self.controls
    c.movement     = 0
    c.sideMovement = 0
    c.yawChange    = 0
    c.pitchChange  = 0
    c.run          = false
    c.sneak        = false
    c.jump         = false
end

-- ---------------------------------------------------------------------------
-- RIDER STATE
-- ---------------------------------------------------------------------------
local IDLE_SPEED_EPSILON = 5     -- units/sec; below this the mount is standing

local function currentState()
    -- Airborne first: a jumping or falling mount is neither walking nor idle.
    if not types.Actor.isOnGround(self) then return STATE.JUMP end

    local speed = types.Actor.getCurrentSpeed(self)
    if not speed or speed < IDLE_SPEED_EPSILON then return STATE.IDLE end

    if throttle < 0 then return STATE.REVERSE end

    local walk = types.Actor.getWalkSpeed(self)
    if walk and speed > walk * 1.15 then return STATE.GALLOP end
    return STATE.WALK
end

-- STALL (2026-11-15): with the rider sat ahead of a small creature's centre,
-- the creature walks into the rider's own collision box and barely moves
-- (frost boar: 1-16 u/s on W with the rider at +5, 85 with the rider at -8;
-- galloping pushes through). When the creature is asked to walk and does not,
-- the global script is told and moves the seat back a little.
local STALL_TIME = 0.35
local STALL_FRACTION = 0.3
local stallFor, stallReported = 0, 0
local lastPos = nil

-- Speed from the position, not getCurrentSpeed: that is the speed the actor is
-- TRYING to move at, and reads the full walk speed while it stands still.
local function checkStall(dt)
    local pos = self.position
    local prev = lastPos
    lastPos = pos
    if throttle <= 0 or flies or not prev or not types.Actor.isOnGround(self) then stallFor = 0; return end
    local walk = types.Actor.getWalkSpeed(self) or 0
    local d = pos - prev
    local speed = math.sqrt(d.x * d.x + d.y * d.y) / dt
    if walk > 0 and speed < walk * STALL_FRACTION then
        stallFor = stallFor + dt
        stallReported = stallReported + dt
        if stallFor >= STALL_TIME and stallReported >= STALL_TIME and rider and rider:isValid() then
            stallReported = 0
            core.sendGlobalEvent('WhyWalk_MountStalled', { mount = self.object })
        end
    else
        stallFor = 0
    end
end

local function reportState()
    if not rider or not rider:isValid() then return end
    local st = currentState()
    if st == lastState then return end
    lastState = st
    rider:sendEvent(EV_ANIM_STATE, { state = st })
end

-- ---------------------------------------------------------------------------
-- EVENTS
-- ---------------------------------------------------------------------------

local function onMountStart(data)
    mounted  = true
    throttle, steer, gallop = 0, 0, false
    jumpPending = false
    rider    = data and data.player
    lastState = nil
    turnRate = (data and tonumber(data.turnRate)) or turnRate
    flies    = data and data.flies == true or false
    climb    = 0

    if SUPPRESS_AI then self:enableAI(false) end
    clearControls()
end

local function onMountStop()
    mounted = false
    throttle, steer, gallop = 0, 0, false
    jumpPending = false
    rider, lastState = nil, nil
    climb = 0

    clearControls()
    if SUPPRESS_AI then self:enableAI(true) end
end

local function onMountControl(data)
    if not mounted or type(data) ~= 'table' then return end

    if data.jump then
        jumpPending = true
        return
    end

    throttle = tonumber(data.throttle) or 0
    steer    = tonumber(data.steer) or 0
    gallop   = data.gallop == true
    climb    = tonumber(data.climb) or 0
end

-- ---------------------------------------------------------------------------
-- THE PER-FRAME HANDLER
-- ---------------------------------------------------------------------------

local function onUpdate(dt)
    if not mounted then return end
    if dt <= 0 then return end

    local c = self.controls

    c.movement = throttle

    c.run = gallop and throttle > 0

    c.yawChange = steer ~= 0 and (steer * turnRate * dt) or 0

    if flies then
        local want = PITCH_SIGN * climb * (throttle == 0 and HOVER_PITCH or CLIMB_PITCH)
        local d = want - self.rotation:getPitch()
        local step = PITCH_RATE * dt
        c.pitchChange = math.max(-step, math.min(step, d))
        if climb ~= 0 and throttle == 0 then c.movement = HOVER_DRIVE end
    end

    if jumpPending then
        c.jump = true
        jumpPending = false
    else
        c.jump = false
    end

    checkStall(dt)
    reportState()
end

-- ---------------------------------------------------------------------------
-- SAVE / LOAD
-- ---------------------------------------------------------------------------

local function onLoad()
    mounted = false
    throttle, steer, gallop = 0, 0, false
    jumpPending = false
    rider, lastState = nil, nil
    clearControls()
    self:enableAI(true)
end

return {
    eventHandlers = {
        [EV_START]   = onMountStart,
        [EV_STOP]    = onMountStop,
        [EV_CONTROL] = onMountControl,
    },
    engineHandlers = {
        onUpdate = onUpdate,
        onLoad   = onLoad,
    },
}
