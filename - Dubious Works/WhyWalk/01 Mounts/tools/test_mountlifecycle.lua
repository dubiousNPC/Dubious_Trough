-- test_mountlifecycle.lua -- whywalk_global's mount request and dismount, on
-- a scripted world: the aggression test with taming (Lua Beast Tamer), and the
-- mount script told to stop BEFORE it is removed.
--
--   run from "01 Mounts":  python3 -I tools/luarun.py tools/test_mountlifecycle.lua
--
-- The stop matters: an event to a local script is delivered on a later frame,
-- and a script removed in the same frame never receives it. WhyWalk removed it
-- in the same call, so WhyWalk_MountStop never ran and the creature's AI stayed
-- off after every ride (engine, 2026-11-24).

package.path = './?.lua;../00 Core/?.lua;' .. package.path  -- Core's whywalk_anim, hull code
local pass, fail = 0, 0
local function check(name, cond, got)
    if cond then pass = pass + 1; print(('  ok   %s'):format(name))
    else fail = fail + 1; print(('  FAIL %s  -> %s'):format(name, tostring(got))) end
end

-- --- stubs -----------------------------------------------------------------
local V3 = {}
V3.__index = V3
local function v3(x, y, z) return setmetatable({ x = x, y = y, z = z }, V3) end
V3.__add = function(a, b) return v3(a.x + b.x, a.y + b.y, a.z + b.z) end
V3.__sub = function(a, b) return v3(a.x - b.x, a.y - b.y, a.z - b.z) end
V3.__mul = function(a, b) if type(a) == 'number' then a, b = b, a end return v3(a.x * b, a.y * b, a.z * b) end
function V3:length() return math.sqrt(self.x ^ 2 + self.y ^ 2 + self.z ^ 2) end

package.loaded['openmw.util'] = {
    vector3 = v3,
    vector2 = function(x, y) return { x = x, y = y } end,
    transform = { rotateZ = function() return {} end },
    clamp = function(v, lo, hi) return math.max(lo, math.min(hi, v)) end,
}
package.loaded['openmw.core'] = {
    l10n = function() return function(k) return k end end,
    getGMST = function(k) return ({ iFightDistanceBase = 20, fFightDistanceMultiplier = 0.005 })[k] end,
    -- paused: a ridden frame returns before the rider placement, which this
    -- test does not stub; the dismount side runs before that early-out
    isWorldPaused = function() return true end,
}
local fightOf = {}
package.loaded['openmw.types'] = {
    Creature = {
        objectIsInstance = function(o) return o.isCreature == true end,
        record = function() return { canFly = false } end,
    },
    Actor = { stats = { ai = { fight = function(o) return { modified = fightOf[o.id] or 0 } end },
                        dynamic = { health = function() return { current = 100 } end } } },
}
-- No WhyWalkRiderPin: the global falls back to a plain teleport.
package.loaded['openmw.interfaces'] = {}
package.loaded['openmw.world'] = {
    players = {},
    mwscript = { getGlobalVariables = function() return {} end },
}

-- A creature with scripts and an event queue: events sent this frame reach
-- the scripts attached when they are DELIVERED (next frame), as in the engine.
local function creature(id, fight)
    fightOf[id] = fight
    local c = { id = id, recordId = id, isCreature = true, position = v3(0, 100, 0),
                rotation = { getYaw = function() return 0 end }, cell = { isExterior = true },
                scripts = {}, queue = {}, received = {} }
    function c:isValid() return true end
    function c:hasScript(p) return self.scripts[p] == true end
    function c:addScript(p) self.scripts[p] = true end
    function c:removeScript(p) self.scripts[p] = nil end
    function c:sendEvent(name, data) self.queue[#self.queue + 1] = name end
    function c:getBoundingBox() return { center = v3(0, 100, 50), halfSize = v3(20, 40, 50) } end
    function c:deliver()
        for _, name in ipairs(self.queue) do
            if self.scripts['scripts/WhyWalk/whywalk_mount.lua'] then self.received[#self.received + 1] = name end
        end
        self.queue = {}
    end
    return c
end
local player = { id = 'player', position = v3(0, 0, 0), rotation = { getYaw = function() return 0 end },
                 cell = { isExterior = true }, events = {} }
function player:isValid() return true end
function player:sendEvent(name, data) self.events[#self.events + 1] = { name = name, data = data } end
function player:teleport() end
local function lastEvent() return player.events[#player.events] end

package.path = './?.lua;' .. package.path
local G = dofile('scripts/WhyWalk/whywalk_global.lua')
local H, E = G.eventHandlers, G.engineHandlers

local function request(mount, extra)
    local d = { player = player, mount = mount, mountType = 'guar', freeRide = false,
                allowInteriors = true, allowAggressive = false, transition = false }
    for k, v in pairs(extra or {}) do d[k] = v end
    player.events = {}
    H.WhyWalk_RequestMount(d)
    return lastEvent()
end
local function dismount()
    H.WhyWalk_RequestDismount({ player = player, animated = false })
end
local function frame(...)
    for _, c in ipairs({ ... }) do c:deliver() end
    E.onUpdate(1 / 60)
end

-- --- the aggression test, with taming --------------------------------------
local wolf = creature('wolf_a', 87)
local ev = request(wolf)
check('wild wolf (Fight 87), Free ride off: refused as aggressive',
      ev and ev.name == 'WhyWalk_MountRefused' and ev.data.reason == 'aggressive', ev and ev.data.reason)

ev = request(wolf, { tamed = true })
check('the same wolf tamed: mounted', ev and ev.name == 'WhyWalk_Mounted', ev and ev.name)
dismount(); for _ = 1, 4 do frame(wolf) end

local frenzied = creature('wolf_b', 100)
ev = request(frenzied, { tamed = true })
check('tamed with Fight raised to 100 (a spell, another mod): still mounted', ev and ev.name == 'WhyWalk_Mounted', ev and ev.name)
dismount(); for _ = 1, 4 do frame(frenzied) end

local guar = creature('guar_a', 70)
ev = request(guar, { tamedOnly = true })
check('"Only tamed": a docile wild guar refuses (untamed)',
      ev and ev.data and ev.data.reason == 'untamed', ev and ev.data and ev.data.reason)
ev = request(guar, { tamedOnly = true, whitelisted = true })
check('"Only tamed": a whitelisted one is ridden', ev and ev.name == 'WhyWalk_Mounted', ev and ev.name)
dismount(); for _ = 1, 4 do frame(guar) end
ev = request(guar, { tamedOnly = true, tamed = true })
check('"Only tamed": a tamed one is ridden', ev and ev.name == 'WhyWalk_Mounted', ev and ev.name)
dismount(); for _ = 1, 4 do frame(guar) end
ev = request(guar, { tamedOnly = true, allowAggressive = true })
check('"Only tamed" applies only with Free ride off', ev and ev.name == 'WhyWalk_Mounted', ev and ev.name)
dismount(); for _ = 1, 4 do frame(guar) end

-- --- the mount script gets its stop -----------------------------------------
local g2 = creature('guar_b', 0)
request(g2)
frame(g2)
g2.received = {}
check('mount script attached while ridden', g2:hasScript('scripts/WhyWalk/whywalk_mount.lua'), 'no script')
dismount()
check('still attached on the dismount frame', g2:hasScript('scripts/WhyWalk/whywalk_mount.lua'), 'removed at once')
for _ = 1, 4 do frame(g2) end
local got = table.concat(g2.received, ',')
check('WhyWalk_MountStop delivered to the mount script', got:find('WhyWalk_MountStop') ~= nil, got)
check('script removed a few frames later', not g2:hasScript('scripts/WhyWalk/whywalk_mount.lua'), 'still attached')

-- ridden again inside the window: the script is kept
local g3 = creature('guar_c', 0)
request(g3); frame(g3)
dismount()
frame(g3)
request(g3)
for _ = 1, 5 do frame(g3) end
check('remounted before the removal: the script stays', g3:hasScript('scripts/WhyWalk/whywalk_mount.lua'), 'removed under the rider')
dismount(); for _ = 1, 4 do frame(g3) end

print(('\n%d passed, %d failed'):format(pass, fail))
if fail > 0 then os.exit(1) end
