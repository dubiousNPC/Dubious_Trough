---@omw-context global
--[[
    fleet_global.lua -- your ships: bought, moored, crewed, sailed

    Phase 1 of the plan in WHYWALK_SHIPPING_AND_STORMRIDER_PATH (2026-11-24):
    Stormrider's sailing on WhyWalk's machinery, with no plugin.

    THE FLEET. Every ship you own is a hull object in the world (an activator
    record per hull, created once and kept in the save) with its crew seated
    at fixed stations on deck. You can own several; one sails at a time.

    THE STATIONS (2026-11-26; mast reworked 2026-11-27). You work her from
    where you stand aboard:
      * the ANCHOR is the switch. Activate her at the anchor (or anywhere
        aboard, on a hull with no anchor fixture or with the anchorAnywhere
        setting) to weigh it: the session starts. Activate it again to drop
        it: she brakes, and once at rest the session ends and nothing more
        runs for her.
      * the MAST: Activate there to take the halyard (locked, facing the
        mast); [Move Forward] held hauls the sail up, [Move Backward] lets it
        down (the player script reads the keys; Fleet_Sail); Activate again
        to leave. At anchor too.
      * the TILLER: Activate there to take it (locked, facing the bow);
        [Move Left] / [Move Right] work the rudder; Activate again to leave
        it, and she holds her course.
      Under way Core's rider pin holds you at either station.
    Under way this script moves her each frame: Stormrider's sails, rudder
    and speed (Core's hull_physics SAILING), and with her the player at a station,
    anyone walking her deck (Core's hull_deck), the crew at their stations
    and your followers in their seats. The player script reads the keys and
    casts the rays this script cannot (openmw.nearby is not available to
    global scripts): what the player stands on, and the bumper.

    GETTING ABOARD. On foot: from a quay, or climbing (FLOW) from the water.
    Phase 1's boarding teleport and the 2026-11-26 gangplank are gone.

    THE SHIPWRIGHT. Sneak + Activate on any shipmaster (class Shipmaster)
    opens the harbour menu instead of their dialogue: buy, repair, sell. A
    bought ship is moored in the nearest water deep enough for her, which the
    player script finds (rays and the heightmap).
]]

local world = require('openmw.world')
local types = require('openmw.types')
local util  = require('openmw.util')
local core  = require('openmw.core')
local I     = require('openmw.interfaces')
local vfs   = require('openmw.vfs')

local hulls = require('scripts.WhyWalk.Fleet.fleet_hulls')
local windm = require('scripts.WhyWalk.Fleet.fleet_wind')
local logic = require('scripts.WhyWalk.Fleet.fleet_logic')
local deck  = require('scripts.WhyWalk.hull.hull_deck')   -- Core's
local phys  = require('scripts.WhyWalk.hull.hull_physics') -- Core's

hulls.prepare()

local EV = {
    -- player -> global
    SNEAK = 'Fleet_Sneak', BUY = 'Fleet_Buy', HARBOUR = 'Fleet_Harbour',
    HELM = 'Fleet_Helm', SAIL = 'Fleet_Sail', SETTINGS = 'Fleet_Settings',
    LEAVE_HELM = 'Fleet_LeaveHelm', FOOTING = 'Fleet_Footing',
    BUMPER = 'Fleet_Bumper',
    -- local -> global
    FOLLOWER_REPLY = 'Fleet_FollowerReply', GUEST_DONE = 'Fleet_GuestDone',
    -- global -> player
    OPEN_HARBOUR = 'Fleet_OpenHarbour', ROSTER = 'Fleet_Roster',
    HELM_TAKEN = 'Fleet_HelmTaken', HELM_LEFT = 'Fleet_HelmLeft',
    SESSION_ENDED = 'Fleet_SessionEnded', STATUS = 'Fleet_Status',
    MESSAGE = 'Fleet_Message', RESCUED = 'Fleet_Rescued',
    UNDER_WAY = 'Fleet_UnderWay', SAILS = 'Fleet_Sails',
    -- global -> local
    ROLE = 'Fleet_Role', SEAT = 'Fleet_Seat', STAND = 'Fleet_Stand',
}

local ABOARD_SCRIPT = 'scripts/WhyWalk/Fleet/fleet_aboard.lua'
local TAG = '[WhyWalk Fleet] '
local DEBUG = false

local YAW_SIGN = (util.transform.rotateZ(0.5):getYaw() > 0) and 1 or -1

local T = {
    followerReach = 3000,   -- followers this near come along
    probeWait     = 0.3,    -- s to wait for their answers
    crewDelay     = 0.5,    -- s after a hull appears before its crew is placed
    statusPeriod  = 0.2,    -- s between HUD updates
    skillPeriod   = 2,      -- s between reading the sailing skill
    boardDedupe   = 0.4,    -- s: one activation, two routes (engine and the tiller's Activate)
}

-- ---------------------------------------------------------------------------
-- STATE (saved)
-- ---------------------------------------------------------------------------
-- fleet[i] = { id, hullId, name, object, crew = { actor... }, hp, heading,
--              sails (the canvas set, kept at anchor) }
local fleet = {}
local hullRecords = {}   -- hullId -> activator record id
local crewRecords = {}   -- template id -> cloned NPC record id

-- (not saved)
local session = nil
local sneaking = {}      -- player id -> bool
local later = {}         -- { at = sim time, fn }

-- The wind (phase 2; saved). See fleet_wind.lua.
local wind = windm.new(math.random)
local windT = 0
local WIND_PERIOD = 1    -- s between looks at the weather

-- THE SKY (2026-12-27). Fleet's wind is drawn in the sky: its direction goes
-- into the current and next weather records' stormDirection (OpenMW 0.52), so
-- the clouds drift with the wind you sail by, and a blizzard's snow with them.
-- Fleet takes the wind from the sky instead (getCurrentStormDirection):
--   * with the setting Wind direction: the sky (another mod draws it, e.g.
--     Dynamic Storm Winds);
--   * in an ash storm or blight, which OpenMW's own omw/weather.lua points away
--     from Red Mountain on every frame;
--   * once another mod writes a record Fleet drew (it no longer holds what
--     Fleet wrote): Fleet says so once and stops writing, rather than fight it.
-- Handing the sky back restores what Fleet changed, where it still holds
-- Fleet's value. `written`/`original` are saved, so a load is not taken for
-- another mod.
local windSource = 'fleet'  -- the setting: 'fleet' or 'sky'
local skyTaken = false      -- another mod writes the direction (this session)
local written = {}          -- weather id -> { x, y } Fleet last wrote
local original = {}         -- weather id -> { x, y } before Fleet's first write
local releaseSky            -- defined with the wind update, below
local lastBoard = -1e9
local rosterDue = true   -- the player script learns its hulls after a load

local function now() return core.getSimulationTime() end
local function after(seconds, fn) later[#later + 1] = { at = now() + seconds, fn = fn } end

local function message(player, key, args)
    if player and player:isValid() then player:sendEvent(EV.MESSAGE, { key = key, args = args }) end
end

-- ---------------------------------------------------------------------------
-- HULL MESHES: by file name, wherever the load order put them
-- ---------------------------------------------------------------------------
local meshIndex = nil
local function baseName(model)
    return model and model:lower():gsub('\\', '/'):match('([^/]+)$') or nil
end
local function withMeshes(model)
    local m = model:gsub('\\', '/')
    if m:lower():sub(1, 7) == 'meshes/' then return m end
    return 'meshes/' .. m
end

local function resolveMesh(hull)
    if not meshIndex then
        meshIndex = {}
        local want = {}
        for _, h in pairs(hulls.HULLS) do want[h.mesh:lower()] = true end
        for _, list in ipairs({ types.Static.records, types.Activator.records }) do
            for _, rec in ipairs(list) do
                local b = baseName(rec.model)
                if b and want[b] and not meshIndex[b] then meshIndex[b] = withMeshes(rec.model) end
            end
        end
        local missing = false
        for b in pairs(want) do if not meshIndex[b] then missing = true end end
        if missing then
            -- once per game session: a mesh no record uses (a resource pack)
            for path in vfs.pathsWithPrefix('meshes/') do
                local b = baseName(path)
                if b and want[b] and not meshIndex[b] then meshIndex[b] = path end
            end
        end
        for id, h in pairs(hulls.HULLS) do
            print(TAG .. id .. ': ' .. (meshIndex[h.mesh:lower()] or 'mesh not installed, not for sale'))
        end
    end
    return meshIndex[hull.mesh:lower()]
end

local function hullRecord(hull)
    if hullRecords[hull.id] and types.Activator.records[hullRecords[hull.id]] then
        return hullRecords[hull.id]
    end
    local mesh = resolveMesh(hull)
    if not mesh then return nil end
    local rec = world.createRecord(types.Activator.createRecordDraft({ name = hull.name, model = mesh }))
    hullRecords[hull.id] = rec.id
    return rec.id
end

local function shipOfObject(object)
    if not object then return nil end
    for _, ship in ipairs(fleet) do
        if ship.object == object then return ship end
    end
    return nil
end

-- ---------------------------------------------------------------------------
-- PLACING THINGS
-- ---------------------------------------------------------------------------
local function waterLevel(obj)
    local c = obj and obj.cell
    if c and c.hasWater and c.waterLevel then return c.waterLevel end
    return 0
end

local function worldspaceOf(obj)
    local c = obj and obj.cell
    if c and not c.isExterior then return c end
    return ''
end

local ROLL_AXIS = { ['-y'] = 'Y', ['+y'] = 'Y', ['-x'] = 'X', ['+x'] = 'X' }

local function hullRotation(hull, heading, heel)
    local rot = util.transform.rotateZ(YAW_SIGN * (heading + hull.yawOffset))
    if heel and heel ~= 0 then
        if ROLL_AXIS[hull.bow] == 'X' then rot = rot * util.transform.rotateX(heel)
        else rot = rot * util.transform.rotateY(heel) end
    end
    return rot
end

---Put a ship's hull at an origin xy, on the water, with a heading and heel.
---@return any pose { pos, rot } -- the frame its deck is carried in
local function placeHull(ship, x, y, heading, heel, bob)
    local hull = hulls.HULLS[ship.hullId]
    local z = waterLevel(ship.object) + hull.float + (bob or 0)
    local pos, rot = util.vector3(x, y, z), hullRotation(hull, heading, heel)
    ship.object:teleport(worldspaceOf(ship.object), pos, rot)
    return { pos = pos, rot = rot }
end

local function placeAtStation(actor, ship, ox, oy, oz, heading, st)
    local x, y, z, yaw = logic.stationWorld(ox, oy, oz, heading, st)
    actor:teleport(worldspaceOf(ship.object), util.vector3(x, y, z), util.transform.rotateZ(YAW_SIGN * yaw))
end

local function placeCrew(ship, ox, oy, oz, heading)
    local hull = hulls.HULLS[ship.hullId]
    for i, actor in ipairs(ship.crew) do
        local st = hull.ship.crew[i]
        if st and actor:isValid() and not types.Actor.isDead(actor) then
            placeAtStation(actor, ship, ox, oy, oz, heading, st)
        end
    end
end

local function liveCrew(ship)
    local n = 0
    for _, actor in ipairs(ship.crew) do
        if actor:isValid() and not types.Actor.isDead(actor) then n = n + 1 end
    end
    return n
end

-- ---------------------------------------------------------------------------
-- THE PLAYER: CORE'S PIN
-- ---------------------------------------------------------------------------
local PIN_OWNER = {}
local function pinPlayer(player, pos, yawDelta)
    local pin = I.WhyWalkRiderPin
    if pin and pin.place(PIN_OWNER, player, pos, yawDelta) then return end
    if yawDelta and math.abs(yawDelta) > 1e-4 then
        player:teleport(worldspaceOf(player), pos, util.transform.rotateZ(player.rotation:getYaw() + yawDelta))
    else
        player:teleport(worldspaceOf(player), pos)
    end
end
local function releasePin()
    local pin = I.WhyWalkRiderPin
    if pin then pin.release(PIN_OWNER) end
end
local function canWalkDeck()
    local pin = I.WhyWalkRiderPin
    return pin ~= nil and pin.isBridged ~= nil and pin.isBridged()
end

-- ---------------------------------------------------------------------------
-- GOLD AND SKILL
-- ---------------------------------------------------------------------------
local function goldOf(player)
    return types.Actor.inventory(player):countOf('gold_001') or 0
end

local function takeGold(player, amount, to)
    if amount <= 0 then return true end
    local gold = types.Actor.inventory(player):find('gold_001')
    if not gold or gold.count < amount then return false end
    if to and to:isValid() then gold:split(amount):moveInto(types.Actor.inventory(to))
    else gold:split(amount):remove() end
    return true
end

local function giveGold(player, amount)
    if amount <= 0 then return end
    world.createObject('gold_001', amount):moveInto(types.Actor.inventory(player))
end

local function mercantileOf(player)
    local s = types.NPC.stats.skills.mercantile(player)
    return s and s.modified or 0
end

-- ---------------------------------------------------------------------------
-- THE ROSTER
-- ---------------------------------------------------------------------------
local function rosterOf()
    local out = {}
    for _, ship in ipairs(fleet) do
        local hull = hulls.HULLS[ship.hullId]
        out[#out + 1] = {
            id = ship.id, hullId = ship.hullId, name = ship.name, object = ship.object,
            hp = ship.hp, durability = hull.stats.durability,
            crew = liveCrew(ship), crewWanted = logic.crewWanted(hull),
            sailing = session ~= nil and session.ship == ship,
            sails = ship.sails or 0,
        }
    end
    return out
end

local function sendRoster(player)
    if player and player:isValid() then player:sendEvent(EV.ROSTER, { ships = rosterOf() }) end
end

-- ---------------------------------------------------------------------------
-- CREW
-- ---------------------------------------------------------------------------
local function availableTemplates()
    local out = {}
    for _, id in ipairs(hulls.CREW_TEMPLATES) do
        if types.NPC.records[id] then out[#out + 1] = id end
    end
    return out
end

local function crewRecord(templateId)
    local id = crewRecords[templateId]
    if id and types.NPC.records[id] then return id end
    local template = types.NPC.records[templateId]
    if not template then return nil end
    local rec = world.createRecord(types.NPC.createRecordDraft({ template = template, name = 'Deckhand' }))
    crewRecords[templateId] = rec.id
    return rec.id
end

local function signOn(ship)
    local hull = hulls.HULLS[ship.hullId]
    local templates = availableTemplates()
    local want = logic.crewWanted(hull)
    local o = ship.object
    for i = #ship.crew + 1, want do
        local recId = crewRecord(logic.pickTemplate(templates, i) or '')
        if not recId then break end
        local actor = world.createObject(recId, 1)
        ship.crew[i] = actor
        placeAtStation(actor, ship, o.position.x, o.position.y, o.position.z, ship.heading, hull.ship.crew[i])
        actor:addScript(ABOARD_SCRIPT)
        actor:sendEvent(EV.ROLE, { role = 'crew' })
    end
end

local function isCrew(actor)
    for _, ship in ipairs(fleet) do
        for _, c in ipairs(ship.crew) do if c == actor then return true end end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- FOLLOWERS
-- ---------------------------------------------------------------------------
-- Who follows the player is known only to each actor's own AI, which only a
-- local script can read: fleet_aboard.lua is attached to the actors near the
-- player and asked; those that follow stay attached (as guests) and the rest
-- are let go. A script is removed a frame after its last event, never in the
-- same frame (an event to a script removed that frame is lost; Mounts'
-- AI-restore bug, 2026-11-24).
local removals = {}
local function removeAboard(actor)
    removals[#removals + 1] = { actor = actor, frames = 2 }
end

local probe = nil   -- { player, replies = {actor -> bool}, until, done = fn(list) }

local function probeFollowers(player, done)
    local asked = {}
    for _, actor in ipairs(world.activeActors) do
        if actor ~= player and actor:isValid() and not types.Player.objectIsInstance(actor)
            and not types.Actor.isDead(actor) and not isCrew(actor)
            and (actor.position - player.position):length() <= T.followerReach then
            if not actor:hasScript(ABOARD_SCRIPT) then actor:addScript(ABOARD_SCRIPT) end
            actor:sendEvent(EV.ROLE, { role = 'probe', player = player })
            asked[#asked + 1] = actor
        end
    end
    probe = { player = player, asked = asked, replies = {}, untilT = now() + T.probeWait, done = done }
end

local function onFollowerReply(data)
    if not probe or not data or not data.actor then return end
    probe.replies[data.actor.id] = data.follows == true
end

local function finishProbe()
    local p = probe
    probe = nil
    local followers = {}
    for _, actor in ipairs(p.asked) do
        if actor:isValid() and p.replies[actor.id] then
            followers[#followers + 1] = actor
        elseif actor:isValid() then
            removeAboard(actor)
        end
    end
    p.done(followers)
end

local function releaseFollowers(list)
    for _, f in ipairs(list or {}) do
        if f.actor:isValid() then
            f.actor:sendEvent(EV.STAND, {})
            removeAboard(f.actor)
        end
    end
end

-- ---------------------------------------------------------------------------
-- THE OLD GANGPLANK
-- ---------------------------------------------------------------------------
-- 2026-11-26 to 27 a ship at anchor laid two ex_ship_plank over her side
-- (removed 2026-11-27). A save from then may still carry them: they are taken
-- away on load.
local function removePlank(ship)
    local p = ship.plank
    if type(p) == 'table' and not p.isValid then
        for _, o in ipairs(p) do if o:isValid() then o:remove() end end
    elseif p and p.isValid and p:isValid() then
        p:remove()
    end
    ship.plank = nil
end

-- ---------------------------------------------------------------------------
-- THE STATIONS (2026-11-26; the mast worked like the tiller, 2026-11-27)
-- ---------------------------------------------------------------------------
-- The anchor is the switch: at anchor nothing runs per frame; weighing it
-- starts the session (the phase 1 loop), and dropping it brakes her until
-- she is at rest, when the session ends by itself. The tiller and the mast
-- are both taken with Activate and left with Activate: the player is locked
-- there (one teleport at anchor; Core's rider pin every frame under way),
-- movement overridden. At the tiller Move Left / Right work the rudder; at
-- the mast Move Forward / Backward haul the sail up and let it down. Both
-- work at anchor too: canvas set at anchor drives her the moment she is free.
local station = nil      -- { player, ship, kind = 'tiller' | 'mast' }
local hauls = {}         -- ship id -> { player, dir, statusT } hauling at anchor
local anchorAnywhere = {} -- player id -> bool (their setting)
local blacklist = {}      -- player id -> { npc record id = true } (their setting)

local function hullOf(s) return hulls.HULLS[s.ship.hullId] end

local function sendStatus(s)
    local hull = hullOf(s)
    s.player:sendEvent(EV.STATUS, {
        shipId = s.ship.id, name = s.ship.name, object = s.ship.object,
        sails = s.sail.sails, rudder = s.sail.rudder, speedf = s.sail.speedf,
        top = s.sail.top, limit = s.sail.limit, reverse = s.sail.reverse,
        heading = s.sail.heading, anchored = s.sail.anchored, helm = s.helm,
        hp = s.ship.hp, durability = hull.stats.durability,
        crew = liveCrew(s.ship), crewWanted = logic.crewWanted(hull),
        windFrom = wind.from, windSpeed = wind.speed, offWind = s.sail.offWind,
        point = s.sail.point, windMult = s.sail.windMult, inIrons = s.sail.inIrons,
    })
end

local function sendSails(player, ship)
    if player and player:isValid() then
        player:sendEvent(EV.SAILS, { shipId = ship.id, sails = ship.sails or 0 })
    end
end

local function seatFollowers(s, followers)
    local hull = hullOf(s)
    s.followers = {}
    for n, actor in ipairs(followers) do
        local st = logic.guestSeat(hull, n, liveCrew(s.ship))
        s.followers[n] = { actor = actor, seat = st or hull.ship.board }
        actor:sendEvent(EV.ROLE, { role = 'guest', player = s.player })
        if st then actor:sendEvent(EV.SEAT, {}) end
    end
end

---Is this player at a station (of this ship, of this kind, when given)?
local function atStation(player, ship, kind)
    return station ~= nil and station.player == player
        and (ship == nil or station.ship == ship) and (kind == nil or station.kind == kind)
end

local function standSpot(ship, kind)
    return hulls.HULLS[ship.hullId].ship.zones[kind].stand
end

-- Stand a player at a station of a ship at anchor: one teleport, facing the
-- way the station faces. (Under way the session pins them there every frame.)
local function standAt(player, ship, kind, ox, oy, oz, heading)
    local x, y, z, yaw = logic.stationWorld(ox, oy, oz, heading, standSpot(ship, kind))
    player:teleport(worldspaceOf(ship.object), util.vector3(x, y, z),
        { rotation = util.transform.rotateZ(YAW_SIGN * yaw), onGround = true })
end

-- The session's view of the station: the helm (the rudder answers) only at
-- the tiller; the player pinned at either.
local function applyStation(s)
    local here = station and station.ship == s.ship and station.kind or nil
    s.station = here
    s.helm = here == 'tiller'
    s.deck = nil
    if not s.helm then s.sail.input.rudder, s.sail.input.back = 0, false end
    if here ~= 'mast' and not (here == 'tiller' and not canWalkDeck()) then s.sail.input.sail = 0 end
    if here then s.riderYaw = nil end
    -- a station taken under way: set on its stand point once, then carried
    s.stationSnap = here ~= nil and s.t > 0
end

local function takeStation(player, ship, kind)
    if station and station.player ~= player then return message(player, 'msg_station_taken') end
    if session and session.ship ~= ship then return message(player, 'msg_busy') end
    local pin = I.WhyWalkRiderPin
    if not session and pin and pin.isHeld() then return message(player, 'msg_pin_held') end
    station = { player = player, ship = ship, kind = kind }
    hauls[ship.id] = nil
    if session then
        applyStation(session)
    else
        local o = ship.object.position
        standAt(player, ship, kind, o.x, o.y, o.z, ship.heading)
    end
    player:sendEvent(EV.HELM_TAKEN, { shipId = ship.id, object = ship.object, hullId = ship.hullId,
                                      station = kind, canWalk = canWalkDeck() })
end

local function leaveStation(player)
    if not atStation(player) then return end
    local s = session
    if s and s.ship == station.ship and not logic.atRest(s.sail) and not canWalkDeck() then
        return message(player, 'msg_need_pin')
    end
    local kind = station.kind
    hauls[station.ship.id] = nil
    station = nil
    if s then
        applyStation(s)
        releasePin()
    end
    player:sendEvent(EV.HELM_LEFT, { station = kind, underway = s ~= nil and not logic.atRest(s.sail) })
end

local function weighAnchor(player, ship)
    if session and session.ship ~= ship then return message(player, 'msg_busy') end
    if session then
        -- she was still running her way off: free again
        session.sail.anchored = false
        message(player, 'msg_anchor_up')
        return sendStatus(session)
    end
    -- Without the pin bridge nobody can walk her deck under way: the one who
    -- weighs her takes the tiller (unless at the mast already), and keeps the
    -- station until she is anchored again.
    if not canWalkDeck() and not atStation(player, ship) then
        takeStation(player, ship, 'tiller')
        if not atStation(player, ship) then return end
    end
    hauls[ship.id] = nil
    local o = ship.object.position
    session = {
        ship = ship, player = player, helm = false,
        sail = logic.newSail(ship.heading, ship.sails),
        x = o.x, y = o.y,
        followers = {},
        riderYaw = player.rotation:getYaw(),
        skill = logic.skillOf(mercantileOf(player)), skillT = 0, statusT = 0,
        t = 0,
        -- where she lies now, so the first step can carry a hand already at a
        -- station instead of setting them back on its stand point
        pose = { pos = ship.object.position, rot = ship.object.rotation },
    }
    applyStation(session)
    player:sendEvent(EV.UNDER_WAY, { shipId = ship.id, object = ship.object, hullId = ship.hullId })
    message(player, 'msg_anchor_up')
    sendStatus(session)
    sendRoster(player)
    if not probe then
        probeFollowers(player, function(followers)
            if session and session.ship == ship then seatFollowers(session, followers)
            else for _, a in ipairs(followers) do removeAboard(a) end end
        end)
    end
end

local function dropAnchor(s)
    if s.sail.anchored then return end
    s.sail.anchored = true
    s.sail.input.back = false
    message(s.player, 'msg_anchor_down')
    sendStatus(s)
end

-- At rest with the anchor down: she is set level and nothing more runs for
-- her. A player at a station stays there.
local function endSession(s)
    session = nil
    releasePin()
    releaseFollowers(s.followers)
    s.ship.sails = s.sail.sails
    if s.ship.object:isValid() then
        local hull = hulls.HULLS[s.ship.hullId]
        placeHull(s.ship, s.x, s.y, s.sail.heading, 0, 0)
        s.ship.heading = s.sail.heading
        local oz = waterLevel(s.ship.object) + hull.float
        placeCrew(s.ship, s.x, s.y, oz, s.sail.heading)
        if station and station.ship == s.ship and station.player:isValid() then
            standAt(station.player, s.ship, station.kind, s.x, s.y, oz, s.sail.heading)
        end
    end
    if s.player:isValid() then
        s.player:sendEvent(EV.SESSION_ENDED, {})
        sendRoster(s.player)
    end
end

-- Walking the deck under way: Shipping's carry, unchanged.
local function carryOnDeck(s, dt)
    local t = now()
    local hull = hullOf(s)
    if not s.deck then s.deck = deck.new(t) end
    local verdict = deck.step(s.deck, dt, t)
    if verdict == 'rescue' then
        local p = s.pose.pos
        local x, y, z = logic.stationWorld(p.x, p.y, p.z, s.sail.heading, hull.ship.board)
        pinPlayer(s.player, util.vector3(x, y, z), nil)
        s.player:sendEvent(EV.RESCUED, {})
        return
    end
    if verdict ~= 'carry' or not s.lastPose then
        releasePin()
        return
    end
    pinPlayer(s.player, deck.carry(s.lastPose, s.pose, s.player.position), s.yawStep)
end

-- Where a hand locked at a station is put this frame (2026-12-03).
--
-- It used to be the station's stand point, every frame. But the stand point
-- is never exactly where physics lets a body rest: measured at anchor, the
-- feet settle 1.3-3.4 below it on every hull, 3 ABOVE it at the Dunmer Ship's
-- tiller, and 35 units off it at the Longboat's tiller (its stand point
-- touches the rudder head). Under way the pin set the player there, physics
-- moved them back, and the pin set them there again: the view shook by 3.7 at
-- the Dunmer Ship's tiller and jumped 24-29 units at the Longboat's, and since
-- the camera rides the player, it was the whole ship that seemed to jerk.
--
-- Now the hand is carried with the hull from wherever physics left them, as a
-- deck walker is (hull_deck.carry), and set on the stand point only when the
-- station is taken under way, or if they have somehow drifted off it (beyond
-- the station's radius, or 40 up or down).
local STATION_DRIFT_Z = 40
local function stationTarget(s, hull, oz)
    local zone = hull.ship.zones[s.station]
    local x, y, z = logic.stationWorld(s.x, s.y, oz, s.sail.heading, zone.stand)
    local stand = util.vector3(x, y, z)
    if s.stationSnap or not s.lastPose then
        s.stationSnap = false
        return stand
    end
    local carried = deck.carry(s.lastPose, s.pose, s.player.position)
    local dx, dy = carried.x - x, carried.y - y
    local r = zone.r or 70
    if dx * dx + dy * dy > r * r or math.abs(carried.z - z) > STATION_DRIFT_Z then return stand end
    return carried
end

local function stepSession(s, dt)
    local ship, player = s.ship, s.player
    if not player:isValid() or not ship.object:isValid() or types.Actor.isDead(player) then
        s.sail.anchored, s.sail.speedf = true, 0
        if station and station.ship == ship then station = nil end
        return endSession(s)
    end
    -- Ended at the top of a frame, before she is moved: endSession sets her
    -- down level, and an object may be teleported only once a frame.
    if s.sail.anchored and logic.atRest(s.sail) then return endSession(s) end
    local hull = hullOf(s)
    s.t = s.t + dt

    s.skillT = s.skillT - dt
    if s.skillT <= 0 then
        s.skillT = T.skillPeriod
        s.skill = logic.skillOf(mercantileOf(player))
    end
    local crewShare = liveCrew(ship) / math.max(1, logic.crewWanted(hull))
    local before = s.sail.heading
    local dx, dy = logic.step(s.sail, hull, dt, s.helm, s.skill, crewShare,
        ship.hp / hull.stats.durability, { from = wind.from, speed = wind.speed })
    s.x, s.y = s.x + dx, s.y + dy
    s.yawStep = phys.angleDiff(before, s.sail.heading)
    ship.sails = s.sail.sails

    s.lastPose = s.pose
    s.pose = placeHull(ship, s.x, s.y, s.sail.heading, s.sail.heel, logic.bob(s.t))
    ship.heading = s.sail.heading
    local oz = s.pose.pos.z

    -- a player at a station, or a walker
    if s.station then
        local delta = s.riderYaw and phys.angleDiff(s.riderYaw, s.sail.heading) or nil
        s.riderYaw = s.sail.heading
        pinPlayer(player, stationTarget(s, hull, oz), delta)
    elseif not logic.atRest(s.sail) then
        carryOnDeck(s, dt)
    else
        releasePin()
    end

    placeCrew(ship, s.x, s.y, oz, s.sail.heading)
    for _, f in ipairs(s.followers) do
        if f.actor:isValid() then placeAtStation(f.actor, ship, s.x, s.y, oz, s.sail.heading, f.seat) end
    end

    s.statusT = s.statusT - dt
    if s.statusT <= 0 then
        s.statusT = T.statusPeriod
        sendStatus(s)
    end
end

-- Canvas hauled at anchor: only the sails move, a light step while the key
-- is held.
local function stepHauls(dt)
    for id, h in pairs(hauls) do
        local ship = logic.findShip(fleet, id)
        if not ship or not h.player:isValid() then
            hauls[id] = nil
        else
            local hull = hulls.HULLS[ship.hullId]
            local skill = logic.skillOf(mercantileOf(h.player))
            local crewShare = liveCrew(ship) / math.max(1, logic.crewWanted(hull))
            ship.sails = phys.stepSails(ship.sails or 0, h.dir, skill, crewShare, dt)
            h.statusT = (h.statusT or 0) - dt
            if h.statusT <= 0 then
                h.statusT = T.statusPeriod
                sendSails(h.player, ship)
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- EVENTS FROM THE PLAYER
-- ---------------------------------------------------------------------------
local function playerOf(data)
    local p = data and data.player
    if p and p:isValid() and types.Player.objectIsInstance(p) then return p end
    return nil
end

local function onSneak(data)
    local p = playerOf(data)
    if p then sneaking[p.id] = data.on == true end
end

local function onSettings(data)
    local p = playerOf(data)
    if p then
        anchorAnywhere[p.id] = data.anchorAnywhere == true
        blacklist[p.id] = data.blacklist or {}
    end
    local src = data.windSource == 'sky' and 'sky' or 'fleet'
    if src ~= windSource then
        windSource = src
        skyTaken = false   -- asked again: Fleet looks afresh
        if src == 'sky' then releaseSky() end
    end
end

-- The tiller: the rudder, and backing her with the sails furled.
local function onHelm(data)
    local s = session
    local p = playerOf(data)
    if not s or not s.helm or not atStation(p, s.ship, 'tiller') then return end
    s.sail.input.rudder = util.clamp(tonumber(data.rudder) or 0, -1, 1)
    s.sail.input.back = data.back == true
end

-- The mast: dir 1 hauls the sail up, -1 lets it down, 0 stops. Only from a
-- player at the mast (or at the tiller, when nobody can walk her deck).
local function onSail(data)
    local p = playerOf(data)
    local ship = p and logic.findShip(fleet, data.shipId)
    if not ship then return end
    if not (atStation(p, ship, 'mast') or (atStation(p, ship, 'tiller') and not canWalkDeck())) then return end
    local dir = util.clamp(tonumber(data.dir) or 0, -1, 1)
    if session and session.ship == ship then
        session.sail.input.sail = dir
        if dir == 0 then sendStatus(session) end
        return
    end
    if dir == 0 then
        hauls[ship.id] = nil
        sendSails(p, ship)
    else
        hauls[ship.id] = { player = p, dir = dir, statusT = 0 }
    end
end

local function onFooting(data)
    local s = session
    if not s or not s.deck or not data then return end
    deck.setFooting(s.deck, { onVessel = data.onVessel == true, swimming = data.swimming == true })
end

local function onBumper(data)
    local s = session
    if not s or not data or not (data.hit or data.ground) then return end
    local hull = hullOf(s)
    local damage, hp = logic.hit(s.sail, hull, s.ship.hp, now())
    if damage > 0 or hp ~= s.ship.hp then
        s.ship.hp = hp
        message(s.player, data.ground and 'msg_aground' or 'msg_hit', { damage = damage })
        sendStatus(s)
    end
end

-- One Activate can arrive twice: the engine's activation of the hull, and the
-- player script's own Activate while locked at a station (looking at open
-- sky, say). The first one counts.
local function deduped()
    local t = now()
    if t - lastBoard < T.boardDedupe then return true end
    lastBoard = t
    return false
end

-- Weigh her anchor, or drop it if she is under way.
local function workAnchor(player, ship)
    if session and session.ship == ship and not session.sail.anchored then dropAnchor(session)
    else weighAnchor(player, ship) end
end

-- Sneak + Activate works the anchor from anywhere aboard (2026-12-03),
-- including from the tiller or the mast, and leaves you at your station:
-- so the one at the helm can bring her up or get her under way without
-- walking forward to the bitts.
local function sneakAnchor(player, ship)
    if not sneaking[player.id] then return false end
    workAnchor(player, ship)
    return true
end

local function onLeaveHelm(data)
    local p = playerOf(data)
    if not (p and atStation(p)) or deduped() then return end
    if sneakAnchor(p, station.ship) then return end
    leaveStation(p)
end

-- Activating your hull: what it does depends on where you stand aboard.
local function hullActivated(player, ship)
    if deduped() then return end
    if atStation(player) then
        if station.ship == ship and sneakAnchor(player, ship) then return end
        return leaveStation(player)
    end
    local hull = hulls.HULLS[ship.hullId]
    local ox, oy, oz, heading
    if session and session.ship == ship then
        ox, oy, oz, heading = session.x, session.y, session.pose and session.pose.pos.z or ship.object.position.z,
            session.sail.heading
    else
        local o = ship.object.position
        ox, oy, oz, heading = o.x, o.y, o.z, ship.heading
    end
    local p = player.position
    if not logic.isAboard(hull, ox, oy, oz, heading, p.x, p.y, p.z) then return end
    if sneakAnchor(player, ship) then return end
    local lx, ly = logic.toShip(ox, oy, heading, p.x, p.y)
    local zone = logic.zoneAt(hull, lx, ly, p.z - oz)
    local action = logic.activationAction(hull, zone, anchorAnywhere[player.id])
    if action == 'tiller' or action == 'mast' then
        takeStation(player, ship, action)
    elseif action == 'anchor' then
        workAnchor(player, ship)
    else
        message(player, 'msg_anchor_where')
    end
end

-- ---------------------------------------------------------------------------
-- THE HARBOUR
-- ---------------------------------------------------------------------------
local function isShipmaster(npc)
    local rec = types.NPC.record(npc)
    return rec ~= nil and rec.class ~= nil and rec.class:lower() == 'shipmaster'
end

local function offersFor(player)
    local merc = mercantileOf(player)
    local out = {}
    for _, id in ipairs(hulls.ORDER) do
        local hull = hulls.HULLS[id]
        if resolveMesh(hull) then
            out[#out + 1] = { hullId = id, name = hull.name, price = hulls.buyPrice(hull, merc),
                              crew = logic.crewWanted(hull) }
        end
    end
    return out
end

local function openHarbour(player, shipmaster)
    local merc = mercantileOf(player)
    local ships = rosterOf()
    for _, r in ipairs(ships) do
        local hull = hulls.HULLS[r.hullId]
        r.repair = hulls.repairPrice(hull, r.hp)
        r.sell = hulls.sellPrice(hull, merc, r.hp / hull.stats.durability)
    end
    player:sendEvent(EV.OPEN_HARBOUR, {
        shipmaster = shipmaster, offers = offersFor(player), ships = ships, gold = goldOf(player),
        wind = { quarter = windm.quarter(wind.from), speed = wind.speed },
    })
end

local function onBuy(data)
    local player = playerOf(data)
    if not player then return end
    local hull = hulls.HULLS[data.hullId]
    if not hull or not tonumber(data.x) or not tonumber(data.y) then return end
    local recId = hullRecord(hull)
    if not recId then return message(player, 'msg_no_mesh') end
    local price = hulls.buyPrice(hull, mercantileOf(player))
    if not takeGold(player, price, data.shipmaster) then return message(player, 'msg_cannot_afford') end

    local heading = (tonumber(data.heading) or 0) % (2 * math.pi)
    local object = world.createObject(recId, 1)
    local ship = {
        id = logic.nextId(fleet), hullId = hull.id, name = hull.name,
        object = object, crew = {}, hp = hull.stats.durability, heading = heading, sails = 0,
    }
    fleet[#fleet + 1] = ship
    local z = waterLevel(player) + hull.float
    object:teleport(worldspaceOf(player), util.vector3(data.x, data.y, z), hullRotation(hull, heading, 0))
    -- the crew a moment later, once the hull's collision is in the world
    after(T.crewDelay, function()
        if not object:isValid() then return end
        signOn(ship)
    end)
    message(player, 'msg_bought', { name = hull.name, price = price })
    sendRoster(player)
end

local function onHarbour(data)
    local player = playerOf(data)
    if not player then return end
    local ship = data.shipId and (logic.findShip(fleet, data.shipId))
    if not ship then return end
    local hull = hulls.HULLS[ship.hullId]
    if data.action == 'repair' then
        local price = hulls.repairPrice(hull, ship.hp)
        if price <= 0 then return end
        if not takeGold(player, price, data.shipmaster) then return message(player, 'msg_cannot_afford') end
        ship.hp = hull.stats.durability
        signOn(ship)   -- and the shipwright finds you hands for empty stations
        message(player, 'msg_repaired', { name = ship.name, price = price })
    elseif data.action == 'sell' then
        if session and session.ship == ship then return message(player, 'msg_busy') end
        local price = hulls.sellPrice(hull, mercantileOf(player), ship.hp / hull.stats.durability)
        if station and station.ship == ship then leaveStation(station.player) end
        hauls[ship.id] = nil
        for _, actor in ipairs(ship.crew) do if actor:isValid() then actor:remove() end end
        removePlank(ship)
        if ship.object:isValid() then ship.object:remove() end
        local _, i = logic.findShip(fleet, ship.id)
        table.remove(fleet, i)
        giveGold(player, price)
        message(player, 'msg_sold', { name = ship.name, price = price })
    end
    sendRoster(player)
end

-- ---------------------------------------------------------------------------
-- ACTIVATION
-- ---------------------------------------------------------------------------
-- Returning false stops the chain for her. Boats also asks isFleetHull, so
-- the load order does not matter.
I.Activation.addHandlerForType(types.Activator, function(object, actor)
    local ship = shipOfObject(object)
    if not ship then return end
    if types.Player.objectIsInstance(actor) then hullActivated(actor, ship) end
    return false
end)

I.Activation.addHandlerForType(types.NPC, function(object, actor)
    if not types.Player.objectIsInstance(actor) or not sneaking[actor.id] then return end
    if not isShipmaster(object) then return end
    if (blacklist[actor.id] or {})[object.recordId:lower()] then return end
    openHarbour(actor, object)
    return false
end)

-- ---------------------------------------------------------------------------
-- THE FRAME
-- ---------------------------------------------------------------------------
local function runLater()
    if #later == 0 then return end
    local t, keep = now(), {}
    local due = {}
    for _, job in ipairs(later) do
        if t >= job.at then due[#due + 1] = job else keep[#keep + 1] = job end
    end
    later = keep
    for _, job in ipairs(due) do job.fn() end
end

-- A follower seated in the running session keeps its script.
local function isGuest(actor)
    if not session then return false end
    for _, f in ipairs(session.followers) do if f.actor == actor then return true end end
    return false
end

local function runRemovals()
    if #removals == 0 then return end
    local keep = {}
    for _, r in ipairs(removals) do
        r.frames = r.frames - 1
        if r.frames > 0 then keep[#keep + 1] = r
        elseif r.actor:isValid() and r.actor:hasScript(ABOARD_SCRIPT)
            and not isCrew(r.actor) and not isGuest(r.actor) then
            r.actor:removeScript(ABOARD_SCRIPT)
        end
    end
    removals = keep
end

local function holds(rec, w)
    local d = rec.stormDirection
    return math.abs(d.x - w.x) < 0.02 and math.abs(d.y - w.y) < 0.02
end

-- Give the sky back: each record Fleet wrote goes back to what it was, where
-- it still holds Fleet's value (another mod's value is left alone).
releaseSky = function()
    for id, w in pairs(written) do
        local rec = core.weather.records[id]
        local o = original[id]
        if rec and o and holds(rec, w) then rec.stormDirection = util.vector3(o.x, o.y, 0) end
    end
    written, original = {}, {}
end

-- Draw the wind in one record; false when another mod has written it since.
local function drawSky(rec)
    if not rec or windm.RED_MOUNTAIN_STORMS[rec.recordId] then return true end
    local id = rec.recordId
    local w = written[id]
    if w and not holds(rec, w) then return false end
    local x, y = windm.toStorm(wind.from)
    if w and math.abs(w.x - x) < 1e-4 and math.abs(w.y - y) < 1e-4 then return true end
    if not original[id] then
        local d = rec.stormDirection
        original[id] = { x = d.x, y = d.y }
    end
    rec.stormDirection = util.vector3(x, y, 0)
    written[id] = { x = x, y = y }
    return true
end

-- Who draws the wind now: 'fleet', or the sky and why ('setting', 'other mod',
-- 'red mountain').
local function windOwner(current, nextW)
    if windSource == 'sky' then return 'setting' end
    if skyTaken then return 'other mod' end
    local R = windm.RED_MOUNTAIN_STORMS
    if (current and R[current.recordId]) or (nextW and R[nextW.recordId]) then return 'red mountain' end
    return 'fleet'
end
local lastOwner = 'fleet'

-- The wind follows the weather where the player is, outdoors; indoors it
-- keeps what it had. Then it is drawn in the sky, or taken from it.
local function updateWind(dt)
    windT = windT - dt
    if windT > 0 then return end
    windT = WIND_PERIOD
    local player = world.players[1]
    local cell = player and player.cell
    if not cell or not (cell.isExterior or cell:hasTag('QuasiExterior')) then return end
    local current = core.weather.getCurrent(cell)
    local nextW = core.weather.getNext(cell)
    local region = cell.region
    windm.update(wind, core.getGameTime() / 3600, current and current.recordId or nil,
        core.weather.getCurrentWindSpeed(cell), region ~= nil and region ~= '', math.random)
    local owner = windOwner(current, nextW)
    if owner == 'fleet' and not (drawSky(current) and drawSky(nextW)) then
        skyTaken = true
        written, original = {}, {}   -- the other mod's now: nothing of Fleet's to give back
        print('[WhyWalk Fleet] another mod sets the wind direction in the sky: Fleet sails by it')
        owner = 'other mod'
    end
    if owner ~= 'fleet' and not wind.frozen then
        local d = core.weather.getCurrentStormDirection(cell)
        if d then
            wind.from = windm.fromStorm(d.x, d.y)
            wind.target = wind.from
        end
    end
    lastOwner = owner
end

local function onUpdate(dt)
    updateWind(dt)
    runRemovals()
    runLater()
    if rosterDue and world.players[1] then
        rosterDue = false
        sendRoster(world.players[1])
    end
    if probe and now() >= probe.untilT then finishProbe() end
    if core.isWorldPaused() or dt <= 0 then return end
    if session then stepSession(session, dt) end
    if next(hauls) then stepHauls(dt) end
end

local function onGuestDone(data)
    if data and data.actor and data.actor:isValid() then removeAboard(data.actor) end
end

-- ---------------------------------------------------------------------------
-- SAVE / LOAD
-- ---------------------------------------------------------------------------
local function onSave()
    local saved = { hullRecords = hullRecords, crewRecords = crewRecords, fleet = {},
                    wind = windm.save(wind), sky = { written = written, original = original } }
    for i, ship in ipairs(fleet) do
        saved.fleet[i] = { id = ship.id, hullId = ship.hullId, name = ship.name,
                           object = ship.object, crew = ship.crew, hp = ship.hp,
                           heading = ship.heading, sails = ship.sails }
    end
    -- under way: she is saved where she is, level, anchored at the load
    if session then
        saved.sailing = { id = session.ship.id, x = session.x, y = session.y, heading = session.sail.heading }
    end
    return saved
end

local function onLoad(data)
    session, probe, later, removals = nil, nil, {}, {}
    station, hauls = nil, {}
    rosterDue = true
    releasePin()
    hullRecords = (data and data.hullRecords) or {}
    crewRecords = (data and data.crewRecords) or {}
    wind = windm.load(data and data.wind, math.random)
    -- what Fleet drew before the save, where the records still hold it (if a
    -- load put the records back, there is nothing of Fleet's in them)
    written, original, skyTaken = {}, {}, false
    local sky = data and data.sky
    if type(sky) == 'table' and type(sky.written) == 'table' and type(sky.original) == 'table' then
        for id, w in pairs(sky.written) do
            local rec = core.weather.records[id]
            local o = sky.original[id]
            if rec and type(w) == 'table' and type(o) == 'table' and holds(rec, w) then
                written[id] = { x = w.x, y = w.y }
                original[id] = { x = o.x, y = o.y }
            end
        end
    end
    windT = 0
    fleet = {}
    for _, s in ipairs((data and data.fleet) or {}) do
        if s.object and s.object:isValid() and hulls.HULLS[s.hullId] then
            local ship = { id = s.id, hullId = s.hullId, name = s.name, object = s.object,
                           crew = s.crew or {}, hp = s.hp, heading = s.heading or 0,
                           sails = s.sails or 0, plank = s.plank }
            fleet[#fleet + 1] = ship
            if ship.plank then after(0, function() removePlank(ship) end) end   -- a 2026-11-26 save's gangplank
        end
    end
    local sailing = data and data.sailing
    if sailing then
        local ship = logic.findShip(fleet, sailing.id)
        if ship then
            after(0, function()
                if not ship.object:isValid() then return end
                ship.heading = sailing.heading
                placeHull(ship, sailing.x, sailing.y, sailing.heading, 0, 0)
                placeCrew(ship, sailing.x, sailing.y,
                    waterLevel(ship.object) + hulls.HULLS[ship.hullId].float, sailing.heading)
            end)
        end
    end
end

return {
    interfaceName = 'WhyWalkFleet',
    interface = {
        version = 5,
        ---Is this object one of the player's hulls?
        isFleetHull = function(object) return shipOfObject(object) ~= nil end,
        ---Is a ship under way (a session running: her anchor weighed, or
        ---dropped and she not yet at rest)?
        isSailing = function() return session ~= nil end,
        ---Is this player locked at a tiller?
        isAtTiller = function(player) return atStation(player, nil, 'tiller') end,
        ---Which station this player is locked at: 'tiller', 'mast' or nil.
        getStation = function(player) return atStation(player) and station.kind or nil end,
        ---Weigh (`down` false) or drop (`down` true) the anchor of one of the
        ---player's hulls, as Activate at her anchor does: for other mods'
        ---events, and for tests.
        setAnchor = function(player, object, down)
            local ship = shipOfObject(object)
            if not ship or not (player and player:isValid()) then return false end
            if down then
                if session and session.ship == ship then dropAnchor(session) end
            elseif not (session and session.ship == ship and not session.sail.anchored) then
                weighAnchor(player, ship)
            end
            return true
        end,
        ---The wind: `from` (radians, the way it blows from; 0 = north,
        ---clockwise), `speed` (Stormrider's scale, about 0-7) and the compass
        ---quarter it blows from.
        ---v5: `drawnBy` is 'fleet' when Fleet draws its wind in the sky, else why
        ---it takes the sky's: 'setting', 'other mod' or 'red mountain'.
        getWind = function()
            return { from = wind.from, speed = wind.speed, quarter = windm.quarter(wind.from), drawnBy = lastOwner }
        end,
        ---Set the wind. `frozen` holds it there (no weather or hourly swing)
        ---until set again without it: for tests and for other mods' events.
        setWind = function(from, speed, frozen)
            if type(from) == 'number' then wind.from = windm.wrap(from); wind.target = wind.from end
            if type(speed) == 'number' then wind.speed = math.max(0, speed) end
            wind.frozen = frozen == true
        end,
    },
    eventHandlers = {
        [EV.SNEAK] = onSneak, [EV.BUY] = onBuy, [EV.HARBOUR] = onHarbour,
        [EV.HELM] = onHelm, [EV.SAIL] = onSail, [EV.SETTINGS] = onSettings,
        [EV.LEAVE_HELM] = onLeaveHelm, [EV.FOOTING] = onFooting, [EV.BUMPER] = onBumper,
        [EV.FOLLOWER_REPLY] = onFollowerReply, [EV.GUEST_DONE] = onGuestDone,
    },
    engineHandlers = {
        onUpdate = onUpdate,
        onSave = onSave,
        onLoad = onLoad,
    },
}
