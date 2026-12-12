---@omw-context none

-- The mantle's finish (F2 stage 2, #17; PROPOSAL R7.2, R8.3, R9.1, R9.2,
-- R10.2, R10.4), shared by today's mantle (O18) and M2: what the controller
-- cannot see yet and how it steers by it, when a neutral body is settled,
-- and where M2's fast finish starts. Plain data in, plain data out.

local constants = require("scripts.RopeArrow.shared.constants")

local MantleFinish = {}

local STEP = constants.PHYSICS_STEP
local MARGIN = 1 + constants.MANTLE_SPEED_MARGIN
local EPSILON = 1e-6

-- The travel not yet published (R9.1, R10.4). The engine adds Lua's frame
-- time to its physics accumulator and runs whole steps; past the step cap it
-- lengthens them, and the accumulator keeps at most half of what it held
-- (mtphysics.cpp:461-505). So a bound on the time it carries follows the
-- frames: Rb := max(h, (Rb + dt) / 2), from the engine's 0.2 s frame cap
-- times the simulation time scale. For each recorded frame the history keeps
-- its commanded speed, its time, a bound on its step (max(h, (Rb + dt) / 2))
-- and Rb before it: the newest frame, and the frames before it back through
-- one step of time, the one that crosses it included (at least two). A ring
-- of parallel arrays, so recording allocates nothing in steady use.
function MantleFinish.newHistory(time_scale)
    assert(type(time_scale) == "number" and time_scale > 0, "the history needs the simulation time scale")
    return { carried = constants.ENGINE_FRAME_CAP * time_scale, count = 0, head = 0, capacity = 8,
        speeds = {}, times = {}, steps = {}, carriedBefore = {} }
end

-- The ring index of the record of an age: 1 is the newest.
local function slot(history, age)
    return (history.head - age) % history.capacity + 1
end

local function grow(history)
    local speeds, times, steps, carried = {}, {}, {}, {}
    for age = history.count, 1, -1 do
        local from, to = slot(history, age), history.count - age + 1
        speeds[to], times[to] = history.speeds[from], history.times[from]
        steps[to], carried[to] = history.steps[from], history.carriedBefore[from]
    end
    history.speeds, history.times, history.steps, history.carriedBefore = speeds, times, steps, carried
    history.capacity = history.capacity * 2
    history.head = history.count
end

-- One frame's command: its speed (units per second, the magnitude) and its
-- time. A paused frame steps nothing, so it changes nothing.
function MantleFinish.record(history, speed, dt)
    assert(type(speed) == "number" and speed >= 0 and speed < math.huge, "a frame's speed is finite and not negative")
    if not (dt > 0) then return end
    if history.count == history.capacity then grow(history) end
    local carried = history.carried
    history.head = history.head % history.capacity + 1
    local index = history.head
    history.speeds[index], history.times[index] = speed, dt
    history.steps[index] = math.max(STEP, (carried + dt) / 2)
    history.carriedBefore[index] = carried
    history.carried = math.max(STEP, (carried + dt) / 2)
    history.count = history.count + 1
    local elapsed = 0
    for age = 2, history.count do
        elapsed = elapsed + history.times[slot(history, age)]
        if elapsed >= STEP then
            history.count = age
            return
        end
    end
end

-- A new attachment's history: the grab's teleport sets both samples. The
-- carried-time bound goes on.
function MantleFinish.clear(history)
    history.count, history.head = 0, 0
end

-- The carried estimate, which steers (a tested heuristic, not a bound):
-- (1 + m) [v1 (Rb2 + dt1) + v2 s2], the last frame with its carried time and
-- the frame before at its step bound.
function MantleFinish.estimate(history)
    if history.count == 0 then return 0 end
    local newest = history.head
    local total = history.speeds[newest] * (history.carriedBefore[newest] + history.times[newest])
    if history.count > 1 then
        local before = slot(history, 2)
        total = total + history.speeds[before] * history.steps[before]
    end
    return MARGIN * total
end

-- The derived bound, a checked diagnostic that never steers (steering by it
-- stalls, R9.1): (1 + m) [v1 (Rb2 + dt1) + max over W of v_j s_j], W being
-- the frames before the last one, back through one step of time.
function MantleFinish.bound(history)
    if history.count == 0 then return 0 end
    local newest = history.head
    local total = history.speeds[newest] * (history.carriedBefore[newest] + history.times[newest])
    local older, elapsed = 0, 0
    for age = 2, history.count do
        local index = slot(history, age)
        older = math.max(older, history.speeds[index] * history.steps[index])
        elapsed = elapsed + history.times[index]
        if elapsed >= STEP then break end
    end
    return MARGIN * (total + older)
end

-- A leg's commanded speed: the lower of its speed and what is left after the
-- estimate, over the span (1 + m)(Rb + dt). The estimate is subtracted whole,
-- so old motion only slows or holds the command; the direction stays the
-- caller's, from the published position.
function MantleFinish.commandSpeed(history, leg_speed, remaining, dt)
    local ahead = remaining - MantleFinish.estimate(history)
    if ahead <= 0 then return 0 end
    return math.min(leg_speed, ahead / (MARGIN * (history.carried + dt)))
end

-- The settle (R9.2). A step in a neutral frame leaves the body's two samples
-- equal (actor.cpp:209-211), and their interpolation is where it is
-- (mtphysics.cpp:134-138). Once neutral frames add up to one step, such a
-- step has run: the accumulator never goes below zero, and the frame that
-- brings it to one step runs at least one (mtphysics.cpp:461-505). Async
-- physics publishes it a frame later, and onFrame reads it the frame after
-- (engine.cpp:230, 292). So: neutral time worth 1.1 steps (a float32 margin),
-- then two more frames. Each unpaused frame of the stage calls settleReady at
-- its top, and settleNeutral once it has commanded nothing.
function MantleFinish.newSettle()
    return { frames = 0, neutral = 0, readyAt = nil }
end

function MantleFinish.settleReady(settle)
    settle.frames = settle.frames + 1
    return settle.readyAt ~= nil and settle.frames >= settle.readyAt
end

function MantleFinish.settleNeutral(settle, dt)
    settle.neutral = settle.neutral + dt
    if settle.readyAt == nil and settle.neutral >= constants.MANTLE_SETTLE_STEPS * STEP then
        settle.readyAt = settle.frames + constants.MANTLE_SETTLE_FRAMES
    end
end

local function distance(a, b)
    local dx, dy, dz = b.x - a.x, b.y - a.y, b.z - a.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- M2's legs (R6.2, R7.2, R8.3), from the plan's own points: S, the rise's
-- start (the outward leg's end, or the feet); T, the rise's top; the hang
-- point, at S's x and y and the edge's height less the hang's hand height.
-- Every M2 hangs (the owner's "Hang where you are", 2026-10-16). With room
-- for an approach (the hang point more than MANTLE_HANG_MIN_APPROACH above S
-- and below T): rising to it at the planned speed, then hanging there;
-- without it, hanging at S. Then rising fast to T and crossing fast. The
-- outward leg is never fast, and a rising leg of zero length is left out.
-- finishDistance is the length of the legs marked fast. Returns nil when no
-- fast travel is left: that plan stays the legacy tuple.
function MantleFinish.shape(plan, hand_height)
    local legs = {}
    local start = plan.feetPosition
    if plan.outwardPosition then
        legs[#legs + 1] = { name = "outward", from = start, target = plan.outwardPosition, fast = false }
        start = plan.outwardPosition
    end
    local top, finish = plan.risePosition, plan.finishPosition
    local hang_z = plan.edgePosition.z - hand_height
    local split = { x = start.x, y = start.y, z = start.z }
    local approach = hang_z - start.z > constants.MANTLE_HANG_MIN_APPROACH and hang_z < top.z
    if approach then
        split.z = hang_z
        legs[#legs + 1] = { name = "rising", from = start, target = split, fast = false }
    end
    legs[#legs + 1] = { name = "hanging", from = split, target = split, fast = false }
    local finish_distance = 0
    if distance(split, top) > EPSILON then
        legs[#legs + 1] = { name = "rising", from = split, target = top, fast = true }
        finish_distance = distance(split, top)
    end
    legs[#legs + 1] = { name = "crossing", from = top, target = finish, fast = true }
    finish_distance = finish_distance + distance(top, finish)
    if finish_distance <= EPSILON then return nil end
    return { legs = legs, finishDistance = finish_distance, hang = true, approach = approach, splitPoint = split }
end

-- The Levitate points a boosted finish adds (R6.4, R7.8): the fly speed,
-- Npc::getMaxSpeed's formula as climbing.levitationSpeed has it (npc.cpp:
-- 938-948), must reach the finish speed under the controller's input cap and
-- its correction. inputs: finishSpeed; speed (the attribute) and levitate
-- (the current total); encumbrance and capacity; minimum, maximum and
-- encumberedEffect (the GMSTs); scale (the object's scale, the race weight
-- and the werewolf multiplier together); correction (the measured native
-- speed over the formula's); controlCap. The binding rounds a fraction to the
-- nearest whole number, so the points are rounded up. Returns the points (0
-- when none are needed), or nil and why the boost is infeasible.
function MantleFinish.boostPoints(inputs)
    local function finite(value) return type(value) == "number" and value == value and value > -math.huge
        and value < math.huge end
    for _, key in ipairs({ "finishSpeed", "speed", "levitate", "encumbrance", "capacity", "minimum", "maximum",
        "encumberedEffect", "scale", "correction", "controlCap" }) do
        if not finite(inputs[key]) then return nil, "invalid_inputs" end
    end
    if inputs.capacity <= 0 or inputs.scale <= 0 or inputs.correction <= 0 or inputs.controlCap <= 0 then
        return nil, "invalid_inputs"
    end
    local normalized = math.max(0, inputs.encumbrance) / inputs.capacity
    local carried = 1 - inputs.encumberedEffect * normalized
    if normalized > 1 or carried <= 0 then return nil, "encumbered" end
    local span = inputs.maximum - inputs.minimum
    if span <= 0 then return nil, "no_gain" end
    -- The formula's base the finish needs, then the Levitate total for it.
    local base = inputs.finishSpeed / (inputs.controlCap * inputs.scale * inputs.correction * carried)
    local total = (base - inputs.minimum) / (0.01 * span) - inputs.speed
    local points = math.ceil(total - inputs.levitate - 1e-9)
    if not finite(points) then return nil, "out_of_range" end
    if points <= 0 then return 0 end
    if points > constants.MANTLE_BOOST_MAXIMUM then return nil, "out_of_range" end
    return points
end

-- The mantle clip's rate (R9.5): its 0.4 s over the finish's cruising time,
-- never above 1.
function MantleFinish.clipRate(finish_distance, finish_speed)
    return math.min(1, constants.MANTLE_CLIP_TIME * finish_speed / finish_distance)
end

return MantleFinish
