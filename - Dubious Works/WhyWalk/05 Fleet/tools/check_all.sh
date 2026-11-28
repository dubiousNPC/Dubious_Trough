#!/bin/sh
# Every check this module has, from the module root:  sh tools/check_all.sh [cod3x-dir]
set -e
cd "$(dirname "$0")/.."
S=scripts/WhyWalk/Fleet

python3 -I tools/luacheck.py        $S/*.lua tools/*.lua
python3 -I tools/check_load.py --root "../00 Core" $S/*.lua
python3 -I tools/check_handlers.py --root "../00 Core" $S/*.lua
python3 -I tools/globalcheck.py     $S/*.lua
python3 -I tools/check_declorder.py $S/*.lua
python3 -I tools/check_names.py     $S/*.lua
python3 -I tools/check_manifest.py  WhyWalk_Fleet.omwscripts
python3 -I tools/check_luajit.py    $S/*.lua
if [ -n "$1" ]; then python3 -I tools/ctxcheck.py    "$1" $S/*.lua; fi
if [ -n "$1" ]; then python3 -I tools/check_enums.py "$1" $S/*.lua; fi
python3 -I tools/luarun.py tools/test_fleet.lua
echo "FLEET: ALL PASS"
