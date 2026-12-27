-- test_fleet.lua -- Fleet's pure modules: the hulls, the session, the bumper,
-- the mooring search, prices and the roster.
--
--   run from "05 Fleet":  python3 -I tools/luarun.py tools/test_fleet.lua
package.path = './?.lua;../00 Core/?.lua;' .. package.path
local hulls = require('scripts.WhyWalk.Fleet.fleet_hulls')
local logic = require('scripts.WhyWalk.Fleet.fleet_logic')
local phys  = require('scripts.WhyWalk.hull.hull_physics')

local pass, fail = 0, 0
local function check(name, cond, got)
    if cond then pass = pass + 1; print('  ok   ' .. name)
    else fail = fail + 1; print('  FAIL ' .. name .. '  -> ' .. tostring(got)) end
end
local function near(a, b, e) return math.abs(a - b) <= (e or 1e-3) end

hulls.prepare()

print('[1] the hulls')
local n = 0
for id, h in pairs(hulls.HULLS) do
    n = n + 1
    check(id .. ': prepared', h.ship ~= nil and h.id == id)
    check(id .. ': a crew seat for every hand', #h.stations.crew >= h.stats.crew, #h.stations.crew)
    check(id .. ': at least two guest seats', #h.stations.guests >= 2)
    local s = h.ship
    local inside = true
    for _, st in ipairs({ s.helm, s.board, table.unpack(s.crew) }) do
        if math.abs(st.x) > s.halfBeam or st.y > s.bowY or st.y < s.sternY then inside = false end
    end
    for _, st in ipairs(s.guests) do
        if math.abs(st.x) > s.halfBeam or st.y > s.bowY or st.y < s.sternY then inside = false end
    end
    check(id .. ': every station inside the outline', inside)
    check(id .. ': the helm is abaft the board station or level with it', s.helm.y <= s.board.y + 1, s.helm.y)
end
check('five hulls', n == 5, n)
for _, id in ipairs(hulls.ORDER) do check('listed: ' .. id, hulls.HULLS[id] ~= nil) end

-- the bosmer ship lies along X in its mesh, her bow (the figurehead) at +X
-- and her fin rudder at -X (confirmed in game, 2026-11-26)
local b = hulls.HULLS.bosmer
check('bosmer: yawOffset is a quarter turn (bow +x)', near(b.yawOffset, -math.pi / 2), b.yawOffset)
check('bosmer: the tiller (mesh x -880, over the fin) is aft', b.ship.helm.y < -800, b.ship.helm.y)
check('bosmer: the crew seat at mesh x -700 is aft', b.ship.crew[1].y < -600, b.ship.crew[1].y)
check('bosmer: the mast (mesh x 60) is amidships', math.abs(b.ship.zones.mast.stand.y - 60) < 1)
check('bosmer: bow and stern ends', near(b.ship.bowY, 972) and near(b.ship.sternY, -1298))
-- the redguard ship's bow is -Y (the raked stem; the poop deck is the
-- stern), corrected 2026-12-11: she sailed stern first with her helm forward
local rg = hulls.HULLS.redguard
check('redguard: half a turn (bow -y)', near(rg.yawOffset, math.pi), rg.yawOffset)
check('redguard: the helm on the poop deck (mesh y +660) is aft', rg.ship.helm.y < -600, rg.ship.helm.y)
check('redguard: the anchor at the stem (mesh y -600) is forward', rg.ship.zones.anchor.stand.y > 550, rg.ship.zones.anchor.stand.y)
local d = hulls.HULLS.deship
check('deship: the poop-deck helm (mesh y +760) is aft', d.ship.helm.y < -700, d.ship.helm.y)
check('deship: a port-side seat faces inboard (starboard, +yaw)', d.ship.crew[1].x > 0 and near(d.ship.crew[1].yaw, -math.pi / 2)
    or d.ship.crew[1].x < 0 and near(d.ship.crew[1].yaw, math.pi / 2), d.ship.crew[1].x)

print('[2] frames')
local x, y = logic.toWorld(100, 200, 0, 0, 50)
check('heading 0: the bow is north', near(x, 100) and near(y, 250))
x, y = logic.toWorld(0, 0, math.pi / 2, 0, 50)
check('heading east: the bow is east', near(x, 50) and near(y, 0), x .. ',' .. y)
x, y = logic.toWorld(0, 0, math.pi / 2, 10, 0)
check('heading east: starboard is south', near(x, 0) and near(y, -10), x .. ',' .. y)
local lx, ly = logic.toShip(30, 40, 1.1, logic.toWorld(30, 40, 1.1, 12, -34))
check('toShip inverts toWorld', near(lx, 12) and near(ly, -34))
local wx, wy, wz, wyaw = logic.stationWorld(0, 0, 10, 0, { x = 5, y = 6, z = 7, yaw = math.pi / 2 })
check('stationWorld', near(wx, 5) and near(wy, 6) and near(wz, 17) and near(wyaw, math.pi / 2))
local hx, hy = logic.toWorld(1000, 1000, 0.7, d.ship.board.x, d.ship.board.y)
check('aboard on the main deck', logic.isAboard(d, 1000, 1000, -50, 0.7, hx, hy, -50 + 211))
check('not aboard in the water beside her', not logic.isAboard(d, 1000, 1000, -50, 0.7, hx + 500, hy, 0))
check('not aboard far below', not logic.isAboard(d, 1000, 1000, -50, 0.7, hx, hy, -500))

print('[3] sailing')
local st = logic.newSail(0)
st.input = { sail = 1, rudder = 0 }
local px, py = 0, 0
for _ = 1, 60 * 30 do
    local dx, dy = logic.step(st, d, 1 / 60, true, 0.5, 1, 1)
    px, py = px + dx, py + dy
end
check('sails raised in 30 s', near(st.sails, 100), st.sails)
check('at top speed: base + wind x bonus x skill = 7.5', near(st.speedf, 7.5, 0.05), st.speedf)
check('she moved north', py > 1000 and math.abs(px) < 1, py)
st.input = { sail = 0, rudder = 1 }
local h0 = st.heading
for _ = 1, 60 do logic.step(st, d, 1 / 60, true, 0.5, 1, 1) end
check('starboard rudder turns her right', phys.angleDiff(h0, st.heading) > 0, st.heading)
check('and heels her', st.heel ~= 0, st.heel)
st.input = { sail = 1, rudder = 0 }
local s2 = logic.newSail(0); s2.sails, s2.speedf = 80, 5
logic.step(s2, d, 0.1, false, 0.5, 1, 1)
check('nobody at the helm: the sails stay', near(s2.sails, 80), s2.sails)
s2.anchored = true
for _ = 1, 120 do logic.step(s2, d, 1 / 60, false, 0.5, 1, 1) end
check('anchor down: she stops within 2 s', s2.speedf == 0, s2.speedf)
local s3 = logic.newSail(0)
s3.input = { sail = 0, rudder = 0, back = true }
for _ = 1, 600 do logic.step(s3, d, 1 / 60, true, 0.5, 1, 1) end
check('back held at the tiller, sails furled: astern', s3.reverse and s3.speedf < -1, s3.speedf)
s3.input = { sail = 0, rudder = 0 }
logic.step(s3, d, 1 / 60, true, 0.5, 1, 1)
check('let go: no longer backing', not s3.reverse)
local s4 = logic.newSail(0); s4.input = { sail = 0, rudder = 0, back = true }
for _ = 1, 120 do logic.step(s4, d, 1 / 60, false, 0.5, 1, 1) end
check('back with nobody at the tiller: nothing', not s4.reverse and s4.speedf == 0)
local s5 = logic.newSail(0); s5.input = { sail = 1, rudder = 1 }
local h5 = s5.heading
for _ = 1, 60 * 5 do logic.step(s5, d, 1 / 60, false, 0.5, 1, 1) end
check('the mast hauls with nobody at the tiller', s5.sails > 50, s5.sails)
check('...and the rudder stays centred: she holds her course', near(s5.heading, h5) and s5.rudder == 0, s5.heading)
check('a new sail keeps the canvas set at anchor', logic.newSail(1, 40).sails == 40)
check('at rest', logic.atRest({ speedf = 0.01, sails = 0 }) and not logic.atRest({ speedf = 0, sails = 30 }))
local hurt = logic.newSail(0); hurt.input = { sail = 1, rudder = 0 }
for _ = 1, 60 * 30 do logic.step(hurt, d, 1 / 60, true, 0.5, 1, 0.25) end
check('a quarter-hull ship is held to a quarter of the limit (3)', near(hurt.speedf, 3, 0.05), hurt.speedf)
local fewer = logic.newSail(0); fewer.input = { sail = 1, rudder = 0 }
logic.step(fewer, d, 1, true, 0, 0, 1)
check('no crew, no skill: sails at 5 %/s', near(fewer.sails, 5), fewer.sails)

print('[3b] stations')
for id, h in pairs(hulls.HULLS) do
    local z = h.ship.zones
    check(id .. ': a mast and a tiller', z.mast ~= nil and z.tiller ~= nil)
    check(id .. ': the tiller is aft of the mast', z.tiller.stand.y < z.mast.stand.y, z.tiller.stand.y)
    check(id .. ': the tiller zone is found at its stand spot',
        logic.zoneAt(h, z.tiller.stand.x, z.tiller.stand.y, z.tiller.stand.z) == 'tiller')
    check(id .. ': the mast zone is found at its stand spot',
        logic.zoneAt(h, z.mast.stand.x, z.mast.stand.y, z.mast.stand.z) == 'mast')
    if z.anchor then
        check(id .. ': the anchor zone is found at its stand spot',
            logic.zoneAt(h, z.anchor.stand.x, z.anchor.stand.y, z.anchor.stand.z) == 'anchor')
    end
    -- no two zones overlap
    local names = { 'mast', 'tiller', 'anchor' }
    local apart = true
    for i = 1, 3 do for j = i + 1, 3 do
        local a, c = z[names[i]], z[names[j]]
        if a and c then
            local dd = math.sqrt((a.stand.x - c.stand.x) ^ 2 + (a.stand.y - c.stand.y) ^ 2)
            if dd < a.r + c.r and math.abs(a.stand.z - c.stand.z) < 2 * logic.TUNING.zoneHeight then apart = false end
        end
    end end
    check(id .. ': the zones do not overlap', apart)
    -- the mast faces its mast; the tiller faces the bow
    local m = z.mast
    local fx, fy = math.sin(m.stand.yaw), math.cos(m.stand.yaw)
    local tx, ty = m.fixture.x - m.stand.x, m.fixture.y - m.stand.y
    check(id .. ': at the mast you face it', (fx * tx + fy * ty) / math.sqrt(tx * tx + ty * ty) > 0.99)
    check(id .. ': at the tiller you face the bow', z.tiller.stand.yaw == 0)
    check(id .. ': no gangplank data any more', h.plank == nil and h.ship.plank == nil)
end
check('the gangplank is gone', logic.plankPose == nil)
local dz = d.ship.zones
check('deship: off the zones, nothing', logic.zoneAt(d, dz.mast.stand.x + 200, dz.mast.stand.y, dz.mast.stand.z) == nil)
check('deship: the tiller zone does not reach the main deck below it',
    logic.zoneAt(d, dz.tiller.stand.x, dz.tiller.stand.y, dz.tiller.stand.z - 150) == nil)
check('activate at the tiller: the tiller', logic.activationAction(d, 'tiller', false) == 'tiller')
check('activate at the anchor: the anchor', logic.activationAction(d, 'anchor', false) == 'anchor')
check('activate at the mast: the mast (taken like the tiller)', logic.activationAction(d, 'mast', false) == 'mast'
    and logic.activationAction(d, 'mast', true) == 'mast')
check('deship: activate elsewhere: nothing', logic.activationAction(d, nil, false) == nil)
check('deship, anchor anywhere: the anchor', logic.activationAction(d, nil, true) == 'anchor')
check('longboat (no anchor fixture): the anchor from anywhere',
    logic.activationAction(hulls.HULLS.longboat, nil, false) == 'anchor')
check('...but the tiller still at the tiller', logic.activationAction(hulls.HULLS.longboat, 'tiller', false) == 'tiller')
check('...and the mast at the mast', logic.activationAction(hulls.HULLS.longboat, 'mast', false) == 'mast')

print('[4] damage')
local hs = logic.newSail(0); hs.speedf = 7
local dmg, hp = logic.hit(hs, d, 200, 10)
check("a hit costs Stormrider's damage: the speed", dmg == 7 and hp == 193, dmg .. '/' .. hp)
check('and bounces her back', hs.speedf < 0, hs.speedf)
local dmg2 = logic.hit(hs, d, hp, 10.5)
check('not twice within a second', dmg2 == 0)
hs.speedf = 12
local _, low = logic.hit(hs, d, 22, 20)
check('phase 1: never below 10% of durability', low == 20, low)

print('[5] the bumper')
local rays = logic.bumperRays(d, 0, 0, 0, 5)
check('three rays ahead', #rays == 3)
check('from the bow tip, pointing north', near(rays[1].y, d.ship.bowY) and near(rays[1].dy, 1))
local astern = logic.bumperRays(d, 0, 0, 0, -2)
check('astern: from the stern, pointing south', near(astern[1].y, d.ship.sternY) and near(astern[1].dy, -1))
check('contact distance grows with speed', logic.contactDistance(10) > logic.contactDistance(1))
local sd = logic.soundings(d, 0, 0, 0, 5)
check('soundings ahead of the bow', #sd == 3 and sd[3].y > sd[1].y)
check('shoal under 0.6 draft', logic.isShoal(d, 100) and not logic.isShoal(d, 400))

print('[6] the mooring search')
local lb0 = hulls.HULLS.longboat
local cands = logic.mooringCandidates(0, 0)
check('rings of candidates', #cands == logic.TUNING.rings * logic.TUNING.ringPoints, #cands)
check('nearest first', cands[1].radius <= cands[#cands].radius)
local c = cands[1]
local rx, ry = phys.right(c.heading)
local tox, toy = -c.x, -c.y
check('lying along the shore: beam toward the buyer', math.abs(rx * tox + ry * toy) > 0.99 * math.sqrt(tox * tox + toy * toy))
local fx, fy = phys.forward(c.heading)
check('her bow not toward the buyer', math.abs(fx * tox + fy * toy) < 1)
local pts = logic.outlinePoints(d, 0, 0, 0)
check('seven outline points', #pts == 7)
check('deep enough everywhere', logic.deepEnough(d, { 800, 900, 600, 700, 700, 800, 800 }))
check('one shallow point refuses', not logic.deepEnough(d, { 800, 900, 100, 700, 700, 800, 800 }))
check('no bed found = deep', logic.deepEnough(d, { nil, 900 }))
check('clear of a ship far off', logic.clearOfOthers(lb0, 0, 0, { { x = 5000, y = 0, hull = d } }))
check('not on top of another', not logic.clearOfOthers(lb0, 0, 0, { { x = 900, y = 0, hull = d } }))

print('[7] prices and roster')
local lb = hulls.HULLS.longboat
check("Stormrider's price at no Mercantile", hulls.buyPrice(lb, 0) == 5000)
check('Mercantile 100: 22.5% off (capped at 0.9)', hulls.buyPrice(lb, 100) == 3875, hulls.buyPrice(lb, 100))
check('selling a sound ship: half', hulls.sellPrice(lb, 0, 1) == 2500)
check('selling a wreck: a quarter', hulls.sellPrice(lb, 0, 0) == 1250)
check('repair: a tenth of the price for a full repair', hulls.repairPrice(lb, 0) == 500)
check('repair: nothing when sound', hulls.repairPrice(lb, 150) == 0)
check('crew wanted: Stormrider number', logic.crewWanted(d) == 8 and logic.crewWanted(lb) == 1)
check('first guest: a guest seat', logic.guestSeat(d, 1, 8) == d.ship.guests[1])
check('guests beyond the seats: none', logic.guestSeat(d, 99, 8) == nil)
check('a spare crew seat for an extra guest', logic.guestSeat(lb, #lb.ship.guests + 1, 0) == lb.ship.crew[1])
check('next id', logic.nextId({ { id = 3 }, { id = 1 } }) == 4 and logic.nextId({}) == 1)
check('templates cycle', logic.pickTemplate({ 'a', 'b' }, 3) == 'a' and logic.pickTemplate({}, 1) == nil)
check('rudder text', logic.rudderText(0) == '|' and logic.rudderText(-40) == '< 40' and logic.rudderText(12.4) == '12 >')

print('[8] the wind (phase 2)')
local windm = require('scripts.WhyWalk.Fleet.fleet_wind')
local function seq(list) local i = 0; return function() i = i % #list + 1; return list[i] end end
local w = windm.new(seq({ 0.25 }))
check('a new wind blows from somewhere', math.abs(w.from - math.pi / 2) < 1e-6, w.from)
check('a 30-degree swing at most, the short way round',
    near(windm.swing(math.rad(170), math.rad(-170), math.rad(30)), math.rad(-170)))
check('...and only so far', near(windm.swing(0, math.rad(90), math.rad(30)), math.rad(30)))
check('...counter-clockwise too', near(windm.swing(0, math.rad(-90), math.rad(30)), math.rad(-30)))
w = { from = 0, target = 0, speed = 3, weather = nil, hour = nil, frozen = false }
windm.update(w, 10.2, 'clear', 0.8, true, seq({ 0.5 }))
check('the first look reads the weather and the hour', w.hour == 10 and near(w.speed, 0.8) and w.weather == 'clear')
windm.update(w, 10.9, 'clear', 4, true, seq({ 0.5 }))
check('within the hour nothing changes', near(w.speed, 0.8))
windm.update(w, 11.1, 'thunderstorm', 4, true, seq({ 0.5 }))
check('a weather change: a new target (rng 0.5: due south)', near(math.abs(w.target), math.pi), w.target)
check('the hour: the speed read again', near(w.speed, 4), w.speed)
local w2 = { from = 0, target = math.rad(90), speed = 3, weather = 'clear', hour = 5, frozen = false }
windm.update(w2, 8, 'clear', 2, true, seq({ 0.999 }))
check('three hours: three swings of up to 30 degrees', near(math.deg(w2.from), 89.91, 0.1), math.deg(w2.from))
windm.update(w2, 40, 'clear', 2, false, seq({ 0.5 }))
check('open sea (no region): 1 + 0..4', near(w2.speed, 3))
local fz = { from = 1, target = 2, speed = 3, weather = 'clear', hour = 5, frozen = true }
windm.update(fz, 9, 'rain', 6, true, seq({ 0.5 }))
check('frozen: held', fz.from == 1 and fz.speed == 3)
check('quarters', windm.quarter(0) == 'n' and windm.quarter(math.pi / 2) == 'e' and windm.quarter(-math.pi / 4) == 'nw')
-- the sky (2026-12-27): the storm vector points the way the wind blows TO
do
    local x, y = windm.toStorm(0)            -- from the north: blows south
    check('sky: a north wind blows toward -y', near(x, 0) and near(y, -1), x .. ',' .. y)
    x, y = windm.toStorm(math.pi / 2)        -- from the east: blows west
    check('sky: an east wind blows toward -x', near(x, -1) and near(y, 0), x .. ',' .. y)
    check("sky: the vanilla (0,1,0) is a wind from the south", near(math.abs(windm.fromStorm(0, 1)), math.pi))
    local ok = true
    for deg = -175, 180, 5 do
        local a = windm.wrap(math.rad(deg))
        local b = windm.fromStorm(windm.toStorm(a))
        if math.abs(windm.wrap(b - a)) > 1e-9 then ok = false end
    end
    check('sky: from -> storm vector -> from, all round the compass', ok)
    check('sky: Fleet leaves ashstorm and blight to the engine',
        windm.RED_MOUNTAIN_STORMS.ashstorm and windm.RED_MOUNTAIN_STORMS.blight and not windm.RED_MOUNTAIN_STORMS.blizzard)
end
check('bearings', windm.bearing(0, 0) == 'ahead' and windm.bearing(0, math.pi / 2) == 'stbd_beam'
    and windm.bearing(math.pi, 0) == 'astern' and windm.bearing(0, -math.pi / 4) == 'port_bow')
local saved = windm.save({ from = 0.3, target = 0.5, speed = 2.5, weather = 'rain', hour = 7 })
local back = windm.load(saved, seq({ 0.1 }))
check('save and load', near(back.from, 0.3) and near(back.speed, 2.5) and back.weather == 'rain')
check('a missing save: a new wind', windm.load(nil, seq({ 0.1 })).from ~= nil)

-- the same sails on three points of sail
local function steady(offDeg)
    local stw = logic.newSail(0)
    stw.input = { sail = 1, rudder = 0 }
    local wnd = { from = math.rad(offDeg), speed = 4 }
    for _ = 1, 60 * 40 do logic.step(stw, d, 1 / 60, true, 0.5, 1, 1, wnd) end
    return stw
end
local run, beam, beat, irons = steady(180), steady(90), steady(50), steady(10)
print(string.format('       run %.2f (%s)  beam %.2f (%s)  beat %.2f (%s)  irons %.2f (%s)',
    run.speedf, run.point, beam.speedf, beam.point, beat.speedf, beat.point, irons.speedf, irons.point))
check('running beats a beam reach, which beats close-hauled', run.speedf > beam.speedf and beam.speedf > beat.speedf)
check('in irons: held to the floor', near(irons.speedf, 0.5, 0.01) and irons.inIrons, irons.speedf)
check('running: Stormrider numbers (3 + 6 x 0.861)', near(run.speedf, 3 + 6 * phys.windMult(180, 150, 45), 0.02), run.speedf)
check('the points named', run.point == 'running' and beam.point == 'beam_reach' and beat.point == 'close_hauled')
check('heeled on a reach, upright running before it', math.abs(beam.heel) > 0.01 and math.abs(run.heel) < 1e-6, beam.heel)
local into = logic.newSail(0); into.speedf, into.sails = 8, 0
local free = logic.newSail(0); free.speedf, free.sails = 8, 0
logic.step(into, d, 1, true, 0.5, 1, 1, { from = 0, speed = 4 })
logic.step(free, d, 1, true, 0.5, 1, 1, { from = math.pi, speed = 4 })
check('in irons she loses way twice as fast', near(8 - into.speedf, 2 * (8 - free.speedf)), (8 - into.speedf) .. ' vs ' .. (8 - free.speedf))

print(('\n%d passed, %d failed'):format(pass, fail))
if fail > 0 then os.exit(1) end
print('ALL PASS')
