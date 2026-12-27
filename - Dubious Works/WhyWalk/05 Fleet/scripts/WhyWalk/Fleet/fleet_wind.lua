---@omw-context none
--[[
    fleet_wind.lua -- the wind: where it blows from, how hard (phase 2)

    Pure. Stormrider's SC_WindAngleScript, made deterministic enough to test:

      DIRECTION. Each time the weather changes, the wind picks a new target
      direction at random. Once a game hour it swings toward that target by a
      random 0-30 degrees. (Stormrider steps by plain subtraction, so a swing
      from +170 to -170 goes the long way round, 340 degrees; here it takes
      the short way.) Directions are where the wind blows FROM, in radians,
      in the same frame as a ship's heading (0 = north, clockwise).

      SPEED. Read once a game hour, as Stormrider does: the weather's own
      wind speed where the cell has a region (OpenMW's getCurrentWindSpeed,
      which is MWScript's GetWindSpeed: 8 x the weather record's wind speed,
      wandering between half and twice that -- about 1 in clear weather, 4 in
      a thunderstorm, 7 in a blight storm); in open sea with no region,
      Stormrider's "Wilderness" rule, 1 + a random 0-4.

    `rng` is a function returning 0 <= x < 1 (math.random in the engine, a
    fixed sequence in the tests).
]]

local M = {}

local PI, TWO_PI = math.pi, 2 * math.pi

M.TUNING = {
    swingMax     = math.rad(30),   -- per game hour, toward the target
    wildBase     = 1,              -- open sea: 1 + a random 0..wildRange
    wildRange    = 4,
    minSpeed     = 0,
    defaultSpeed = 3,              -- before the first reading
}

local function wrap(a)
    a = a % TWO_PI
    if a > PI then a = a - TWO_PI end
    return a
end
M.wrap = wrap

---A fresh wind, from a random quarter.
function M.new(rng)
    local from = wrap(rng() * TWO_PI)
    return { from = from, target = from, speed = M.TUNING.defaultSpeed,
             weather = nil, hour = nil, frozen = false }
end

---One swing toward the target: at most `step` radians, the short way.
function M.swing(from, target, step)
    local d = wrap(target - from)
    if math.abs(d) <= step then return wrap(target) end
    return wrap(from + (d > 0 and step or -step))
end

---The speed for this hour: the region's weather, or the open sea's.
function M.speedFor(regionSpeed, hasRegion, rng)
    local T = M.TUNING
    if hasRegion and regionSpeed then return math.max(T.minSpeed, regionSpeed) end
    return T.wildBase + rng() * T.wildRange
end

---Bring the wind up to date. `hours` is the game time in hours (any
---monotonic count), `weather` the current weather's id (nil when unknown),
---`regionSpeed` the weather's wind speed, `hasRegion` whether the cell has a
---region. Several hours passed at once (a rest) swing it several times.
---@return boolean changed  the direction or speed moved
function M.update(w, hours, weather, regionSpeed, hasRegion, rng)
    if w.frozen then return false end
    local changed = false
    if weather ~= nil and weather ~= w.weather then
        if w.weather ~= nil then w.target = wrap(rng() * TWO_PI) end
        w.weather = weather
    end
    local hour = math.floor(hours)
    if w.hour == nil then
        w.hour = hour
        w.speed = M.speedFor(regionSpeed, hasRegion, rng)
        return true
    end
    local passed = math.min(hour - w.hour, 24)   -- a long rest: a day's swing at most
    if passed > 0 then
        for _ = 1, passed do
            w.from = M.swing(w.from, w.target, rng() * M.TUNING.swingMax)
        end
        w.speed = M.speedFor(regionSpeed, hasRegion, rng)
        w.hour = hour
        changed = true
    elseif passed < 0 then
        w.hour = hour   -- the clock went back (a load): start counting again
    end
    return changed
end

-- THE SKY (2026-12-27). OpenMW 0.52's weather records carry a
-- stormDirection: the cloud layer drifts along it in every weather, a storm's
-- particles follow it, and an actor facing into it in a storm staggers
-- (idlestorm). It points the way the wind blows TO; Fleet's `from` is the way
-- it blows from. These convert between the two (z is always 0).

---The storm vector (x, y) for a wind blowing from `from`.
function M.toStorm(from)
    return -math.sin(from), -math.cos(from)
end

---The `from` angle of a storm vector (x, y).
function M.fromStorm(x, y)
    return wrap(math.atan2(-x, -y))
end

-- The storms OpenMW's own omw/weather.lua points away from Red Mountain on
-- every frame: Fleet never writes these, it takes their wind from the sky.
M.RED_MOUNTAIN_STORMS = { ashstorm = true, blight = true }

-- The eight quarters the wind is named by, clockwise from north.
M.QUARTERS = { 'n', 'ne', 'e', 'se', 's', 'sw', 'w', 'nw' }

---The compass quarter the wind blows from: 'n', 'ne', ... (l10n keys).
function M.quarter(from)
    local i = math.floor(((from % TWO_PI) + PI / 8) / (PI / 4)) % 8
    return M.QUARTERS[i + 1]
end

-- Where the wind comes from relative to the bow, in eight sectors; the HUD's
-- "arrow".
M.BEARINGS = { 'ahead', 'stbd_bow', 'stbd_beam', 'stbd_quarter',
               'astern', 'port_quarter', 'port_beam', 'port_bow' }

---The relative bearing of the wind seen from the helm (l10n key).
function M.bearing(heading, from)
    local rel = (from - heading) % TWO_PI
    local i = math.floor((rel + PI / 8) / (PI / 4)) % 8
    return M.BEARINGS[i + 1]
end

---The save form: plain numbers.
function M.save(w)
    return { from = w.from, target = w.target, speed = w.speed, weather = w.weather, hour = w.hour }
end

function M.load(data, rng)
    if type(data) ~= 'table' or type(data.from) ~= 'number' then return M.new(rng) end
    return { from = wrap(data.from), target = wrap(data.target or data.from),
             speed = tonumber(data.speed) or M.TUNING.defaultSpeed,
             weather = data.weather, hour = nil, frozen = false }
end

return M
