---@omw-context none
--[[
    whywalk_shared.lua -- data + pure helpers for WhyWalk

    Dependency-free by design (---@omw-context none): no openmw.* requires at
    all, so global, player and mount scripts can all require it. Callers inject
    anything engine-shaped (content-file predicates, RNG) rather than this file
    reaching for it.

    Owns: mount classification, saddles, size categories, per-type tuning.
    The rider animation groups are Core's whywalk_anim, re-exported.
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
-- The rider animation tables and the vessel stances are Core's (2026-11-24):
-- Core's ridingAnim is the pose server for every module, so they live in
-- 00 Core/scripts/WhyWalk/whywalk_anim.lua. Re-exported here unchanged, so
-- `shared.STATE`, `shared.resolveAnim` and the rest read as before.
local anim = require('scripts.WhyWalk.whywalk_anim')

local M = {}
for k, v in pairs(anim) do M[k] = v end

M.CREATURES = creatures
local T = M.MOUNT_TYPE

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
local MOUNT_TUNING = {
    freeRideEnabled = true,
    freeRideRange   = 400,

    useLevitation      = true,

    suppressMountAI = true,

    dismountClearance = 115,   -- sideways offset when stepping off
    maxRiderDrift     = 700,   -- hard resync distance
}

-- The animation module's TUNING (useFallbackAnim) is the same table, so a
-- caller that sets shared.TUNING.useFallbackAnim still reaches resolveAnim.
M.TUNING = anim.TUNING
for k, v in pairs(MOUNT_TUNING) do M.TUNING[k] = v end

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


return M
