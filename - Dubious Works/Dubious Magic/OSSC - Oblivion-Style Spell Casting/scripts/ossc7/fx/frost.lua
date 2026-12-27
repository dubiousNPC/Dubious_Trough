---@omw-context player
--[[
Frost channel visuals: Devilish Elemental Spells 3.7.1's Ice Wind shader
(shaders/ossc7_ice_wind.omwfx, or the _lite variant), fed the way
detaildevil/ice_lance/gust.lua feeds it: a mist cone from the casting hand(s)
along the channel, with its front advancing from the start of the hold. Up to
three channels. DES's floes, frost patches, freezing and shield boundaries
are left out.
]]
local postprocessing = require('openmw.postprocessing')
local util = require('openmw.util')

local M = {}
local v3 = util.vector3
local ZERO = v3(0, 0, 0)
local shader, lite
local slots = {} -- [1..3] = channel

function M.setLite(on)
    if lite == on then return end
    if shader and shader:isEnabled() then shader:disable() end
    shader, lite, slots = nil, on, {}
end

local function ensure()
    if shader then return end
    shader = postprocessing.load(lite and 'ossc7_ice_wind_lite' or 'ossc7_ice_wind')
    shader:setFloat('uWindSamples', lite and 10 or 16)
    shader:setFloat('uAdaptive', 1)
    for i = 1, 3 do shader:setVector3('uBoundary' .. i, ZERO) end
end

function M.update(ch, _, left, right, endpoint)
    if ch.age < ch.windup then return end
    ensure()
    if not ch.slot then
        for i = 1, 3 do
            if not slots[i] then ch.slot = i; break end
        end
        if not ch.slot then return end
        slots[ch.slot] = ch
    end
    local pos, spread
    if ch.hands == 'both' then
        pos, spread = (left + right) * 0.5, (right - left):length()
    else
        pos, spread = left, 3 -- one hand: a narrow cone
    end
    local beam = endpoint - pos
    local length = beam:length()
    local dir = length > 0.001 and beam / length or v3(0, 1, 0)
    local i = ch.slot
    shader:setVector3('uMistOrigin' .. i, pos)
    shader:setVector3('uMistAxis' .. i, dir)
    shader:setVector3('uGust' .. i, v3(ch.age - ch.windup, math.max(15, length - 18), spread))
    if not shader:isEnabled() then shader:enable() end
end

function M.stop(ch)
    if not shader then return end
    if ch.slot and slots[ch.slot] == ch then
        shader:setVector3('uGust' .. ch.slot, ZERO)
        slots[ch.slot] = nil
    end
    ch.slot = nil
    if not next(slots) and shader:isEnabled() then shader:disable() end
end

function M.flush() end

M.busy = function() return next(slots) ~= nil end

return M
