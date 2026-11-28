-- Pure tests for the 2026-11-15 fit work: where along the back, size
-- categories, animation sets, the saddle with a category's offsets, and the
-- aggression test.   python3 -I tools/luarun.py tools/test_fit.lua
package.path = './?.lua;../00 Core/?.lua;' .. package.path  -- Core's whywalk_anim, hull code
package.path = "./?.lua;" .. package.path
local shared = require('scripts.WhyWalk.whywalk_shared')

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print("  ok   " .. name)
    else fail = fail + 1; print("  FAIL " .. name .. (detail ~= nil and ("  -- " .. tostring(detail)) or "")) end
end
local function prof(t) local out = {} for f, z in pairs(t) do out[#out + 1] = { f = f, z = z } end return out end

print("[1] where along the back (profiles measured in OpenMW 0.52)")
-- guar, nose +125 .. tail -103: back rises to the hump, then the head
local guar = prof({ [-103] = 25, [-82] = 35, [-61] = 38, [-41] = 63, [-20] = 87, [1] = 104, [21] = 111,
    [42] = 114, [63] = 111, [83] = 104, [104] = 94, [125] = 65 })
local f, z = shared.saddlePointFromSamples(guar)
check("guar: on the hump, not the haunches", f and f >= 20 and f <= 65 and z >= 110, string.format("%s %s", tostring(f), tostring(z)))
-- clannfear: long flat tail, short back, tall frill at the front
local clann = prof({ [-126] = 48, [-110] = 46, [-95] = 46, [-80] = 47, [-64] = 48, [-49] = 50, [-34] = 54,
    [-18] = 56, [-3] = 57, [12] = 64, [28] = 73, [43] = 98, [59] = 91, [74] = 89 })
f, z = shared.saddlePointFromSamples(clann)
check("clannfear: not on the frill", f and f < 30 and z < 80, string.format("%s %s", tostring(f), tostring(z)))
local netch = prof({ [-71] = 273, [-58] = 292, [-44] = 303, [-31] = 312, [-18] = 319, [-5] = 323, [8] = 322,
    [22] = 317, [35] = 310, [48] = 301, [61] = 290, [74] = 270 })
f, z = shared.saddlePointFromSamples(netch)
check("netch betty: the top of the bell", f and math.abs(f) <= 15 and z >= 320, string.format("%s %s", tostring(f), tostring(z)))
check("no hits: nothing", shared.saddlePointFromSamples({ { f = 0 }, { f = 10 } }) == nil)
local missing = prof({ [-20] = 50, [0] = 52, [20] = 51 }); missing[#missing + 1] = { f = 40 }
f = shared.saddlePointFromSamples(missing)
check("misses are ignored", f ~= nil and f >= -20 and f <= 20, tostring(f))

print("[2] size categories")
local cases = { { 31, "tiny" }, { 44.9, "tiny" }, { 45, "small" }, { 56, "small" }, { 114, "medium" },
    { 146, "large" }, { 323, "huge" }, { 763, "huge" } }
for _, c in ipairs(cases) do
    check(("back %s -> %s"):format(c[1], c[2]), shared.categoryFor(c[1]) == c[2], shared.categoryFor(c[1]))
end
check("unmeasured -> medium", shared.categoryFor(nil) == "medium")

print("[3] animation sets")
check("a guar keeps its own (verified) set", shared.animSetFor(shared.MOUNT_TYPE.GUAR, "sit") == nil)
check("a placeholder type takes the category's", shared.animSetFor(shared.MOUNT_TYPE.KAGOUTI, "guar") == "guar")
check("an untyped creature takes the category's", shared.animSetFor(nil, "sit") == "sit")
check("an unknown set name is ignored", shared.animSetFor(nil, "nonsense") == nil)
local all = function() return true end
local g, hold = shared.resolveAnim(nil, shared.STATE.WALK, nil, all, "sit")
check("sit set: the held sit-down end", g == "wwsitd2" and hold == true, tostring(g))
g, hold = shared.resolveAnim(nil, shared.STATE.GALLOP, nil, all, "guar")
check("guar set on a wolf gallops rideg3", g == "rideg3" and hold == false, tostring(g))
g = shared.resolveAnim(shared.MOUNT_TYPE.GUAR, shared.STATE.IDLE, nil, all, nil)
check("no set: the type's own", g == "rideg1", tostring(g))
g = shared.resolveAnim(nil, shared.STATE.IDLE, nil, function(n) return n ~= "wwsitd2" end, "sit")
check("a set whose clip is missing falls back to the horse", g == "rideh1", tostring(g))

print("[4] the saddle with a category's offsets")
local s, src = shared.chooseSaddle("wolf", nil, 52, nil, nil, 10, { up = 5, forward = -3, seatLift = 1 })
check("measured: back + seat lift + category up, forward + category forward",
    src == "measured" and s.up == 58 and s.forward == 7, string.format("%s up %s fwd %s", src, s.up, s.forward))
s, src = shared.chooseSaddle("wolf", nil, 52, nil, nil, nil, nil)
check("no fit: the old clearance and the type's forward", src == "measured" and s.up == 54 and s.forward == 0, string.format("%s %s", s.up, s.forward))
s, src = shared.chooseSaddle("detd_guarride1", shared.MOUNT_TYPE.GUAR, 52, nil, nil, 30, { up = 50 })
check("an authored mount ignores the measurement and the category", src == "authored" and s.up == 130, src)

print("[5] aggressive (Free ride off), Morrowind's fight test")
check("guar 70 at 150: not aggressive", not shared.isAggressive(70, 150))
check("scrib 50: not aggressive", not shared.isAggressive(50, 100))
check("wolf 87 at 150: aggressive", shared.isAggressive(87, 150))
check("netch 80 at 0: aggressive (80 + 20 = 100)", shared.isAggressive(80, 0))
check("netch 80 at 400: not (it would not attack from there)", not shared.isAggressive(80, 400))
check("pack guar 0: never", not shared.isAggressive(0, 0))
check("no fight value: not aggressive", not shared.isAggressive(nil, 0))

print(string.format("\n%d passed, %d failed", pass, fail))
if fail > 0 then os.exit(1) end
