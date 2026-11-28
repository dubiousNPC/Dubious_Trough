---@omw-context none
--[[
    whywalk_anim.lua -- rider and vessel animation tables, and the pure helpers
    that choose a group from them

    Core's (2026-11-24). ridingAnim.lua is the pose server for every WhyWalk
    module -- Mounts' riders, Boats' pilots, Shipping's and Fleet's passengers
    and crew -- so the tables it reads live in Core. Mounts' whywalk_shared
    re-exports all of this unchanged.

    Dependency-free (---@omw-context none): no openmw.* requires.
]]

local M = {}

-- useFallbackAnim: a rider whose set has no group for a state takes the
-- horse straddle's.
M.TUNING = { useFallbackAnim = true }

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
