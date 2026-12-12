---@omw-context none
--[[
    fleet_hulls.lua -- the ships you can own: numbers, geometry, stations

    Pure: no openmw requires, so the global and player scripts share it and
    tools/test_fleet.lua runs it outside the engine.

    THE NUMBERS are Stormrider Expanded's (SC_SRE_ShipStats), in its own units
    (see Core's hull_physics SAILING: speedf x 72 = u/s). Each of these five
    hulls IS one of Stormrider's: its ships are these meshes copied under new
    names (the dimensions match to the unit), so the stats come with them.

        hull          mesh                    Stormrider's ship
        longboat      x/ex_longboat.nif       Longboat         (SC_NewShip05)
        smallship     ex_de_ship_small.nif    Dunmer Small Ship (SC_NewShip06)
        deship        x/ex_de_ship.nif        Stormrider       (KS_SR_Ship)
        bosmer        va_ex_ship_01.nif       Bosmer Ship      (SC_NewShip08)
        redguard      ex_rga_ship_01.nif      Redguard Ship    (SC_NewShip09)

    The longboat and the Dunmer ship are vanilla. The other three come with
    Tamriel_Data / OAAB_Data, wherever those put them: `mesh` is a file NAME,
    found in the load order at run time (fleet_global resolveMesh), so a
    hull whose mesh is not installed is simply not for sale.

    THE GEOMETRY is measured (2026-11-24, tools in the report): each hull
    spawned in OpenMW 0.52 and cast top-down every 40 units with repeated
    collision hits, every upward-facing surface logged with the clear height
    above it. All positions here are in the MESH's own frame, exactly as
    measured; prepare() turns them into the ship frame (x right, y bow) with
    the hull's yawOffset, the same rotation Shipping's slotWorld uses.

        float      the mesh origin's height above the water. Shipping/IT:
                   longboat +74, Dunmer ship -20. Ours sit a little deeper
                   (moored vanilla hulls sit at -51 to -103).
        bow        which way the mesh's bow points; yawOffset follows from it
        ends       mesh-frame bow tip and stern along the long axis, and the
                   half beam, for the collision probes
        draft      keel below the water: the probes' shoal depth
        zones      the stations you work her from (2026-11-26, measured in
                   OpenMW 0.52: floor, headroom and a clear reach to the
                   fixture checked at every stand spot):
            mast    stand: where you are locked to haul the sail, facing the
                    fixture: the mast
            tiller  stand: where the helmsman is locked, facing the bow;
                    fixture: the tiller, rudder head or steering oar
            anchor  stand and fixture (bitts, a bow post), or absent: then
                    the anchor is worked from anywhere aboard
            r       the zone's radius (units, across the deck); a zone also
                    spans ZONE_HEIGHT up and down from its stand height
        stations   z is the surface + 3: a pinned actor must start each frame
                   just above what it stands on (Shipping, 2026-11-12)
            crew    seats for the crew, in order; as many are used as the
                    hull carries crew (Stormrider's crew number)
            guests  seats for your followers while under way

    ORIENTATION (2026-11-26, Redguard corrected 2026-12-11). The Redguard
    ship's bow is -Y: the long raked stem that sweeps up to 373 at mesh y
    -1040, the hull narrowing to it; the stern is the broad, high, square
    poop deck (319, the full beam to y 720) over the cabin, the usual
    lateen-rigged (dhow-like) shape. 2026-11-26 read it the other way, from
    the oculus decal and the long oar at -Y: in game she then sailed stern
    first with her helm at the bow (reported 2026-12-11). The helm is now on
    the poop deck, the anchor on the foredeck at the stem. The Bosmer ship's
    bow is +X (its fin is the rudder, at -X; the wide end with the figurehead
    is the prow, confirmed in game).
]]

local M = {}

local PI = math.pi

-- One table per hull. `stats` keeps Stormrider's field names.
M.HULLS = {
    longboat = {
        name = 'Longboat', mesh = 'ex_longboat.nif', price = 5000,
        bow = '-y', float = 74,
        ends = { bow = -746, stern = 761, halfBeam = 230 }, draft = 127,
        deckZ = -21,
        zones = {
            mast   = { stand = { x = -8, y = 75, z = -18 }, fixture = { x = -8, y = -1 }, r = 60 },
            -- stand point where a body rests (measured 2026-12-03): the old
            -- -100, 445 touched the rudder head and physics pushed the helmsman 35 off
            tiller = { stand = { x = -67, y = 433, z = -42 }, fixture = { x = -137, y = 485 }, r = 60 },
        },
        stations = {
            crew   = { { x = 100, y = -100, z = -18 } },
            guests = { { x = -100, y = 100, z = -18 }, { x = 100, y = 200, z = -18 },
                       { x = -100, y = -200, z = -18 } },
        },
        stats = { durability = 150, speedLimit = 8, baseSpeed = 3, windBonus = 2,
                  cargo = 500, turnRate = 2, crew = 1, bestPoint = 160, closestPoint = 40,
                  accel = 1.0, decel = 0.75 },
    },
    smallship = {
        name = 'Dunmer Small Ship', mesh = 'ex_de_ship_small.nif', price = 10000,
        bow = '-y', float = -40,
        ends = { bow = -906, stern = 971, halfBeam = 200 }, draft = 421,
        deckZ = 168,
        zones = {
            mast   = { stand = { x = 0, y = -260, z = 171 }, fixture = { x = 0, y = -316 }, r = 70 },
            tiller = { stand = { x = -70, y = 530, z = 171 }, fixture = { x = -150, y = 598 }, r = 70 },
            anchor = { stand = { x = 3, y = -690, z = 171 }, fixture = { x = 3, y = -817 }, r = 80 },
        },
        stations = {
            crew   = { { x = -89, y = -360, z = 171 }, { x = 111, y = -100, z = 171 } },
            guests = { { x = -89, y = 100, z = 171 }, { x = 111, y = 250, z = 171 },
                       { x = -9, y = -560, z = 171 } },
        },
        stats = { durability = 100, speedLimit = 8, baseSpeed = 2, windBonus = 2,
                  cargo = 500, turnRate = 2.5, crew = 2, bestPoint = 110, closestPoint = 30,
                  accel = 0.8, decel = 0.4 },
    },
    deship = {
        name = 'Dunmer Ship', mesh = 'ex_de_ship.nif', price = 30000,
        bow = '-y', float = -50,
        ends = { bow = -1133, stern = 1310, halfBeam = 300 }, draft = 431,
        deckZ = 208,
        zones = {
            mast   = { stand = { x = 4, y = 110, z = 211 }, fixture = { x = 4, y = 33 }, r = 75 },
            -- a body rests at 363 here, not 360 (measured 2026-12-03)
            tiller = { stand = { x = 0, y = 760, z = 363 }, fixture = { x = 0, y = 840 }, r = 70 },
            anchor = { stand = { x = 13, y = -850, z = 258 }, fixture = { x = 13, y = -915 }, r = 90 },
        },
        stations = {
            crew   = { { x = -182, y = 0,   z = 211 }, { x = 178, y = 50,   z = 211 },
                       { x = -182, y = 200, z = 211 }, { x = 178, y = 250,  z = 211 },
                       { x = -182, y = 380, z = 211 }, { x = 138, y = -150, z = 211 },
                       { x = -142, y = -150, z = 211 }, { x = 58, y = -500, z = 257 } },
            guests = { { x = -110, y = 270, z = 211 }, { x = 100, y = 330, z = 211 },
                       { x = -22, y = 320, z = 211 }, { x = -22, y = -560, z = 257 } },
        },
        stats = { durability = 200, speedLimit = 12, baseSpeed = 3, windBonus = 3,
                  cargo = 1500, turnRate = 3, crew = 8, bestPoint = 150, closestPoint = 45,
                  accel = 0.8, decel = 0.4 },
    },
    bosmer = {
        name = 'Bosmer Ship', mesh = 'va_ex_ship_01.nif', price = 15000,
        bow = '+x', float = 20,
        ends = { bow = 972, stern = -1298, halfBeam = 330 }, draft = 206,
        deckZ = 172,
        -- no tiller bar is modelled: the helm stands just abaft the post on
        -- the centre line aft (mesh x -840..-900, up to 95 above the deck),
        -- over the fin rudder (Plane.002); the deck there is level (178-180)
        zones = {
            mast   = { stand = { x = 60, y = 0, z = 177 }, fixture = { x = 140, y = 0 }, r = 70 },
            -- rests 7 further aft than the old -935 (measured 2026-12-03)
            tiller = { stand = { x = -943, y = 0, z = 181 }, fixture = { x = -865, y = 0 }, r = 80 },
        },
        stations = {
            crew   = { { x = -700, y = -100, z = 173 }, { x = -600, y = 120, z = 174 },
                       { x = -300, y = -220, z = 171 }, { x = -200, y = 220, z = 171 },
                       { x = 100, y = -200, z = 172 } },
            guests = { { x = -450, y = 0, z = 174 }, { x = -150, y = 0, z = 175 },
                       { x = 150, y = 100, z = 175 } },
        },
        stats = { durability = 200, speedLimit = 10, baseSpeed = 2, windBonus = 3,
                  cargo = 1000, turnRate = 2, crew = 5, bestPoint = 160, closestPoint = 45,
                  accel = 0.7, decel = 0.35 },
    },
    redguard = {
        name = 'Redguard Ship', mesh = 'ex_rga_ship_01.nif', price = 20000,
        bow = '-y', float = 0,
        ends = { bow = -1064, stern = 885, halfBeam = 220 }, draft = 228,
        deckZ = 153,
        zones = {
            -- stand points where a body rests (probed 2026-12-03): at the old
            -- mast spot (0, -30) the body was pushed 10 aft; the mast is
            -- worked from forward of it now (bow -Y), which is the same spot
            mast   = { stand = { x = 0, y = -50, z = 155 }, fixture = { x = 4, y = 65 }, r = 60 },
            -- the helm on the poop deck, at the stern rail (2026-12-11)
            tiller = { stand = { x = 0, y = 660, z = 322 }, fixture = { x = 0, y = 770 }, r = 70 },
            -- the anchor on the foredeck, at the foot of the stem
            anchor = { stand = { x = 0, y = -600, z = 198 }, fixture = { x = 0, y = -760 }, r = 90 },
        },
        stations = {
            crew   = { { x = -60, y = -250, z = 156 }, { x = 81, y = -300, z = 156 },
                       { x = -79, y = 300, z = 322 }, { x = 81, y = 476, z = 322 } },
            guests = { { x = 1, y = -200, z = 156 }, { x = -79, y = 556, z = 322 },
                       { x = 81, y = 236, z = 322 } },
        },
        stats = { durability = 200, speedLimit = 6, baseSpeed = 1, windBonus = 2,
                  cargo = 1500, turnRate = 1.5, crew = 4, bestPoint = 120, closestPoint = 30,
                  accel = 0.5, decel = 0.25 },
    },
}

-- The order the shipwright lists them in: cheapest first.
M.ORDER = { 'longboat', 'smallship', 'bosmer', 'redguard', 'deship' }

-- Mesh-frame bow direction -> yawOffset (object yaw = heading + yawOffset).
-- A mesh whose bow is -Y needs half a turn (Shipping's vanilla hulls);
-- -X a quarter turn the other way (see prepare()).
M.YAW_OFFSET = { ['+y'] = 0, ['-y'] = PI, ['-x'] = PI / 2, ['+x'] = -PI / 2 }

---Mesh frame -> ship frame (x right, y bow), for yawOffset `a`. The same
---rotation as Shipping's slotWorld.
function M.meshToShip(a, mx, my)
    local s, c = math.sin(a), math.cos(a)
    return mx * c + my * s, -mx * s + my * c
end

-- Which way a seated actor faces, in the ship frame: inboard from the side
-- they sit on (a right turn increases yaw), along the deck if central.
local function inboardYaw(sx)
    if sx > 40 then return -PI / 2 end
    if sx < -40 then return PI / 2 end
    return 0
end

local function toShip(a, p)
    local sx, sy = M.meshToShip(a, p.x, p.y)
    return { x = sx, y = sy, z = p.z, yaw = inboardYaw(sx) }
end

-- How far above or below its stand height a zone reaches: a deck above or
-- below (the Small Ship's cabin roof over its tiller) is another place.
M.ZONE_HEIGHT = 80

-- A station faces the bow, or with `faceFixture` its fixture (the mast).
local function zoneToShip(a, z, faceFixture)
    if not z then return nil end
    local stand = toShip(a, z.stand)
    local fx, fy = M.meshToShip(a, z.fixture.x, z.fixture.y)
    stand.yaw = 0
    if faceFixture and (fx - stand.x) ^ 2 + (fy - stand.y) ^ 2 > 1 then
        stand.yaw = math.atan2(fx - stand.x, fy - stand.y) % (2 * PI)
    end
    return { stand = stand, fixture = { x = fx, y = fy }, r = z.r or 70 }
end

---Fill in the derived fields of every hull once: yawOffset, and each station
---in the ship frame (`ship.*`). Idempotent.
function M.prepare()
    for id, h in pairs(M.HULLS) do
        if not h.ship then
            h.id = id
            h.yawOffset = M.YAW_OFFSET[h.bow] or PI
            local a = h.yawOffset
            local st = h.stations
            local zones = h.zones
            local ship = {
                zones = {
                    mast = zoneToShip(a, zones.mast, true),
                    tiller = zoneToShip(a, zones.tiller),
                    anchor = zoneToShip(a, zones.anchor),
                },
                crew = {}, guests = {},
            }
            -- the helmsman is pinned at the tiller; a swimmer is hauled to the mast
            ship.helm = ship.zones.tiller.stand
            ship.board = ship.zones.mast.stand
            for i, p in ipairs(st.crew) do ship.crew[i] = toShip(a, p) end
            for i, p in ipairs(st.guests) do ship.guests[i] = toShip(a, p) end
            -- The probes' outline: along the ship's own axis the bow is the
            -- end the mesh's bow points to.
            local e = h.ends
            ship.bowY = math.abs(e.bow)
            ship.sternY = -math.abs(e.stern)
            ship.halfBeam = e.halfBeam
            h.ship = ship
        end
    end
    return M.HULLS
end

-- ---------------------------------------------------------------------------
-- PRICES
-- ---------------------------------------------------------------------------
-- Stormrider's: its price list, less SRE_Discount (0.25) x Mercantile/100,
-- capped at 0.9 (SC_SRE_SailingSkill). Selling back pays half, the same way.
M.DISCOUNT = 0.25

function M.mercantileMult(mercantile)
    return math.min(0.9, math.max(0, (mercantile or 0) / 100))
end

function M.buyPrice(hull, mercantile)
    return math.floor(hull.price * (1 - M.DISCOUNT * M.mercantileMult(mercantile)) + 0.5)
end

function M.sellPrice(hull, mercantile, hullFrac)
    local base = hull.price * 0.5 * (0.5 + 0.5 * math.max(0, math.min(1, hullFrac or 1)))
    return math.floor(base * (1 + M.DISCOUNT * M.mercantileMult(mercantile)) + 0.5)
end

---Repair at a shipwright: Stormrider has no price for it (its crew and your
---Armorer skill repair); phase 1 charges a tenth of the hull's price for a
---full repair, pro rata.
function M.repairPrice(hull, hp)
    local missing = math.max(0, hull.stats.durability - (hp or 0))
    return math.ceil(hull.price * 0.1 * missing / hull.stats.durability)
end

-- ---------------------------------------------------------------------------
-- CREW
-- ---------------------------------------------------------------------------
-- Crew are clones of plain vanilla commoners (types.NPC.createRecordDraft with
-- the record as `template`, renamed): their clothes, faces and races come
-- with them, and no plugin is needed. Unique NPCs are not used as such: the
-- clone is a new record, so no quest or dialogue keyed to the original's id
-- can see it. Only the ones present in the load order are used.
M.CREW_TEMPLATES = {
    'bradil elarven', 'braynas hlervu', 'anglalos', 'achel', 'aldi',
    'bashag gro-snagdu', 'adaves therayn', "dro'tasarr", 'busheeus',
    'fevila bethrano', 'endul rothandus', 'erval',
}

-- The crew sits. Tier 0: the first group the actor's skeleton has, held or
-- looped. rasit6 is Take a Seat's floor cushion sit (TaS's CUSHION), the
-- closest to sitting on a deck; vasittingfloor is the sitting-on-the-floor
-- group several animation packs add; wwsitd2 is Core's sit-down, held at its
-- end (always present: Core ships it for every skeleton).
M.SIT_GROUPS = {
    { group = 'rasit6' },
    { group = 'vasittingfloor' },
    { group = 'wwsitd2', hold = true },
    { group = 'idle' },
}

return M
