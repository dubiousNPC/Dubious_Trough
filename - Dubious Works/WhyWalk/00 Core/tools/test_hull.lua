-- test_hull.lua -- Core's hull_physics SAILING section (Fleet's ships)
--
--   run from "00 Core":  python3 -I tools/luarun.py tools/test_hull.lua
--
-- The polar curve is checked against values computed independently from
-- Stormrider's SC_WindAngleScript (a literal Python transcription of the
-- MWScript, in the 2026-11-24 report), at 14 angles for three hulls.
package.path = './?.lua;' .. package.path
local P = dofile('scripts/WhyWalk/hull/hull_physics.lua')

local pass, fail = 0, 0
local function check(name, cond, got)
    if cond then pass = pass + 1; print('  ok   ' .. name)
    else fail = fail + 1; print('  FAIL ' .. name .. '  -> ' .. tostring(got)) end
end
local function near(a, b, e) return math.abs(a - b) <= (e or 1e-3) end

print('[1] the polar curve, against Stormrider')
local REF = {
    stormrider = { 150, 45, { [0] = -0.25, [20] = -0.1292, [30] = -0.0688, [40] = -0.0085, [45] = 0.25,
        [50] = 0.5068, [60] = 0.5551, [90] = 0.7, [110] = 0.8, [130] = 0.9, [150] = 1.0,
        [160] = 0.9536, [170] = 0.9073, [180] = 0.8609 } },
    longboat = { 160, 40, { [0] = -0.25, [20] = -0.1126, [30] = -0.044, [40] = 0.2652, [45] = 0.5378,
        [50] = 0.5644, [60] = 0.6176, [90] = 0.7773, [110] = 0.8409, [130] = 0.9046, [150] = 0.9682,
        [160] = 1.0, [170] = 0.9243, [180] = 0.8486 } },
    small = { 110, 30, { [0] = 0, [20] = 0, [30] = 0.3062, [40] = 0.6603, [45] = 0.6978,
        [50] = 0.7352, [60] = 0.8101, [90] = 1.0348, [110] = 1.0, [130] = 0.9484, [150] = 0.8968,
        [160] = 0.871, [170] = 0.8451, [180] = 0.8193 } },
}
for name, r in pairs(REF) do
    local bad = {}
    for deg, want in pairs(r[3]) do
        local got = P.windMult(deg, r[1], r[2])
        if not near(got, want, 2e-4) then bad[#bad + 1] = deg .. ':' .. string.format('%.4f', got) .. '/' .. want end
    end
    check(name .. ': 14 angles match', #bad == 0, table.concat(bad, ' '))
end
check('the sign of the angle does not matter', near(P.windMult(-90, 150, 45), P.windMult(90, 150, 45)))

print('[2] sails and rudder')
local s = P.stepSails(0, 1, 0, 0, 1)
check('raising with no skill or crew: 5 %/s', near(s, 5), s)
s = P.stepSails(0, 1, 1, 1, 1)
check('full skill and crew: 30 %/s', near(s, 30), s)
check('sails clamp at 100', P.stepSails(99, 1, 1, 1, 1) == 100)
check('and at 0', P.stepSails(1, -1, 0, 0, 1) == 0)
local r = P.stepRudder(0, 1, 0, 1)
check('rudder held to starboard moves at its rate', near(r, 5), r)
r = P.stepRudder(50, 0, 0, 1)
check('let go, it re-centres at 5/s', near(r, 45), r)
check('and stops at 0', P.stepRudder(2, 0, 0, 1) == 0)
check('rudder clamps', P.stepRudder(99, 1, 1, 1) == 100)

print('[3] speed')
local hull = { baseSpeed = 3, speedLimit = 12, windBonus = 3, accel = 0.8, decel = 0.4, turnRate = 3 }
local top, limit = P.sailLimits(hull, 3, 1, 0.5, 1)
check('top speed: base + wind x bonus x skill', near(top, 7.5), top)
check('limit: the hull limit', near(limit, 12), limit)
local _, lim2 = P.sailLimits(hull, 3, 1, 0.5, 0.5)
check('a half-wrecked hull: half the limit', near(lim2, 6), lim2)
local topW, limW = P.sailLimits(hull, 3, 0.5, 0.5, 1)
check("half the wind: only the wind's share halves (Stormrider's precedence)", near(topW, 3 + 4.5 * 0.5), topW)
check('half the wind: the limit halves', near(limW, 6), limW)
local topI, limI = P.sailLimits(hull, 3, -0.25, 0.5, 1)
check('in irons: the limit is the floor', near(limI, P.SAIL.MIN_LIMIT), limI)
check('in irons: the top is the base less a little', near(topI, 3 - 4.5 * 0.25), topI)
local sp = 0
for _ = 1, 600 do sp = P.stepSailSpeed(sp, hull, 100, top, limit, false, false, 1 / 60) end
check('full sail for 10 s reaches top speed (0.8/s)', near(sp, 7.5), sp)
sp = P.stepSailSpeed(7.5, hull, 0, top, limit, false, false, 1)
check('sails down: slows at decel', near(sp, 7.1), sp)
sp = P.stepSailSpeed(7.5, hull, 0, top, limit, true, false, 1)
check('in irons: twice as hard', near(sp, 6.7), sp)
sp = P.stepSailSpeed(0, hull, 0, top, limit, false, true, 10)
check('reverse backs at -2', near(sp, -2), sp)
sp = P.stepSailSpeed(7, hull, 100, top, limit, false, false, 1 / 60, 3)
check('the bumper cap holds it', sp <= 3, sp)

print('[4] turning')
check('no turning at rest', P.sailTurnRate(hull, 0, 100) == 0)
check('slow: at least 3 deg/s', near(math.deg(P.sailTurnRate(hull, 1, 100)), 3), math.deg(P.sailTurnRate(hull, 1, 100)))
check('fast: turnRate x speedf', near(math.deg(P.sailTurnRate(hull, 7.5, 100)), 22.5), math.deg(P.sailTurnRate(hull, 7.5, 100)))
check('half rudder, half rate', near(math.deg(P.sailTurnRate(hull, 7.5, 50)), 11.25))
check('astern, the rudder works the other way', P.sailTurnRate(hull, -2, 100) < 0)

print('[5] the wind against the bow')
check('bow into the wind: 0 off', near(P.offWind(1.0, 1.0), 0))
check('running before it: 180 off', near(P.offWind(0, math.pi), 180))
check('wind from the east, heading north: 90 off', near(P.offWind(0, math.pi / 2), 90))
check('...and over the starboard side', P.windSide(0, math.pi / 2) == 1)
check('wind from the west: port', P.windSide(0, -math.pi / 2) == -1)
check('across the +-180 seam', near(P.offWind(math.rad(170), math.rad(-170)), 20))
check('points of sail', P.pointOfSail(20, 45) == 'in_irons' and P.pointOfSail(50, 45) == 'close_hauled'
    and P.pointOfSail(90, 45) == 'beam_reach' and P.pointOfSail(140, 45) == 'broad_reach'
    and P.pointOfSail(175, 45) == 'running')
check('a fore-and-aft rig points higher', P.pointOfSail(35, 30) == 'close_hauled')

print(('\n%d passed, %d failed'):format(pass, fail))
if fail > 0 then os.exit(1) end
print('ALL PASS')
