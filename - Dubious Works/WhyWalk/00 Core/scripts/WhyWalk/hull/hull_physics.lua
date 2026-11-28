---@omw-context none
--[[
    hull_physics.lua -- a vessel's equations of motion, and nothing else

    Core's (2026-11-24): shared by WhyWalk Boats (rowed and poled small craft)
    and WhyWalk Fleet (sailed ships). It was boats_physics.lua; Boats' API is
    unchanged, and the SAILING section below is Fleet's, after Stormrider.

    Pure functions on numbers, so the whole model is testable outside the
    engine (02 Boats/tools/test_boats.lua, 00 Core/tools/test_hull.lua). Yaw follows the engine convention
    used across WhyWalk: forward = (sin y, cos y), right = (cos y, -sin y),
    a right turn increases yaw.

    The model, and where each piece comes from:
      speed    accelerate / brake toward the throttle, coast with exponential
               drag                        Skyships, Stormrider, Aetherius
      heading  the yaw RATE eases toward rudder * turnRate * authority, so a
               turn starts and stops softly                       Skyships
      bumper   speed is capped so the hull can still stop before an obstacle
               ahead                          Skyships' safe-height look-ahead
      roll     sway sine plus a heel that leans into the turn  Immersive Travel
      pitch    triangle-wave rocking                       Your Own Gondola
]]

local M = {}

local exp, abs, sqrt, sin, cos, pi = math.exp, math.abs, math.sqrt, math.sin, math.cos, math.pi
local TWO_PI = 2 * pi

local function clamp(x, lo, hi)
    if x < lo then return lo end
    if x > hi then return hi end
    return x
end
M.clamp = clamp

---Shortest signed angle from a to b, in (-pi, pi].
function M.angleDiff(a, b)
    local d = (b - a) % TWO_PI
    if d > pi then d = d - TWO_PI end
    return d
end

function M.forward(yaw) return sin(yaw), cos(yaw) end
function M.right(yaw)   return cos(yaw), -sin(yaw) end

---Vessel-frame (x right, y forward) offset to a world-frame (x, y) offset.
function M.toWorld(x, y, yaw)
    local s, c = sin(yaw), cos(yaw)
    return x * c + y * s, -x * s + y * c
end

---World-frame (x, y) offset to the vessel frame; inverse of toWorld.
function M.toLocal(x, y, yaw)
    local s, c = sin(yaw), cos(yaw)
    return x * c - y * s, x * s + y * c
end

-- ---------------------------------------------------------------------------
-- SPEED
-- ---------------------------------------------------------------------------

---Advance signed speed (u/s, + ahead) by dt under a throttle in [-1, 1].
---`cap` is an extra ahead-limit from the bumper (nil = none); `capAstern` the
---same astern.
function M.stepSpeed(speed, throttle, v, dt, cap, capAstern)
    if throttle > 0 then
        local target = v.maxSpeed * throttle
        if speed < 0 then
            speed = math.min(0, speed + v.brake * dt)
        elseif speed < target then
            speed = math.min(target, speed + v.accel * dt)
        else
            speed = math.max(target, speed * exp(-v.drag * dt))
        end
    elseif throttle < 0 then
        local target = v.reverseSpeed * throttle
        if speed > 0 then
            speed = math.max(0, speed - v.brake * dt)
        elseif speed > target then
            speed = math.max(target, speed - v.accel * dt)
        else
            speed = math.min(target, speed * exp(-v.drag * dt))
        end
    else
        speed = speed * exp(-v.drag * dt)
        if abs(speed) < 1 then speed = 0 end
    end
    if cap and speed > cap then speed = math.max(cap, 0) end
    if capAstern and speed < -capAstern then speed = -math.max(capAstern, 0) end
    return speed
end

function M.stoppingCap(distance, brake, margin)
    local room = distance - (margin or 0)
    if room <= 0 then return 0 end
    return sqrt(2 * brake * room)
end

-- ---------------------------------------------------------------------------
-- HEADING
-- ---------------------------------------------------------------------------

---Rudder authority in [0, 1]: `pivot` at rest rising to 1 at full way.
function M.authority(speed, v)
    local way = v.maxSpeed > 0 and math.min(1, abs(speed) / v.maxSpeed) or 0
    return v.pivot + (1 - v.pivot) * way
end

function M.stepYawRate(yawRate, rudder, speed, v, dt)
    local sense = speed < -1 and -1 or 1
    local target = rudder * v.turnRate * M.authority(speed, v) * sense
    local k = math.min(1, v.turnResponse * dt)
    return yawRate + (target - yawRate) * k
end

function M.viewRudder(boatYaw, viewYaw, engaged, t)
    local d = M.angleDiff(boatYaw, viewYaw)
    local mag = abs(d)
    if engaged then
        if mag < t.viewSteerRelease then return 0, false end
    elseif mag < t.viewSteerEngage then
        return 0, false
    end
    return clamp(d / t.viewSteerFull, -1, 1), true
end

-- ---------------------------------------------------------------------------
-- DELIVERY -- turning a world velocity into the pilot's movement controls
-- ---------------------------------------------------------------------------

---@return number movement, number sideMovement, boolean run, number achievable
function M.controlsFor(vx, vy, pilotYaw, walkSpeed, runSpeed, gain)
    local speed = sqrt(vx * vx + vy * vy)
    if speed < 1e-3 then return 0, 0, false, 0 end

    local fx, fy = M.forward(pilotYaw)
    local rx, ry = M.right(pilotYaw)
    local f = (vx * fx + vy * fy) / speed
    local s = (vx * rx + vy * ry) / speed
    local dominant = math.max(abs(f), abs(s))

    local run, factor, achievable
    if walkSpeed and walkSpeed > 0 and speed <= walkSpeed then
        run = false
        factor = speed / (2 * walkSpeed)
        achievable = speed
    else
        run = true
        local top = (runSpeed and runSpeed > 0) and runSpeed or speed
        factor = math.min(1, speed / top)
        achievable = math.min(speed, top)
    end
    factor = clamp(factor * (gain or 1), 0, 1)

    local k = factor / dominant
    return f * k, s * k, run, achievable
end

function M.stepGain(gain, asked, achieved, dt, t)
    if asked < 20 then return gain end
    local ratio = achieved / asked
    if ratio < t.bumpRatio then return gain end
    local target = clamp(gain / math.max(ratio, 0.05), t.gainMin, t.gainMax)
    return gain + (target - gain) * math.min(1, t.gainRate * dt)
end

-- ---------------------------------------------------------------------------
-- MOTION (cosmetic)
-- ---------------------------------------------------------------------------

function M.triangle(t, period)
    local p = (t % period) / period
    if p < 0.25 then return p * 4 end
    if p < 0.75 then return 1 - (p - 0.25) * 4 end
    return -1 + (p - 0.75) * 4
end

---Heel eases toward a lean into the turn at heelRate (rad/s).
function M.stepHeel(heel, turnSign, m, dt)
    local target = -turnSign * m.heelMax
    local step = m.heelRate * dt
    if heel < target then return math.min(target, heel + step) end
    if heel > target then return math.max(target, heel - step) end
    return heel
end

---@return number roll, number pitch
function M.motion(t, heel, m)
    local roll = m.roll * sin(TWO_PI * m.rollFreq * t) + heel
    local pitch = m.pitch * M.triangle(t, m.pitchPeriod)
    return roll, pitch
end

-- ---------------------------------------------------------------------------
-- SAILING (WhyWalk Fleet, after Stormrider Expanded)
-- ---------------------------------------------------------------------------
-- Stormrider's model, ported by reading its MWScript (SC_NewShip01,
-- SC_SRE_Controls, SC_WindAngleScript; Kellick Stormcrow, SuperCrumpets).
-- Its hull numbers are in its own units and kept so here, so the per-hull
-- tables read exactly like Stormrider's SC_SRE_ShipStats:
--
--   speedf   speed in Stormrider units; x SPEED_UNIT = units per second (its
--            SRE_SpeedFPSMod, 72). It moved the hull speedf x 72 / 60 per
--            frame at its assumed 60 fps; here it is scaled by dt, never by
--            frames.
--   sails    0..100, the share of canvas set. Raising and lowering take time.
--   rudder   -100..100, re-centring on its own when let go.
--   turn     deg/s = turnRate x speedf x rudder/100, at least MIN_TURN once
--            under way: a ship cannot turn at rest, and turns harder the
--            faster it goes, until the speed limit.
--
-- Wind: windMult(offWind) is Stormrider's polar curve, from the hull's best
-- and closest points of sail. Fleet phase 1 sails in a steady fair wind
-- (windMult = 1, a fixed wind speed); phase 2 gives it direction and weather.
M.SAIL = {
    SPEED_UNIT   = 72,     -- Stormrider's SRE_SpeedFPSMod: speedf -> u/s
    MIN_TURN     = 3,      -- deg/s once speedf >= 1 (SRE_ShipMinTurnRate)
    MIN_LIMIT    = 0.5,    -- speedf: the lowest limit or top speed (SRE_ShipMinSpeedLimit)
    REVERSE      = -2,     -- speedf when backing (SRE_ReverseSpeed)
    SAIL_RATE    = 5,      -- sails %/s with no skill and no crew (SC_SRE_Controls)
    SAIL_SKILL   = 10,     --   + this x sailing skill (0..1)
    SAIL_CREW    = 15,     --   + this x the share of the crew sailing
    RUDDER_RATE  = 5,      -- rudder /s with no skill
    RUDDER_SKILL = 25,     --   + this x sailing skill
    RUDDER_CENTRE = 5,     -- rudder /s back toward 0 (SRE_RudderAutoCenter)
}

---Sails 0..100 after dt with `input` -1 (lower), 0, 1 (raise).
function M.stepSails(sails, input, skill, crewShare, dt)
    local S = M.SAIL
    local rate = S.SAIL_RATE + S.SAIL_SKILL * (skill or 0) + S.SAIL_CREW * (crewShare or 0)
    return clamp(sails + (input or 0) * rate * dt, 0, 100)
end

---Rudder -100..100 after dt with `input` -1 (port), 0, 1 (starboard). It
---always drifts back toward 0 by RUDDER_CENTRE; held, it moves at the rate
---plus that, so the hold wins.
function M.stepRudder(rudder, input, skill, dt)
    local S = M.SAIL
    local centre = S.RUDDER_CENTRE * dt
    if input and input ~= 0 then
        rudder = rudder + input * ((S.RUDDER_RATE + S.RUDDER_SKILL * (skill or 0)) * dt + centre)
    end
    if rudder > 0 then rudder = math.max(0, rudder - centre)
    elseif rudder < 0 then rudder = math.min(0, rudder + centre) end
    return clamp(rudder, -100, 100)
end

---Stormrider's polar curve: the speed multiplier for a heading `offWind`
---degrees off the wind (0 = straight into it, 180 = running before it), for a
---hull whose best and closest points of sail are `best` and `closest`
---degrees. SC_WindAngleScript, band for band.
function M.windMult(offWind, best, closest)
    local off = clamp(abs(offWind or 0), 0, 180) / 180
    local bp = (best or 150) / 180
    local cp = (closest or 45) / 180
    local offset = 0.02
    local rbwMax = sqrt(sqrt(sqrt(cp))) + 0.02            -- running before the wind
    local beam = 1 / (20 * sqrt(cp * cp * cp)) + 0.3      -- beam reach
    local tack = 1 / (sqrt(cp) * 4)                       -- the closest point
    local function between(v1, v2, a, b, x)
        x = clamp(x, a, b)
        return v1 + (x - a) / (b - a) * (v2 - v1)
    end
    if off > bp then return between(1, rbwMax, bp, 1, off) end
    if off > 0.5 then return between(beam, 1, 0.5, bp, off) end
    if off > cp + offset then return between(tack, beam, cp + offset, 0.5, off) end
    if off > cp - offset then return between(0, tack, cp - offset, cp + offset, off) end
    -- inside the closest point: a square-rigger (closest > 36 deg) is blown
    -- slowly backwards; a fore-and-aft rig just stops
    if cp > 0.2 then return between(-0.25, 0, 0, cp - offset, off) end
    return 0
end

---The speeds a hull may reach, in speedf. `v` is a hull table in
---Stormrider's terms (baseSpeed, speedLimit, windBonus); `hullFrac` its hull
---points over its durability; `skill` 0..1.
---
---KS_SR_Ship_Script, operator precedence and all:
---    MaxSpeed   = Base + (Wind x WindBonus x Skill) x WindMult
---    SpeedLimit = Limit x (Hull / Durability) x WindMult
---The point of sail scales only the wind's share of the top speed; the
---limit takes all of it, so pointing too high (WindMult <= 0) holds her to
---MIN_LIMIT whatever the canvas. (Until 2026-11-25 the whole top speed was
---scaled; with WindMult = 1, phase 1's fair wind, the two agree.)
---@return number top  the speed a full set of sails drives it to
---@return number limit  the most it may go at all
function M.sailLimits(v, windSpeed, windMult, skill, hullFrac)
    local S = M.SAIL
    local wm = windMult or 1
    local top = v.baseSpeed + (windSpeed or 0) * (v.windBonus or 0) * (skill or 0) * wm
    local limit = v.speedLimit * clamp(hullFrac or 1, 0, 1) * wm
    return math.max(top, S.MIN_LIMIT), math.max(limit, S.MIN_LIMIT)
end

---Degrees off the wind, 0..180, for a ship heading `heading` (radians) in a
---wind blowing FROM `windFrom` (radians): 0 = bow straight into it, 180 =
---running before it.
function M.offWind(heading, windFrom)
    return abs(math.deg(M.angleDiff(windFrom, heading)))
end

---Which side the wind comes over, seen from the helm: 1 = starboard,
----1 = port, 0 = dead ahead or astern.
function M.windSide(heading, windFrom)
    local d = M.angleDiff(heading, windFrom)
    if abs(d) < 1e-3 or abs(abs(d) - pi) < 1e-3 then return 0 end
    return d > 0 and 1 or -1
end

-- The points of sail, by degrees off the wind. `irons` is inside the hull's
-- closest point, whatever that is; the rest are the usual names.
M.POINTS = {
    { upTo = 75,  key = 'close_hauled' },
    { upTo = 112, key = 'beam_reach' },
    { upTo = 160, key = 'broad_reach' },
    { upTo = 181, key = 'running' },
}

---The point of sail's name (a key for l10n): 'in_irons', 'close_hauled',
---'beam_reach', 'broad_reach' or 'running'.
function M.pointOfSail(offWind, closest)
    if offWind < (closest or 45) then return 'in_irons' end
    for _, p in ipairs(M.POINTS) do
        if offWind < p.upTo then return p.key end
    end
    return 'running'
end

---Speed (speedf) after dt. Stormrider: the target is top x sails/100, capped
---by the limit; it accelerates at accel x sails/100 and slows at decel, and
---twice as hard when pointing inside the closest point of sail. `reverse`
---backs at SAIL.REVERSE whatever the sails. `cap` (speedf, from the bumper)
---limits it further, ahead only.
function M.stepSailSpeed(speedf, v, sails, top, limit, inIrons, reverse, dt, cap)
    local S = M.SAIL
    local target = reverse and S.REVERSE or math.min(top * sails / 100, limit)
    if cap and target > cap then target = math.max(cap, 0) end
    local change
    if speedf < target then
        change = reverse and v.decel * dt or v.accel * dt * math.max(sails, 10) / 100
        speedf = math.min(target, speedf + change)
    elseif speedf > target then
        change = (inIrons and 2 or 1) * v.decel * dt
        speedf = math.max(target, speedf - change)
    end
    if cap and speedf > cap then speedf = math.max(cap, 0) end
    return speedf
end

---Turn rate in radians/s for this speed and rudder: Stormrider's
---turnRate x speedf x rudder/100 degrees, at least MIN_TURN once under way.
function M.sailTurnRate(v, speedf, rudder)
    local S = M.SAIL
    local rate = v.turnRate * abs(speedf)
    if abs(speedf) >= 1 and rate < S.MIN_TURN then rate = S.MIN_TURN end
    if abs(speedf) < 1e-3 then rate = 0 end
    local sense = speedf < 0 and -1 or 1
    return math.rad(rate) * (rudder or 0) / 100 * sense
end

return M
