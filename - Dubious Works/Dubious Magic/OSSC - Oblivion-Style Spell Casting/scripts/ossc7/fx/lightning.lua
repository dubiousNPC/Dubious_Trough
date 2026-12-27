---@omw-context player
--[[
Shock channel visuals: Devilish Elemental Spells 3.7.1's lightning shader
(shaders/ossc7_lightning.omwfx) and its path code, adapted from
detaildevil/lightning_bolt/player.lua. Up to three channels; each draws three
branching strands from the casting hand(s) to the endpoint, plus DES's charge
between the hands during the wind-up. Shield deflection and DES timing are
left out: a strand lives until its channel stops.
]]
local postprocessing = require('openmw.postprocessing')
local util = require('openmw.util')
local chords = require('scripts.ossc7.fx.chords')

local M = {}
local v3, v4 = util.vector3, util.vector4
local DES_WINDUP = 0.65 -- the shader's charge animation length
local shader
local curveX, curveY, paths = {}, {}, {}
local slots = {} -- [1..3] = channel
local charging = nil
local sent = {}

local function ensure()
    if shader then return end
    shader = postprocessing.load('ossc7_lightning')
    -- A cyclic polyline in beam-local coordinates, sampled at a different phase per strand.
    local shape = {}
    for i = 0, 63 do
        local t = i * math.pi / 32
        local x = 0.40 * math.sin(3 * t) + 0.18 * math.cos(9 * t) + 0.158 * math.sin(23 * t + 0.6)
        local y = 0.38 * math.cos(4 * t + 0.7) + 0.18 * math.sin(11 * t) + 0.154 * math.cos(27 * t)
        local pulse = (0.5 + 0.5 * math.sin(5 * t)) ^ 4
        curveX[i], curveY[i] = x, y
        shape[i + 1] = v4(x, y, 0.51 + 0.11 * math.cos(17 * t) + 0.23 * pulse,
            0.74 + 0.46 * pulse + 0.14 * math.sin(13 * t))
    end
    local zero = v4(0, 0, 0, 0)
    for i = 1, 54 do paths[i] = zero end
    shader:setVector4Array('uArcShape', shape)
    shader:setFloat('uFastChannels', 0)
end

local function send(name, p)
    if sent[name] ~= p then
        shader:setVector3(name, p)
        sent[name] = p
    end
end

-- One six-chord polyline per strand, with each chord's maximum deviation.
local function pathBlocks(slot, ch, t)
    local tableForMode = chords[6]
    for strand = 0, 2 do
        local seed = ch.seed + (strand == 0 and 0 or strand == 1 and 31.7 or 71.3)
        local pos = 64 * ((seed * 0.1731 - t * 0.58) % 1)
        local idx = math.floor(pos)
        local frac = pos - idx
        local w = frac * frac * (3 - 2 * frac)
        local row, nextRow = idx * 6, ((idx + 1) % 64) * 6
        local start = (slot - 1) * 18 + strand * 6
        for block = 1, 6 do
            local k = (idx + block * 6) % 64
            local h = (k + 1) % 64
            local x = curveX[k] * (1 - w) + curveX[h] * w
            local y = curveY[k] * (1 - w) + curveY[h] * w
            local deviation = tableForMode[row + block] * (1 - w) + tableForMode[nextRow + block] * w
            paths[start + block] = v4(x, y, deviation * 0.001 + 0.003, pos)
        end
    end
end

local function busy() return charging ~= nil or next(slots) ~= nil end

local function stopCharge()
    charging = nil
    shader:setFloat('uChargeTime', -1)
end

local function across(left, right, dir)
    local d = right - left
    if d:length() > 0.5 then return d:normalize() end
    local r = v3(dir.y, -dir.x, 0)
    return r:length() > 0.001 and r:normalize() or v3(1, 0, 0)
end

--- Per frame, per channel. left/right are the casting points (the same point
--- for a one-handed cast), endpoint where the channel lands.
function M.update(ch, _, left, right, endpoint)
    ensure()
    local dir = endpoint - (left + right) * 0.5
    dir = dir:length() > 0.001 and dir:normalize() or v3(0, 1, 0)
    local side = across(left, right, dir)
    if ch.age < ch.windup then
        if charging ~= nil and charging ~= ch then return end
        charging = ch
        -- DES's charge arcs between two points: the hands, or around one hand.
        local a, b = left, right -- the manager passes the wind-up hands here
        if ch.windupHands ~= 'both' then a, b = a - side * 6, a + side * 6 end
        send('uChargeRight', b)
        send('uChargeLeft', a)
        send('uChargeForward', dir)
        shader:setFloat('uChargeTier', 2)
        shader:setFloat('uChargeTime', ch.age / ch.windup * DES_WINDUP)
        if not shader:isEnabled() then shader:enable() end
        return
    end
    if charging == ch then stopCharge() end
    if not ch.slot then
        for i = 1, 3 do
            if not slots[i] then ch.slot = i; break end
        end
        if not ch.slot then return end
        slots[ch.slot] = ch
        shader:setFloat('uSeed' .. ch.slot, ch.seed)
        shader:setFloat('uTier' .. ch.slot, 2)
        shader:setFloat('uSustain' .. ch.slot, 1)
    end
    local i = ch.slot
    local start, l, third
    if ch.hands == 'both' then
        local fromLeft = math.floor(ch.seed) % 2 == 0
        start, l = right, left
        third = fromLeft and left - side * 3 or right + side * 3
    else
        -- One hand: the three strands leave from its fingertips.
        start, l, third = left, left + side * 2.5, left - side * 2.5
    end
    send('uStart' .. i, start)
    send('uLeft' .. i, l)
    send('uThird' .. i, third)
    send('uEnd' .. i, endpoint)
    local t = ch.age - ch.windup
    pathBlocks(i, ch, t)
    shader:setFloat('uTime' .. i, t)
    if not shader:isEnabled() then shader:enable() end
end

function M.stop(ch)
    if not shader then return end
    if charging == ch then stopCharge() end
    if ch.slot and slots[ch.slot] == ch then
        shader:setFloat('uTime' .. ch.slot, -1)
        slots[ch.slot] = nil
    end
    ch.slot = nil
    if not busy() and shader:isEnabled() then shader:disable() end
end

--- Once per frame after every channel's update.
function M.flush()
    if not shader then return end
    if next(slots) then
        shader:setVector4Array('uPathBlocks', paths)
    elseif not charging and shader:isEnabled() then
        shader:disable()
    end
end

M.busy = function() return shader ~= nil and busy() end
function M.setLite(_) end -- no lite variant

return M
