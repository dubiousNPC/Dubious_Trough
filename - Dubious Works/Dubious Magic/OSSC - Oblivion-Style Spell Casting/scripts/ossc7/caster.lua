---@omw-context local
--[[
OSSC 7: the caster side shared by player.lua and actor.lua.

One handler on the AnimationController sees every 'spellcast' the engine is
about to play. By then World::startSpellCast has paid the cost and refused
an unaffordable cast.

  * A channel spell (common.classify) is taken over: the animation is
    skipped and the caller's take() starts a channel (wind-up, then ticks
    while the key is held).
  * Any other cast plays as usual with the one-handed OSSC gesture over it,
    and the engine's 'spellcast' is retimed so its release lands on the
    gesture's release.

Equip and unequip of magic (and lowering a weapon) can be sped up, for the
player's Quick Cast and for NPCs.

A grimoire (a tome held in the left hand, Eternal Grimoire's by default)
makes every cast and channel one-handed: the gesture is xTome's 'eqcastr'
and channel poses move the right arm only, so the left arm keeps the book.
]]
local core = require('openmw.core')
local self = require('openmw.self')
local types = require('openmw.types')
local storage = require('openmw.storage')
local async = require('openmw.async')
local anim = require('openmw.animation')
local I = require('openmw.interfaces')
local C = require('scripts.ossc7.common')
local settingsCache = require('scripts.DropinUtils.utils.settingsCache')

local Actor = types.Actor
local RANGE = core.magic.RANGE
local isPlayer = types.Player.objectIsInstance(self)

local shared = settingsCache.new(storage.globalSection(C.SHARED), async)
local channel = settingsCache.new(storage.globalSection(C.CHANNEL), async)

local M = {}

-- Settings -------------------------------------------------------------------

function M.gestureValue(field, default) return C.flag(shared, 'gestures', field, default) end
function M.timing(field, default) return C.flag(channel, 'timing', field, default) end
function M.npcGesture() return shared.npcGesture ~= false end
function M.allowed(who) return C.flag(channel, 'casters', who, true) end
local function presentation(field) return C.flag(channel, 'presentation', field, true) end

function M.kindEnabled(kind)
    if not C.flag(channel, 'kinds', kind.kind, true) then return false end
    if kind.range == RANGE.Touch and not M.allowed('touch') then return false end
    return true
end

-- Gesture (engine casts) -------------------------------------------------------

-- Defaults of OSSC 4.4: [school] = { self, touch, target }; Conjuration's
-- self cast (summons, bound items) uses OSSC's conjuring gesture.
M.GROUPS = {
    alteration = { 'qcsnap', 'qctouch', 'qcalt' },
    conjuration = { 'qcconj', 'qctouch', 'quickcast' },
    destruction = { 'quickbuff', 'qcdrain', 'quickcast' },
    illusion = { 'qcill', 'qcill', 'quickcast' },
    mysticism = { 'qcsnap', 'qctouch', 'quickcast' },
    restoration = { 'quickbuff', 'qcdrain', 'quickcast' },
}
M.FALLBACK = { 'quickbuff', 'qctouch', 'quickcast' }
M.TOME_CAST = 'eqcastr'

-- Grimoires --------------------------------------------------------------------

-- Record ids of left-hand items that are held as a grimoire.
local TOMES = { eternal_grimoire = true }

function M.addTome(recordId) TOMES[recordId:lower()] = true end

--- True while the caster holds a grimoire in the left hand.
function M.tome()
    local item = Actor.getEquipment(self, Actor.EQUIPMENT_SLOT.CarriedLeft)
    return item ~= nil and TOMES[item.recordId] == true
end
M.RANGE_OF_KEY = { ['self start'] = 1, ['touch start'] = 2, ['target start'] = 3 }
local RANGE_NAME = { 'self', 'touch', 'target' }
local SNAP = 'sound/ossc/qcsnap.mp3'

-- First effect of what the caster has selected: an enchanted item wins, as in
-- the engine.
local function firstEffect()
    local item = Actor.getSelectedEnchantedItem(self)
    if item then
        local rec = item.type.records[item.recordId]
        local ench = rec and rec.enchant and core.magic.enchantments.records[rec.enchant]
        return ench and ench.effects[1]
    end
    local spell = Actor.getSelectedSpell(self)
    return spell and spell.effects[1]
end

function M.groupFor(rangeIndex)
    local effect = firstEffect()
    local school = effect and effect.effect and effect.effect.school
    local row = (school and M.GROUPS[school]) or M.FALLBACK
    return row[rangeIndex]
end

local function keyTime(group, key)
    return anim.getTextKeyTime(self, group .. ': ' .. key)
end

-- Speed for the vanilla 'spellcast' so that its release key arrives when the
-- gesture, played at `speed`, reaches its own release.
local function syncSpeed(group, rangeIndex, speed)
    local name = RANGE_NAME[rangeIndex]
    local vs, vr = keyTime('spellcast', name .. ' start'), keyTime('spellcast', name .. ' release')
    local gs, gr = keyTime(group, 'start'), keyTime(group, 'release')
    if not (vs and vr and gs and gr) or gr <= gs or vr <= vs then return nil end
    return speed * (vr - vs) / (gr - gs)
end

-- Arms and torso, above the vanilla cast (PRIORITY.Weapon) and below
-- knockdown, so a hit reaction still interrupts it.
-- One-handed (a grimoire held) it is the right arm only.
local BONE = anim.BONE_GROUP
local function upperBody(speed, firstPerson, oneHand)
    local p = anim.PRIORITY.Block
    if oneHand then
        return { startKey = 'start', stopKey = 'stop', speed = speed, autoDisable = true,
            priority = { [BONE.RightArm] = p }, blendMask = anim.BLEND_MASK.RightArm }
    end
    local mask = anim.BLEND_MASK.LeftArm + anim.BLEND_MASK.RightArm
    local priority = { [BONE.LeftArm] = p, [BONE.RightArm] = p }
    if not firstPerson then
        mask = mask + anim.BLEND_MASK.Torso
        priority[BONE.Torso] = p
    end
    return { startKey = 'start', stopKey = 'stop', speed = speed, autoDisable = true,
        priority = priority, blendMask = mask }
end

local EQUIP_KEYS = { ['equip start'] = true, ['unequip start'] = true }
local CAST_STOP = { ['self stop'] = true, ['touch stop'] = true, ['target stop'] = true }
local inCast = false -- a cast segment of 'spellcast' is playing

--- Installs the hooks.
---   gesture()            whether this caster gets the gesture on engine casts
---   stanceSpeed(g, key)  speed multiplier for an equip/unequip (1 = engine's)
---   take(spell, kind)    starts a channel; true when it took the cast over
function M.install(gesture, stanceSpeed, take)
    I.AnimationController.addPlayBlendedAnimationHandler(function(group, options)
        if options.skip then return end
        local key = options.startKey
        if EQUIP_KEYS[key] then
            if group == 'spellcast' then inCast = false end -- an interrupted cast ends here too
            local k = stanceSpeed(group, key)
            if k ~= 1 then options.speed = (options.speed or 1) * k end
            return
        end
        if group ~= 'spellcast' then return end
        local rangeIndex = M.RANGE_OF_KEY[key]
        if not rangeIndex then return end

        -- A channel spell (never an enchanted item) is taken over here.
        if rangeIndex > 1 and not Actor.getSelectedEnchantedItem(self) then
            local spell = Actor.getSelectedSpell(self)
            local kind = C.classify(spell)
            if kind and M.kindEnabled(kind) and take(spell, kind) then
                options.skip = true
                return
            end
        end

        inCast = true
        if not gesture() then return end
        local oneHand = M.tome()
        local g = oneHand and M.TOME_CAST or M.groupFor(rangeIndex)
        if not anim.hasGroup(self, g) then return end
        local speed = M.gestureValue('castSpeed', 1.0)
        local vanilla = syncSpeed(g, rangeIndex, speed)
        if not vanilla then return end
        options.speed = vanilla
        I.AnimationController.playBlendedAnimation(g, upperBody(speed, false, oneHand))
    end)
    I.AnimationController.addTextKeyHandler('spellcast', function(group, key)
        if CAST_STOP[key] then
            inCast = false
        elseif EQUIP_KEYS[key] then
            -- magic going up or down is played outside the handler: retime it
            -- on its own start key. A cast passes these keys too; leave it be.
            if inCast then return end
            local k = stanceSpeed(group, key)
            if k ~= 1 then anim.setSpeed(self, group, k) end
        end
    end)
    -- The snap of the finger-snap gesture, as in OSSC.
    I.AnimationController.addTextKeyHandler('qcsnap', function(_, key)
        if key ~= 'start' then return end
        local volume = M.gestureValue('snapVolume', 0.45)
        if volume > 0 then
            core.sound.playSoundFile3d(SNAP, self, { timeOffset = 0.6, volume = volume })
        end
    end)
end

-- Rolling and paying -----------------------------------------------------------

local function failSound(school)
    local rec = school and core.stats.Skill.records[school]
    local id = rec and rec.school and rec.school.failureSound
    if id then core.sound.playSound3d(id, self) end
end

-- What the engine would do at the release key: roll, and on failure show the
-- message and play the school's failure sound.
function M.roll(spell)
    local chance, school = C.successChance(self, spell)
    if math.random() * 100 >= chance then
        if isPlayer then
            self:sendEvent('ShowMessage', { message = core.getGMST('sMagicSkillFail') })
        end
        failSound(school)
        return false, school
    end
    return true, school
end

-- Pays one further tick. The first tick is the engine's own debit.
function M.pay(spell)
    local cost = C.spellCost(spell)
    local m = Actor.stats.dynamic.magicka(self)
    if m.current < cost then
        if isPlayer then
            self:sendEvent('ShowMessage', { message = core.getGMST('sMagicInsufficientSP') })
        end
        return false
    end
    m.current = m.current - cost
    return true
end

-- Gives back an engine debit for a cast skipped while already channelling.
function M.refund(spell)
    local m = Actor.stats.dynamic.magicka(self)
    m.current = math.min(m.base + m.modifier, m.current + C.spellCost(spell))
end

-- Channel animations ----------------------------------------------------------

local function canAnimate(group)
    return presentation('animations') and anim.hasAnimation(self) and anim.hasGroup(self, group)
end

local function span(group, from, to)
    local a, b = keyTime(group, from), keyTime(group, to)
    if a and b and b > a then return b - a end
    return nil
end

--- Wind-up: OSSC's charge (or the ice lance for frost), timed to end on the
--- first tick.
function M.playWindup(kind, firstPerson, seconds)
    local group = C.windupGroup(kind.kind)
    if not canAnimate(group) then return end
    local stop = group == C.ANIM.iceLance and 'stop' or 'release'
    local length = span(group, 'start', stop)
    if not length then return end
    local options = upperBody(length / math.max(0.05, seconds), firstPerson, M.tome())
    options.stopKey = stop
    I.AnimationController.playBlendedAnimation(group, options)
end

--- Held pose for the channel: the lightning loop for shock, OSSC's ray (raised
--- to its release and held there) for everything else.
function M.playHold(kind, firstPerson)
    local group = C.holdGroup(kind.kind)
    if not canAnimate(group) then return end
    local options = upperBody(1, firstPerson, M.tome())
    if group == C.ANIM.lightning then
        options.loops, options.forceLoop = 1000, true
    else
        local length = span(group, 'start', 'release') or 1
        options.stopKey, options.speed, options.autoDisable = 'release', length / 0.2, false
    end
    I.AnimationController.playBlendedAnimation(group, options)
end

local function playing(group)
    return anim.hasAnimation(self) and anim.getCompletion(self, group) ~= nil
end

--- Plays out from the held pose to the group's end. The held playback is
--- cancelled first: the engine does not restart a group that is playing.
function M.endHold(kind, firstPerson)
    for _, g in ipairs({ C.windupGroup(kind.kind), C.holdGroup(kind.kind) }) do
        if playing(g) then anim.cancel(self, g) end
    end
    local group = C.holdGroup(kind.kind)
    if not canAnimate(group) then return end
    local options = upperBody(1, firstPerson, M.tome())
    options.startKey = group == C.ANIM.lightning and 'loop stop' or 'release'
    I.AnimationController.playBlendedAnimation(group, options)
end

-- Channel sounds ---------------------------------------------------------------

local function soundsFor(kind)
    local files = C.SOUND[kind.kind]
    if files then return files, true end
    local mgef = core.magic.effects.records[kind.effectId]
    return mgef and { start = mgef.castSound, loop = mgef.boltSound } or {}, false
end

function M.startSounds(kind)
    if not presentation('sounds') then return end
    local s, files = soundsFor(kind)
    if files then
        core.sound.playSoundFile3d(s.start, self, { volume = 0.9 })
        core.sound.playSoundFile3d(s.loop, self, { loop = true, volume = 0.7 })
    else
        if s.start and s.start ~= '' then core.sound.playSound3d(s.start, self, { volume = 0.9 }) end
        if s.loop and s.loop ~= '' then core.sound.playSound3d(s.loop, self, { loop = true, volume = 0.7 }) end
    end
end

function M.stopSounds(kind)
    if not kind then return end
    local s, files = soundsFor(kind)
    if not s.loop or s.loop == '' then return end
    if files then
        if core.sound.isSoundFilePlaying(s.loop, self) then core.sound.stopSoundFile3d(s.loop, self) end
    elseif core.sound.isSoundPlaying(s.loop, self) then
        core.sound.stopSound3d(s.loop, self)
    end
end

return M
