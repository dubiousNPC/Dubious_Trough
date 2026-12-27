---@omw-context local
--[[
OSSC 7: NPCs and creatures.

Engine AI casting, with the one-handed gesture on every cast (OSSC 5). A
hostile channel spell (Destruction or Absorb at touch or target range) is
channelled at the combat target for a few ticks (Devilish Elemental Spells
2.0); restoring spells cast on others stay ordinary casts, since the AI's
combat target is an enemy.

No per-frame handler: a channel runs on unsavable simulation timers that
exist only while it lasts.
]]
local core = require('openmw.core')
local self = require('openmw.self')
local types = require('openmw.types')
local nearby = require('openmw.nearby')
local async = require('openmw.async')
local I = require('openmw.interfaces')
local C = require('scripts.ossc7.common')
local Caster = require('scripts.ossc7.caster')

local Actor = types.Actor
local EFFECT = core.magic.EFFECT_TYPE
local LOS = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap + nearby.COLLISION_TYPE.Door

local channel = nil
local serial = 0

local function stop(notifyGlobal)
    if not channel then return end
    local kind = channel.kind
    channel = nil
    Caster.endHold(kind, false)
    Caster.stopSounds(kind)
    if notifyGlobal then core.sendGlobalEvent(C.EV_STOP, { caster = self.object }) end
end

local function blocked(target)
    local eye = self:getBoundingBox().center
    local aim = target:getBoundingBox().center
    local ray = nearby.castRay(eye, aim, { ignore = self, collisionType = LOS })
    return ray.hit and ray.hitObject ~= target
end

local function canContinue(target)
    if Actor.isDead(self) then return false end
    local active = Actor.activeEffects(self)
    if active:getEffect(EFFECT.Silence).magnitude > 0 or active:getEffect(EFFECT.Paralyze).magnitude > 0 then
        return false
    end
    if not target:isValid() or not target.enabled or Actor.isDead(target) or target.cell == nil
        or not self.cell:isInSameSpace(target) then
        return false
    end
    local d = (target.position - self.position):length()
    return d <= C.reach(channel.kind.range) and not blocked(target)
end

local tick
local function schedule(token, delay)
    async:newUnsavableSimulationTimer(delay, function() tick(token) end)
end

tick = function(token)
    if not channel or channel.token ~= token then return end
    local target = channel.target
    if not canContinue(target) then stop(true); return end
    if channel.ticks > 0 and not Caster.pay(channel.spell) then stop(true); return end
    if channel.ticks == 0 then Caster.playHold(channel.kind, false) end
    channel.ticks = channel.ticks + 1
    core.sendGlobalEvent(C.EV_TICK, {
        caster = self.object, spellId = channel.spell.id, range = channel.kind.range,
        target = target, hitPos = C.centerOf(target),
    })
    local interval = Caster.timing('tickInterval', 1.0)
    if channel.ticks >= Caster.timing('npcTicks', 3) then
        -- Hold the last beam for one interval, then end.
        async:newUnsavableSimulationTimer(interval, function()
            if channel and channel.token == token then stop(true) end
        end)
    else
        schedule(token, interval)
    end
end

local function take(spell, kind)
    if channel then
        -- An AI recast while channelling: the engine has debited it again.
        Caster.refund(spell)
        return true
    end
    if not kind.hostile or not Caster.allowed('npc') then return false end
    local target = I.AI.getActiveTarget('Combat')
    if not target or not target:isValid() then return false end -- no combat target: vanilla cast
    if not Caster.roll(spell) then return true end
    serial = serial + 1
    local windup = Caster.timing('windup', 0.5)
    channel = { token = serial, spell = spell, kind = kind, target = target, ticks = 0 }
    Caster.playWindup(kind, false, windup)
    Caster.startSounds(kind)
    core.sendGlobalEvent(C.EV_START, {
        caster = self.object, spellId = spell.id, range = kind.range, target = target, windup = windup,
        hands = C.castHands(kind.kind, 'hold', Caster.tome()), windupHands = C.castHands(kind.kind, 'windup', Caster.tome()),
    })
    schedule(serial, windup)
    return true
end

Caster.install(
    Caster.npcGesture,
    -- magic up and down only; NPC weapon draws are left alone
    function(group) return group == 'spellcast' and Caster.gestureValue('npcStanceSpeed', 2.0) or 1 end,
    take)

return {
    engineHandlers = {
        onInactive = function() stop(true) end,
    },
    eventHandlers = {
        [C.EV_ENDED] = function() stop(false) end,
    },
}
