#!/bin/sh
# Every check Mounts has, from the module root:  sh tools/check_all.sh [cod3x-dir]
# The Lua tests put ../00 Core on the path: Mounts requires Core's
# whywalk_anim (re-exported by whywalk_shared), as the VFS does in game.
set -e
cd "$(dirname "$0")/.."
S=scripts/WhyWalk

python3 -I tools/luacheck.py        $S/*.lua tools/*.lua
python3 -I tools/check_load.py      --root "../00 Core" $S/*.lua
python3 -I tools/check_handlers.py  --root "../00 Core" $S/*.lua
python3 -I tools/globalcheck.py     $S/*.lua
python3 -I tools/check_declorder.py $S/*.lua
python3 -I tools/check_names.py     $S/*.lua
python3 -I tools/check_manifest.py  WhyWalk_Mounts.omwscripts
if [ -n "$1" ]; then python3 -I tools/ctxcheck.py    "$1" $S/*.lua; fi
if [ -n "$1" ]; then python3 -I tools/check_enums.py "$1" $S/*.lua; fi
python3 -I tools/luarun.py tools/test_blacklist.lua
python3 -I tools/luarun.py tools/test_saddlebox.lua
python3 -I tools/luarun.py tools/test_mountcontrols.lua
python3 -I tools/luarun.py tools/test_riderflow.lua
python3 -I tools/luarun.py tools/test_transitions.lua
python3 -I tools/luarun.py tools/test_fit.lua
python3 -I tools/luarun.py tools/test_mountlifecycle.lua
# Regenerating whywalk_creatures.lua needs the compiled profile; see docs/CREATURES.md
python3 -I tools/gen_creatures.py tools/creatures_all.csv > /dev/null
echo "MOUNTS: ALL PASS"
