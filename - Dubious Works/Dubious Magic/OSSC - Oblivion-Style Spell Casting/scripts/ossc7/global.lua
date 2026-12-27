---@omw-context global
--[[
OSSC 7: global side.

  * Settings read by every caster (gestures, channelling), rendered with
    Bor's Drop-in Utils (multiCheckbox_V1, multiInput_V1).
  * Channel authority: a tick inflicts the caster's own spell record through
    I.SpellCasting.inflict, the same Lua path a vanilla bolt hit takes in
    0.52, so every ApplyMagicEffects handler (resistances, reflect,
    absorption, other magic mods) sees an ordinary hit. Area ticks apply the
    effects the way explodeSpell does, but without its explosion: one
    explosion per tick stacks into a white-out, so a channel shows a single
    explosion (and area sound) where it ends.
  * BeamFX producer for the channel visuals. Without BeamFX only the beams
    are lost; casting, damage and sound are unaffected.
]]
local core = require('openmw.core')
local world = require('openmw.world')
local types = require('openmw.types')
local util = require('openmw.util')
local async = require('openmw.async')
local storage = require('openmw.storage')
local I = require('openmw.interfaces')
local C = require('scripts.ossc7.common')
local settingsCache = require('scripts.DropinUtils.utils.settingsCache')
local magic = require('scripts.omw.spellcasting.common')

local Actor = types.Actor

local PRODUCER_ID = 'ossc.channel'
local MIN_TICK_GAP = 0.2  -- simulation seconds; a faster tick request is dropped

-- Settings ------------------------------------------------------------------

I.Settings.registerGroup({
    key = C.SHARED, page = C.PAGE, l10n = C.L10N, name = 'sharedGroup', permanentStorage = true, order = 2,
    settings = {
        { key = 'gestures', renderer = 'multiInput_V1', name = 'gestures', description = 'gesturesDesc',
            default = { castSpeed = 1.0, snapVolume = 0.45, npcStanceSpeed = 2.0 },
            argument = { mode = 'number', l10n = C.L10N, keys = { 'castSpeed', 'snapVolume', 'npcStanceSpeed' },
                min = { castSpeed = 0.25, snapVolume = 0, npcStanceSpeed = 1 },
                max = { castSpeed = 4, snapVolume = 1, npcStanceSpeed = 10 } } },
        { key = 'npcGesture', renderer = 'checkbox', default = true, name = 'npcGesture', description = 'npcGestureDesc' },
    },
})

I.Settings.registerGroup({
    key = C.CHANNEL, page = C.PAGE, l10n = C.L10N, name = 'channelGroup', description = 'channelGroupDesc',
    permanentStorage = true, order = 3,
    settings = {
        { key = 'casters', renderer = 'multiCheckbox_V1', name = 'casters', description = 'castersDesc',
            default = { player = true, npc = true, touch = true },
            argument = { l10n = C.L10N, keys = { 'player', 'npc', 'touch' } } },
        { key = 'kinds', renderer = 'multiCheckbox_V1', name = 'kinds', description = 'kindsDesc',
            default = { fire = true, frost = true, shock = true, poison = true, destruction = true,
                absorb = true, restore = true },
            argument = { l10n = C.L10N, keys = C.KINDS } },
        { key = 'timing', renderer = 'multiInput_V1', name = 'timing', description = 'timingDesc',
            default = { windup = 0.5, tickInterval = 1.0, maxDuration = 4, npcTicks = 3, beamScale = 1.0 },
            argument = { mode = 'number', l10n = C.L10N,
                keys = { 'windup', 'tickInterval', 'maxDuration', 'npcTicks', 'beamScale' },
                min = { windup = 0.2, tickInterval = 0.25, maxDuration = 1, npcTicks = 1, beamScale = 0.25 },
                max = { windup = 2, tickInterval = 3, maxDuration = 12, npcTicks = 10, beamScale = 3 } } },
        { key = 'presentation', renderer = 'multiCheckbox_V1', name = 'presentation', description = 'presentationDesc',
            default = { sounds = true, animations = true, shaders = true, liteShaders = false },
            argument = { l10n = C.L10N, keys = { 'sounds', 'animations', 'shaders', 'liteShaders' } } },
    },
})

local channelSettings = settingsCache.new(storage.globalSection(C.CHANNEL), async)

-- BeamFX --------------------------------------------------------------------

local channels = {}       -- caster id -> channel
local count = 0
local producer, epoch = nil, nil
local warned = false

local function forgetProducer()
    producer = nil
    for _, ch in pairs(channels) do ch.drawn = false end
end

local function acquire()
    local api = I.BeamFX
    if not api or api.apiMajor ~= 1 then
        if not warned then warned = true; print('[OSSC] BeamFX not found: channels run without beams') end
        return nil
    end
    local current = api.providerEpoch()
    if current == nil then return nil end -- provider not initialised yet
    if current ~= epoch then epoch = current; forgetProducer() end
    if producer then return producer end
    local p, err = api.registerProducer({ id = PRODUCER_ID, displayName = 'Oblivion-Style Spell Casting',
        apiMajor = 1, apiMinor = 9 })
    if not p then
        if not warned then warned = true; print('[OSSC] BeamFX registration failed: ' .. tostring(err)) end
        return nil
    end
    producer = p
    return producer
end

-- A producer call; a reset or stale handle drops the producer so the next
-- frame re-registers and redraws.
local function call(method, ...)
    local p = acquire()
    if not p then return nil end
    local result, err, detail = p[method](p, ...)
    if err == 'stale_producer' or err == 'provider_reset' then
        forgetProducer()
    elseif err and not warned then
        warned = true
        print(('[OSSC] BeamFX %s: %s %s %s'):format(method, tostring(err),
            tostring(detail and detail.path or ''), tostring(detail and detail.message or '')))
    end
    return result
end

local function segment(kind, from, to)
    local s = {}
    for k, v in pairs(C.BEAM[kind]) do s[k] = v end
    s.radius = s.radius * C.flag(channelSettings, 'timing', 'beamScale', 1)
    s.startPos, s.endPos = from, to
    return s
end

-- One beam per casting hand: two only for the two-handed poses.
local function beamSegments(ch)
    if ch.hands ~= 'both' then return { segment(ch.kind, ch.left, ch.endpoint) } end
    return { segment(ch.kind, ch.left, ch.endpoint), segment(ch.kind, ch.right, ch.endpoint) }
end

local function beamId(ch) return 'ch_' .. ch.caster.id end

-- Channels ------------------------------------------------------------------

-- Area effects, applied as I.SpellCasting.explodeSpell applies them (engine
-- spellcasting/global.lua) but with no explosion VFX or area sound.
local function applyArea(cast, position, range, ignoreId)
    local record = magic.getMagicRecord(cast.id)
    local effects, maxArea = {}, 0
    for _, e in pairs(magic.filterByRange(record.effects, range)) do
        if e.area > 0 then
            effects[#effects + 1] = e
            maxArea = math.max(maxArea, e.area)
        end
    end
    if maxArea <= 0 then return end
    for _, object in pairs(world.getObjectsInRange(position, maxArea * magic.UnitsPerFoot)) do
        if magic.targetIsValid(object) and object.id ~= cast.caster.id and object.id ~= ignoreId then
            local distance = (object.position - position):length() / magic.UnitsPerFoot
            local indexes = {}
            for _, e in ipairs(effects) do
                if distance < e.area then indexes[#indexes + 1] = e.index end
            end
            indexes = magic.filterApplicableEffects(indexes, record.effects, object)
            if #indexes > 0 then
                object:sendEvent('ApplyMagicEffects', { id = cast.id, caster = cast.caster, effects = indexes })
            end
        end
    end
end

-- The one explosion of an area channel, as the engine's explodeEffect draws it.
local function explode(spellId, position, range)
    local record = core.magic.spells.records[spellId]
    for _, e in ipairs(record and magic.filterByRange(record.effects, range) or {}) do
        if e.area > 0 then
            local mgef = e.effect
            local static = types.Static.records[mgef.areaStatic or 'VFX_DefaultArea']
            if static then
                world.vfx.spawn(static.model, position, { particleTextureOverride = mgef.particle, scale = e.area * 2 })
            end
            local sound = mgef.areaSound or core.stats.Skill.records[mgef.school].school.areaSound
            core.sendGlobalEvent('PlaySound3d', { sound = sound, position = position })
            return
        end
    end
end

-- Shader visuals are drawn by each player's fx module; only start and stop are sent.
local function fxSend(event, data)
    for _, p in ipairs(world.players) do p:sendEvent(event, data) end
end

local function endChannel(id, notifyCaster)
    local ch = channels[id]
    if not ch then return end
    channels[id] = nil
    count = count - 1
    if ch.fx then fxSend(C.EV_FX_STOP, { caster = ch.caster }) end
    if ch.aoe and ch.lastHit then explode(ch.spellId, ch.lastHit, ch.range) end
    if ch.drawn then call('finish', beamId(ch), { holdDuration = 0, fadeDuration = 0.18 }) end
    if notifyCaster and ch.caster:isValid() then ch.caster:sendEvent(C.EV_ENDED, {}) end
end

local function onStart(d)
    local caster = d.caster
    if not caster or not caster:isValid() or not Actor.objectIsInstance(caster) or caster.cell == nil then return end
    if not Actor.spells(caster)[d.spellId] then return end -- only spells the caster knows
    local kind = C.classify(core.magic.spells.records[d.spellId])
    if not kind then return end
    if channels[caster.id] then endChannel(caster.id, false) end
    local windup = tonumber(d.windup) or 0.5
    local hands = (d.hands == 'left' or d.hands == 'right') and d.hands or 'both'
    local windupHands = (d.windupHands == 'left' or d.windupHands == 'right') and d.windupHands or 'both'
    local left, right = C.handsOf(caster, hands)
    local ch = {
        caster = caster, spellId = d.spellId, kind = kind.kind, effectId = kind.effectId, range = kind.range,
        aoe = kind.aoe, target = d.target, cell = caster.cell, started = core.getSimulationTime(),
        windup = windup, lastTick = -math.huge, left = left, right = right, hands = hands,
        endpoint = d.target and C.centerOf(d.target) or nil, drawn = false,
    }
    channels[caster.id] = ch
    count = count + 1
    if C.FX_KINDS[ch.kind] and C.flag(channelSettings, 'presentation', 'shaders', true) then
        ch.fx = true
        fxSend(C.EV_FX_START, { caster = caster, target = d.target, kind = ch.kind, hands = hands,
            windupHands = windupHands, windup = windup, range = ch.range, seed = math.random() * 89,
            lite = C.flag(channelSettings, 'presentation', 'liteShaders', false) })
        return
    end
    -- Charge arc between the hands for a two-handed wind-up; one-handed, a
    -- short arc rising from the casting hand.
    local from, to = C.handsOf(caster, windupHands)
    if windupHands ~= 'both' then to = { x = from.x, y = from.y, z = from.z + 14 } end
    call('emit', { cell = caster.cell, from = from, to = to, duration = windup, fadeDuration = 0.1,
        preset = C.CHARGE.preset, radius = C.CHARGE.radius, styleScale = C.CHARGE.styleScale,
        intensity = C.CHARGE.intensity })
end

local function onAim(d)
    local ch = d.caster and channels[d.caster.id]
    if not ch then return end
    ch.left, ch.right, ch.endpoint = d.left, d.right, d.endpoint
end

local function vec(t) return util.vector3(t.x, t.y, t.z) end

-- A miss shows the strongest effect's area static where the aim landed, as
-- the engine's bolt hit handler does.
local function missVfx(ch, position)
    local mgef = core.magic.effects.records[ch.effectId]
    local static = mgef and types.Static.records[mgef.areaStatic or 'VFX_DefaultArea']
    if static then world.vfx.spawn(static.model, position, { particleTextureOverride = mgef.particle }) end
end

local function onTick(d)
    local caster = d.caster
    local ch = caster and channels[caster.id]
    if not ch or ch.spellId ~= d.spellId or not caster:isValid() or Actor.isDead(caster) then return end
    local now = core.getSimulationTime()
    if now - ch.lastTick < MIN_TICK_GAP then return end
    ch.lastTick = now
    local cast = { id = d.spellId, caster = caster }
    local target = d.target
    if target and (not target:isValid() or target.cell == nil or not caster.cell:isInSameSpace(target)
        or (target.position - caster.position):length() > C.reach(ch.range) + 256) then
        target = nil
    end
    local position = vec(d.hitPos)
    if target then I.SpellCasting.inflict(cast, target, ch.range) end
    if ch.aoe then
        applyArea(cast, position, ch.range, target and target.id)
        ch.lastHit = position
    elseif not target then
        missVfx(ch, position)
    end
end

local function onStop(d)
    if d.caster then endChannel(d.caster.id, false) end
end

local function draw(ch)
    if ch.fx then return end
    if not (C.finite(ch.endpoint) and C.finite(ch.left) and C.finite(ch.right)) then return end
    if not ch.drawn then
        local key = I.BeamFX and I.BeamFX.spaceKeyForCell(ch.caster.cell)
        if not key then return end
        local ok = call('upsert', beamId(ch), {
            spaceKey = key, lifecycle = { mode = 'persistent', leaseSeconds = 2 },
            priority = 'high', maxSegments = 2, segments = beamSegments(ch),
        })
        ch.drawn = ok ~= nil
    else
        call('replaceSegments', beamId(ch), beamSegments(ch))
    end
end

local function onUpdate()
    if count == 0 then return end
    acquire() -- an epoch change marks every beam for a fresh upsert this frame
    local now = core.getSimulationTime()
    for id, ch in pairs(channels) do
        local caster = ch.caster
        if not caster:isValid() or Actor.isDead(caster) or caster.cell == nil or not ch.cell:isInSameSpace(caster) then
            endChannel(id, true)
        else
            local target = ch.target
            if target and (not target:isValid() or target.cell == nil or Actor.isDead(target)) then
                -- NPC target gone or dead: end now rather than at the caster's next tick.
                endChannel(id, true)
            else
                if target then
                    ch.left, ch.right = C.handsOf(caster, ch.hands)
                    ch.endpoint = C.centerOf(target)
                end
                if now - ch.started >= ch.windup then draw(ch) end
            end
        end
    end
end

local function reset()
    channels, count = {}, 0
    producer, epoch, warned = nil, nil, false
end

return {
    interfaceName = 'OSSCChannels',
    interface = {
        version = 1,
        --- Number of channels running.
        channelCount = function() return count end,
        --- True while the actor is channelling.
        isChannelling = function(actor) return actor ~= nil and channels[actor.id] ~= nil end,
    },
    engineHandlers = {
        onUpdate = onUpdate,
        onLoad = reset,
        onNewGame = reset,
    },
    eventHandlers = {
        [C.EV_START] = onStart,
        [C.EV_AIM] = onAim,
        [C.EV_TICK] = onTick,
        [C.EV_STOP] = onStop,
    },
}
