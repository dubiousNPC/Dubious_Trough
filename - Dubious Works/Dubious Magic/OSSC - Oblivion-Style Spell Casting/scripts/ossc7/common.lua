---@omw-context global | local | player
--[[
OSSC 7: shared rules for the global, actor and player scripts.

Classification of channel spells, their look and sound, and the engine's
spell cost and success-chance formulas (Lua ports of OpenMW 0.52
mwmechanics/spellutil.cpp, as in Devilish Elemental Spells 2.0). Reads
records and stats only; never edits a record.
]]
local core = require('openmw.core')
local types = require('openmw.types')

local Actor = types.Actor
local RANGE = core.magic.RANGE

local M = {}

M.L10N = 'OSSC7'
M.PAGE = 'OSSC7'
M.SHARED = 'SettingsOSSC7'          -- gestures (global)
M.CHANNEL = 'SettingsOSSC7Channel'  -- channelling (global)
M.PLAYER = 'SettingsOSSC7Player'    -- quick cast (player)

-- Events. Local -> global requests, global -> local notices.
M.EV_START = 'OSSC7_ChannelStart'   -- {caster, spellId, range, target}
M.EV_AIM = 'OSSC7_ChannelAim'       -- {caster, left, right, endpoint}   (player, per frame)
M.EV_TICK = 'OSSC7_ChannelTick'     -- {caster, spellId, range, target, hitPos}
M.EV_STOP = 'OSSC7_ChannelStop'     -- {caster}
M.EV_ENDED = 'OSSC7_ChannelEnded'   -- global -> caster: the global side ended it

M.TARGET_REACH = 2400   -- world units for target-range channels
M.TOUCH_REACH = 192     -- world units for touch-range channels (iMaxActivateDist)

-- Channel kinds. `hostile` kinds are aimed at enemies; NPCs only channel
-- those, at their combat target.
M.KINDS = { 'fire', 'frost', 'shock', 'poison', 'destruction', 'absorb', 'restore' }
M.HOSTILE = { fire = true, frost = true, shock = true, poison = true, destruction = true, absorb = true }

local ELEMENT_OF = { firedamage = 'fire', frostdamage = 'frost', shockdamage = 'shock', poison = 'poison' }

-- The kind an effect at the cast range gives, or nil.
local function kindOf(effect)
    local id = effect.id
    if ELEMENT_OF[id] then return ELEMENT_OF[id] end
    local school = effect.effect and effect.effect.school
    if school == 'destruction' then return 'destruction' end
    if school == 'mysticism' and id:sub(1, 6) == 'absorb' then return 'absorb' end
    if school == 'restoration' and (id:sub(1, 7) == 'restore' or id:sub(1, 7) == 'fortify'
        or id:sub(1, 4) == 'cure' or id:sub(1, 6) == 'resist') then
        return 'restore'
    end
    return nil
end

-- A spell channels when the range its cast animation uses (the first
-- effect's) is Touch or Target and an effect at that range is Destruction,
-- Absorb (Mysticism) or a restoring Restoration effect. The strongest such
-- effect sets the kind. Ordinary spells only (not powers, not items). Works
-- for any spell, modded or player-made; nothing is keyed to record IDs.
local cache = {}
function M.classify(spell)
    if not spell then return nil end
    local known = cache[spell.id]
    if known ~= nil then return known or nil end
    local result = false
    local effects = spell.effects
    if spell.type == core.magic.SPELL_TYPE.Spell and #effects > 0 then
        local range = effects[1].range
        if range == RANGE.Touch or range == RANGE.Target then
            local best, bestPower, bestEffect, aoe = nil, -1, nil, false
            for _, e in ipairs(effects) do
                if e.range == range then
                    if e.area > 0 then aoe = true end
                    local kind = kindOf(e)
                    local power = (e.magnitudeMin + e.magnitudeMax) * 0.5
                    if kind and power > bestPower then best, bestPower, bestEffect = kind, power, e end
                end
            end
            if best then
                result = { kind = best, range = range, aoe = aoe, hostile = M.HOSTILE[best] == true,
                    effectId = bestEffect.id }
            end
        end
    end
    cache[spell.id] = result
    return result or nil
end

-- Look and sound -------------------------------------------------------------

-- Elemental kinds keep Devilish Elemental Spells' sound files; the others use
-- the strongest effect's own cast and bolt sounds (records, no files).
M.SOUND = {
    fire = { start = 'sound/detaildevil/fire_burst.wav', loop = 'sound/detaildevil/fire_stream.wav' },
    frost = { start = 'sound/detaildevil/frost_crack.wav', loop = 'sound/detaildevil/frost_gust.wav' },
    shock = { start = 'sound/detaildevil/shock_snap.wav', loop = 'sound/detaildevil/lightning_channel.wav' },
}

-- BeamFX appearance per kind: a preset plus overrides, validated by BeamFX.
-- Channel beams (BeamFX). Tuned against in-engine renders: thin, tapered
-- jets rather than thick glowing tubes; plasma kinds use dense noise with a
-- coarse grain so they read as a stream, not a dotted carpet.
M.BEAM = {
    fire = { preset = 'fire', radius = 3, endRadius = 9, plasmaNoise = true, styleScale = 16,
        plasmaFlowSpeed = 520, intensity = 1.7, coreRatio = 0.45, baseOpacity = 0.15, endFadeLength = 30,
        outerColor = { 1.00, 0.36, 0.05 }, coreColor = { 1.55, 1.05, 0.45 }, baseColor = { 0.30, 0.06, 0.01 } },
    frost = { preset = 'frost', radius = 2.5, endRadius = 4, intensity = 1.0, coreRatio = 0.25,
        longitudinal = { mode = 'dash', speed = 300, dashLength = 46, gapLength = 10, fadeLength = 10 }, endFadeLength = 16 },
    shock = { preset = 'lightning', radius = 1.6, styleScale = 24, intensity = 1.3, coreRatio = 0.14 },
    poison = { preset = 'fire', radius = 2.5, endRadius = 6, plasmaNoise = true, styleScale = 16, plasmaFlowSpeed = 220,
        intensity = 1.35, coreRatio = 0.45, baseOpacity = 0.15, endFadeLength = 20,
        outerColor = { 0.20, 0.70, 0.10 }, coreColor = { 0.70, 1.10, 0.35 }, baseColor = { 0.05, 0.16, 0.02 } },
    destruction = { preset = 'fire', radius = 2.5, endRadius = 7, plasmaNoise = true, styleScale = 18, plasmaFlowSpeed = 380,
        intensity = 1.4, coreRatio = 0.45, baseOpacity = 0.15, endFadeLength = 20,
        outerColor = { 0.50, 0.08, 0.80 }, coreColor = { 1.00, 0.65, 1.25 }, baseColor = { 0.12, 0.02, 0.20 } },
    absorb = { preset = 'frost', radius = 2, endRadius = 3, intensity = 1.0, endFadeLength = 16,
        longitudinal = { mode = 'dash', speed = -240, dashLength = 30, gapLength = 18, fadeLength = 8 },
        outerColor = { 0.35, 0.20, 0.95 }, coreColor = { 0.95, 0.85, 1.35 }, baseColor = { 0.08, 0.04, 0.22 } },
    restore = { preset = 'frost', radius = 2.5, endRadius = 3.5, intensity = 0.95, endFadeLength = 16,
        longitudinal = { mode = 'pulse', period = 60, pulseLength = 20, speed = 200, carrierLevel = 0.35, fadeLength = 6 },
        outerColor = { 1.00, 0.80, 0.25 }, coreColor = { 1.35, 1.25, 0.85 }, baseColor = { 0.22, 0.17, 0.04 } },
}
-- Kinds drawn with Devilish Elemental Spells 3's shaders (fx/) when the
-- 'shaders' presentation option is on; the rest use BeamFX.
M.FX_KINDS = { fire = true, frost = true, shock = true }
M.EV_FX_START, M.EV_FX_STOP = 'OSSC7_FxStart', 'OSSC7_FxStop'

M.CHARGE = { preset = 'lightning', radius = 1.5, styleScale = 6, intensity = 1.2 }

-- Animations. The wind-up is timed to end on the first tick; the held pose
-- lasts until the channel ends.
M.ANIM = {
    charge = 'qccharge',                         -- start -> release
    iceLance = 'detd_ice_lance_cast',            -- start -> stop (frost wind-up)
    ray = 'qcray',                               -- start -> release, held; release -> stop to end
    lightning = 'detd_lightning_player_channel', -- start -> loop, looped; loop stop -> stop to end
}
function M.windupGroup(kind) return kind == 'frost' and M.ANIM.iceLance or M.ANIM.charge end
function M.holdGroup(kind) return kind == 'shock' and M.ANIM.lightning or M.ANIM.ray end

--- Which hands a channel's pose casts from, so beams match the arms:
--- 'both' for the two-handed DES poses (ice lance wind-up, lightning hold),
--- 'left' for the one-handed OSSC poses (charge, ray), and 'right' whenever a
--- grimoire holds the left hand.
---@param phase string 'windup' or 'hold'
function M.castHands(kind, phase, tome)
    if tome then return 'right' end
    local group = phase == 'windup' and M.windupGroup(kind) or M.holdGroup(kind)
    if group == M.ANIM.iceLance or group == M.ANIM.lightning then return 'both' end
    return 'left'
end

function M.reach(range)
    return range == RANGE.Touch and M.TOUCH_REACH or M.TARGET_REACH
end

-- Engine formulas -------------------------------------------------------------

-- MWMechanics::calcEffectCost (GameSpell) and calcSpellCost.
local function effectCost(e)
    local mgef = e.effect
    local lo = mgef.hasMagnitude and math.max(1, e.magnitudeMin) or 1
    local hi = mgef.hasMagnitude and math.max(1, e.magnitudeMax) or 1
    local duration = mgef.hasDuration and e.duration or 1
    if not mgef.isAppliedOnce then duration = math.max(1, duration) end
    local x = 0.5 * (lo + hi) * 0.1 * mgef.baseCost * duration + 0.05 * e.area * mgef.baseCost
    x = math.max(0, x * core.getGMST('fEffectCostMult'))
    if e.range == RANGE.Target then x = x * 1.5 end
    return x
end

function M.spellCost(spell)
    if not spell.isAutocalc then return spell.cost end
    local total = 0
    for _, e in ipairs(spell.effects) do total = total + effectCost(e) end
    return math.floor(total + 0.5)
end

local function skill(actor, school)
    if types.NPC.objectIsInstance(actor) then
        return types.NPC.stats.skills[school](actor).modified
    end
    -- Creatures use one value for every skill of a specialization; all six
    -- magic schools are magic-specialized.
    return types.Creature.records[actor.recordId].magicSkill
end

local function fatigueTerm(actor)
    local f = Actor.stats.dynamic.fatigue(actor)
    local max = f.base + f.modifier
    local normalised = max == 0 and 1 or math.max(0, f.current / max)
    return core.getGMST('fFatigueBase') - core.getGMST('fFatigueMult') * (1 - normalised)
end

-- MWMechanics::getSpellSuccessChance(spell, actor, cap=true, checkMagicka=false)
-- for ordinary spells. Returns 0..100 and the effective school.
function M.successChance(actor, spell)
    local y, lowest, school = math.huge, 0, nil
    for _, e in ipairs(spell.effects) do
        local mgef = e.effect
        local x = e.duration
        if not mgef.isAppliedOnce then x = math.max(1, x) end
        x = x * 0.1 * mgef.baseCost * 0.5 * (e.magnitudeMin + e.magnitudeMax) + e.area * 0.05 * mgef.baseCost
        if e.range == RANGE.Target then x = x * 1.5 end
        x = x * core.getGMST('fEffectCostMult')
        local s = 2 * skill(actor, mgef.school)
        if s - x < y then y, lowest, school = s - x, s, mgef.school end
    end
    local active = Actor.activeEffects(actor)
    if active:getEffect(core.magic.EFFECT_TYPE.Silence).magnitude > 0 then return 0, school end
    if spell.alwaysSucceedFlag then return 100, school end
    local attrs = Actor.stats.attributes
    local chance = lowest - M.spellCost(spell) + 0.2 * attrs.willpower(actor).modified
        + 0.1 * attrs.luck(actor).modified
    chance = (chance - active:getEffect(core.magic.EFFECT_TYPE.Sound).magnitude) * fatigueTerm(actor)
    return math.max(0, math.min(100, chance)), school
end

-- Geometry -------------------------------------------------------------------

-- Visual hand positions in world space for an actor seen from outside, from its
-- bounding box (OpenMW Lua exposes no bone positions).
--- Beam origins from the bounding box: the left and right hand for 'both',
--- otherwise the one casting hand twice ('left' or 'right', see castHands).
function M.handsOf(object, hands)
    local box = object:getBoundingBox()
    local c, half = box.center, box.halfSize
    local yaw = object.rotation:getYaw()
    local fx, fy = math.sin(yaw), math.cos(yaw)
    local rx, ry = fy, -fx
    local fwd, up, spread = half.z * 0.315, half.z * 0.56, half.z * 0.26
    local bx, by, bz = c.x + fx * fwd, c.y + fy * fwd, c.z + up
    local right = { x = bx + rx * spread, y = by + ry * spread, z = bz }
    local left = { x = bx - rx * spread, y = by - ry * spread, z = bz }
    if hands == 'right' then return right, right end
    if hands == 'left' then return left, left end
    return left, right
end

--- True when every coordinate is a usable world position. A bounding box can
--- briefly read NaN or a huge empty-box value, e.g. on the frame an actor
--- dies or is placed; BeamFX rejects anything past 1e7.
function M.finite(p)
    if not p then return false end
    for _, v in ipairs({ p.x, p.y, p.z }) do
        if type(v) ~= 'number' or v ~= v or math.abs(v) > 1e7 then return false end
    end
    return true
end

function M.centerOf(object)
    local c = object:getBoundingBox().center
    return { x = c.x, y = c.y, z = c.z }
end

-- Settings helpers (multi-value settings from DropinUtils renderers) ---------

--- Value of field `field` of the table setting `key` in a cache, with default.
-- Table settings read back from storage are read-only userdata, not tables.
function M.flag(cache, key, field, default)
    local t = cache[key]
    local kind = type(t)
    if kind ~= 'table' and kind ~= 'userdata' then return default end
    local v = t[field]
    if v == nil then return default end
    return v
end

return M
