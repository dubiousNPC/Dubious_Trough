-- test_blacklist.lua -- the mount blacklist, code-level and player-level
--
--   run from "01 Mounts":  luarun.py tools/test_blacklist.lua
--
-- Split out of Core's test_resolveanim.lua when Mounts left Core (2026-11-24).
package.path = './?.lua;../00 Core/?.lua;' .. package.path
local shared = dofile('scripts/WhyWalk/whywalk_shared.lua')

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

-- --- TEST 11: the blacklist, code-level and player-level ---------------

-- isBlacklisted gained a second argument so the player's own list can be
-- consulted without this file reading player storage (which it cannot: it
-- requires no openmw module, which is what lets global, player and local
-- scripts share it).

check('nil record id is not blacklisted', shared.isBlacklisted(nil) == false)
check('an unlisted creature is not blacklisted',
      shared.isBlacklisted('guar') == false)
check('the code-level list still applies with no player list',
      shared.isBlacklisted('placeholder_questcreature_01') == true)

local mine = { ['guar'] = true, ['nix_hound'] = true }
check('a player-listed creature is blacklisted',
      shared.isBlacklisted('guar', mine) == true)
check('a creature on neither list is not',
      shared.isBlacklisted('kagouti', mine) == false)
check('the code-level list still applies alongside a player list',
      shared.isBlacklisted('placeholder_questcreature_01', mine) == true)

-- Record ids are matched lower-cased, and the renderer is configured with
-- lower = true, but a DEFAULT value or a hand-edited cfg is not lowercased
-- for you -- so the id side must do the folding.
check('a mixed-case record id matches a lower-cased entry',
      shared.isBlacklisted('Guar', mine) == true)
check('an upper-case record id matches a lower-cased entry',
      shared.isBlacklisted('NIX_HOUND', mine) == true)

-- An empty or absent list must not block anything, and must not throw.
check('an empty player list blocks nothing',
      shared.isBlacklisted('guar', {}) == false)
check('no player list blocks nothing', shared.isBlacklisted('guar', nil) == false)

-- A set with a false value is not a listing: the renderer stores `true`, and
-- a removed entry should not keep blocking.
check('an entry set to false is not blacklisted',
      shared.isBlacklisted('guar', { ['guar'] = false }) == false)

print(('\n%d passed, %d failed'):format(pass, fail))
if fail > 0 then os.exit(1) end
print('ALL PASS')
