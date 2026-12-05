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
local types  = require('openmw.types')
local async  = require('openmw.async')
local nearby = require('openmw.nearby')
local util   = require('openmw.util')
local I      = require('openmw.interfaces')
local ui     = require('openmw.ui')
local storage = require('openmw.storage')

local shared = require('scripts.WhyWalk.whywalk_shared')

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
-- The page is Core's (registered by Core's ridingAnim.lua); Mounts' strings
-- are its own l10n context. The storage group keeps its name, so settings
-- saved before Mounts left Core are kept.
local L10N_CONTEXT   = "WhyWalkMounts"
local SETTINGS_PAGE  = "WhyWalk"
local SETTINGS_GROUP = "SettingsWhyWalkRiding"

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
            default     = "run_activate",
            argument    = { l10n = L10N_CONTEXT, items = { "run_activate", "activate" } },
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

-- getCopy, not get: a table setting read in a local script comes back as
-- USERDATA from get(), so the old `type(set) ~= "table"` test was always true
-- and the player's blacklist was silently empty (suite rule, see the DED
-- review: never type(section:get(k)) == 'table').
local function idSet(key)
    local ok, set = pcall(function() return ridingSettings:getCopy(key) end)
    if not ok or type(set) ~= "table" then return {} end
    return set
end
local function blacklistedIds() return idSet("BLACKLIST_IDS") end

-- Lists shipped as YAML (scripts/WhyWalk/config/*.yaml), merged across every
-- file so other mods can add their own. Read once.
local yamlLists = nil
local function configLists()
    if yamlLists then return yamlLists end
    yamlLists = { black = {}, white = {} }
    local ok, parser = pcall(require, 'scripts.WhyWalk.utils.yamlFolderParser')
    if ok and parser then
        local cfg = parser.new("scripts/WhyWalk/config/", { logTag = "[WhyWalk]", silent = true })
        local okLoad = pcall(function() cfg:load() end)
        if okLoad then
            yamlLists.black = cfg:getSet("blacklisted_creatures")
            yamlLists.white = cfg:getSet("whitelisted_creatures")
        end
    end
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

-- Sneak + Activate on a tamed creature is the taming mod's order (wait /
-- follow), not a mount: both mods read the same Activate press.
local function sneaking()
    return input.isActionPressed(input.ACTION.Sneak)
end

local function categoryEnabled(cat)
    local ok, set = pcall(function() return ridingSettings:getCopy("CATEGORIES") end)
    if not ok or type(set) ~= "table" then return true end
    -- multiCheckbox stores the l10n keys ("size_tiny")
    return set["size_" .. cat] ~= false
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

local function addLevitation()
    if not TUNING.useLevitation or levitationAdded then return end
    types.Actor.activeEffects(self):modify(1, core.magic.EFFECT_TYPE.Levitate)
    levitationAdded = true
end

local function removeLevitation()
    if not levitationAdded then return end
    types.Actor.activeEffects(self):modify(-1, core.magic.EFFECT_TYPE.Levitate)
    levitationAdded = false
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
    if sneaking() and isTamed(obj) then return nil, "order" end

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

    -- Seeded from what is held now: an action handler fires on a CHANGE, so
    -- W held through the climb-on would otherwise not count until re-pressed.
    local function rng(a) local ok, v = pcall(input.getRangeActionValue, a); return ok and (v or 0) > 0.5 end
    held.forward, held.back = rng('MoveForward'), rng('MoveBackward')
    held.left, held.right   = rng('MoveLeft'), rng('MoveRight')
    held.up, held.down      = false, false
    local okRun, run = pcall(input.getBooleanActionValue, 'Run')
    local always = storage.playerSection('SettingsOMWControls'):get('alwaysRun') == true
    held.gallop = (not mountFlies) and ((okRun and run == true) ~= always)
    lastSent = nil

    flowYield(true)
    lockControls()
    addLevitation()

    self.object:sendEvent('WhyWalk_AnimMounted', {
        mount = data and data.mount, mountType = mountType, freeRide = freeRiding,
        transition = data and data.transition, animSet = data and data.animSet,
    })

    if not freeRiding then sendControl(true) end
end

local function onDismountStart(data)
    self.object:sendEvent('WhyWalk_AnimDismountStart', data or {})
end

local function onDismounted()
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
end

local function onMountRefused(data)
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
    return I.UI and I.UI.isHudVisible and not I.UI.isHudVisible()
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
    local ok, busy = pcall(T.isBusy)
    return ok and busy == true
end

local lastSeatedSent = nil
local function sendSeated(seated)
    seated = seated == true
    if seated == lastSeatedSent then return end
    lastSeatedSent = seated
    core.sendGlobalEvent(EV.PLAYER_SEATED, { player = self.object, seated = seated })
end

local mountTarget

-- MOUNTING TAKES RUN + ACTIVATE (2026-12-04): a plain Activate on a creature
-- is left to whatever else uses it (a companion's inventory, a taming mod's
-- orders); holding Run as you press Activate is the request to ride. "Run" is
-- the key itself, held, whatever "Always run" says. MOUNT_CHORD = "activate"
-- restores mounting on Activate alone. Dismounting is still Activate (or X).
local chordHinted = false
local function chordHeld()
    if ridingSettings:get("MOUNT_CHORD") == "activate" then return true end
    local ok, run = pcall(input.getBooleanActionValue, 'Run')
    return ok and run == true
end

local function requestMount()
    if hudHidden() then return end
    if not mounted and tasBusy() then return end

    if mounted then
        core.sendGlobalEvent(EV.REQUEST_DISMOUNT, { player = self.object })
        return
    end

    local target, mt, free = findMountTarget()
    if not target then
        if mt == "blacklisted" and chordHeld() then
            ui.showMessage(core.l10n(L10N_CONTEXT)("msg_blacklisted"))
        end
        return
    end
    if not chordHeld() then
        -- once a session, so the change of key is found, then quietly
        if not chordHinted then
            chordHinted = true
            ui.showMessage(core.l10n(L10N_CONTEXT)("msg_hold_run"))
        end
        return
    end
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
        core.sendGlobalEvent(EV.REQUEST_MOUNT, {
            player = self.object, mount = target, mountType = mt, freeRide = free,
            allowInteriors = allowInteriors(), measuredUp = measuredUp,
            measuredForward = measuredForward, category = cat, fit = fit, animSet = animSet,
            whitelisted = white, allowAggressive = freeRide(),
            tamed = isTamed(target), tamedOnly = tamedOnly(),
        })
    end)
end

input.registerTriggerHandler("Activate", async:callback(requestMount))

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
    pcall(function() omwControls:set('alwaysRun', not alwaysRun()) end)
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

-- I.WhyWalk (player). For mods that share the Activate key: claimsActivate
-- says whether a press NOW, at this object, is WhyWalk's (a dismount while
-- riding, or a mount of a creature WhyWalk would try to ride). Synchronous,
-- so the answer is the same whichever handler runs first.
--   if I.WhyWalk and I.WhyWalk.claimsActivate(obj) then return end
local WhyWalkInterface = {
    version = 1,
    isMounted = function() return mounted == true end,
    claimsActivate = function(obj)
        if hudHidden() then return false end
        if mounted then return true end
        if tasBusy() then return false end
        if not chordHeld() then return false end
        local target = findMountTarget()
        return target ~= nil and (obj == nil or target == obj)
    end,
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
