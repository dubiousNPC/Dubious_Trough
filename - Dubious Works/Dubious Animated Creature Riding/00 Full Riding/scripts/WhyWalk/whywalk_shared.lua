---@omw-context none
--[[
    whywalk_shared.lua -- data + pure helpers for WhyWalk

    Dependency-free by design (---@omw-context none): no openmw.* requires at
    all, so global, player and mount scripts can all require it. Callers inject
    anything engine-shaped (content-file predicates, RNG) rather than this file
    reaching for it.

    Owns: mount classification, rider animation groups, per-type tuning.
    Does NOT own: placement offsets, movement maths, any engine call.

    ###########################################################################
    #  Group names and PLACEHOLDER-marked record IDs need confirming.         #
    #  VERIFIED entries were read out of the shipped ESP/config files.        #
    ###########################################################################
]]

-- The compiled creature profile: ride height and rideability for 917 CREA
-- records across Morrowind, Tribunal, Bloodmoon, Tamriel Data and OAAB.
-- Generated, and pure data like this file, so requiring it keeps the
-- no-openmw-modules contract that lets every context share this module.
local creatures = require('scripts.WhyWalk.whywalk_creatures')

local M = {}

M.CREATURES = creatures

-- ---------------------------------------------------------------------------
-- MOUNT TYPES
-- ---------------------------------------------------------------------------

M.MOUNT_TYPE = {
    HORSE        = "horse",
    GUAR         = "guar",
    BOAR         = "boar",
    NIX          = "nix",
    STRIDENT     = "strident",
    SKYRENDER    = "skyrender",
    KAGOUTI      = "kagouti",
    SILT_STRIDER = "silt_strider",
    NETCH        = "netch",
    GENERIC      = "generic",
}
local T = M.MOUNT_TYPE

M.STATE = {
    IDLE    = "idle",
    WALK    = "walk",
    GALLOP  = "gallop",
    REVERSE = "reverse",
    JUMP    = "jump",
}
local S = M.STATE

-- ---------------------------------------------------------------------------
-- RIDER ANIMATION GROUPS
-- ---------------------------------------------------------------------------
local HORSE_ANIM = {
    [S.IDLE] = "rideh1", [S.WALK] = "rideh2", [S.GALLOP] = "rideh3",
    [S.REVERSE] = "rideh4", [S.JUMP] = "rideh5",
}

M.RIDE_ANIM = {
    [T.HORSE] = HORSE_ANIM,   -- VERIFIED: Devilish Horse Riding
    [T.GUAR] = {    -- VERIFIED: Devilish Guar Riding
        [S.IDLE] = "rideg1", [S.WALK] = "rideg2", [S.GALLOP] = "rideg3",
        [S.REVERSE] = "rideg4", [S.JUMP] = "rideg5",
    },
    [T.BOAR] = {    -- PLACEHOLDER
        [S.IDLE] = { "rideb1", "rideb1_alt" }, [S.WALK] = "rideb2",
        [S.GALLOP] = "rideb3", [S.REVERSE] = "rideb4", [S.JUMP] = "rideb5",
    },
    [T.NIX] = {     -- PLACEHOLDER
        [S.IDLE] = { "riden1", "riden1_alt" }, [S.WALK] = "riden2",
        [S.GALLOP] = "riden3", [S.REVERSE] = "riden4", [S.JUMP] = "riden5",
    },
    [T.STRIDENT] = {-- PLACEHOLDER
        [S.IDLE] = "rides1", [S.WALK] = "rides2",
        [S.GALLOP] = { "rides3", "rides3_alt" },
        [S.REVERSE] = "rides4", [S.JUMP] = "rides5",
    },
    [T.KAGOUTI] = { -- PLACEHOLDER
        [S.IDLE] = "ridek1", [S.WALK] = "ridek2", [S.GALLOP] = "ridek3",
        [S.REVERSE] = "ridek4", [S.JUMP] = "ridek5",
    },
    [T.SKYRENDER] = {   -- PLACEHOLDER, flying: no reverse, no jump
        [S.IDLE] = "ridefly1", [S.WALK] = "ridefly2", [S.GALLOP] = "ridefly3",
        [S.REVERSE] = false, [S.JUMP] = false,
    },
    [T.NETCH] = {       -- PLACEHOLDER, flying
        [S.IDLE] = "ridenetch1", [S.WALK] = "ridenetch2", [S.GALLOP] = "ridenetch3",
        [S.REVERSE] = false, [S.JUMP] = false,
    },
    -- Rider sits rather than straddles. The shipped Rideable Silt Striders mod
    -- uses the vanilla group "vasittingfloor" for exactly this, which is a real
    -- group and a usable stand-in until a bespoke clip exists.
    [T.SILT_STRIDER] = {
        [S.IDLE] = "vasittingfloor", [S.WALK] = "vasittingfloor",
        [S.GALLOP] = "vasittingfloor", [S.REVERSE] = false, [S.JUMP] = false,
    },
}

M.FALLBACK_ANIM = HORSE_ANIM

-- ---------------------------------------------------------------------------
-- RIDER ANIMATION SETS, chosen per size category (2026-11-15)
-- ---------------------------------------------------------------------------
-- "horse" and "guar" are the two straddles that ship; "sit" holds the end of
-- the bench sit-down (wwsitd2): knees forward and together, so a broad back
-- (a netch's bell, a strider's shell) is sat ON rather than straddled through.
-- Measured with forward kinematics on the shipped clips:
--     straddle (rideh1/rideg1)  pelvis 8.7 above the origin, knees 52/49 apart,
--                               feet 40/36 below it
--     sit (wwsitd2 end)         pelvis 5.8, knees 29 apart and 27 ahead,
--                               feet 33 below and 22 ahead
-- A table entry { group = ..., hold = true } is played from its end and held.
local SIT_HOLD = { group = "wwsitd2", hold = true }
M.ANIM_SETS = {
    horse = HORSE_ANIM,
    guar  = M.RIDE_ANIM[T.GUAR],
    sit   = { [S.IDLE] = SIT_HOLD, [S.WALK] = SIT_HOLD, [S.GALLOP] = SIT_HOLD,
              [S.REVERSE] = SIT_HOLD, [S.JUMP] = SIT_HOLD },
}
M.ANIM_SET_NAMES = { "horse", "guar", "sit" }

-- Where the rider's ORIGIN goes relative to the back, per set: the clip puts
-- the pelvis this far above the origin and the seat is ~10 below the pelvis
-- bone, so origin = back + (10 - pelvis), rounded.
M.SEAT_LIFT = { horse = 1, guar = 1, sit = 4 }

-- Mount types whose own clips were VERIFIED with their riding mod. Every other
-- type's set is a placeholder that falls back, so its category decides.
M.VERIFIED_ANIM_TYPE = { [T.HORSE] = true, [T.GUAR] = true }

-- ---------------------------------------------------------------------------
-- SIZE CATEGORIES (2026-11-15)
-- ---------------------------------------------------------------------------
-- By the height of the back at the saddle, measured when mounting (units
-- above the creature's origin). Bands from 20 creatures measured in OpenMW
-- 0.52 on the drawn meshes:
--     tiny    < 45   scrib 31, rat 37, horker 38
--     small   < 75   shalk 45, centurion spider 52, wolf 55, clannfear 56, boar 58
--     medium  < 130  mudcrab 85, nix-hound 103, durzog 104, bear 112, guar 114, alit 129
--     large   < 250  kwama warrior 138, kagouti 146
--     huge           netch betty 323, cliff racer 327, netch bull 763, silt strider
-- Each has player-adjustable offsets and animation set (settings, "Size
-- categories"); these are the defaults.
M.SIZE_CATEGORIES = {
    { key = "tiny",   maxBack = 45,        anim = "sit",   up = 0, forward = 0 },
    { key = "small",  maxBack = 75,        anim = "horse", up = 0, forward = 0 },
    { key = "medium", maxBack = 130,       anim = "horse", up = 0, forward = 0 },
    { key = "large",  maxBack = 250,       anim = "guar",  up = 0, forward = 0 },
    { key = "huge",   maxBack = math.huge, anim = "sit",   up = 0, forward = 0 },
}
-- AGGRESSIVE ("Free ride" off): would this creature attack at the distance
-- you mount it from? Morrowind's own test: Fight + iFightDistanceBase -
-- fFightDistanceMultiplier x distance reaches 100 (GMSTs 20 and 0.005 by
-- default). At mounting range that is Fight >= ~81: vanilla scrib 50 and
-- guar 70 stay rideable; wolves 87, netches 80+, kagouti and alit 90 refuse.
-- (A pack guar is 0.) Pure; the caller supplies the GMSTs.
M.AGGRESSIVE_TEST = { base = 20, mult = 0.005, threshold = 100 }
function M.isAggressive(fight, distance, base, mult)
    if type(fight) ~= "number" then return false end
    local t = M.AGGRESSIVE_TEST
    local adjusted = fight + (base or t.base) - (mult or t.mult) * math.max(0, distance or 0)
    return adjusted >= t.threshold
end

M.SIZE_CATEGORY = {}
for _, c in ipairs(M.SIZE_CATEGORIES) do M.SIZE_CATEGORY[c.key] = c end

---Category for a back this many units above the creature's origin. Pure.
function M.categoryFor(backUp)
    if type(backUp) ~= "number" then return "medium" end
    for _, c in ipairs(M.SIZE_CATEGORIES) do
        if backUp < c.maxBack then return c.key end
    end
    return "huge"
end

---Which animation set the rider uses: the mount type's own when it is a
---verified one, otherwise the category's. Pure.
function M.animSetFor(mountType, categoryAnim)
    if mountType and M.VERIFIED_ANIM_TYPE[mountType] then return nil end
    if categoryAnim and M.ANIM_SETS[categoryAnim] then return categoryAnim end
    return nil
end

-- ---------------------------------------------------------------------------
-- WHERE ALONG THE BACK (2026-11-15)
-- ---------------------------------------------------------------------------
-- The back is sampled nose to tail with rendering rays when mounting. The
-- rider goes where it is high and level, in the middle 60% of the drawn body,
-- not over the head or the tail: score = height - 1.5 x slope to the
-- neighbours - 0.15 x distance from the middle. Fitted on 20 creatures; it
-- picks a guar's hump (+42, back 114) where the old fixed -10 put the rider on
-- its haunches (back 100, knees in the flanks), and a clannfear's back behind
-- the frill rather than the frill.
M.SADDLE_SEARCH = { samples = 13, window = 0.30, slopeWeight = 1.5, centreWeight = 0.15 }

---@param samples table list of { f = forward offset, z = back height or nil }, nose-to-tail order not required
---@return number|nil forward, number|nil up
function M.saddlePointFromSamples(samples)
    local hits = {}
    for _, p in ipairs(samples or {}) do
        if type(p.z) == "number" then hits[#hits + 1] = p end
    end
    if #hits == 0 then return nil, nil end
    table.sort(hits, function(a, b) return a.f < b.f end)
    local f0, f1 = hits[1].f, hits[#hits].f
    local span, mid = f1 - f0, (f0 + f1) / 2
    local cfg = M.SADDLE_SEARCH
    local best, bf, bz
    for i, p in ipairs(hits) do
        if math.abs(p.f - mid) <= cfg.window * span + 1e-6 then
            local slope = 0
            for _, j in ipairs({ i - 1, i + 1 }) do
                local q = hits[j]
                if q then slope = math.max(slope, math.abs(p.z - q.z)) end
            end
            local score = p.z - cfg.slopeWeight * slope - cfg.centreWeight * math.abs(p.f - mid)
            if not best or score > best then best, bf, bz = score, p.f, p.z end
        end
    end
    return bf, bz
end

-- ---------------------------------------------------------------------------
-- CREATURE -> MOUNT TYPE
-- ---------------------------------------------------------------------------
M.MOUNT_TYPE_BY_RECORD = {
    ["ttd_horseride"]        = T.HORSE,      -- VERIFIED: Horse config HORSE_ID
    ["detd_guarride1"]       = T.GUAR,       -- VERIFIED: Guar config GUAR_ID
    ["ttd_boarride"]         = T.BOAR,       -- VERIFIED: Boar Riding.ESP
    ["detd_boarnoride1"]     = T.BOAR,       -- VERIFIED
    ["ttd_nixride"]          = T.NIX,        -- VERIFIED: Nix Riding.ESP
    ["detd_nixnoride"]       = T.NIX,        -- VERIFIED
    ["ttd_stridentride"]     = T.STRIDENT,   -- VERIFIED: Strident Riding.ESP
    ["detd_stridentnoride1"] = T.STRIDENT,   -- VERIFIED
    ["detd_skybug_riding"]   = T.SKYRENDER,  -- VERIFIED: Sky Render Riding.esp

    ["placeholder_kagoutiride"] = T.KAGOUTI,       -- PLACEHOLDER
    ["placeholder_netchride"]   = T.NETCH,         -- PLACEHOLDER
}

M.MOUNT_TYPE_PATTERNS = {
    { mount = T.SILT_STRIDER, patterns = { "siltstrider", "silt_strider" } },
    { mount = T.SKYRENDER,    patterns = { "skyrender", "skybug", "sky_render" } },
    { mount = T.STRIDENT,     patterns = { "strident" } },
    { mount = T.KAGOUTI,      patterns = { "kagouti" } },
    { mount = T.NETCH,        patterns = { "netch" } },
    { mount = T.NIX,          patterns = { "nixmount", "nixhound", "nix" } },
    { mount = T.BOAR,         patterns = { "boar" } },
    { mount = T.GUAR,         patterns = { "guar" } },
    { mount = T.HORSE,        patterns = { "horse", "pony", "steed" } },
}

M.BLACKLIST = {
    ["placeholder_questcreature_01"] = true,
}

-- ---------------------------------------------------------------------------
-- PER-TYPE TUNING
-- ---------------------------------------------------------------------------
local DEFAULT_PROFILE = {
    saddle   = { forward = -10, right = 0, up = 130 },
    turnRate = 2.6,
    flying   = false,
}

M.PROFILE = {
    -- Saddle offsets VERIFIED against Devilish Guar Riding config.lua.
    [T.GUAR]     = { saddle = { forward = -10, right = 0, up = 130 },  turnRate = 2.6 },
    [T.HORSE]    = { saddle = { forward = -10, right = 0, up = 130 },  turnRate = 2.4 },
    -- boar and nix re-tested on the vanilla meshes 2026-11-15 (bm_frost_boar
    -- back 58 at +5; nix-hound 103 at +29). The riding mods' own creatures
    -- are matched by record id first and keep MEASURED or authored values.
    [T.BOAR]     = { saddle = { forward = 5,   right = 0, up = 60  },  turnRate = 3.0 },
    [T.NIX]      = { saddle = { forward = 29,  right = 0, up = 105 },  turnRate = 3.2 },
    [T.STRIDENT] = { saddle = { forward = -12, right = 0, up = 150 },  turnRate = 2.2 },
    [T.KAGOUTI]  = { saddle = { forward = 39,  right = 0, up = 148 },  turnRate = 2.8 },  -- re-tested 2026-11-15: back 146 at +39
    [T.SKYRENDER]= { saddle = { forward = 0,   right = 0, up = 90  },  turnRate = 1.8, flying = true },
    -- One height cannot serve a betty (back ~320) and a bull (~755); the
    -- per-creature table and the measured back know which is which.
    [T.NETCH]    = { saddle = { forward = 0,   right = 0, up = 200 },  turnRate = 1.2, flying = true,
                     preferCompiled = true },
    [T.SILT_STRIDER] = {
        saddle = { forward = 80, right = 0, up = 1223 }, turnRate = 0.6,
    },
}

-- ---------------------------------------------------------------------------
-- TUNING
-- ---------------------------------------------------------------------------
M.TUNING = {
    useFallbackAnim = true,

    freeRideEnabled = true,
    freeRideRange   = 400,

    useLevitation      = true,

    riderBackend = "mwscript",

    mwGlobals = {
        active = "whywalk_active",
        x = "whywalk_x", y = "whywalk_y", z = "whywalk_z",
        yawDelta = "whywalk_yawdelta",
    },

    suppressMountAI = true,

    dismountClearance = 115,   -- sideways offset when stepping off
    maxRiderDrift     = 700,   -- hard resync distance
}

-- ---------------------------------------------------------------------------
-- MOUNTING TRANSITIONS (2026-11-12)
-- ---------------------------------------------------------------------------
-- Getting on and off is animated with the clips in animations/*/xmounting1.kf
-- (wwvault1/2, wwmantle1-3, wwboostup: FLOW's vault/mantle/boost, adapted and
-- renamed for WhyWalk) and xdbsWWsitT1.kf (wwsitd1/2, wwsitu1/2: Take a Seat's
-- sit-down / stand-up, adapted). Blending is in the .yaml beside each .kf.
--
-- WHICH CLIP is chosen the way FLOW chooses a move: by how high the target is
-- above the player's feet, as a fraction of the player's height. FLOW's bands
-- are vault 0.18-0.58 and mantle to 0.95 (Flow/core/sensor.lua); a saddle is
-- climbed onto rather than over, so the bands here end higher:
--     rise <= 0.58 body   wwvault1   a hop onto a low back (scrib, wolf)
--     rise <= 1.10 body   wwmantle1  a climb onto a guar, a kagouti
--     above that          wwboostup  a boost onto a netch's bell
--
-- WHO MOVES THE PLAYER: whywalk_global, on the rider pin, along an arc from
-- where they stood to the saddle, over `duration`. The clip is only the body;
-- ridingAnim plays it scaled so it lasts exactly `duration`.
M.MOUNT_TRANSITION = {
    enabled = true,
    body    = 128,   -- player height the bands are fractions of
    bands = {
        { maxRise = 0.58,      group = "wwvault1",  duration = 0.50 },
        { maxRise = 1.10,      group = "wwmantle1", duration = 0.60 },
        { maxRise = math.huge, group = "wwboostup", duration = 0.90 },
    },
    perExtraBody = 0.15,
    reach        = 120,
    perExtraUnit = 1 / 600,
    maxDuration  = 1.6,
    dismount = { group = "wwdismount", duration = 0.50 },
    arcClearance = 18,
}

M.VESSEL_SEAT_TRANSITION = {
    rowing    = { enter = "wwsitd2", exit = "wwsitu2" },
    sit       = { enter = "wwsitd1", exit = "wwsitu1" },
    passenger = { enter = "wwsitd1", exit = "wwsitu1" },
}

-- The transition clips, for ridingAnim's ended handler.
M.TRANSITION_GROUPS = {
    "wwvault1", "wwvault2", "wwmantle1", "wwmantle2", "wwmantle3", "wwboostup",
    "wwsitd1", "wwsitd2", "wwsitu1", "wwsitu2",
}

---@param rise number
---@param across number|nil
---@return string group, number duration
function M.mountTransition(rise, across)
    local T = M.MOUNT_TRANSITION
    local frac = (rise or 0) / T.body
    for _, b in ipairs(T.bands) do
        if frac <= b.maxRise then
            local extra = math.max(0, frac - 1) * T.perExtraBody
                        + math.max(0, (across or 0) - T.reach) * T.perExtraUnit
            return b.group, math.min(T.maxDuration, b.duration + extra)
        end
    end
    local last = T.bands[#T.bands]
    return last.group, last.duration
end

function M.mountArc(from, to, k, clearance)
    k = math.max(0, math.min(1, k))
    local up = 1 - (1 - k) * (1 - k)          -- fast rise
    if (to.z - from.z) > M.MOUNT_TRANSITION.body then up = k * k * (3 - 2 * k) end
    local across = k * k * (3 - 2 * k)        -- smoothstep: late, eased
    local lift = (clearance or 0) * 4 * k * (1 - k)
    return {
        x = from.x + (to.x - from.x) * across,
        y = from.y + (to.y - from.y) * across,
        z = from.z + (to.z - from.z) * up + lift,
    }
end

-- ---------------------------------------------------------------------------
-- PURE HELPERS
-- ---------------------------------------------------------------------------

local typeCache = {}

function M.getMountType(recordId)
    if not recordId then return nil end
    local cached = typeCache[recordId]
    if cached ~= nil then return cached or nil end

    local lower, result = recordId:lower(), false
    if not M.BLACKLIST[lower] then
        result = M.MOUNT_TYPE_BY_RECORD[lower] or false
        if not result then
            for _, entry in ipairs(M.MOUNT_TYPE_PATTERNS) do
                for _, p in ipairs(entry.patterns) do
                    if lower:find(p, 1, true) then result = entry.mount; break end
                end
                if result then break end
            end
        end
    end
    typeCache[recordId] = result
    return result or nil
end

---@param recordId string|nil
---@param extra table|nil set of lower-cased ids, e.g. { ["guar"] = true }
function M.isBlacklisted(recordId, extra)
    if recordId == nil then return false end
    local id = recordId:lower()
    if M.BLACKLIST[id] == true then return true end
    if extra ~= nil and extra[id] == true then return true end
    local known = creatures.get(id)
    return known ~= nil and known.ride == false
end

-- ---------------------------------------------------------------------------
-- BIPEDS AND WEAPON CARRIERS ARE NOT MOUNTS
-- ---------------------------------------------------------------------------
--
---@param recordId string|nil
---@param record table|nil the live CreatureRecord, when the caller has one
---@return boolean barred, string|nil why
function M.barredFromRiding(recordId, record)
    if record ~= nil then
        if record.isBiped == true then return true, 'biped' end
        if record.canUseWeapons == true then return true, 'carries weapons' end
    end
    local known = recordId and creatures.get(recordId)
    if known and known.ride == false then
        return true, 'biped or weapon carrier'
    end
    return false, nil
end

---@param recordId string|nil
---@return table|nil saddle `{forward, right, up}`
function M.saddleFromProfile(recordId)
    local known = recordId and creatures.get(recordId)
    if not known or not known.up then return nil end
    return { forward = 0, right = 0, up = known.up }
end

---Is this the riding mod's own creature (an exact record id), whose saddle
---and animations were authored together? Then its PROFILE saddle stands.
function M.isAuthoredMount(recordId)
    return recordId ~= nil and M.MOUNT_TYPE_BY_RECORD[recordId:lower()] ~= nil
end

-- A measured back is trusted inside these bounds (units above the origin);
-- anything else is a ray that missed the body and hit something under it.
M.MEASURED_SADDLE = { min = 8, max = 2000, clearance = 2 }

-- MEASURED BACKS (2026-11-15): where the rider goes on 20 vanilla creatures,
-- measured on the drawn meshes in OpenMW 0.52 (rendering rays nose to tail,
-- the creature standing, saddlePointFromSamples). Used when the live
-- measurement is not available (a ray that missed, first person under a
-- netch). They beat the compiled table, whose single 0.86-of-the-box fraction
-- is off by 14 units on average over these and by 58 on a clannfear, and the
-- type profiles where those were guesses (boar 95 against a measured 58,
-- kagouti 120 against 146).
M.MEASURED_BACKS = {
    ["scrib"]            = { forward = 3,   up = 31 },
    ["rat"]              = { forward = -5,  up = 37 },
    ["mudcrab"]          = { forward = 0,   up = 85 },
    ["kwama forager"]    = { forward = -16, up = 50 },
    ["bm_wolf_grey"]     = { forward = -2,  up = 55 },
    ["nix-hound"]        = { forward = 29,  up = 103 },
    ["clannfear"]        = { forward = -18, up = 56 },
    ["bm_frost_boar"]    = { forward = 5,   up = 58 },
    ["guar"]             = { forward = 42,  up = 114 },
    ["alit"]             = { forward = -49, up = 129 },
    ["durzog_war"]       = { forward = -17, up = 104 },
    ["kagouti"]          = { forward = 39,  up = 146 },
    ["shalk"]            = { forward = 11,  up = 45 },
    ["kwama warrior"]    = { forward = 20,  up = 138 },
    ["bm_bear_black"]    = { forward = 19,  up = 112 },
    ["bm_horker"]        = { forward = 25,  up = 38 },
    ["centurion_spider"] = { forward = -11, up = 52 },
    ["netch_betty"]      = { forward = -5,  up = 323 },
    ["netch_bull"]       = { forward = 54,  up = 763 },
    ["cliff racer"]      = { forward = -64, up = 327 },
}

---@param measuredForward number|nil where along the back measuredUp was taken
---@param fit table|nil { up, forward, seatLift } the category's offsets and the
---       animation set's seat lift; added to a MEASURED saddle only
---@return table saddle {forward, right, up}, string source
function M.chooseSaddle(recordId, mountType, measuredUp, compiled, boxed, measuredForward, fit)
    local prof = M.profileFor(mountType)
    if mountType and M.isAuthoredMount(recordId) then
        return prof.saddle, "authored"
    end
    local m = M.MEASURED_SADDLE
    if type(measuredUp) == "number" and measuredUp >= m.min and measuredUp <= m.max then
        local fwd = type(measuredForward) == "number" and measuredForward
            or (mountType and prof.saddle.forward or 0)
        local lift = (fit and fit.seatLift) or m.clearance
        return { forward = fwd + ((fit and fit.forward) or 0), right = 0,
                 up = measuredUp + lift + ((fit and fit.up) or 0) }, "measured"
    end
    local known = recordId and M.MEASURED_BACKS[recordId:lower()]
    if known then
        local lift = (fit and fit.seatLift) or m.clearance
        return { forward = known.forward + ((fit and fit.forward) or 0), right = 0,
                 up = known.up + lift + ((fit and fit.up) or 0) }, "table"
    end
    if mountType and not (prof.preferCompiled and compiled) then return prof.saddle, "profile" end
    if compiled then return compiled, "compiled" end
    if boxed then return boxed, "box" end
    return prof.saddle, "default"
end

function M.profileFor(mountType)
    local p = mountType and M.PROFILE[mountType]
    if not p then
        return {
            saddle   = {
                forward = DEFAULT_PROFILE.saddle.forward,
                right   = DEFAULT_PROFILE.saddle.right,
                up      = DEFAULT_PROFILE.saddle.up,
            },
            turnRate = DEFAULT_PROFILE.turnRate,
            flying   = DEFAULT_PROFILE.flying,
        }
    end
    local sd = p.saddle or DEFAULT_PROFILE.saddle
    return {
        saddle   = { forward = sd.forward, right = sd.right, up = sd.up },
        turnRate = p.turnRate or DEFAULT_PROFILE.turnRate,
        flying   = p.flying == true,
        preferCompiled = p.preferCompiled == true,
    }
end

-- ---------------------------------------------------------------------------
-- SADDLE FROM THE BOUNDING BOX
-- ---------------------------------------------------------------------------
local SADDLE_TOP_FRACTION = 0.72

local reportedBoxes = {}

---@param mount any a creature object (any context -- getBoundingBox is on Object)
---@return table|nil saddle `{forward, right, up}`, or nil if the box is unusable
function M.saddleFromBoundingBox(mount)
    if not mount then return nil end

    local box = mount:getBoundingBox()
    if not box or not box.halfSize or not box.center then return nil end
    if not (box.halfSize.z > 0) then return nil end

    local centreAboveOrigin = box.center.z - mount.position.z
    local up = centreAboveOrigin + box.halfSize.z * SADDLE_TOP_FRACTION

    local saddle = { forward = 0, right = 0, up = up }

    local id = mount.recordId
    if id and not reportedBoxes[id] then
        reportedBoxes[id] = true
        print(string.format(
            "[WhyWalk] '%s' has no mount profile; saddle derived from its"
            .. " bounding box as up = %.1f (box half-height %.1f, centre %.1f"
            .. " above origin). To pin it down, add it to"
            .. " whywalk_shared.M.PROFILE with"
            .. " saddle = { forward = 0, right = 0, up = %.0f }.",
            tostring(id), up, box.halfSize.z, centreAboveOrigin, up))
    end

    return saddle
end

---@param mountType string|nil
---@param state string
---@param rng function|nil
---@param hasGroup function|nil `animation.hasGroup` bound to the actor.
---@param animSet string|nil a key of M.ANIM_SETS chosen by the size category;
---       used instead of the mount type's own set (see M.animSetFor).
---@return string|nil group, boolean|nil hold  hold: play from the end and keep the last frame
function M.resolveAnim(mountType, state, rng, hasGroup, animSet)
    local set = (animSet and M.ANIM_SETS[animSet]) or (mountType and M.RIDE_ANIM[mountType])

    if set and set[state] == false then return nil end

    local function pick(value)
        if value == nil or value == false then return nil end
        local list
        if type(value) ~= "table" or value.group then list = { value } else list = value end

        local usable = {}
        for _, g in ipairs(list) do
            local name = type(g) == "table" and g.group or g
            if not hasGroup or hasGroup(name) then usable[#usable + 1] = g end
        end

        local n = #usable
        if n == 0 then return nil end
        local chosen = n == 1 and usable[1] or usable[(rng or math.random)(n)]
        if type(chosen) == "table" then return chosen.group, chosen.hold == true end
        return chosen, false
    end

    local group, hold = nil, nil
    if set then group, hold = pick(set[state]) end
    if group then return group, hold end

    if not M.TUNING.useFallbackAnim then return nil end
    return pick(M.FALLBACK_ANIM[state])
end

function M.allJumpGroups()
    local seen, out = {}, {}
    local function collect(set)
        local v = set and set[S.JUMP]
        if v == nil or v == false then return end
        for _, g in ipairs(type(v) == "table" and v or { v }) do
            if not seen[g] then seen[g] = true; out[#out + 1] = g end
        end
    end
    for _, set in pairs(M.RIDE_ANIM) do collect(set) end
    collect(M.FALLBACK_ANIM)
    return out
end

-- ---------------------------------------------------------------------------
-- VESSEL STANCES (WhyWalk Boats)
-- ---------------------------------------------------------------------------
M.VESSEL_GROUP = {
    GONDOLA       = "gondola1",   -- poling, straight ahead
    GONDOLA_RIGHT = "gondolar",   -- poling, turning to starboard
    GONDOLA_LEFT  = "gondolal",   -- poling, turning to port

    -- xRowing1.kf (and xBeastRowing1.kf for the beast skeleton), all six
    -- skeleton folders. Five segments laid end to end in one clip:
    --
    --     0.000- 2.833  rowingidle   oars shipped          (no loop keys)
    --     3.667-10.533  rowing1      pulling ahead         loop 4.167- 9.833
    --    10.833-13.700  rowingr      starboard oar         loop 11.700-13.000
    --    13.733-16.333  rowingl      port oar              loop 14.500-15.833
    --    16.667-19.300  rowslow      pulling ahead, gently loop 17.467-18.800
    --
    ROW_IDLE      = "rowingidle",
    ROW_STROKE    = "rowing1",
    ROW_SLOW      = "rowslow",
    ROW_RIGHT     = "rowingr",
    ROW_LEFT      = "rowingl",
}
local VG = M.VESSEL_GROUP

M.VESSEL_KEY_CANDIDATES = {
    { start = "loop start", stop = "loop stop" },
    { start = "start",      stop = "stop" },
}

-- base   - straight ahead, or stopped. A LIST means the first group the
--          skeleton has (animation.hasGroup), for packs that may be absent.
-- left   - rudder to port. Optional: absent means base.
-- right  - rudder to starboard. Optional: absent means base.
-- stroke - throttle ahead, at speed. Optional: absent means base.
-- slow   - throttle ahead, below hull speed. Optional: absent means stroke.
-- back   - throttle astern. Optional: absent means base.
-- Lower case throughout: OpenMW stores group names lower-cased.
local VESSEL_STANCE_BY_NAME = {
    gondola = {
        base  = VG.GONDOLA,
        left  = VG.GONDOLA_LEFT,
        right = VG.GONDOLA_RIGHT,
    },

    -- Vanilla; always present. Any vessel without a stance of its own.
    stand = {
        base = { "idle" },
    },

    sit = {
        base = { "vasittingfloor", "idle" },
    },

    -- -----------------------------------------------------------------------
    -- RIDING AS A PASSENGER
    -- -----------------------------------------------------------------------
    passenger = {
        base = { "rasit2", "vasittingfloor", "idle" },
    },

    -- -----------------------------------------------------------------------
    -- ROWING
    -- -----------------------------------------------------------------------
    rowing = {
        base   = VG.ROW_IDLE,
        stroke = VG.ROW_STROKE,
        slow   = VG.ROW_SLOW,
        left   = VG.ROW_LEFT,
        right  = VG.ROW_RIGHT,
    },
}

local VESSEL_FIELDS = { "base", "left", "right", "stroke", "slow", "back" }

local function validateVesselStances(byName)
    for name, s in pairs(byName) do
        if type(s) ~= "table" then
            error(("[WhyWalk] vessel stance '%s' is %s, expected table"):format(name, type(s)))
        end
        if s.base == nil then
            error(("[WhyWalk] vessel stance '%s' has no 'base' group"):format(name))
        end
        for _, field in ipairs(VESSEL_FIELDS) do
            local v = s[field]
            if v ~= nil then
                local list = type(v) == "table" and v or { v }
                if #list == 0 then
                    error(("[WhyWalk] vessel stance '%s'.%s is an empty list"):format(name, field))
                end
                for _, g in ipairs(list) do
                    if type(g) ~= "string" or g ~= g:lower() then
                        error(("[WhyWalk] vessel stance '%s'.%s '%s' must be a lower-case group name")
                            :format(name, field, tostring(g)))
                    end
                end
            end
        end
    end
    if not byName.stand then
        error("[WhyWalk] a 'stand' vessel stance is required (the fallback)")
    end
    return byName
end

M.VESSEL_STANCE = validateVesselStances(VESSEL_STANCE_BY_NAME)

M.VESSEL_TUNING = {
    minPoseTime = 0.3,
}

function M.buildVesselLayer(anim)
    local BG, P = anim.BONE_GROUP, anim.PRIORITY
    return {
        priority = {
            [BG.LowerBody] = P.Weapon,
            [BG.Torso]     = P.Hit,
            [BG.LeftArm]   = P.Hit,
            [BG.RightArm]  = P.Hit,
        },
        blendMask = anim.BLEND_MASK.All,
    }
end

---@param stance table an entry of M.VESSEL_STANCE
---@param turn number -1 port, 0, 1 starboard
---@param throttle number -1 astern, 0, 1 ahead
---@param fast boolean|nil at or above hull speed. nil means yes, which keeps
---       every caller that predates the speed band selecting `stroke`.
function M.vesselField(stance, turn, throttle, fast)
    if turn < 0 and stance.left then return "left" end
    if turn > 0 and stance.right then return "right" end
    if throttle > 0 then
        if fast == false and stance.slow then return "slow" end
        if stance.stroke then return "stroke" end
        -- A stance with `slow` but no `stroke` uses it at any speed.
        if stance.slow then return "slow" end
    end
    if throttle < 0 and stance.back then return "back" end
    return "base"
end

function M.resolveVesselGroup(stanceName, field, hasGroup)
    local stance = M.VESSEL_STANCE[stanceName] or M.VESSEL_STANCE.stand
    local value = stance[field] or stance.base
    for _, g in ipairs(type(value) == "table" and value or { value }) do
        if hasGroup(g) then return g end
    end
    if stance ~= M.VESSEL_STANCE.stand then
        return M.resolveVesselGroup("stand", "base", hasGroup)
    end
    return nil
end

return M
