---@omw-context player
--[[
Shader visuals for fire, frost and shock channels (Devilish Elemental Spells
3.7.1's renderers, see fx/fire.lua, fx/frost.lua, fx/lightning.lua).

The global script sends one start and one stop event per channel; positions
are worked out here every frame, so nothing is sent per frame:
  * the player's own channel uses the points player.lua already computes for
    its aim (first-person fingertips, the crosshair endpoint);
  * other casters use the bounding-box hands (common.handsOf) and their
    target's centre.
The casting hands follow common.castHands: the wind-up hands until the first
tick, then the hold hands, so a one-handed pose draws from one hand.
]]
local self = require('openmw.self')
local types = require('openmw.types')
local util = require('openmw.util')
local C = require('scripts.ossc7.common')

local M = {}
local RENDERERS = {
    shock = require('scripts.ossc7.fx.lightning'),
    fire = require('scripts.ossc7.fx.fire'),
    frost = require('scripts.ossc7.fx.frost'),
}
local channels = {} -- [caster id] = channel
local count = 0
local own = nil     -- the player's own points this frame (vectors)

local function vec(t) return util.vector3(t.x, t.y, t.z) end

function M.handles(kind) return RENDERERS[kind] ~= nil end

function M.setLite(on)
    RENDERERS.fire.setLite(on)
    RENDERERS.frost.setLite(on)
end

function M.stop(d)
    local id = d.caster and d.caster.id
    local ch = id and channels[id]
    if not ch then return end
    channels[id] = nil
    count = count - 1
    ch.renderer.stop(ch)
end

function M.start(d)
    local renderer = d.caster and RENDERERS[d.kind]
    if not renderer then return end
    M.stop(d)
    channels[d.caster.id] = {
        caster = d.caster, target = d.target, kind = d.kind, renderer = renderer,
        hands = d.hands or 'both', windupHands = d.windupHands or 'both',
        windup = tonumber(d.windup) or 0.5, seed = tonumber(d.seed) or 0, range = d.range, age = 0,
    }
    count = count + 1
end

--- player.lua, every frame of its own channel: the points it aims with.
--- Wind-up and hold hands are both passed; the manager picks by phase.
function M.setOwn(windupLeft, windupRight, left, right, endpoint, target)
    own = { windupLeft = vec(windupLeft), windupRight = vec(windupRight), left = vec(left), right = vec(right),
        endpoint = vec(endpoint), target = target }
end

local function points(ch)
    local windup = ch.age < ch.windup
    if ch.caster == self.object and own then
        ch.target = own.target
        if windup then return own.windupLeft, own.windupRight, own.endpoint end
        return own.left, own.right, own.endpoint
    end
    local l, r = C.handsOf(ch.caster, windup and ch.windupHands or ch.hands)
    local left, right = vec(l), vec(r)
    local target = ch.target
    if target and target:isValid() and target.cell then
        return left, right, vec(C.centerOf(target))
    end
    local yaw = ch.caster.rotation:getYaw()
    return left, right, left + util.vector3(math.sin(yaw), math.cos(yaw), 0) * C.reach(ch.range)
end

--- Shader channels drawn here, and how many hand origins they draw from now
--- (two for a two-handed phase, one otherwise).
function M.status()
    local origins = 0
    for _, ch in pairs(channels) do
        local h = ch.age < ch.windup and ch.windupHands or ch.hands
        origins = origins + (h == 'both' and 2 or 1)
    end
    return { channels = count, origins = origins }
end

function M.busy()
    if count > 0 then return true end
    for _, r in pairs(RENDERERS) do if r.busy() then return true end end
    return false
end

function M.update(dt)
    if not M.busy() then return end
    for id, ch in pairs(channels) do
        local c = ch.caster
        if not c:isValid() or c.cell == nil or not self.cell or not self.cell:isInSameSpace(c)
            or types.Actor.isDead(c) then
            M.stop({ caster = c })
        else
            ch.age = ch.age + dt
            local left, right, endpoint = points(ch)
            ch.renderer.update(ch, dt, left, right, endpoint)
        end
    end
    for _, r in pairs(RENDERERS) do r.flush(dt) end
    own = nil
end

return M
