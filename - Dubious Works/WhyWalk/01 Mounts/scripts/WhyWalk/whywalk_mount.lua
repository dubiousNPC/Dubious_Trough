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
local I      = require('openmw.interfaces')
local anim   = require('openmw.animation')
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

-- STEERING (2026-12-04). The key used to set the full turn rate at once and
-- take it away at once: 149 deg/s on a guar from the first frame of A/D to
-- the frame after release, standing, walking or galloping alike, so every
-- correction was a lurch. Now the turn rate eases toward the key (a rein, not
-- a switch): it builds over RAMP seconds, eases off a little quicker over
-- EASE, and a galloping mount turns at a fraction of its standing rate. A tap
-- is a small correction; held, it is a curve. 'instant' is the old behaviour.
local steering = 'gradual'
local STEER = {
    --          top rate (x turnRate)  build to it (s)  ease off (s)
    standing = { top = 1.00, ramp = 0.25, ease = 0.15 },
    walking  = { top = 0.80, ramp = 0.45, ease = 0.25 },
    galloping= { top = 0.55, ramp = 0.70, ease = 0.35 },
}
local yawRate = 0         -- radians/sec, the rate actually turning now

-- BACKING (2026-12-04). No vanilla creature has a walkback or runback
-- animation group (guar, kagouti, alit, nix-hound, wolf, boar, bear, mudcrab,
-- rat, scrib, shalk, durzog, cliff racer, netch: walkforward and runforward
-- only), and the engine moves a creature by its animation. A creature without
-- walkback does not reverse: S does nothing on it, and the rider stays idle.
-- One with walkback (a mod can add it as an extra animation source) backs up
-- under the engine, with its own animation.
local backNative = nil    -- does this creature have walkback? (on start)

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
    yawRate  = 0
    backNative = anim.hasGroup(self, 'walkback')

    if SUPPRESS_AI then self:enableAI(false) end
    clearControls()
end

local function onMountStop(data)
    mounted = false
    yawRate = 0
    throttle, steer, gallop = 0, 0, false
    jumpPending = false
    rider, lastState = nil, nil
    climb = 0

    clearControls()
    if SUPPRESS_AI and not (data and data.keepAIOff) then self:enableAI(true) end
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
    if data.steering == 'instant' or data.steering == 'gradual' then steering = data.steering end
end

-- The turn this frame: the rate eases toward steer x top, as above.
local function steerStep(dt)
    if steering == 'instant' or flies then
        yawRate = steer * turnRate
        return yawRate * dt
    end
    local mode = (throttle > 0 and gallop) and STEER.galloping
              or (throttle ~= 0) and STEER.walking or STEER.standing
    local top = mode.top * turnRate
    local want = steer * top
    -- toward a bigger turn: the build rate; toward a smaller one: the ease rate
    local building = math.abs(want) > math.abs(yawRate) and (want * yawRate >= 0)
    local step = top / (building and mode.ramp or mode.ease) * dt
    local d = want - yawRate
    if math.abs(d) <= step then yawRate = want else yawRate = yawRate + step * (d > 0 and 1 or -1) end
    return yawRate * dt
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

    c.yawChange = steerStep(dt)

    -- no walkback animation: no reverse (see BACKING)
    if throttle < 0 and not flies and not backNative then c.movement = 0 end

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

-- THROWN (2026-12-12): a hit on the ridden mount is reported, and the global
-- script rolls whether it throws the rider. Only successful hits that did
-- health damage count; the attack itself is left alone.
if I.Combat and I.Combat.addOnHitHandler then
    I.Combat.addOnHitHandler(function(attack)
        if not mounted or not attack or not attack.successful then return end
        local dmg = attack.damage and attack.damage.health or 0
        if not dmg or dmg <= 0 then return end
        core.sendGlobalEvent('WhyWalk_MountHit', { mount = self.object, attacker = attack.attacker, damage = dmg })
    end)
end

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
