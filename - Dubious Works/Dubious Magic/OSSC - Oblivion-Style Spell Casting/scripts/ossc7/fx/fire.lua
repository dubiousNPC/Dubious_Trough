---@omw-context player
--[[
Fire channel visuals: Devilish Elemental Spells 3.7.1's fire shader
(shaders/ossc7_fire.omwfx, or the _lite variant) driven the way
detaildevil/fire/player.lua drives its Fire Stream: a turbulent jet from the
casting hand(s) to the endpoint, and flames with lingering smoke on a struck
actor. DES's burning ground, scorch marks, fire lights and reactions are left
out. At most four sources are drawn (the shader's moving-source block).
]]
local postprocessing = require('openmw.postprocessing')
local util = require('openmw.util')
local self = require('openmw.self')
local camera = require('openmw.camera')
local types = require('openmw.types')

local M = {}
local v3, v4 = util.vector3, util.vector4
local UP, FORWARD = v3(0, 0, 1), v3(0, 1, 0)
local LIVE = 4          -- sources in the shader's per-frame block
local LINGER = 3        -- seconds a struck actor keeps burning
local shader, lite
local active = false
local sources = {}      -- this frame: { pos4, axis4, state4 }
local bodies = {}       -- [actor id] = { actor, age, left, seed }
local live = {}
local zero = v4(0, 0, 0, 0)
for i = 1, 3 * LIVE do live[i] = zero end

-- DES defaults for its tuning uniforms (ground effects off).
local SETTINGS = {
    uHeatPower = 1, uSootPower = 0, uSparks = 1, uBurn = 1, uLinger = 1, uFireSmoke = 1,
    uSmokeTime = 3, uDensity = 1, uQuality = 1, uFastChannels = 0, uAdaptive = 1,
    uCoolScale = 1, uSurfaceDelta = 0, uGroupFire = 0,
}

function M.setLite(on)
    if lite == on then return end
    if shader and shader:isEnabled() then shader:disable() end
    shader, active, lite = nil, false, on
end

local function ensure()
    if shader then return end
    shader = postprocessing.load(lite and 'ossc7_fire_lite' or 'ossc7_fire')
    for name, value in pairs(SETTINGS) do shader:setFloat(name, value) end
end

local function bounds(a)
    local b = a:getBoundingBox()
    if b.halfSize.z > 2 then return b.center, b.halfSize.z end
    return a.position + UP * 65, 65
end

local function add(pos, radius, axis, length, state)
    if #sources >= LIVE then return end
    sources[#sources + 1] = { v4(pos.x, pos.y, pos.z, radius), v4(axis.x, axis.y, axis.z, length), state }
end

function M.update(ch, dt, left, right, endpoint)
    if ch.age < ch.windup then return end
    ensure()
    local pos, spread
    if ch.hands == 'both' then
        pos, spread = (left + right) * 0.5, (right - left):length()
    else
        pos, spread = left, 2 -- one hand: a single narrow jet
    end
    local beam = endpoint - pos
    local length = math.max(1, beam:length())
    local dir = length > 0.001 and beam / length or FORWARD
    -- Kind 2 is DES's stream; its fade field carries the jet radius tier.
    add(pos, spread, dir, length, v4(2, ch.age - ch.windup, ch.seed, 1))
    local target = ch.target
    if target and target:isValid() then
        local b = bodies[target.id]
        if not b then
            b = { actor = target, age = 0, seed = math.random() * 91 }
            bodies[target.id] = b
        end
        b.left = LINGER
    end
    ch.drew = true
end

function M.stop(_) end

local function body(b)
    local a = b.actor
    if a == self.object and camera.getMode() == camera.MODE.FirstPerson then return end
    local p, h = bounds(a)
    local facing = a.rotation * FORWARD
    if types.Actor.isDead(a) then
        local size = math.max(40, h)
        add(a.position + UP * (size * 0.27), size * 0.56, facing, size, v4(6, b.age, b.seed, b.left))
    else
        add(p, math.max(22, h * 0.54), facing, h, v4(4, b.age, b.seed, b.left))
    end
end

--- Once per frame after every channel's update: burning bodies, then upload.
function M.flush(dt)
    local smoke = SETTINGS.uSmokeTime
    for id, b in pairs(bodies) do
        b.age, b.left = b.age + dt, b.left - dt
        if b.left <= -smoke or not b.actor:isValid() or b.actor.cell == nil then
            bodies[id] = nil
        else
            body(b)
        end
    end
    local count = #sources
    if count == 0 then
        if active then
            shader:disable()
            active = false
        end
        return
    end
    ensure()
    for i = 1, LIVE do
        local s = sources[i]
        live[i], live[i + LIVE], live[i + 2 * LIVE] = s and s[1] or zero, s and s[2] or zero, s and s[3] or zero
    end
    shader:setFloat('uCount', count)
    shader:setFloat('uLiveCount', count)
    shader:setVector4Array('uLive', live)
    if not active then
        shader:enable()
        active = true
    end
    for i = #sources, 1, -1 do sources[i] = nil end
end

M.busy = function() return active or next(bodies) ~= nil end

return M
