---@omw-context player
--[[
OSSC 7: player.

Quick Cast (OSSC 5): one press readies magic with a quick equip, presses
Use, lets the engine cast, and puts the previous stance back.

Channelling (Devilish Elemental Spells 2.0): a Destruction, Absorb or
restoring spell at touch or target range is held. Its cast is taken over at
'spellcast': the engine has already paid it; the roll is the engine's
formula; on success the hands wind up, the first tick lands when the
wind-up ends, and further ticks follow while Quick Cast or Use is held, each
paying the spell again. A tap still delivers the one paid tick. Aim is the
crosshair.

The weapon-drawn design (OSSC 6 prototype) is kept as a future option: only
how a cast is started would change, not the channel itself.
]]
local core = require('openmw.core')
local self = require('openmw.self')
local types = require('openmw.types')
local input = require('openmw.input')
local async = require('openmw.async')
local storage = require('openmw.storage')
local nearby = require('openmw.nearby')
local camera = require('openmw.camera')
local util = require('openmw.util')
local anim = require('openmw.animation')
local I = require('openmw.interfaces')
local C = require('scripts.ossc7.common')
local Caster = require('scripts.ossc7.caster')
local Fx = require('scripts.ossc7.fx.init')

local Actor, Player = types.Actor, types.Player
local STANCE = Actor.STANCE
local SWITCH = Player.CONTROL_SWITCH
local EFFECT = core.magic.EFFECT_TYPE
local MODE = camera.MODE
local ACTION = 'OSSC7_QuickCast'

-- Settings ------------------------------------------------------------------

input.registerAction({ key = ACTION, type = input.ACTION_TYPE.Boolean, l10n = C.L10N, name = 'quickCast',
    description = 'quickCastDesc', defaultValue = false })

I.Settings.registerPage({ key = C.PAGE, l10n = C.L10N, name = 'pageName', description = 'pageDescription' })
I.Settings.registerGroup({
    key = C.PLAYER, page = C.PAGE, l10n = C.L10N, name = 'playerGroup', permanentStorage = true, order = 1,
    settings = {
        { key = 'binding', renderer = 'inputBinding', default = 'OSSC7_QuickCast_default', name = 'binding',
            description = 'bindingDesc', argument = { type = 'action', key = ACTION } },
        { key = 'options', renderer = 'multiCheckbox_V1', name = 'options', description = 'optionsDesc',
            default = { gestures = true, quickKeys = false, grimoirePose = true },
            argument = { l10n = C.L10N, keys = { 'gestures', 'quickKeys', 'grimoirePose' } } },
        { key = 'stanceSpeed', renderer = 'number', default = 4, name = 'stanceSpeed', description = 'stanceSpeedDesc',
            argument = { min = 1, max = 10 } },
    },
})
local playerSettings = storage.playerSection(C.PLAYER)
local optionCache = { options = nil }
local function option(field, default)
    optionCache.options = playerSettings:get('options')
    return C.flag(optionCache, 'options', field, default)
end

-- Quick Cast cycle -------------------------------------------------------------

local IDLE, ARMING, FIRE, SENT, CASTING, CHANNEL, REVERT, SETTLE =
    'idle', 'arming', 'fire', 'sent', 'casting', 'channel', 'revert', 'settle'
local ARM_TIMEOUT, SENT_TIMEOUT, CAST_TIMEOUT, REVERT_TIMEOUT = 2.0, 0.75, 6.0, 2.0
-- The engine takes Use only once the magic equip has completed: wait this
-- many frames after it, and press again every RETRY frames until it casts.
local SETTLE_FRAMES, RETRY_FRAMES = 2, 4
local REVERT_HOLD = 0.25  -- seconds the previous stance must hold before the cycle counts as done
local SETTLE_TIME = 0.35  -- let a sped-up weapon draw finish before magic comes up again

local state, since = IDLE, 0
local prevStance = STANCE.Nothing
local queued = false
local equipped = false
local frames = 0
local held = 0
local fromQuickKey = false
local cycles = 0

local function now() return core.getSimulationTime() end
local function go(s) state, since, frames, held = s, now(), 0, 0 end

local function selected()
    return Actor.getSelectedEnchantedItem(self) or Actor.getSelectedSpell(self)
end

local function canCast()
    return Player.getControlSwitch(self, SWITCH.Controls) and Player.getControlSwitch(self, SWITCH.Magic)
        and not Actor.isDead(self) and I.UI.getMode() == nil and selected() ~= nil
end

local function quickCast()
    if state ~= IDLE then
        queued = true
        return true
    end
    if not canCast() then return false end
    prevStance, fromQuickKey, equipped = Actor.getStance(self), false, false
    if prevStance == STANCE.Spell then
        go(FIRE)
    else
        Actor.setStance(self, STANCE.Spell)
        go(ARMING)
    end
    return true
end

local function finish()
    cycles = cycles + 1
    if queued then go(SETTLE) else go(IDLE) end
end

-- The cast (or channel) has ended. A press queued during it casts again at
-- once, with magic still up; otherwise the previous stance comes back.
local function castEnded()
    if queued then
        queued = false
        cycles = cycles + 1
        go(FIRE)
    elseif prevStance == STANCE.Spell then
        finish()
    else
        go(REVERT)
    end
end

local function revert()
    if prevStance == STANCE.Spell then finish() else go(REVERT) end
end

input.registerActionHandler(ACTION, async:callback(function(pressed)
    if pressed and not core.isWorldPaused() then quickCast() end
end))

-- Quick keys 1-9: the engine selects the spell and readies magic itself; with
-- the option on, the cast follows and the stance goes back afterwards.
for i = 1, 9 do
    input.registerTriggerHandler('QuickKey' .. i, async:callback(function()
        if not option('quickKeys', false) or state ~= IDLE or core.isWorldPaused() then return end
        prevStance, fromQuickKey, equipped = Actor.getStance(self), true, false
        go(ARMING)
    end))
end

I.AnimationController.addTextKeyHandler('spellcast', function(group, key)
    if key == 'equip stop' and (anim.getCompletion(self, group) or 1) >= 1 then
        if not equipped then frames = 0 end
        equipped = true
    elseif state == SENT and Caster.RANGE_OF_KEY[key] then
        go(CASTING)
    elseif state == CASTING and (key == 'self stop' or key == 'touch stop' or key == 'target stop') then
        castEnded()
    end
end)

-- Channel ---------------------------------------------------------------------

-- First-person fingertip placement on screen, measured from renders of each
-- pose: two-handed (DES lightning) and one-handed (OSSC ray, or a grimoire's
-- right-hand cast).
local FP = {
    both = { { 0.25, 0.68 }, { 0.76, 0.68 } },
    left = { { 0.14, 0.62 } },
    right = { { 0.86, 0.62 } },
}
local FP_DEPTH = 42
local CENTER = util.vector2(0.5, 0.5)

local channel = nil

local function firstPerson() return camera.getMode() == MODE.FirstPerson end

local function stopChannel(notifyGlobal)
    if not channel then return end
    local kind, fp = channel.kind, channel.fp
    channel = nil
    Caster.endHold(kind, fp)
    Caster.stopSounds(kind)
    if notifyGlobal then core.sendGlobalEvent(C.EV_STOP, { caster = self.object }) end
    if state == CHANNEL then castEnded() end
end

local function toTable(v) return { x = v.x, y = v.y, z = v.z } end

local function hands(which)
    if not firstPerson() then return C.handsOf(self, which) end
    local eye = camera.getPosition()
    local forward = camera.viewportToWorldVector(CENTER):normalize()
    local function at(p)
        local ray = camera.viewportToWorldVector(util.vector2(p[1], p[2]))
        local along = ray:dot(forward)
        if along <= 0.0001 then return toTable(eye + forward * FP_DEPTH) end
        return toTable(eye + ray * (FP_DEPTH / along))
    end
    local spots = FP[which]
    return at(spots[1]), at(spots[2] or spots[1])
end

-- The crosshair ray, limited to the channel's reach from the caster's eye.
-- In vanity and preview modes the caster's facing is used instead.
local function aim(reach)
    local box = self:getBoundingBox()
    local eye = box.center + util.vector3(0, 0, box.halfSize.z * 0.65)
    local mode = camera.getMode()
    local start, dir
    if mode == MODE.FirstPerson or mode == MODE.ThirdPerson then
        start, dir = camera.getPosition(), camera.viewportToWorldVector(CENTER):normalize()
    else
        start, dir = eye, self.rotation * util.vector3(0, 1, 0)
    end
    local length = reach + (start - eye):length()
    local ray = nearby.castRay(start, start + dir * length, { ignore = self })
    local point = ray.hitPos or (start + dir * length)
    local delta = point - eye
    local target = ray.hitObject
    if delta:length() > reach then
        point = eye + delta:normalize() * reach
        target = nil
    end
    if target and not (Actor.objectIsInstance(target) or types.Lockable.objectIsInstance(target)) then
        target = nil
    end
    return point, target
end

local function canContinue()
    if Actor.isDead(self) or I.UI.getMode() then return false end
    if Actor.getStance(self) ~= STANCE.Spell then return false end
    local current = Actor.getSelectedSpell(self)
    if not current or current.id ~= channel.spell.id then return false end
    local active = Actor.activeEffects(self)
    return active:getEffect(EFFECT.Silence).magnitude <= 0 and active:getEffect(EFFECT.Paralyze).magnitude <= 0
end

local function heldDown()
    return input.getBooleanActionValue('Use') or input.getBooleanActionValue(ACTION)
end

local function onUpdate(dt)
    if dt > 0 then Fx.update(dt) end
    if not channel or dt <= 0 then return end
    channel.elapsed = channel.elapsed + dt
    -- A tap still delivers the cast that was paid for: release ends the
    -- channel only after the first tick.
    if not canContinue() or (not heldDown() and channel.ticks > 0) then
        stopChannel(true)
        return
    end
    local windup = channel.windup
    local limit = windup + Caster.timing('maxDuration', 4)
    local tome = Caster.tome()
    local left, right = hands(C.castHands(channel.kind.kind, 'hold', tome))
    local point, target = aim(C.reach(channel.kind.range))
    if Fx.handles(channel.kind.kind) then
        local wl, wr = hands(C.castHands(channel.kind.kind, 'windup', tome))
        Fx.setOwn(wl, wr, left, right, point, target)
    end
    core.sendGlobalEvent(C.EV_AIM, { caster = self.object, left = left, right = right, endpoint = toTable(point) })
    if channel.elapsed >= channel.nextTick and channel.nextTick <= limit then
        if channel.ticks > 0 and not Caster.pay(channel.spell) then stopChannel(true); return end
        if channel.ticks == 0 then Caster.playHold(channel.kind, channel.fp) end
        channel.ticks = channel.ticks + 1
        channel.nextTick = channel.nextTick + Caster.timing('tickInterval', 1.0)
        core.sendGlobalEvent(C.EV_TICK, {
            caster = self.object, spellId = channel.spell.id, range = channel.kind.range,
            target = target, hitPos = toTable(point),
        })
    end
    if channel.elapsed > limit then stopChannel(true) end
end

local function take(spell, kind)
    if channel then
        Caster.refund(spell)
        return true
    end
    if not Caster.allowed('player') then return false end
    if state == SENT or state == CASTING then go(CHANNEL) end
    local ok, school = Caster.roll(spell)
    if not ok then
        if state == CHANNEL then castEnded() end
        return true
    end
    -- Credited exactly as a successful vanilla cast.
    I.SkillProgression.skillUsed(school, { useType = I.SkillProgression.SKILL_USE_TYPES.Spellcast_Success })
    local fp = firstPerson()
    local windup = Caster.timing('windup', 0.5)
    channel = { spell = spell, kind = kind, elapsed = 0, nextTick = windup, windup = windup, ticks = 0, fp = fp }
    Caster.playWindup(kind, fp, windup)
    Caster.startSounds(kind)
    core.sendGlobalEvent(C.EV_START, {
        caster = self.object, spellId = spell.id, range = kind.range, windup = windup,
        hands = C.castHands(kind.kind, 'hold', Caster.tome()), windupHands = C.castHands(kind.kind, 'windup', Caster.tome()),
    })
    return true
end

-- Inside a Quick Cast only: magic up and down, and lowering the weapon, are
-- sped up. Drawing the weapon again keeps the engine's speed.
Caster.install(
    function() return option('gestures', true) end,
    function(group, key)
        if state == IDLE or (group ~= 'spellcast' and key ~= 'unequip start') then return 1 end
        return playerSettings:get('stanceSpeed') or 4
    end,
    take)

-- Grimoire pose -----------------------------------------------------------------

-- While a grimoire is held the left arm holds it open (xTome 'egidle1'), in
-- every stance. Whether one is held is checked four times a second. The
-- engine cancels the pose whenever it restarts an idle (it does so often in
-- spell stance), so while held it is re-played on the next frame. The engine
-- hides the book itself in spell stance (Eternal Grimoire shows it then).
local TOME_IDLE = 'egidle1'
local tomePose = false

local function playTomePose()
    if anim.isPlaying(self, TOME_IDLE) then return end
    I.AnimationController.playBlendedAnimation(TOME_IDLE, {
        startKey = 'loop start', stopKey = 'loop stop', loops = 100000, forceLoop = true,
        priority = { [anim.BONE_GROUP.LeftArm] = anim.PRIORITY.Block },
        blendMask = anim.BLEND_MASK.LeftArm })
end

local function poseTome()
    local want = Caster.tome() and option('grimoirePose', true) and anim.hasGroup(self, TOME_IDLE)
    if want then
        playTomePose()
    elseif tomePose and anim.isPlaying(self, TOME_IDLE) then
        anim.cancel(self, TOME_IDLE)
    end
    tomePose = want
    async:newUnsavableSimulationTimer(0.25, poseTome)
end
poseTome()

local function onFrame(dt)
    if tomePose and dt > 0 then playTomePose() end
    if state == IDLE or state == CHANNEL or core.isWorldPaused() then return end
    local t = now() - since
    frames = frames + 1
    local stance = Actor.getStance(self)
    if state == ARMING then
        if stance == STANCE.Spell and ((equipped and frames > SETTLE_FRAMES)
            or (fromQuickKey and prevStance == STANCE.Spell and t > 0.1)) then
            go(FIRE)
        elseif t > ARM_TIMEOUT then
            if fromQuickKey and stance ~= STANCE.Spell then go(IDLE) else revert() end
        elseif stance ~= STANCE.Spell and not fromQuickKey and frames % RETRY_FRAMES == 0 then
            Actor.setStance(self, STANCE.Spell)
        end
    elseif state == FIRE then
        -- controls are read in the input pass: onUpdate would be too late
        self.controls.use = 1
        go(SENT)
    elseif state == SENT then
        if t > SENT_TIMEOUT then
            revert() -- the engine refused the cast (e.g. no magicka)
        elseif frames % RETRY_FRAMES == 0 then
            self.controls.use = 1
        end
    elseif state == CASTING then
        if t > CAST_TIMEOUT then revert() end
    elseif state == SETTLE then
        if t > SETTLE_TIME then
            go(IDLE)
            queued = false
            quickCast()
        end
    elseif state == REVERT then
        if stance == prevStance then
            held = held + dt
            if held >= REVERT_HOLD then finish() end
        else
            held = 0
            if t > REVERT_TIMEOUT then
                go(IDLE)
            elseif frames % RETRY_FRAMES == 1 then
                Actor.setStance(self, prevStance)
            end
        end
    end
end

return {
    interfaceName = 'OSSC',
    interface = {
        version = 7,
        --- Casts the selected spell or enchanted item; true if started or queued.
        quickCast = quickCast,
        --- True while a Quick Cast is in flight (including its channel).
        isCasting = function() return state ~= IDLE end,
        --- Number of Quick Casts completed this session.
        completed = function() return cycles end,
        --- True while the player is channelling.
        isChannelling = function() return channel ~= nil end,
        --- Treats a left-hand item as a grimoire (one-handed casts, book pose).
        addTome = function(recordId) Caster.addTome(recordId) end,
        --- True while the player holds a grimoire.
        isHoldingTome = function() return Caster.tome() end,
        --- Shader visuals in this player's view: { channels, origins }.
        fxStatus = function() return Fx.status() end,
        --- A copy of the running channel, or nil.
        getChannel = function()
            if not channel then return nil end
            return { spellId = channel.spell.id, kind = channel.kind.kind, range = channel.kind.range,
                ticks = channel.ticks, elapsed = channel.elapsed }
        end,
    },
    engineHandlers = {
        onFrame = onFrame,
        onUpdate = onUpdate,
        onLoad = function() state, queued, channel = IDLE, false, nil end,
    },
    eventHandlers = {
        [C.EV_ENDED] = function() stopChannel(false) end,
        [C.EV_FX_START] = function(d) Fx.setLite(d.lite == true); Fx.start(d) end,
        [C.EV_FX_STOP] = Fx.stop,
        -- Menus pause the world, so onUpdate cannot see them: end on the event.
        UiModeChanged = function(d) if d.newMode then stopChannel(true) end end,
    },
}
