---@omw-context player
--[[
    whywalk_player.lua -- input, targeting, rider state

    ZERO per-frame handlers. Both reference implementations (Devilish and
    Sturdy Steed) run three: player onFrame + mount onUpdate + global onUpdate.
    The player-side one exists in both purely to poll held movement keys and
    re-send the same control values every frame.

    WHEN NOT MOUNTED THIS FILE COSTS: nothing. No handler runs until a key is
    pressed or the activate trigger fires.
]]

local self   = require('openmw.self')
local core   = require('openmw.core')
local input  = require('openmw.input')
local anim   = require('openmw.animation')
local types  = require('openmw.types')
local async  = require('openmw.async')
local nearby = require('openmw.nearby')
local util   = require('openmw.util')
local I      = require('openmw.interfaces')
local ui     = require('openmw.ui')
local storage = require('openmw.storage')

local shared = require('scripts.WhyWalk.whywalk_shared')
local yamlFolderParser = require('scripts.WhyWalk.utils.yamlFolderParser')   -- 00 Core

local TUNING = shared.TUNING

local EV = {
    REQUEST_MOUNT   = 'WhyWalk_RequestMount',
    REQUEST_DISMOUNT= 'WhyWalk_RequestDismount',
    CONTROL         = 'WhyWalk_Control',
    MOUNTED         = 'WhyWalk_Mounted',
    DISMOUNTED      = 'WhyWalk_Dismounted',
    MOUNT_REFUSED   = 'WhyWalk_MountRefused',
    PLAYER_SEATED   = 'WhyWalk_PlayerSeated',
    DISMOUNT_START  = 'WhyWalk_DismountStart',
}

local DEBUG = false

-- ---------------------------------------------------------------------------
-- SETTINGS
-- ---------------------------------------------------------------------------
-- Mounts' own page. The storage groups keep their names, so settings saved
-- on the shared WhyWalk page are kept.
local L10N_CONTEXT   = "WhyWalkMounts"
local SETTINGS_PAGE  = "WhyWalkCreatures"
local SETTINGS_GROUP = "SettingsWhyWalkRiding"

I.Settings.registerPage {
    key = SETTINGS_PAGE, l10n = L10N_CONTEXT,
    name = "settings_page_name", description = "settings_page_description",
}


-- The Ride hotkey (2026-12-11): mount what you look at, or get off. A Lua
-- trigger, so it binds to a keyboard key, a mouse button or a controller
-- button in the settings below. With "Mount and dismount with" set to
-- hotkeys, it is the only way on and off, and Activate is left alone.
local RIDE_TRIGGER = "WhyWalk_Ride"
if not input.triggers[RIDE_TRIGGER] then
    input.registerTrigger {
        key = RIDE_TRIGGER, l10n = L10N_CONTEXT,
        name = "trigger_ride_name", description = "trigger_ride_description",
    }
end

I.Settings.registerGroup {
    key              = SETTINGS_GROUP,
    page             = SETTINGS_PAGE,
    l10n             = L10N_CONTEXT,
    name             = "riding_group_name",
    description      = "riding_group_description",
    permanentStorage = true,
    order            = -1,          -- above the camera group
    settings = {
        {
            key         = "ALLOW_INTERIORS",
            name        = "riding_interiors_name",
            description = "riding_interiors_description",
            renderer    = "checkbox",
            default     = false,
        },
        {
            key         = "BLACKLIST_IDS",
            name        = "riding_blacklist_name",
            description = "riding_blacklist_description",
            renderer    = "whywalk_textSet_V1",
            default     = {},
            argument    = { lower = true },
        },
        {
            key         = "WHITELIST_IDS",
            name        = "riding_whitelist_name",
            description = "riding_whitelist_description",
            renderer    = "whywalk_textSet_V1",
            default     = {},
            argument    = { lower = true },
        },
        {
            key         = "FREE_RIDE",
            name        = "riding_freeride_name",
            description = "riding_freeride_description",
            renderer    = "checkbox",
            default     = true,
        },
        {
            key         = "TAMED_ONLY",
            name        = "riding_tamedonly_name",
            description = "riding_tamedonly_description",
            renderer    = "checkbox",
            default     = false,
        },
        {
            key         = "CATEGORIES",
            name        = "riding_categories_name",
            description = "riding_categories_description",
            renderer    = "whywalk_multiCheckbox_V1",
            default     = { size_tiny = true, size_small = true, size_medium = true, size_large = true, size_huge = true },
            argument    = { l10n = L10N_CONTEXT, keys = { "size_tiny", "size_small", "size_medium", "size_large", "size_huge" } },
        },
        {
            key         = "MOUNT_CHORD",
            name        = "riding_chord_name",
            description = "riding_chord_description",
            renderer    = "select",
            default     = "sneak_activate",
            argument    = { l10n = L10N_CONTEXT, items = { "sneak_activate", "run_activate", "activate" } },
        },
        {
            key         = "ACTIVATION_MODE",
            name        = "riding_activation_name",
            description = "riding_activation_description",
            renderer    = "select",
            default     = "activate_and_hotkey",
            argument    = { l10n = L10N_CONTEXT, items = { "activate_and_hotkey", "hotkeys" } },
        },
        {
            key         = "THROW_MODE",
            name        = "riding_throw_name",
            description = "riding_throw_description",
            renderer    = "select",
            default     = "throw_all",
            argument    = { l10n = L10N_CONTEXT, items = { "throw_all", "throw_untamed", "throw_off" } },
        },
        {
            key         = "THROW_CHANCE",
            name        = "riding_throw_chance_name",
            description = "riding_throw_chance_description",
            renderer    = "number",
            default     = 1,
            argument    = { min = 0, max = 3 },
        },
        {
            key         = "WELL_TAMED_LEVEL",
            name        = "riding_well_tamed_name",
            description = "riding_well_tamed_description",
            renderer    = "number",
            default     = 6,
            argument    = { integer = true, min = 0, max = 50 },
        },
        {
            key         = "RIDE_HOTKEY",
            name        = "riding_hotkey_name",
            description = "riding_hotkey_description",
            renderer    = "inputBinding",
            default     = RIDE_TRIGGER,
            argument    = { type = "trigger", key = RIDE_TRIGGER },
        },
        {
            key         = "STEERING",
            name        = "riding_steering_name",
            description = "riding_steering_description",
            renderer    = "select",
            default     = "gradual",
            argument    = { l10n = L10N_CONTEXT, items = { "gradual", "instant" } },
        },
        {
            key         = "LOOK_LIMIT",
            name        = "riding_looklimit_name",
            description = "riding_looklimit_description",
            renderer    = "number",
            default     = 100,
            argument    = { integer = true, min = 30, max = 180 },
        },
        {
            key         = "RIDE_TOOLTIP",
            name        = "riding_tooltip_name",
            description = "riding_tooltip_description",
            renderer    = "checkbox",
            default     = true,
        },
        {
            key         = "SHOW_HINTS",
            name        = "riding_hints_name",
            description = "riding_hints_description",
            renderer    = "checkbox",
            default     = true,
        },
        {
            key         = "FLY_KEYS",
            name        = "riding_flykeys_name",
            description = "riding_flykeys_description",
            renderer    = "select",
            default     = "p37z",
            argument    = { l10n = L10N_CONTEXT, items = { "p37z", "inverted" } },
        },
    },
}

-- SIZE CATEGORIES: per-category seat offsets and rider animation set.
local SIZES_GROUP = "SettingsWhyWalkSizes"
do
    local list = {}
    for _, c in ipairs(shared.SIZE_CATEGORIES) do
        list[#list + 1] = { key = "SIZE_" .. c.key .. "_UP", name = "size_" .. c.key .. "_up_name",
            description = "size_up_description", renderer = "number", default = c.up,
            argument = { integer = true, min = -200, max = 200 } }
        list[#list + 1] = { key = "SIZE_" .. c.key .. "_FWD", name = "size_" .. c.key .. "_fwd_name",
            description = "size_fwd_description", renderer = "number", default = c.forward,
            argument = { integer = true, min = -300, max = 300 } }
        list[#list + 1] = { key = "SIZE_" .. c.key .. "_ANIM", name = "size_" .. c.key .. "_anim_name",
            description = "size_anim_description", renderer = "select", default = c.anim,
            argument = { l10n = L10N_CONTEXT, items = shared.ANIM_SET_NAMES } }
    end
    I.Settings.registerGroup {
        key = SIZES_GROUP, page = SETTINGS_PAGE, l10n = L10N_CONTEXT,
        name = "sizes_group_name", description = "sizes_group_description",
        permanentStorage = true, order = 0, settings = list,
    }
end
local sizeSettings = storage.playerSection(SIZES_GROUP)

local ridingSettings = storage.playerSection(SETTINGS_GROUP)

local function allowInteriors()
    return ridingSettings:get("ALLOW_INTERIORS") == true
end

-- getCopy, not get: get() returns a table setting as userdata. Copied once
-- per change, not per call: a tooltip asks getRideInfo every frame it shows.
local listCache = {}
local function idSet(key)
    local set = listCache[key]
    if set == nil then
        set = ridingSettings:getCopy(key)
        if type(set) ~= "table" then set = {} end
        listCache[key] = set
    end
    return set
end
ridingSettings:subscribe(async:callback(function(_, key)
    if key == nil then listCache = {} else listCache[key] = nil end
end))
local function blacklistedIds() return idSet("BLACKLIST_IDS") end

-- Lists shipped as YAML (scripts/WhyWalk/config/*.yaml), merged across every
-- file so other mods can add their own. Read once.
local yamlLists = nil
local function configLists()
    if yamlLists then return yamlLists end
    yamlLists = { black = {}, white = {} }
    -- Core's parser (Mounts needs Core); it skips a file it cannot parse itself
    local cfg = yamlFolderParser.new("scripts/WhyWalk/config/", { logTag = "[WhyWalk]", silent = true })
    cfg:load()
    yamlLists.black = cfg:getSet("blacklisted_creatures")
    yamlLists.white = cfg:getSet("whitelisted_creatures")
    return yamlLists
end

local function isWhitelisted(id)
    if not id then return false end
    id = id:lower()
    return idSet("WHITELIST_IDS")[id] == true or configLists().white[id] == true
end

local function isPlayerBlacklisted(id)
    if not id then return false end
    id = id:lower()
    return blacklistedIds()[id] == true or configLists().black[id] == true
end

local function freeRide()
    return ridingSettings:get("FREE_RIDE") ~= false
end

-- TAMED CREATURES (Lua Beast Tamer). I.Tamer is that mod's player
-- interface; isTamed is a lookup in its own roster cache. No taming mod: no
-- creature is tamed, and "Only tamed creatures" is ignored rather than
-- refusing everything.
local function tamer()
    local T = I.Tamer
    if T and type(T.isTamed) == "function" then return T end
    return nil
end
local function isTamed(obj)
    local T = tamer()
    return T ~= nil and obj ~= nil and T.isTamed(obj) == true
end
local function tamedOnly()
    return tamer() ~= nil and ridingSettings:get("TAMED_ONLY") == true
end

-- Sneak held (or toggled on: a controller's L3 click) is the default mount
-- chord. Until 2026-12-11 Sneak + Activate on a tamed creature was left to
-- Lua Beast Tamer; Tamer's orders are a plain Activate now and it asks
-- I.WhyWalk.claimsInput, so that exemption is gone.
local function sneaking()
    if input.isActionPressed(input.ACTION.Sneak) then return true end
    if input.getBooleanActionValue('Sneak') then return true end
    return self.controls ~= nil and self.controls.sneak == true
end

local function categoryEnabled(cat)
    -- multiCheckbox stores the l10n keys ("size_tiny")
    return idSet("CATEGORIES")["size_" .. cat] ~= false
end

local function categoryFit(cat, mt)
    local c = shared.SIZE_CATEGORY[cat] or shared.SIZE_CATEGORY.medium
    local up = tonumber(sizeSettings:get("SIZE_" .. cat .. "_UP")) or c.up
    local fwd = tonumber(sizeSettings:get("SIZE_" .. cat .. "_FWD")) or c.forward
    local animName = sizeSettings:get("SIZE_" .. cat .. "_ANIM") or c.anim
    local set = shared.animSetFor(mt, animName)
    local liftKey = set or ((mt == shared.MOUNT_TYPE.GUAR) and "guar" or "horse")
    return { up = up, forward = fwd, seatLift = shared.SEAT_LIFT[liftKey] or 1 }, set
end

-- ---------------------------------------------------------------------------
-- STATE
-- ---------------------------------------------------------------------------

local mounted        = false
local freeRiding     = false
local mountType      = nil
local controlsLocked = false
local levitationAdded = false
local currentMount   = nil   -- the creature being ridden (I.WhyWalk.getMount)
local riderPhase     = 'none'  -- none | mounting | mounted | dismounting
local mountingToken  = nil

local autoMove = false     -- the AutoMove key: the mount keeps going forward
local mountFlies = false
local held = { forward = false, back = false, left = false, right = false,
               up = false, down = false,
               gallop = false }
local lastSent = nil


-- ---------------------------------------------------------------------------
-- PARKOURWIND FLOW
-- ---------------------------------------------------------------------------
local FLOW_OWNER = 'WhyWalk.Core'
local function flowYield(on)
    local F = I.Flow
    if not (F and F.yield and F.resume) then return end
    if on then F.yield(FLOW_OWNER) else F.resume(FLOW_OWNER) end
end

-- ---------------------------------------------------------------------------
-- CONTROL LOCK
-- ---------------------------------------------------------------------------

local function lockControls()
    if controlsLocked then return end
    I.Controls.overrideMovementControls(true)
    controlsLocked = true
end

local function releaseControls()
    if not controlsLocked then return end
    I.Controls.overrideMovementControls(false)
    controlsLocked = false
end

-- ---------------------------------------------------------------------------
-- LEVITATION
-- ---------------------------------------------------------------------------

-- The rider is held up by a Levitate effect of magnitude 1 (the WhyWalk
-- Levitate rule: 2 or less, so Flight Animated, which flies above 2, never
-- takes it for flight). Mods that animate levitation can tell it apart with
-- I.WhyWalk.getLevitation() or the WhyWalk_RiderState event (README, "For
-- other mods"). Animated Levitation 1.0 publishes its own switch for exactly
-- this (I.AnimatedLevitation.deactivate / activate), so it is used here:
-- off for the ride, on again after, which also clears its "deactivated" flag
-- so a later real Levitate spell animates.
local function animatedLevitation(on)
    local AL = I.AnimatedLevitation
    if not AL then return end
    local f = on and AL.activate or AL.deactivate
    if type(f) == 'function' then f() end
end

local function addLevitation()
    if not TUNING.useLevitation or levitationAdded then return end
    animatedLevitation(false)
    types.Actor.activeEffects(self):modify(1, core.magic.EFFECT_TYPE.Levitate)
    levitationAdded = true
end

local function removeLevitation()
    if not levitationAdded then return end
    types.Actor.activeEffects(self):modify(-1, core.magic.EFFECT_TYPE.Levitate)
    levitationAdded = false
    animatedLevitation(true)
end

-- WhyWalk_RiderState: sent to the player's own scripts and to global scripts
-- whenever the rider's phase changes. { phase = 'mounting' | 'mounted' |
-- 'dismounting' | 'none', mounted = bool, mount = creature or nil,
-- levitation = the Levitate magnitude WhyWalk holds on the rider (0 or 1) }.
local function broadcastRiderState(phase)
    if riderPhase == phase then return end
    riderPhase = phase
    local data = { phase = phase, mounted = phase == 'mounted' or phase == 'dismounting',
        mount = currentMount, levitation = levitationAdded and 1 or 0, player = self.object }
    self.object:sendEvent('WhyWalk_RiderState', data)
    core.sendGlobalEvent('WhyWalk_RiderState', data)
end

-- ---------------------------------------------------------------------------
-- FOLLOWING THE BACK IN MOTION (2026-11-15)
-- ---------------------------------------------------------------------------
-- The saddle is measured with the creature standing. Walking and galloping it
-- bobs, and not around the standing height: measured gaps (rider seat minus
-- back) while galloping were guar -27..+1, kagouti -25..+28 -- on average the
-- rider sank into the back. Chasing the bob frame by frame would lag it, so
-- this tracks its MEAN instead: one rendering ray under the rider every
-- FOLLOW_INTERVAL, an average over about a second, and the global script
-- eases the seat to it. Only while mounted; nothing runs otherwise.
local FOLLOW_INTERVAL = 0.12
local FOLLOW_TAU = 0.8          -- seconds: the averaging time
local FOLLOW_SEND = 2           -- units of change worth telling the global
local followMount, followAcc, followMean, followSent = nil, 0, nil, nil
local followBusy = false

local function followReset(mountObj)
    followMount, followAcc, followMean, followSent, followBusy = mountObj, 0, nil, nil, false
end

local function followTick(dt)
    if not followMount or followBusy or not nearby.asyncCastRenderingRay then return end
    followAcc = followAcc + dt
    if followAcc < FOLLOW_INTERVAL then return end
    local step = followAcc
    followAcc = 0
    local m = followMount
    if not m:isValid() then return end
    local rp = self.object.position
    followBusy = true
    nearby.asyncCastRenderingRay(async:callback(function(r)
        followBusy = false
        if not mounted or followMount ~= m or not m:isValid() then return end
        if not (r and r.hit and r.hitObject == m and r.hitPos) then return end
        -- the back under the rider, relative to the CREATURE's origin: not to
        -- the rider, whose height this very correction moves (measured that
        -- way it fed back on itself and swung +-10 around the target)
        local back = r.hitPos.z - m.position.z
        local k = math.min(1, step / FOLLOW_TAU)
        followMean = followMean and (followMean + (back - followMean) * k) or back
        if not followSent or math.abs(followMean - followSent) >= FOLLOW_SEND then
            followSent = followMean
            core.sendGlobalEvent('WhyWalk_SeatBack', { player = self.object, back = followMean })
        end
    end), util.vector3(rp.x, rp.y, rp.z + 300), util.vector3(rp.x, rp.y, m.position.z - 20), { ignore = self.object })
end

-- ---------------------------------------------------------------------------
-- CONTROL INTENT
-- ---------------------------------------------------------------------------

local function intentKey(throttle, steer, gallop)
    return tostring(throttle) .. ":" .. tostring(steer) .. ":" .. tostring(gallop)
end

local function sendControl(force)
    if not mounted or freeRiding then return end

    local throttle = 0
    if held.forward and not held.back then throttle = 1
    elseif held.back and not held.forward then throttle = -1
    elseif autoMove then throttle = 1 end

    local climb = 0
    if mountFlies then
        if held.up and not held.down then climb = 1
        elseif held.down and not held.up then climb = -1 end
    end

    local steer = 0
    if held.left and not held.right then steer = -1
    elseif held.right and not held.left then steer = 1 end

    local key = intentKey(throttle, steer, held.gallop) .. ":" .. climb
    if not force and key == lastSent then return end
    lastSent = key

    core.sendGlobalEvent(EV.CONTROL, {
        player   = self.object,
        throttle = throttle,
        steer    = steer,
        gallop   = held.gallop,
        climb    = climb,
        steering = ridingSettings:get("STEERING"),
    })
end

-- ---------------------------------------------------------------------------
-- (PERSPECTIVE REPORTING -- REMOVED)
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- TARGETING
-- ---------------------------------------------------------------------------
-- Reading SharedRay issues no cast: the service already casts once per frame
-- for whoever listens. requestDistance only raises the shared ray length.

if I.SharedRay and I.SharedRay.requestDistance then
    I.SharedRay.requestDistance(TUNING.freeRideRange)
end

local function findMountTarget()
    if not (I.SharedRay and I.SharedRay.get) then return nil end
    local result = I.SharedRay.get()
    if not result or not result.hit then return nil end

    local obj = result.hitObject
    if not obj or not obj:isValid() then return nil end
    if result.distance and result.distance > TUNING.freeRideRange then return nil end
    if not types.Creature.objectIsInstance(obj) then return nil end

    if isPlayerBlacklisted(obj.recordId)
       or (shared.isBlacklisted(obj.recordId) and not isWhitelisted(obj.recordId)) then
        return nil, "blacklisted"
    end

    local mt = shared.getMountType(obj.recordId)
    if mt then return obj, mt, false end
    if TUNING.freeRideEnabled then return obj, nil, true end
    return nil
end

-- ---------------------------------------------------------------------------
-- MOUNT LIFECYCLE (driven by the global script's confirmation)
-- ---------------------------------------------------------------------------

local function onMounted(data)
    mounted    = true
    freeRiding = data and data.freeRide == true
    mountType  = data and data.mountType or nil
    mountFlies = data and data.flies == true or false
    autoMove   = false
    followReset(data and data.mount)
    -- a toggled Sneak (the chord) would otherwise still be on after the ride
    if self.controls then self.controls.sneak = false end

    -- Seeded from what is held now: an action handler fires on a CHANGE, so
    -- W held through the climb-on would otherwise not count until re-pressed.
    local function rng(a) return input.getRangeActionValue(a) > 0.5 end
    held.forward, held.back = rng('MoveForward'), rng('MoveBackward')
    held.left, held.right   = rng('MoveLeft'), rng('MoveRight')
    held.up, held.down      = false, false
    local run = input.getBooleanActionValue('Run')
    local always = storage.playerSection('SettingsOMWControls'):get('alwaysRun') == true
    held.gallop = (not mountFlies) and ((run == true) ~= always)
    lastSent = nil

    flowYield(true)
    lockControls()
    addLevitation()
    currentMount = data and data.mount or nil
    broadcastRiderState('mounted')

    self.object:sendEvent('WhyWalk_AnimMounted', {
        mount = data and data.mount, mountType = mountType, freeRide = freeRiding,
        transition = data and data.transition, animSet = data and data.animSet,
    })

    if not freeRiding then sendControl(true) end
end

local function onDismountStart(data)
    self.object:sendEvent('WhyWalk_AnimDismountStart', data or {})
    broadcastRiderState('dismounting')
end

-- AI WAITING (2026-12-12). A ridden creature's AI is off and comes back on at
-- the dismount, when Lua Beast Tamer's Wander package for a creature told to
-- wait would walk it back to the spot it was told to wait at. Tamer
-- re-anchors the wait where you got off (Tamer_WaitHere; I.Tamer.waitHere
-- says the build has it). A following creature needs nothing.
local function reanchorTamerWait(m)
    local T = I.Tamer
    if not (m and m:isValid() and T and T.waitHere and type(T.getInfo) == 'function' and isTamed(m)) then return end
    local info = T.getInfo(m)
    if info and info.waiting then m:sendEvent('Tamer_WaitHere', {}) end
end

local function onDismounted(data)
    reanchorTamerWait(currentMount)
    mounted, freeRiding, mountType = false, false, nil
    mountFlies, autoMove = false, false
    followReset(nil)
    held.forward, held.back = false, false
    held.left, held.right   = false, false
    held.gallop             = false
    lastSent = nil

    releaseControls()
    removeLevitation()
    flowYield(false)
    self.object:sendEvent('WhyWalk_AnimDismounted', {})
    currentMount = nil
    broadcastRiderState('none')
end

-- THROWN: the global script has put the rider on the ground beside the
-- mount, away from what hit it (the dismount has already run). The fall is
-- FLOW's when FLOW offers it (I.Flow.thrown, which plans the landing from
-- Acrobatics like its own botched moves); without it, the vanilla knockdown.
local function onThrown(data)
    data = data or {}
    local L = core.l10n(L10N_CONTEXT)
    local name = data.mount and data.mount:isValid() and (types.Creature.record(data.mount) or {}).name or ''
    ui.showMessage(L(data.downed and 'msg_thrown_downed' or 'msg_thrown', { name = name }))
    local acro = types.NPC.stats.skills.acrobatics(self).modified
    local F = I.Flow
    if F and type(F.thrown) == 'function' and F.thrown({ bearing = data.bearing,
        impact = data.impact or 0.5, highSkill = acro >= 75, source = 'whywalk' }) then
        return
    end
    if not anim.hasGroup(self, 'knockdown') then return end
    anim.playBlended(self, 'knockdown', { priority = anim.PRIORITY.Scripted,
        startKey = 'start', stopKey = 'stop', blendMask = anim.BLEND_MASK.All })
end

local function onMountRefused(data)
    if riderPhase == 'mounting' then broadcastRiderState('none') end
    local reason = data and data.reason
    if reason == 'seated' then
        ui.showMessage(core.l10n(L10N_CONTEXT)('msg_seated_refused'))
    elseif reason == 'interior' then
        ui.showMessage(core.l10n(L10N_CONTEXT)('msg_interior_refused'))
    elseif reason == 'notamount' then
        ui.showMessage(core.l10n(L10N_CONTEXT)('msg_not_a_mount'))
    elseif reason == 'aggressive' then
        ui.showMessage(core.l10n(L10N_CONTEXT)(tamer() and 'msg_aggressive_refused_tame' or 'msg_aggressive_refused'))
    elseif reason == 'untamed' then
        ui.showMessage(core.l10n(L10N_CONTEXT)('msg_untamed_refused'))
    end
end

-- ---------------------------------------------------------------------------
-- INPUT
-- ---------------------------------------------------------------------------

local function hudHidden()
    return not I.UI.isHudVisible()
end

-- ---------------------------------------------------------------------------
-- WHERE THE BACK IS
-- ---------------------------------------------------------------------------
-- The rider sits ON the creature, fliers included. Its collision box says
-- little about where its back is (a clannfear's crest, a netch's tentacles),
-- so the drawn, animated mesh is asked instead: rendering rays straight down
-- at the saddle point and a little fore and aft, and the MIDDLE of the hits
-- on the creature itself. Not the highest: a guar's back rises into its neck
-- and a clannfear's into its crest, and the highest of three read 25-30 high
-- on both (measured 2026-11-12). The global script cannot cast rays, so the height (above
-- the creature's origin) travels in the mount request; nil when nothing was
-- hit, and the tables decide as before. (whywalk_shared.chooseSaddle)
local BACK_PROBE = { -20, 0, 20 }

-- WHERE ALONG THE BACK (2026-11-15): the back is sampled nose to tail
-- (whywalk_shared.SADDLE_SEARCH.samples rays, all cast at once, so the answer
-- is one frame away, not thirteen) and whywalk_shared.saddlePointFromSamples
-- picks where the rider goes. The old three rays at a fixed point -10 from the
-- origin put the rider wherever the origin happened to be: a guar's haunches,
-- a bear's rump. Measured on 20 creatures in OpenMW 0.52.
local function measureBack(target, mt, done)
    if not (nearby.asyncCastRenderingRay and target and target:isValid()) then return done(nil) end
    local o = target.position
    local yaw = target.rotation:getYaw()
    local fwdDir = util.vector3(math.sin(yaw), math.cos(yaw), 0)
    local box = target:getBoundingBox()
    local top = box and (box.center.z + box.halfSize.z) or (o.z + 400)
    local half = box and math.max(box.halfSize.x, box.halfSize.y) or 100
    local bc = box and (box.center - o) or util.vector3(0, 0, 0)
    local centreFwd = bc.x * fwdDir.x + bc.y * fwdDir.y
    local n = shared.SADDLE_SEARCH.samples
    local samples, pending = {}, n
    local function finish()
        local f, z = shared.saddlePointFromSamples(samples)
        if not z then return done(nil) end
        done(z, f)
    end
    for i = 1, n do
        local f = centreFwd + half * (2 * (i - 1) / (n - 1) - 1) * 0.95
        local q = o + fwdDir * f
        local entry = { f = f }
        samples[i] = entry
        nearby.asyncCastRenderingRay(async:callback(function(r)
            if r and r.hit and r.hitObject == target and r.hitPos then
                entry.z = r.hitPos.z - o.z
            end
            pending = pending - 1
            if pending == 0 then finish() end
        end), util.vector3(q.x, q.y, top + 200), util.vector3(q.x, q.y, o.z - 20), { ignore = self.object })
    end
end

-- ---------------------------------------------------------------------------
-- TAKE A SEAT (v0.44+): seated or lying, or still getting up
-- ---------------------------------------------------------------------------
-- A press while Take a Seat holds the player is Take a Seat's (it stands you
-- up). The global script is told too, so a mount requested by event from any
-- other mod is refused while seated rather than producing "seated and
-- mounted at once" (Take a Seat docs/tickets/0010).
local function tasBusy()
    local T = I.TakeASeat
    if not (T and T.isBusy) then return false end
    return T.isBusy() == true
end

local lastSeatedSent = nil
local function sendSeated(seated)
    seated = seated == true
    if seated == lastSeatedSent then return end
    lastSeatedSent = seated
    core.sendGlobalEvent(EV.PLAYER_SEATED, { player = self.object, seated = seated })
end

local mountTarget

-- THROWN (2026-12-12). What the global script needs to roll a throw when the
-- mount is hit: the mode, the chance multiplier, and how well tamed the
-- creature is. "Well tamed" is Lua Beast Tamer's level for the creature (it
-- climbs with every level you gain together): the chance falls off in a
-- straight line to nothing at WELL_TAMED_LEVEL (0: tamed creatures get no
-- protection). A creature that is not tamed gets the full chance.
local function throwPayload(target)
    local mode = ridingSettings:get("THROW_MODE") or "throw_all"
    local mult = tonumber(ridingSettings:get("THROW_CHANCE")) or 1
    local factor, tamerLevel = 1, nil
    local tamed = isTamed(target)
    if tamed and type(I.Tamer.getInfo) == 'function' then
        local info = I.Tamer.getInfo(target)
        tamerLevel = info and info.level or nil
        local wl = tonumber(ridingSettings:get("WELL_TAMED_LEVEL")) or 6
        if wl > 0 and tamerLevel then factor = math.max(0, 1 - tamerLevel / wl) end
    end
    return { mode = mode, mult = mult, tamed = tamed, tamedFactor = factor, tamerLevel = tamerLevel }
end

-- MOUNTING TAKES A CHORD (2026-12-04, Sneak by default since 2026-12-11): a
-- plain Activate on a creature is left to whatever else uses it (a
-- companion's inventory, a taming mod's orders); holding Sneak (or Run) as
-- you press Activate is the request to ride. Sneak suits a controller: L3,
-- held or toggled on. Run is the key itself, held, whatever "Always run"
-- says; on a controller it is the stick pushed past half. MOUNT_CHORD =
-- "activate" restores mounting on Activate alone. Dismounting is Activate
-- (or X). ACTIVATION_MODE = "hotkeys" takes all of it off Activate: the Ride
-- hotkey is then the only way on and off.
local chordHinted = false
local function chordName() return ridingSettings:get("MOUNT_CHORD") or "sneak_activate" end
local function hotkeysOnly() return ridingSettings:get("ACTIVATION_MODE") == "hotkeys" end
local function chordHeld()
    local c = chordName()
    if c == "activate" then return true end
    if c == "run_activate" then
        return input.getBooleanActionValue('Run') == true
    end
    return sneaking()
end

-- A hotkey bound to a button that also opens the inventory (a controller's B)
-- must not do both: for a moment after the Ride hotkey, the inventory that
-- opens is closed again. shouldSuppressInventory() is in I.WhyWalk for menu
-- mods (Controller UI) that open their own.
local suppressInventoryUntil = -1
local function shouldSuppressInventory() return core.getRealTime() <= suppressInventoryUntil end

local function requestMount(fromHotkey)
    if hudHidden() then return end
    if not fromHotkey and hotkeysOnly() then return end
    if not mounted and tasBusy() then return end

    if mounted then
        if currentMount then core.sendGlobalEvent('WhyWalk_ClaimActivation', { obj = currentMount }) end
        core.sendGlobalEvent(EV.REQUEST_DISMOUNT, { player = self.object })
        return
    end

    local target, mt, free = findMountTarget()
    if not target then
        if mt == "blacklisted" and (fromHotkey or chordHeld()) then
            ui.showMessage(core.l10n(L10N_CONTEXT)("msg_blacklisted"))
        end
        return
    end
    if not fromHotkey and not chordHeld() then
        -- once a session, so the change of key is found, then quietly
        if not chordHinted then
            chordHinted = true
            if ridingSettings:get("SHOW_HINTS") == false then return end
            ui.showMessage(core.l10n(L10N_CONTEXT)("msg_hold_" .. chordName()))
        end
        return
    end
    -- the press is a mount, not an ordinary activation of the creature
    core.sendGlobalEvent('WhyWalk_ClaimActivation', { obj = target })
    mountTarget(target, mt, free)
end

-- The mount request proper, for a creature already chosen: measure the back,
-- apply the size category and the lists, ask the global script.
mountTarget = function(target, mt, free)
    measureBack(target, mt, function(measuredUp, measuredForward)
        local cat = shared.categoryFor(measuredUp or (shared.saddleFromProfile(target.recordId) or {}).up)
        local white = isWhitelisted(target.recordId)
        if not white and not categoryEnabled(cat) then
            ui.showMessage(core.l10n(L10N_CONTEXT)("msg_category_off", { size = core.l10n(L10N_CONTEXT)("size_" .. cat) }))
            return
        end
        local fit, animSet = categoryFit(cat, mt)
        broadcastRiderState('mounting')
        -- the global script answers most refusals, but not all (a mount that
        -- became invalid, a session already open): give up waiting after 4 s
        local token = {}
        mountingToken = token
        async:newUnsavableSimulationTimer(4, function()
            if mountingToken == token and riderPhase == 'mounting' then broadcastRiderState('none') end
        end)
        core.sendGlobalEvent(EV.REQUEST_MOUNT, {
            player = self.object, mount = target, mountType = mt, freeRide = free,
            allowInteriors = allowInteriors(), measuredUp = measuredUp,
            measuredForward = measuredForward, category = cat, fit = fit, animSet = animSet,
            whitelisted = white, allowAggressive = freeRide(),
            tamed = isTamed(target), tamedOnly = tamedOnly(), throw = throwPayload(target),
        })
    end)
end

input.registerTriggerHandler("Activate", async:callback(function() requestMount(false) end))
input.registerTriggerHandler(RIDE_TRIGGER, async:callback(function()
    suppressInventoryUntil = core.getRealTime() + 0.35
    requestMount(true)
end))

local function requestJump()
    if not mounted or hudHidden() then return end
    core.sendGlobalEvent(EV.CONTROL, { player = self.object, jump = true })
end
input.registerTriggerHandler("Jump", async:callback(requestJump))

-- INPUT ACTIONS, not key symbols (2026-11-15): rebound movement keys work,
-- and nothing runs per frame -- each handler fires on a change of value.
-- Run is the engine's rule: the Run action XOR the "Always run" setting.
local omwControls = storage.playerSection('SettingsOMWControls')
local function alwaysRun() return omwControls:get('alwaysRun') == true end

local function flyKeys()
    -- p37z's mapping by default: Sneak climbs, Run dives.
    if ridingSettings:get("FLY_KEYS") == "inverted" then return "Run", "Sneak" end
    return "Sneak", "Run"
end

local function refreshGallop()
    local run = input.getBooleanActionValue('Run')
    if mountFlies then run = false end   -- on a flier Run steers altitude
    held.gallop = run ~= alwaysRun()
end

local function onMoveAction(slot)
    return async:callback(function(value)
        if not mounted or hudHidden() then
            if not mounted then held[slot] = false end
            return
        end
        local on = (tonumber(value) or (value and 1 or 0)) > 0.5
        held[slot] = on
        -- the engine's rule: pressing forward or back cancels auto-move
        if on and (slot == "forward" or slot == "back") then autoMove = false end
        refreshGallop()
        sendControl(false)
    end)
end
input.registerActionHandler('MoveForward',  onMoveAction("forward"))
input.registerActionHandler('MoveBackward', onMoveAction("back"))
input.registerActionHandler('MoveLeft',     onMoveAction("left"))
input.registerActionHandler('MoveRight',    onMoveAction("right"))

local function onModifier(action)
    return async:callback(function(value)
        if not mounted then return end
        local up, down = flyKeys()
        if mountFlies then
            if action == up then held.up = value == true end
            if action == down then held.down = value == true end
        end
        refreshGallop()
        sendControl(false)
    end)
end
input.registerActionHandler('Run',   onModifier('Run'))
input.registerActionHandler('Sneak', onModifier('Sneak'))

-- AutoMove: the engine's own handler ignores it while movement is
-- overridden (it is, while riding), so the ride takes it.
input.registerTriggerHandler('AutoMove', async:callback(function()
    if not mounted or freeRiding or hudHidden() then return end
    autoMove = not autoMove
    sendControl(false)
end))
-- AlwaysRun likewise: the engine ignores the toggle while overridden.
input.registerTriggerHandler('AlwaysRun', async:callback(function()
    if not mounted or hudHidden() then return end
    omwControls:set('alwaysRun', not alwaysRun())
    refreshGallop()
    sendControl(false)
end))

-- THE RIDER'S BODY (2026-12-04). Mouse look turned the whole body on the
-- saddle: 450 px of mouse put the rider 101 deg off the creature's heading,
-- and they rode on sideways. In OpenMW the player's body follows the view,
-- so the view is what is held: the body may turn LOOK_LIMIT deg either side
-- of the heading (a rider twisting in the saddle), and no further. The mouse
-- yaw for the frame is in self.controls.yawChange when onFrame runs; this
-- trims it (as OpenMW's own move360.lua does). 180 = free, as before.
-- The limit is read once and again only when the setting changes: a storage
-- read every frame was most of this handler's cost (19-28 us of it, measured).
local function wrapAngle(a) return (a + math.pi) % (2 * math.pi) - math.pi end
local lookLimit
local function readLookLimit()
    lookLimit = math.rad(tonumber(ridingSettings:get("LOOK_LIMIT")) or 180)
end
readLookLimit()
ridingSettings:subscribe(async:callback(function(_, key)
    if key == nil or key == "LOOK_LIMIT" then readLookLimit() end
end))
-- Only a frame with mouse yaw can move the body against the heading: the ride
-- turns the rider with the mount (riderYawApplied), keeping the angle between
-- them. So with no yaw this frame there is nothing to do, and the two
-- rotation reads (most of the remaining cost) are skipped.
local function onFrame()
    if not mounted or lookLimit >= math.pi then return end
    local yaw = self.controls.yawChange
    if not yaw or yaw == 0 then return end
    if not followMount or not followMount:isValid() then return end
    local limit = lookLimit
    local rel = wrapAngle(self.rotation:getYaw() - followMount.rotation:getYaw())
    local want = rel + yaw
    local held = math.max(-limit, math.min(limit, want))
    self.controls.yawChange = held - rel
end

local function onKeyPress(key)
    if not mounted then return end
    if hudHidden() then return end
    local sym = key and key.symbol
    if sym == "x" then
        core.sendGlobalEvent(EV.REQUEST_DISMOUNT, { player = self.object })
    end
end

-- ---------------------------------------------------------------------------
-- SAVE / LOAD
-- ---------------------------------------------------------------------------

local function onSave()
    return { controlsLocked = controlsLocked, levitationAdded = levitationAdded }
end

local function onLoad(data)
    mounted, freeRiding, mountType = false, false, nil
    currentMount, riderPhase, mountingToken = nil, 'none', nil
    lastSent = nil
    held.forward, held.back = false, false
    held.left, held.right   = false, false
    held.gallop             = false

    controlsLocked  = data and data.controlsLocked == true or false
    levitationAdded = data and data.levitationAdded == true or false
    releaseControls()
    removeLevitation()
    flowYield(false)

    -- The global script re-sends WhyWalk_Mounted after a load if the ride was
    -- still active, which re-enters onMounted above.

    -- A save made seated loads standing (Take a Seat v0.44); tell the global
    -- what is true now rather than what was saved.
    lastSeatedSent = nil
    sendSeated(tasBusy())
end

-- ---------------------------------------------------------------------------
-- COMPETING RIDING MOD DETECTION
-- ---------------------------------------------------------------------------
local RIVAL_MOUNT_EVENTS = {
    "DETD_GuarRiding_Mounted",
    "DETD_HorseRiding_Mounted",
    "SimpleHorseBaseRideAttach",
}

local rivalWarned = false

local function onRivalMount()
    if rivalWarned then return end
    rivalWarned = true
    print("[WhyWalk] Another riding mod (Devilish Horse/Guar Riding, or Sturdy"
          .. " Steed) just started its own ride. WhyWalk replaces those mods"
          .. " rather than layering on them. Running both means two mods"
          .. " pinning one rider and fighting over the camera, which is why"
          .. " the view will not leave first person and the rider sits wrong."
          .. " Disable the other riding mod's .omwscripts, or disable WhyWalk.")
end

-- INTEROP: another mod (or a test) asks to mount a particular creature, by
-- the same path as looking at it and pressing Activate: the same lists,
-- settings, measuring and messages.  player:sendEvent('WhyWalk_MountTarget', { target = creature })
local function onMountTargetRequest(data)
    local target = data and data.target
    if mounted or not (target and target:isValid()) then return end
    if not types.Creature.objectIsInstance(target) then return end
    if tasBusy() then return end
    if isPlayerBlacklisted(target.recordId)
       or (shared.isBlacklisted(target.recordId) and not isWhitelisted(target.recordId)) then
        ui.showMessage(core.l10n(L10N_CONTEXT)("msg_blacklisted"))
        return
    end
    local mt = shared.getMountType(target.recordId)
    if not mt and not TUNING.freeRideEnabled then return end
    mountTarget(target, mt, mt == nil)
end

-- I.WhyWalk (player). Hooks for other mods: ask instead of patching.
--
-- Input. Mods that act on the same keys (Lua Beast Tamer: Activate gives the
-- wait/follow order, Run pets) ask before acting, in their own handler:
--   if I.WhyWalk and I.WhyWalk.claimsInput and I.WhyWalk.claimsInput(id, obj) then return end
-- claimsInput(action, obj): is a press of `action` NOW WhyWalk's? `action` is
-- an input.ACTION value or its name ('Activate', 'Run', 'Sneak', 'Jump').
--   * riding (or climbing on or off): Activate, Run, Sneak and Jump are all
--     WhyWalk's (dismount, gallop, fly, jump).
--   * on foot: Activate is WhyWalk's only with the mount chord held (Run)
--     at a creature WhyWalk would ride (= claimsActivate, v1); the rest are not.
-- Synchronous, so the answer is the same whichever handler runs first.
--
-- State. isMounted(), getMount(), isMount(obj), getPhase() ('none',
-- 'mounting', 'mounted', 'dismounting'), getLevitation() (the Levitate
-- magnitude WhyWalk holds on the rider: subtract it before treating the
-- player as levitating). The same, pushed: the WhyWalk_RiderState event, to
-- the player's scripts and to global scripts, on every change of phase.
local ACTION_NAME = {}
for name, id in pairs(input.ACTION) do ACTION_NAME[id] = name end
local RIDING_ACTIONS = { Activate = true, Run = true, Sneak = true, Jump = true }

local function claimsActivate(obj)
    if hudHidden() then return false end
    if hotkeysOnly() then return false end
    if mounted or riderPhase ~= 'none' then return true end
    if tasBusy() then return false end
    if not chordHeld() then return false end
    local target = findMountTarget()
    return target ~= nil and (obj == nil or target == obj)
end

-- getRideInfo(obj): what a tooltip can say about riding
-- this creature, without a press. { rideable, reason, category, mountType,
-- tamed, ridden, hint } -- reason when not rideable: 'not_creature',
-- 'blacklisted', 'not_a_mount' (Free ride off), 'not_tamed' (Only tamed),
-- 'size_off' (its size switched off); hint is the line to show, localised
-- ("Sneak + Activate: ride", "Ride hotkey: ride", "Activate: dismount").
local function rideInfo(obj)
    local L = core.l10n(L10N_CONTEXT)
    if not (obj and obj:isValid() and types.Creature.objectIsInstance(obj)) then
        return { rideable = false, reason = 'not_creature' }
    end
    if mounted and currentMount == obj then
        return { rideable = true, ridden = true, hint = L(hotkeysOnly() and 'hint_dismount_hotkey' or 'hint_dismount') }
    end
    local white = isWhitelisted(obj.recordId)
    local function no(reason) return { rideable = false, reason = reason, hint = L('hint_no_' .. reason) } end
    if isPlayerBlacklisted(obj.recordId) or (shared.isBlacklisted(obj.recordId) and not white) then return no('blacklisted') end
    local mt = shared.getMountType(obj.recordId)
    if not mt and not TUNING.freeRideEnabled then return no('not_a_mount') end
    local tamed = isTamed(obj)
    if tamedOnly() and not tamed and not white then return no('not_tamed') end
    local prof = shared.saddleFromProfile(obj.recordId)
    local cat = prof and prof.up and shared.categoryFor(prof.up) or nil
    if cat and not white and not categoryEnabled(cat) then
        local r = no('size_off'); r.category = cat; return r
    end
    local hint = hotkeysOnly() and L('hint_ride_hotkey') or L('hint_ride_' .. chordName())
    return { rideable = true, category = cat, mountType = mt, tamed = tamed, hint = hint }
end

-- v4: no hint while "Riding line in tooltips" is off; the rest still answers.
local function getRideInfo(obj)
    local info = rideInfo(obj)
    if ridingSettings:get("RIDE_TOOLTIP") == false then info.hint = nil end
    return info
end

local WhyWalkInterface = {
    version = 4,
    getRideInfo = getRideInfo,
    isMounted = function() return mounted == true end,
    getMount = function() return mounted and currentMount or nil end,
    isMount = function(obj) return mounted and obj ~= nil and currentMount ~= nil and obj == currentMount end,
    getPhase = function() return riderPhase end,
    getLevitation = function() return levitationAdded and 1 or 0 end,
    claimsActivate = claimsActivate,
    claimsInput = function(action, obj)
        local name = ACTION_NAME[action] or action
        if name == 'Activate' then return claimsActivate(obj) end
        if hudHidden() then return false end
        return (mounted or riderPhase ~= 'none') and RIDING_ACTIONS[name] == true
    end,
    shouldSuppressInventory = shouldSuppressInventory,
    isTamed = isTamed,
}

return {
    interfaceName = 'WhyWalk',
    interface = WhyWalkInterface,
    eventHandlers = {
        WhyWalk_MountTarget = onMountTargetRequest,
        [EV.MOUNTED]       = onMounted,
        [EV.DISMOUNTED]    = onDismounted,
        [EV.DISMOUNT_START] = onDismountStart,
        [EV.MOUNT_REFUSED] = onMountRefused,
        -- Take a Seat's public events (README "For other mods")
        TakeASeat_Seated        = function() sendSeated(true) end,
        TakeASeat_StandComplete = function() sendSeated(false) end,
        [RIVAL_MOUNT_EVENTS[1]] = onRivalMount,
        [RIVAL_MOUNT_EVENTS[2]] = onRivalMount,
        [RIVAL_MOUNT_EVENTS[3]] = onRivalMount,
        WhyWalk_Thrown = onThrown,
        UiModeChanged = function(data)
            if data and data.newMode == 'Interface' and shouldSuppressInventory() then
                suppressInventoryUntil = -1
                I.UI.removeMode('Interface')
            end
        end,
    },
    engineHandlers = {
        onKeyPress   = onKeyPress,
        onFrame      = onFrame,
        onUpdate     = function(dt) if mounted and followMount then followTick(dt) end end,
        onSave       = onSave,
        onLoad       = onLoad,
        onInit       = function() sendSeated(tasBusy()) end,
    },
}
