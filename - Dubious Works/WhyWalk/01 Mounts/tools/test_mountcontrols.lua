-- test_mountcontrols.lua -- whywalk_mount.lua, the controls-driven controller
--
--   run from "01 Mounts":  luarun.py tools/test_mountcontrols.lua
--
-- The mount script is the whole movement model since the controls port, so
-- these are the tests that decide whether the mount moves at all. They cover
-- the three things that cannot be seen by reading the file:
--
--   * ORDER. MountStop must clear the controls BEFORE handing AI back, or the
--     last written movement survives into the first AI frame and the creature
--     walks off on its own.
--   * FRAMERATE INDEPENDENCE. yawChange is a per-frame delta, so it has to
--     scale with dt or the turn rate doubles when the framerate does.
--   * THE EDGE. controls.jump held true retriggers forever; it must be one
--     frame only.
--
-- Plus the thing the port exists to fix: the rider's pose follows the
-- creature's ACTUAL speed, so a mount pressed into a wall reads as idle even
-- at full throttle.

package.path = './?.lua;../00 Core/?.lua;' .. package.path  -- Core's whywalk_anim, hull code
local pass, fail = 0, 0
local function check(name, cond, got)
    if cond then
        pass = pass + 1
        print(('  ok   %s'):format(name))
    else
        fail = fail + 1
        print(('  FAIL %s  -> %s'):format(name, tostring(got)))
    end
end

-- --- stubs -----------------------------------------------------------------

-- Every call that changes the creature's state lands here in order, so the
-- tests can assert on sequence and not just final values.
local log = {}

local controls = {}
local function resetControls()
    controls.movement     = nil
    controls.sideMovement = nil
    controls.yawChange    = nil
    controls.pitchChange  = nil
    controls.run          = nil
    controls.sneak        = nil
    controls.jump         = nil
end
resetControls()

-- The engine's own view of the creature, which the tests drive directly.
local engine = { onGround = true, speed = 0, walkSpeed = 100 }

local sentToRider = {}
local rider = {
    isValid = function() return true end,
    sendEvent = function(_, name, data)
        sentToRider[#sentToRider + 1] = { name = name, data = data }
    end,
}

local selfStub
selfStub = {
    controls = controls,
    object = { recordId = 'guar_test' },
    enableAI = function(_, v)
        log[#log + 1] = 'enableAI(' .. tostring(v) .. ')'
    end,
}

local vmt = {}
vmt.__sub = function(a, b) return setmetatable({ x = a.x - b.x, y = a.y - b.y, z = a.z - b.z }, vmt) end
local posY = 0
setmetatable(selfStub, { __index = function(_, k)
    if k == 'position' then posY = posY + (engine.speed or 0) / 60; return setmetatable({ x = 0, y = posY, z = 0 }, vmt) end
end })
package.loaded['openmw.self'] = selfStub
local stalls = 0
local backs = {}   -- WhyWalk_MountBack steps sent (2026-12-04)
package.loaded['openmw.core'] = { sendGlobalEvent = function(name, data)
    if name == 'WhyWalk_MountStalled' then stalls = stalls + 1 end
    if name == 'WhyWalk_MountBack' then backs[#backs + 1] = data end
end }
package.loaded['openmw.types'] = {
    Actor = {
        isOnGround      = function() return engine.onGround end,
        getCurrentSpeed = function() return engine.speed end,
        getWalkSpeed    = function() return engine.walkSpeed end,
    },
}
-- 2026-12-04: backing (nearby rays, util vectors) and walkback (animation)
local function V(x, y, z) return setmetatable({ x = x, y = y, z = z }, vmt) end
vmt.__add = function(a, b) return V(a.x + b.x, a.y + b.y, a.z + b.z) end
vmt.__mul = function(a, k) return V(a.x * k, a.y * k, a.z * k) end
package.loaded['openmw.util'] = { vector3 = V }
local rays = { blocked = false, ground = true }
package.loaded['openmw.nearby'] = {
    COLLISION_TYPE = { AnyPhysical = 1, World = 2, HeightMap = 4 },
    castRay = function(from, to)
        if to.z < from.z - 1 then   -- the ground probe, straight down
            return rays.ground and { hit = true, hitPos = V(to.x, to.y, 0) } or { hit = false }
        end
        return { hit = rays.blocked, hitObject = {} }
    end,
}
local walkback = false
package.loaded['openmw.animation'] = { hasGroup = function(_, g) return g == 'walkback' and walkback end }
package.loaded['openmw.interfaces'] = {}
selfStub.rotation = { getYaw = function() return 0 end }
selfStub.getBoundingBox = function() return { halfSize = V(40, 60, 45) } end
package.loaded['scripts.WhyWalk.whywalk_shared'] = {
    STATE = { IDLE = 'idle', WALK = 'walk', GALLOP = 'gallop',
              REVERSE = 'reverse', JUMP = 'jump' },
    TUNING = { suppressMountAI = true },
}

-- clearControls writes zeros, so record them as a single log entry rather
-- than seven. Wrapping the table is the only way to see WHEN it happened
-- relative to enableAI, which is the ordering test below.
local realControls = controls
local watched = setmetatable({}, {
    __index = realControls,
    __newindex = function(_, k, v)
        if k == 'movement' and v == 0 then log[#log + 1] = 'clearControls' end
        realControls[k] = v
    end,
})
selfStub.controls = watched

local mod = dofile('scripts/WhyWalk/whywalk_mount.lua')
local ev  = mod.eventHandlers
local eh  = mod.engineHandlers

check('registers onUpdate', type(eh.onUpdate) == 'function', type(eh.onUpdate))
check('registers onLoad', type(eh.onLoad) == 'function', type(eh.onLoad))
check('registers the three mount events',
      type(ev.WhyWalk_MountStart) == 'function'
      and type(ev.WhyWalk_MountStop) == 'function'
      and type(ev.WhyWalk_MountControl) == 'function', 'missing one')

-- --- TEST 1: nothing happens before a ride ---------------------------------

eh.onUpdate(1 / 60)
check('onUpdate is inert before MountStart',
      realControls.movement == nil, realControls.movement)

ev.WhyWalk_MountControl({ throttle = 1 })
eh.onUpdate(1 / 60)
check('control events are ignored before MountStart',
      realControls.movement == nil, realControls.movement)

-- --- TEST 2: MountStart disables AI ----------------------------------------

log = {}
ev.WhyWalk_MountStart({ player = rider, turnRate = 2.0 })
check('MountStart disables standard AI',
      log[#log - 0] == 'clearControls' and log[1] == 'enableAI(false)',
      table.concat(log, ', '))
check('MountStart clears the controls after disabling AI',
      log[1] == 'enableAI(false)' and log[2] == 'clearControls',
      table.concat(log, ', '))

-- --- TEST 3: throttle reaches controls.movement ----------------------------

ev.WhyWalk_MountControl({ throttle = 1, steer = 0, gallop = true })
engine.speed = 300
eh.onUpdate(1 / 60)
check('full throttle writes movement = 1', realControls.movement == 1,
      realControls.movement)
check('gallop sets run', realControls.run == true, realControls.run)

ev.WhyWalk_MountControl({ throttle = 0.4, steer = 0, gallop = false })
eh.onUpdate(1 / 60)
check('partial throttle passes through for analog speed',
      math.abs(realControls.movement - 0.4) < 1e-9, realControls.movement)
check('no gallop clears run', realControls.run == false, realControls.run)

-- --- TEST 4: reverse is never a run ---------------------------------------

ev.WhyWalk_MountControl({ throttle = -1, steer = 0, gallop = true })
eh.onUpdate(1 / 60)
-- no vanilla creature has walkback: without the animation it does not
-- reverse (2026-12-04): engine movement 0, nothing scripted in its place
check('reverse without walkback: no movement, nothing scripted',
      realControls.movement == 0 and #backs == 0, ('%s, %d steps'):format(tostring(realControls.movement), #backs))
check('reverse never runs, even with gallop held',
      realControls.run == false, realControls.run)

-- --- TEST 5: yawChange scales with dt ------------------------------------

ev.WhyWalk_MountControl({ throttle = 0, steer = 1, gallop = false, steering = 'instant' })
eh.onUpdate(1 / 60)
local at60 = realControls.yawChange
eh.onUpdate(1 / 30)
local at30 = realControls.yawChange

check('steering turns right for positive steer', at60 > 0, at60)
check('yawChange = steer * turnRate * dt',
      math.abs(at60 - 2.0 * (1 / 60)) < 1e-9, at60)
-- The whole point: half the framerate, twice the per-frame delta, same
-- radians per second.
check('halving the framerate doubles the per-frame delta',
      math.abs(at30 - at60 * 2) < 1e-9, ('%s vs %s'):format(at30, at60))

ev.WhyWalk_MountControl({ throttle = 0, steer = 0, gallop = false })
eh.onUpdate(1 / 60)
check('no steer writes exactly zero yawChange',
      realControls.yawChange == 0, realControls.yawChange)

-- --- TEST 5b: gradual steering (2026-12-04) --------------------------------
local function turnFor(secs, ctl, dt)
    dt = dt or 1 / 60
    ev.WhyWalk_MountControl(ctl)
    local total, first, last = 0, nil, nil
    for _ = 1, math.floor(secs / dt + 0.5) do
        eh.onUpdate(dt)
        local r = realControls.yawChange / dt
        first = first or r; last = r; total = total + realControls.yawChange
    end
    return total, first, last
end
local function settle() turnFor(1, { throttle = 0, steer = 0, gallop = false, steering = 'gradual' }) end
settle()
local _, first, last = turnFor(0.25, { throttle = 0, steer = 1, gallop = false, steering = 'gradual' })
check('gradual, standing: the first frame is a small fraction of the full rate',
      first < 2.0 * 0.15, first)
check('gradual, standing: full rate (2.0) by 0.25 s', math.abs(last - 2.0) < 1e-6, last)
settle()
local _, _, walkTop = turnFor(1.0, { throttle = 1, steer = 1, gallop = false, steering = 'gradual' })
settle()
local _, gFirst, galTop = turnFor(1.0, { throttle = 1, steer = 1, gallop = true, steering = 'gradual' })
check('gradual: walking tops out at 80% of the rate', math.abs(walkTop - 1.6) < 1e-6, walkTop)
check('gradual: galloping tops out lower still (55%)', math.abs(galTop - 1.1) < 1e-6, galTop)
check('gradual: galloping builds more slowly than standing', gFirst < first, ('%s vs %s'):format(gFirst, first))
local _, rFirst = turnFor(0.35, { throttle = 1, steer = 0, gallop = true, steering = 'gradual' })
check('gradual: on release the turn eases off (not 0 the next frame)', rFirst > 0, rFirst)
check('gradual: ...and has stopped after the ease time (0.35 s at a gallop)',
      realControls.yawChange == 0, realControls.yawChange)
settle()
local tap = turnFor(0.15, { throttle = 1, steer = 1, gallop = false, steering = 'gradual' })
tap = tap + turnFor(0.3, { throttle = 1, steer = 0, gallop = false, steering = 'gradual' })
check('gradual: a 0.15 s tap walking turns under 4 deg (instant: 17 deg)',
      math.deg(tap) < 4 and tap > 0, math.deg(tap))
settle()
local a30 = turnFor(0.6, { throttle = 1, steer = 1, gallop = true, steering = 'gradual' }, 1 / 30)
settle()
local a120 = turnFor(0.6, { throttle = 1, steer = 1, gallop = true, steering = 'gradual' }, 1 / 120)
check('gradual: 30 fps and 120 fps turn within 5% over the same hold',
      math.abs(a30 - a120) / a120 < 0.05, ('%s vs %s'):format(a30, a120))
settle()
turnFor(0.5, { throttle = 1, steer = 1, gallop = false, steering = 'gradual' })
local _, flipFirst = turnFor(1 / 60, { throttle = 1, steer = -1, gallop = false, steering = 'gradual' })
check('gradual: right to left does not flip the turn in one frame', flipFirst > 0, flipFirst)
settle()

-- --- TEST 6: jump is a one-frame edge ------------------------------------

ev.WhyWalk_MountControl({ jump = true })
eh.onUpdate(1 / 60)
check('jump reaches controls.jump', realControls.jump == true,
      realControls.jump)
eh.onUpdate(1 / 60)
check('jump is released on the very next frame',
      realControls.jump == false, realControls.jump)
eh.onUpdate(1 / 60)
check('jump stays released without a new request',
      realControls.jump == false, realControls.jump)

-- A jump request must not disturb the throttle: it arrives as its own event
-- with no throttle field, and an earlier version would have zeroed it.
ev.WhyWalk_MountControl({ throttle = 1, steer = 0, gallop = true })
eh.onUpdate(1 / 60)
ev.WhyWalk_MountControl({ jump = true })
eh.onUpdate(1 / 60)
check('a jump request leaves the throttle alone',
      realControls.movement == 1, realControls.movement)

-- --- TEST 7: rider state follows the ENGINE, not the throttle ------------

sentToRider = {}
local function lastState()
    for i = #sentToRider, 1, -1 do
        if sentToRider[i].name == 'WhyWalk_AnimState' then
            return sentToRider[i].data.state
        end
    end
    return nil
end

engine.onGround, engine.speed = true, 0
ev.WhyWalk_MountControl({ throttle = 1, steer = 0, gallop = true })
eh.onUpdate(1 / 60)
check('full throttle against a wall reads as IDLE, not WALK',
      lastState() == 'idle', lastState())

engine.speed = 90
eh.onUpdate(1 / 60)
check('moving below walk speed reads as WALK', lastState() == 'walk',
      lastState())

engine.speed = 400
eh.onUpdate(1 / 60)
check('moving well above walk speed reads as GALLOP',
      lastState() == 'gallop', lastState())

ev.WhyWalk_MountControl({ throttle = -1, steer = 0, gallop = false })
engine.speed = 60
eh.onUpdate(1 / 60)
check('negative throttle while moving reads as REVERSE',
      lastState() == 'reverse', lastState())

engine.onGround = false
eh.onUpdate(1 / 60)
check('off the ground reads as JUMP regardless of speed',
      lastState() == 'jump', lastState())

-- Sent on change only.
engine.onGround, engine.speed = true, 400
ev.WhyWalk_MountControl({ throttle = 1, steer = 0, gallop = true })
eh.onUpdate(1 / 60)
local before = #sentToRider
eh.onUpdate(1 / 60)
eh.onUpdate(1 / 60)
eh.onUpdate(1 / 60)
check('an unchanged state sends nothing', #sentToRider == before,
      ('%d events for 3 idle frames'):format(#sentToRider - before))

-- --- TEST 8: MountStop order --------------------------------------------

log = {}
ev.WhyWalk_MountStop({})
check('MountStop clears the controls BEFORE re-enabling AI',
      log[1] == 'clearControls' and log[2] == 'enableAI(true)',
      table.concat(log, ', '))
check('MountStop leaves movement at zero', realControls.movement == 0,
      realControls.movement)

eh.onUpdate(1 / 60)
realControls.movement = nil
eh.onUpdate(1 / 60)
check('onUpdate is inert again after MountStop',
      realControls.movement == nil, realControls.movement)

-- --- TEST 9: a stranded script restores the creature --------------------

-- addScript persists in the save, so this script can come back attached to a
-- creature nobody is riding -- with AI still off and the last controls still
-- set. onLoad has to undo both or the creature is a statue for the rest of
-- the save.
ev.WhyWalk_MountStart({ player = rider, turnRate = 2.0 })
ev.WhyWalk_MountControl({ throttle = 1, steer = 1, gallop = true })
eh.onUpdate(1 / 60)
check('precondition: the stranded script was driving', realControls.movement == 1,
      realControls.movement)

log = {}
eh.onLoad()
check('onLoad re-enables standard AI',
      log[#log] == 'enableAI(true)', table.concat(log, ', '))
check('onLoad clears the controls', realControls.movement == 0,
      realControls.movement)
realControls.movement = nil
eh.onUpdate(1 / 60)
check('onLoad leaves the script dormant, not riding',
      realControls.movement == nil, realControls.movement)

-- 2026-11-15: a mount asked to walk that does not move reports a stall
ev.WhyWalk_MountStart({ player = rider, turnRate = 2.0 })
engine.onGround, engine.walkSpeed = true, 100
ev.WhyWalk_MountControl({ throttle = 1 })
engine.speed = 10   -- units per second of REAL movement, via the stub's position
stalls = 0
for _ = 1, 30 do eh.onUpdate(1 / 60) end       -- 0.5 s barely moving
check('walking asked, 10% of the walk speed for 0.5 s: one stall reported', stalls == 1, stalls)
engine.speed = 95
stalls = 0
for _ = 1, 60 do eh.onUpdate(1 / 60) end
check('walking at speed: no stall', stalls == 0, stalls)
ev.WhyWalk_MountControl({ throttle = 0 })
engine.speed = 0
for _ = 1, 60 do eh.onUpdate(1 / 60) end
check('standing still on purpose: no stall', stalls == 0, stalls)
ev.WhyWalk_MountStop({})

-- --- BACKING (2026-12-04): only with a walkback animation -------------------
ev.WhyWalk_MountStart({ player = rider, turnRate = 2.0 })
engine.onGround, engine.walkSpeed, engine.speed = true, 100, 0
ev.WhyWalk_MountControl({ throttle = -1 })
backs = {}
for _ = 1, 5 do eh.onUpdate(1 / 60) end
check('no walkback: S does nothing (movement 0, no steps)', realControls.movement == 0 and #backs == 0,
      ('%s, %d'):format(tostring(realControls.movement), #backs))
check('no walkback: the rider stays idle (no reverse pose)', lastState() == 'idle', lastState())
ev.WhyWalk_MountStop({})
walkback = true
ev.WhyWalk_MountStart({ player = rider, turnRate = 2.0 })
ev.WhyWalk_MountControl({ throttle = -1 })
backs = {}
eh.onUpdate(1 / 60)
check('with a walkback group: engine movement -1, the engine backs it up',
      realControls.movement == -1 and #backs == 0, ('%s, %d'):format(tostring(realControls.movement), #backs))
engine.speed = 60
eh.onUpdate(1 / 60)
check('...and the rider shows the reverse pose', lastState() == 'reverse', lastState())
ev.WhyWalk_MountStop({})
walkback = false
engine.speed = 0

print(('\n%d passed, %d failed'):format(pass, fail))
if fail > 0 then os.exit(1) end
print('ALL PASS')
