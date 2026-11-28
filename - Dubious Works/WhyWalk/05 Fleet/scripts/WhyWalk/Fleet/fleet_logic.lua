---@omw-context none
--[[
    fleet_logic.lua -- the sailing session, the bumper, the mooring search

    Pure: numbers in, numbers out. The global script owns the objects and
    calls these each frame; the player script calls the geometry helpers to
    aim its rays. tools/test_fleet.lua runs all of it outside the engine.

    FRAMES. A ship has an origin (the mesh origin, in the world) and a heading
    (radians, 0 = north, a right turn increases it: forward = (sin h, cos h),
    right = (cos h, -sin h); Core's hull_physics). Stations and outlines are in
    the SHIP frame: x to starboard, y to the bow, z up from the origin
    (fleet_hulls.prepare does the mesh -> ship turn once).
]]

local phys = require('scripts.WhyWalk.hull.hull_physics')   -- Core's

local M = {}

local PI, TWO_PI = math.pi, 2 * math.pi
local sin, cos, abs = math.sin, math.cos, math.abs
local clamp = phys.clamp

M.TUNING = {
    windSpeed   = 3,       -- with no wind given: a steady fair wind (phase 1's)
    windMult    = 1,       --   from every quarter
    heelWind    = math.rad(3),   -- the wind's heel, abeam, full sail, wind 5
    anchorDecel = 4,       -- speedf/s lost with the anchor down
    hpFloor     = 0.10,    -- phase 1: damage stops here (the wreck is phase 3)
    bounce      = 0.3,     -- after a hit, back off at this share of the speed
    hitCooldown = 1.0,     -- s between two hits counted
    restSpeed   = 0.05,    -- speedf below which the ship is at rest
    heelMax     = math.rad(4),
    bobAmp      = 4,       -- units, the swell under a moored or sailing hull
    bobPeriod   = 7,       -- s
    contactBase = 60,      -- bumper: a hit is this close to the bow...
    contactTime = 0.15,    -- ...plus this many seconds of way
    lookTime    = 1.5,     -- the rays reach this many seconds ahead
    lookMin     = 200,
    shoalShare  = 0.6,     -- aground where the water is shallower than this x draft
    -- the mooring search
    ringFirst   = 600, ringStep = 300, rings = 8, ringPoints = 24,
    depthMargin = 60,
    -- the stations (2026-11-26)
    zoneHeight  = 80,      -- a zone spans this far above and below its stand spot
}

-- ---------------------------------------------------------------------------
-- FRAMES
-- ---------------------------------------------------------------------------

---Ship frame -> world (x, y). Same rotation as hull_physics.toWorld.
function M.toWorld(ox, oy, heading, sx, sy)
    local wx, wy = phys.toWorld(sx, sy, heading)
    return ox + wx, oy + wy
end

---World -> ship frame (x, y).
function M.toShip(ox, oy, heading, wx, wy)
    return phys.toLocal(wx - ox, wy - oy, heading)
end

---A station in the world: x, y, z and the facing yaw.
function M.stationWorld(ox, oy, oz, heading, st)
    local x, y = M.toWorld(ox, oy, heading, st.x, st.y)
    return x, y, oz + st.z, (heading + (st.yaw or 0)) % TWO_PI
end

---Is a world point on this ship: inside its outline and between the lowest
---deck and the rigging? (The global script's test for "aboard", which needs
---no ray.)
function M.isAboard(hull, ox, oy, oz, heading, px, py, pz)
    local s = hull.ship
    local lx, ly = M.toShip(ox, oy, heading, px, py)
    if abs(lx) > s.halfBeam or ly > s.bowY or ly < s.sternY then return false end
    local dz = pz - oz
    return dz > hull.deckZ - 120 and dz < hull.deckZ + 700
end

---The outline points the mooring search tests: centre, bow, stern and four
---corners, in the world.
function M.outlinePoints(hull, ox, oy, heading)
    local s = hull.ship
    local b, st, w = s.bowY * 0.95, s.sternY * 0.95, s.halfBeam
    local local_ = { { 0, 0 }, { 0, b }, { 0, st }, { w, b * 0.5 }, { -w, b * 0.5 },
                     { w, st * 0.5 }, { -w, st * 0.5 } }
    local out = {}
    for i, p in ipairs(local_) do
        local x, y = M.toWorld(ox, oy, heading, p[1], p[2])
        out[i] = { x = x, y = y }
    end
    return out
end

-- ---------------------------------------------------------------------------
-- THE SESSION
-- ---------------------------------------------------------------------------

---A fresh sailing state for a ship at rest, with the canvas she was left
---with (the sails are set at the mast, at anchor too).
function M.newSail(heading, sails)
    return {
        heading = heading or 0, speedf = 0, sails = sails or 0, rudder = 0,
        anchored = false, reverse = false, heel = 0,
        input = { sail = 0, rudder = 0, back = false },
        lastHit = -1e9,
    }
end

-- ---------------------------------------------------------------------------
-- THE STATIONS (2026-11-26)
-- ---------------------------------------------------------------------------

---Which station zone a point aboard is in: 'tiller', 'anchor', 'mast' or
---nil. `lx, ly` in the ship frame, `dz` the height above the ship's origin.
function M.zoneAt(hull, lx, ly, dz)
    local zones = hull.ship.zones
    for _, name in ipairs({ 'tiller', 'anchor', 'mast' }) do
        local z = zones[name]
        if z then
            local dx, dy = lx - z.stand.x, ly - z.stand.y
            if dx * dx + dy * dy <= z.r * z.r and abs(dz - z.stand.z) <= M.TUNING.zoneHeight then
                return name
            end
        end
    end
    return nil
end

---What Activate on her hull does, from where you stand aboard: 'tiller',
---'mast', 'anchor' or nil. The anchor is worked at its fixture, or from
---anywhere else aboard on a hull without one, or anywhere else when
---`anchorAnywhere` is set.
function M.activationAction(hull, zone, anchorAnywhere)
    if zone == 'tiller' or zone == 'mast' then return zone end
    if zone == 'anchor' then return 'anchor' end
    if anchorAnywhere or not hull.ship.zones.anchor then return 'anchor' end
    return nil
end


---Sailing skill 0..1 (Stormrider: Mercantile / 100 by default).
function M.skillOf(mercantile)
    return clamp((mercantile or 0) / 100, 0, 1)
end

---One frame of sailing. The sails answer `st.input.sail` (the mast) whoever
---holds the tiller; the rudder and backing her answer only with `helm` (the
---tiller manned): without it the rudder centres and she holds her course.
---`crewShare` 0..1 is the crew aboard over the crew the hull wants.
---@return number dx, number dy  world movement this frame (units)
function M.step(st, hull, dt, helm, skill, crewShare, hullFrac, wind)
    local T, S = M.TUNING, hull.stats
    local given = st.input or {}
    local input = { sail = given.sail or 0, rudder = helm and given.rudder or 0 }
    -- Back held at the tiller with the sails furled and the ship at rest backs
    -- her (Stormrider's reverse: sweeps); letting go ends it.
    local back = helm and given.back == true
    if back and st.sails <= 0 and st.speedf <= T.restSpeed then
        st.reverse = true
    elseif not back then
        st.reverse = false
    end
    if st.anchored then st.reverse = false end
    st.sails = phys.stepSails(st.sails, input.sail, skill, crewShare, dt)
    st.rudder = phys.stepRudder(st.rudder, input.rudder, skill, dt)
    -- The wind (phase 2): Stormrider's polar curve on the angle off it. With
    -- no wind given, phase 1's fair wind from every quarter.
    local windSpeed, windMult, inIrons = T.windSpeed, T.windMult, false
    if wind then
        windSpeed = wind.speed
        st.offWind = phys.offWind(st.heading, wind.from)
        windMult = phys.windMult(st.offWind, S.bestPoint, S.closestPoint)
        inIrons = st.offWind < S.closestPoint
        st.point = phys.pointOfSail(st.offWind, S.closestPoint)
    end
    st.windMult, st.inIrons = windMult, inIrons
    local top, limit = phys.sailLimits(S, windSpeed, windMult, skill, hullFrac)
    st.top, st.limit = top, limit
    if st.anchored then
        local d = T.anchorDecel * dt
        if st.speedf > 0 then st.speedf = math.max(0, st.speedf - d)
        else st.speedf = math.min(0, st.speedf + d) end
    else
        st.speedf = phys.stepSailSpeed(st.speedf, S, st.sails, top, limit, inIrons, st.reverse, dt)
    end
    st.heading = (st.heading + phys.sailTurnRate(S, st.speedf, st.rudder) * dt) % TWO_PI
    local way = clamp(abs(st.speedf) / math.max(limit, 1e-3), 0, 1)
    st.heel = -(st.rudder / 100) * way * T.heelMax
    if wind and st.offWind then
        -- pressed over to leeward: most abeam, by the canvas set and the wind
        local press = math.sin(math.rad(st.offWind)) * (st.sails / 100) * clamp(wind.speed / 5, 0, 1)
        st.heel = st.heel - phys.windSide(st.heading, wind.from) * press * T.heelWind
    end
    local u = st.speedf * phys.SAIL.SPEED_UNIT * dt
    local fx, fy = phys.forward(st.heading)
    return fx * u, fy * u
end

---Is she at rest: no way on, and either no canvas set or the anchor down?
function M.atRest(st)
    return abs(st.speedf) <= M.TUNING.restSpeed and (st.sails <= 0.5 or st.anchored == true)
end

---The swell: a small rise and fall, by simulation time.
function M.bob(t)
    local T = M.TUNING
    return T.bobAmp * sin(t * TWO_PI / T.bobPeriod)
end

---Speed in units per second, for the HUD.
function M.unitsPerSecond(speedf) return speedf * phys.SAIL.SPEED_UNIT end

-- ---------------------------------------------------------------------------
-- DAMAGE
-- ---------------------------------------------------------------------------

---A collision or a grounding: Stormrider's damage (the speed), a bounce, and
---in phase 1 a floor under the hull points.
---@return number damage  what was taken (0 when within the cooldown)
function M.hit(st, hull, hp, now)
    local T = M.TUNING
    if now - st.lastHit < T.hitCooldown then return 0, hp end
    st.lastHit = now
    local damage = math.floor(abs(st.speedf) + 0.5)
    local floor = math.ceil(hull.stats.durability * T.hpFloor)
    local newHp = math.max(floor, hp - damage)
    st.speedf = -T.bounce * st.speedf
    st.sails = math.min(st.sails, 25)
    return hp - newHp, newHp
end

-- ---------------------------------------------------------------------------
-- THE BUMPER (the player script casts these)
-- ---------------------------------------------------------------------------

---How near ahead an obstacle counts as a hit, in units.
function M.contactDistance(speedf)
    local T = M.TUNING
    return T.contactBase + abs(speedf) * phys.SAIL.SPEED_UNIT * T.contactTime
end

---Rays for the bumper, in world xy: each { x, y, dx, dy, len } starts at the
---bow (or the stern, going astern) and points along the way the ship moves.
function M.bumperRays(hull, ox, oy, heading, speedf)
    local T, s = M.TUNING, hull.ship
    local dir = speedf < 0 and -1 or 1
    local endY = dir > 0 and s.bowY or s.sternY
    local len = math.max(T.lookMin, abs(speedf) * phys.SAIL.SPEED_UNIT * T.lookTime)
    local fx, fy = phys.forward(heading)
    fx, fy = fx * dir, fy * dir
    local starts = {
        { 0, endY },
        { s.halfBeam * 0.6, endY * 0.6 },
        { -s.halfBeam * 0.6, endY * 0.6 },
    }
    local rays = {}
    for i, p in ipairs(starts) do
        local x, y = M.toWorld(ox, oy, heading, p[1], p[2])
        local back = i == 1 and 0 or abs(endY) * 0.4   -- the corners start inboard
        rays[i] = { x = x, y = y, dx = fx, dy = fy, len = len + back, back = back }
    end
    return rays
end

---Points ahead where the bed is sounded, world xy, nearest first.
function M.soundings(hull, ox, oy, heading, speedf)
    local s = hull.ship
    local dir = speedf < 0 and -1 or 1
    local endY = dir > 0 and s.bowY or s.sternY
    local fx, fy = phys.forward(heading)
    local bx, by = M.toWorld(ox, oy, heading, 0, endY * 0.9)
    local out = {}
    local reach = M.contactDistance(speedf)
    for i, f in ipairs({ 0, 0.5, 1 }) do
        out[i] = { x = bx + fx * dir * reach * f, y = by + fy * dir * reach * f, d = reach * f }
    end
    return out
end

---Is this depth (water level minus the bed) too shallow for the hull?
function M.isShoal(hull, depth)
    return depth < hull.draft * M.TUNING.shoalShare
end

-- ---------------------------------------------------------------------------
-- THE MOORING SEARCH
-- ---------------------------------------------------------------------------

---Where a new ship might be moored, nearest first: rings around the buyer.
---Each { x, y, heading }: lying along the shore, her side to the buyer.
function M.mooringCandidates(px, py)
    local T = M.TUNING
    local out = {}
    for r = 0, T.rings - 1 do
        local radius = T.ringFirst + r * T.ringStep
        for k = 0, T.ringPoints - 1 do
            local a = k * TWO_PI / T.ringPoints
            local x, y = px + radius * sin(a), py + radius * cos(a)
            -- the bearing from the spot back to the buyer, a quarter turn on
            out[#out + 1] = { x = x, y = y, heading = (a + PI + PI / 2) % TWO_PI, radius = radius }
        end
    end
    return out
end

---The radius of a circle round a hull, from its origin (for keeping new
---moorings off the ships already there).
function M.reach(hull)
    local s = hull.ship
    return math.max(s.bowY, -s.sternY)
end

---Does a candidate for `hull` at (x, y) keep clear of the ships moored
---already? `others` = { { x, y, hull } }.
function M.clearOfOthers(hull, x, y, others)
    local r = M.reach(hull)
    for _, o in ipairs(others or {}) do
        local dx, dy = x - o.x, y - o.y
        local need = r + M.reach(o.hull) + 50
        if dx * dx + dy * dy < need * need then return false end
    end
    return true
end

---Is a candidate deep enough everywhere? `depths` are the water depths at
---outlinePoints (water level minus the bed; nil = no bed found, deep).
function M.deepEnough(hull, depths)
    local need = hull.draft + M.TUNING.depthMargin
    for _, d in ipairs(depths) do
        if d ~= nil and d < need then return false end
    end
    return true
end

-- ---------------------------------------------------------------------------
-- THE ROSTER
-- ---------------------------------------------------------------------------

---The crew a hull carries, capped by the seats it has.
function M.crewWanted(hull)
    return math.min(hull.stats.crew, #hull.stations.crew)
end

---Which seat the n-th follower gets: a guest seat, then the spare crew seats,
---then none (they stand at the boarding station).
function M.guestSeat(hull, n, crewAboard)
    local s = hull.ship
    if n <= #s.guests then return s.guests[n] end
    local spare = n - #s.guests + (crewAboard or 0)
    if spare <= #s.crew then return s.crew[spare] end
    return nil
end

---The next ship id for a fleet list.
function M.nextId(fleet)
    local n = 0
    for _, ship in ipairs(fleet) do n = math.max(n, ship.id or 0) end
    return n + 1
end

function M.findShip(fleet, id)
    for i, ship in ipairs(fleet) do
        if ship.id == id then return ship, i end
    end
    return nil
end

---A template for the n-th crew member: the available ones in turn.
function M.pickTemplate(available, n)
    if #available == 0 then return nil end
    return available[(n - 1) % #available + 1]
end

---The rudder as the HUD shows it: '<<< 40', '|', '40 >>>'.
function M.rudderText(rudder)
    local r = math.floor(abs(rudder) + 0.5)
    if r == 0 then return '|' end
    return rudder < 0 and ('< ' .. r) or (r .. ' >')
end

return M
