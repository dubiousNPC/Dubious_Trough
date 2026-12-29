---@omw-context none

-- The climbing presentation's rules (F2 stage 1, #17; revision 1, sections 4
-- to 8, as PROPOSAL revisions 2 to 5 amend them): the owned groups, the
-- profiles, who owns each bone, the climbing-up rate and the full-body
-- fallback's window. Plain data in, plain answers out; the PLAYER presenter,
-- scripts/RopeArrow/player/climbAnimation.lua, owns every engine call.
local ClimbPresentation = {}

-- The rope groups (animations/<skeleton>/xRopeArrowCLIMB.kf, the tweaked
-- Parkourwind [pw] climb with root motion), lowercase: playback lowercases its
-- name, but cancel, setSpeed and isPlaying match it exactly (revision 1,
-- section 6). FLOW's xParkourwind2CLIMB.kf defines the same names without root
-- motion; the engine takes a group from the last source it added, and it adds a
-- folder's KFs in sorted lowercase order, so xropearrowclimb.kf wins.
ClimbPresentation.GROUPS = { idle = "pwropeidle", down = "pwropedwn", up = "pwropeup", up2 = "pwropeup2" }
ClimbPresentation.ASCENT_GROUPS = { ascent_1 = "pwropeup", ascent_2 = "pwropeup2" }
-- Every rope group we own; a grab needs only idle, down and its selected ascent.
ClimbPresentation.OWNED_GROUPS = { "pwropeidle", "pwropedwn", "pwropeup", "pwropeup2" }
-- The moving loops' root motion, measured on Bip01 (kfmotion, 2026-12-17):
-- forward (+Y) travel per loop and the loop's length (loop start to loop
-- stop), the third-person clips'. The engine moves a body whose legs such a
-- clip owns at travel / loop x its rate, and turns that travel toward the
-- movement state's direction, never against it: a backward command still
-- carries the clip forward. The first-person clips have no root motion.
ClimbPresentation.ROOT_TRAVEL = { pwropeup = 199.8, pwropeup2 = 199.9, pwropedwn = 199.8 }
ClimbPresentation.ROOT_LOOP = { pwropeup = 1.967, pwropeup2 = 2.333, pwropedwn = 1.933 }
function ClimbPresentation.rootSpeed(group)
    local travel, loop = ClimbPresentation.ROOT_TRAVEL[group], ClimbPresentation.ROOT_LOOP[group]
    if travel == nil or loop == nil then return nil end
    return travel / loop
end
-- Stage 2's groups (R6.6, R7.5, O14): the three mantle clips, 0.4 s one-shots
-- of which a mantle plays one at random, and the ledge hang, a loop played at
-- Parkourwind's 0.7 (its playerAnim.lua:26-32). They are checked apart from
-- the rope's: without them only M2 is off.
-- Parkourwind's own mantle and wall hang (xParkourwind2MANTLE2.kf, the same
-- file FLOW ships), which FLOW also plays.
ClimbPresentation.MANTLE_CLIPS = { "pwmantle1", "pwmantle2", "pwmantle3" }
ClimbPresentation.LEDGE_HANG = "pwwallhangidle"
ClimbPresentation.LEDGE_HANG_RATE = 0.7
ClimbPresentation.MANTLE_GROUPS = { "pwmantle1", "pwmantle2", "pwmantle3", "pwwallhangidle" }
-- The start-up sweep cancels the rope groups (revision 1, section 6; R6.6).
-- Not the mantle groups: FLOW plays them, and a sweep must not end its moves.
ClimbPresentation.SWEPT_GROUPS = {}
local OWNED = {}
for _, list in ipairs({ ClimbPresentation.OWNED_GROUPS, ClimbPresentation.MANTLE_GROUPS }) do
    for _, group in ipairs(list) do OWNED[group] = true end
end
for _, group in ipairs(ClimbPresentation.OWNED_GROUPS) do
    ClimbPresentation.SWEPT_GROUPS[#ClimbPresentation.SWEPT_GROUPS + 1] = group
end
ClimbPresentation.MANTLE_GROUP = {}
for _, group in ipairs(ClimbPresentation.MANTLE_GROUPS) do ClimbPresentation.MANTLE_GROUP[group] = true end

-- A one-shot's progress (R7.5): its elapsed time times its rate over its
-- length, clamped to 1 and never wrapped, so a reconstruction after its end
-- plays it from 1, which holds the last pose at once.
function ClimbPresentation.oneShotProgress(progress, dt, rate, length)
    return math.min(1, progress + dt * rate / length)
end

-- The clip follows the travel (the owner's "Clip follows the travel",
-- 2026-10-16): the speed that brings a one-shot from its completion to the
-- share of the finish the body has covered by the next frame, taking this
-- frame's time for the next one. Never negative, so it pauses when the body
-- does, and at most MANTLE_FOLLOW_LIMIT times the planned rate, so a clip
-- behind the body catches up without a snap. Preference.
ClimbPresentation.MANTLE_FOLLOW_LIMIT = 3
function ClimbPresentation.followRate(completion, covered, dt, length, planned)
    local needed = (covered - completion) * length / dt
    return math.max(0, math.min(needed, planned * ClimbPresentation.MANTLE_FOLLOW_LIMIT))
end

ClimbPresentation.BONES = { "LowerBody", "Torso", "LeftArm", "RightArm" }

-- The "Animation profile" choice (R2.11). Off is today's presentation.
ClimbPresentation.PROFILE_ITEMS = { "off", "hybrid", "full_body" }
ClimbPresentation.DEFAULT_PROFILE = "full_body"
-- Priorities by animation.PRIORITY name, per bone group, with mask All.
-- Hybrid (revision 1, section 2): LowerBody at Jump wins over idle (Default),
-- yields to movement (5) while travelling and to hits (6); the arms stay at
-- Block. Full body (R2.11): LowerBody at Weapon, above Movement and Hit, so
-- the grip holds through hits (O3); everything below Knockdown, so
-- knockdown, knockout, torch (O4), storm and death layer over it. Both arrays
-- differ from scalar Block (Parkourwind and the engine's shield) and scalar
-- Weapon (Parkourwind's vaults), so neither evicts them (A5).
ClimbPresentation.PROFILES = {
    hybrid = { LowerBody = "Jump", Torso = "Block", LeftArm = "Block", RightArm = "Block" },
    full_body = { LowerBody = "Weapon", Torso = "Block", LeftArm = "Block", RightArm = "Block" },
}

-- Which priorities a clip plays with (2026-12-17). Full body gives the legs
-- and the root only to a moving loop with root motion, in a third-person
-- view: that clip then sets the speed. Every other clip (the idle, the ledge
-- hang, the mantle's, any clip in first person, whose clips have no root
-- motion) keeps the legs below Movement as Hybrid does, so an orbit, a
-- mantle's finish or a first-person climb moves on the engine's walk.
-- First person (2026-12-28): Full body too. The first-person clips have no
-- root motion and only show the hands; with "player movement ignores
-- animation" on (FLOW's recommended setting) the engine moves the body
-- anyway. With it off they stop the climb, and the first-person fallback
-- (`firstPersonHybrid`, its own session latch) makes first person Hybrid
-- without touching third person.
function ClimbPresentation.clipProfile(profile, clip, firstPerson, firstPersonHybrid)
    if profile ~= "full_body" then return profile end
    if firstPerson and firstPersonHybrid then return "hybrid" end
    if clip ~= nil and ClimbPresentation.ROOT_TRAVEL[clip] ~= nil then return "full_body" end
    return "hybrid"
end

function ClimbPresentation.validProfile(profile)
    for _, item in ipairs(ClimbPresentation.PROFILE_ITEMS) do
        if item == profile then return true end
    end
    return false
end

-- The selected profile, unless the full-body fallback latched it for this
-- game session (R3.2, R4.1): only Full body falls back, and only to Hybrid.
function ClimbPresentation.effectiveProfile(selected, latched)
    if selected == "full_body" and latched == "full_body" then return "hybrid" end
    return selected
end

-- Native background (R5.2): the groups OpenMW's character controller plays
-- for idle, movement, turning and jumping (character.cpp: movementStateTo-
-- AnimGroup 125-185, idleStateToAnimGroup 248-262, refreshJumpAnims 509-514),
-- each optionally followed by a weapon short group (weapontype.cpp), or, for a
-- spellcasting stance's turns, led by "spell" (character.cpp:676-689). They
-- are what plays before the first acquisition and right after a rebuild
-- (npcanimation.cpp:288-301, 428-434; character.cpp:2753-2776).
local IDLE_BASES = { "idle", "idleswim", "idlesneak" }
local MOVEMENT_BASES = {}
for _, gait in ipairs({ "walk", "run", "sneak", "swimwalk", "swimrun" }) do
    for _, direction in ipairs({ "forward", "back", "left", "right" }) do
        MOVEMENT_BASES[#MOVEMENT_BASES + 1] = gait .. direction
    end
end
for _, turn in ipairs({ "turnleft", "turnright", "swimturnleft", "swimturnright" }) do
    MOVEMENT_BASES[#MOVEMENT_BASES + 1] = turn
end
local SHORT_GROUPS = { "", "1h", "spell", "hh", "1s", "1b", "2c", "2b", "2w", "bow", "crossbow", "1t" }
local BACKGROUND = {}
local function addBackground(base, kind)
    for _, suffix in ipairs(SHORT_GROUPS) do BACKGROUND[base .. suffix] = kind end
end
for _, base in ipairs(IDLE_BASES) do addBackground(base, "idle") end
for _, base in ipairs(MOVEMENT_BASES) do addBackground(base, "movement") end
addBackground("jump", "jump")
for _, turn in ipairs({ "turnleft", "turnright" }) do BACKGROUND["spell" .. turn] = "movement" end
-- Each stance's own group (weapontype.cpp's long groups), which its equip,
-- unequip and attacks play at Weapon, with LowerBody at WeaponLowerBody for a
-- biped: below the rope on every bone (character.cpp:1350-1356). The grab's
-- unequip plays it before the first acquisition (1386-1406), and the engine
-- disables it when the unequip completes (1858-1861).
for _, group in ipairs({ "pickprobe", "spellcast", "handtohand", "shortbladeonehand", "weapononehand",
    "bluntonehand", "weapontwohand", "blunttwohand", "weapontwowide", "bowandarrow", "crossbow", "throwweapon" }) do
    BACKGROUND[group] = "weapon"
end
ClimbPresentation.BACKGROUND = BACKGROUND

-- Reactions layer over the rope on any bone (R5.2): a hit (hitN, swimhitN;
-- character.cpp:325-336, 460-466), a block (shield), a knockdown or knockout
-- (hitStateToAnimGroup, 220-245) and death (deathStateToAnimGroup, 189-217).
local REACTIONS = { shield = true, knockdown = true, knockout = true, swimknockdown = true, swimknockout = true,
    swimdeath = true, swimdeathknockdown = true, swimdeathknockout = true, deathknockdown = true,
    deathknockout = true, death1 = true, death2 = true, death3 = true, death4 = true, death5 = true }
local function reaction(group)
    return REACTIONS[group] == true or group:match("^hit%d+$") ~= nil or group:match("^swimhit%d+$") ~= nil
end

-- One bone's owner, by name only: getActiveGroup returns no provenance
-- (animationbindings.cpp:184-188), so a foreign clip named like ours or like
-- a native group is indistinguishable (R4.3's stated limit).
--   "rope"       the owned clip;
--   "allowed"    an expected layer: the torch on LeftArm (character.cpp:1336-
--                1341; O4), the storm brace on Torso and RightArm (1184-1224),
--                a reaction on any bone, and in Hybrid native movement or a
--                jump on LowerBody. A grab while falling turns the jump into
--                its landing, played at Jump from "loop stop" to "stop" and
--                then disabled (529-533, 2239-2293); it ties the hybrid's
--                LowerBody, and a tie goes to the first name;
--   "background" native idle, movement, turning or jumping, or a stance's
--                own group;
--   "conflict"   anything else, another owned name included.
function ClimbPresentation.classify(group, bone, profile, owned)
    if group == nil or group == "" then return "background" end
    if owned ~= nil and group == owned then return "rope" end
    if OWNED[group] then return "conflict" end
    if reaction(group) then return "allowed" end
    if group == "torch" and bone == "LeftArm" then return "allowed" end
    if group == "idlestorm" and (bone == "Torso" or bone == "RightArm") then return "allowed" end
    local background = BACKGROUND[group]
    if (background == "movement" or background == "jump") and bone == "LowerBody" and profile == "hybrid" then
        return "allowed"
    end
    if background ~= nil then return "background" end
    return "conflict"
end

-- The verdict on every bone the profile holds (all four; R5.2):
--   "healthy"  the owned clip plays, and every bone is it or an allowed layer
--              (a wholly allowed layering is healthy too, R5.4);
--   "absent"   the owned clip is not playing (or there is none yet), and every
--              bone is native background or an allowed layer: compatible;
--   "conflict" any one bone is a conflict, or a native owner holds a bone the
--              playing clip should hold.
-- Returns the verdict, and for a conflict the bone and its group.
function ClimbPresentation.assess(owners, profile, owned, ownedPlaying)
    local healthy = ownedPlaying == true
    for _, bone in ipairs(ClimbPresentation.BONES) do
        local group = owners[bone]
        local class = ClimbPresentation.classify(group, bone, profile, owned)
        if class == "conflict" then return "conflict", bone, group end
        if class == "background" and ownedPlaying then return "conflict", bone, group end
        if class ~= "rope" and class ~= "allowed" then healthy = false end
    end
    if healthy then return "healthy" end
    return "absent"
end

-- Climbing up without root motion (R3.4, O6): the clip at the body's speed
-- over the clip's own stride (its root travel per loop), no floor, and a
-- ceiling of 1.0.
ClimbPresentation.ASCENT_RATE_CEILING = 1
function ClimbPresentation.ascentRate(speed, clip)
    if not (speed > 0) then return 0 end
    local stride = ClimbPresentation.rootSpeed(clip)
    if stride == nil then return 0 end
    return math.min(ClimbPresentation.ASCENT_RATE_CEILING, speed / stride)
end
-- A root-motion clip's rate (2026-12-17): the commanded speed over the clip's
-- root speed, with no ceiling, since this rate is the body's speed. It comes
-- from the command, never from the observed travel, which it sets.
function ClimbPresentation.rootMotionRate(speed, clip)
    local stride = ClimbPresentation.rootSpeed(clip)
    if stride == nil or not (speed > 0) then return 0 end
    return speed / stride
end
-- Climbing down without root motion: Hybrid holds the pose (revision 1,
-- section 5; R3.4).
function ClimbPresentation.descentRate(profile)
    return profile == "full_body" and 1 or 0
end

-- The cadence's timing (revision 1, section 5; Preference): a hold freezes the
-- clip for at most the short-hold grace, and the travel observation spans at
-- most the window, so a continuous valid zero reaches idle within 0.25 s. A
-- start may run on the command's own speed for at most the provisional time
-- while it waits for a valid observation.
ClimbPresentation.SHORT_HOLD_GRACE = 0.15
ClimbPresentation.OBSERVATION_WINDOW = 0.10
ClimbPresentation.PROVISIONAL_TIME = 0.15
-- A measured speed at or below this, along the command, counts as no
-- progress. The window holds at least one physics step of travel at 60 Hz.
ClimbPresentation.PROGRESS_SPEED = 0.5

-- The full-body fallback's window (R5.1, replacing R4.1's accumulation):
-- eligible intervals add their simulation time, commanded distance and path
-- length (each interval's own displacement length, which cannot cancel). Over
-- 0.5 units of path restarts it, as does an excluded interval. It fires at
-- 0.25 s, at least 1 unit commanded, and within 0.5 units of path. A
-- starting tolerance, not an engine contract (R5.1).
ClimbPresentation.FALLBACK_TIME = 0.25
ClimbPresentation.FALLBACK_COMMANDED = 1
ClimbPresentation.FALLBACK_PATH = 0.5
-- Progress along the commands, in one attachment's eligible intervals, that
-- proves Full body moves the body; the fallback is then off for the session
-- (B27, #48). Preference.
ClimbPresentation.FALLBACK_PROOF = 2

function ClimbPresentation.newFallbackWindow()
    local window = { time = 0, commanded = 0, path = 0 }
    function window.restart()
        window.time, window.commanded, window.path = 0, 0, 0
    end
    -- Adds one interval; nil for an excluded one. Returns true when it fires.
    function window.add(duration, commanded, path)
        if duration == nil then
            window.restart()
            return false
        end
        window.time = window.time + duration
        window.commanded = window.commanded + commanded
        window.path = window.path + path
        if window.path > ClimbPresentation.FALLBACK_PATH then
            window.restart()
            return false
        end
        return window.time >= ClimbPresentation.FALLBACK_TIME
            and window.commanded >= ClimbPresentation.FALLBACK_COMMANDED
    end
    return window
end

ClimbPresentation.FALLBACK_MESSAGE = "Full-body climbing stopped making progress, so Rope Arrow switched to Hybrid."
    .. " The climbing animations' root motion may be missing or overridden by another mod."

return ClimbPresentation
