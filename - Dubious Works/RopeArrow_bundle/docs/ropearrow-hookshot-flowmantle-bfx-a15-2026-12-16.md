# RopeArrow + Hookshot + FLOW mantle + BeamFX alpha.15 — 2026-12-16

Inputs: RopeArrow_hookshot.zip (RopeArrow = the 2026-12-11 rebuild-handler build, byte-identical; Hookshot-Redux-main), openmw.log, BeamFX.zip (0.1.0-alpha.15, API 1.13), Flow_1.4-slope-slide-2026-12-16.zip.

## Hookshot: settings page missing — fixed
- Cause (user log): "Can't start openmwhookshot/player.lua … Value is not serializable." The key migration in `hookshot_settings.lua` did `bindings:set(new, bindings:get(old))`. In 0.52 `get()` returns a read-only view that `set()` cannot store, so for anyone with the old 'z' binding the player script died and took the settings page with it. A second error followed: "Trigger key HookshotActivate is already in use".
- Fix: `getCopy` (commit 00f4aa3). The tests' storage stub now behaves like the engine: `get()` returns read-only views, `set()` rejects them. The old file fails the hardened keydefaults_test.
- Also fixed: `ragdollTeleport` on an item already pulled into the inventory (the object stays valid with count 0 for a few frames). That logged 8 errors per pull in hs_rope with alpha.14 and with alpha.15. Commit 7323adf.
- Engine runs: hs_oldz 4/4 (new scenario: seeds the old binding), hs_menu 6/6, hs_beta 19/19, hs_rope 9/9 with 0 Lua errors. Unit suites: 36/36 runs (18 suites × LuaJIT and Lua 5.4), with rope_consumer against alpha.15.

## FLOW mantle replaces RopeArrow's mantle
- FLOW gains `I.Flow` **v6**: `findMantle{yaw}` and `mantle{ledge}` (commit 2ef6a64).
  - `findMantle` reuses FLOW's own lip probe (`SensorExt.probeLip`, split out of the ledge-hang probe), the Sensor (with a forward override) and `MantleState.climbableFrom`. It works while FLOW is yielded.
  - `mantle` enters Mantle through `setState`, so all of FLOW's gates still apply.
  - FLOW checkers: 272/272 regressions; handlers and syntax OK.
- RopeArrow (49d7bea): when v6 is present, mantle offers come from `findMantle`. Taking one detaches from the rope (`flow_mantle`), resumes FLOW and hands it the ledge. Without FLOW v6, RopeArrow's own mantle runs unchanged.
- ra_flowmantle (new scenario): 7/7. FLOW's Mantle took it (Idle@mounted > Mantle > Idle), ending on the 420 top. RopeArrow's own mantle still passes with FLOW v5 and with no FLOW.
- Mantle search cost: about 39 queries per frame before; 1–19 with FLOW's probe.

## Climbing slowdown
Profile (ra_perf): `processClimbClearance` was the main cost, about 14k raycasts per run. The worst frame was 34 ms, a 1025-query placement search.
- f15bedc: while hanging still, a settled plan is reused. Over 8 s of hanging: plans 47 → 6, mount queries 846 → 108, RA frame 0.92 → 0.55 ms.
- 095ecb9: a settled plan rechecks every 0.3 s instead of 0.15 s.
  - Climbing up: queries 4636 → 3990, plans 26 → 14.
  - Climbing down: queries 6329 → 6017, plans 24 → 14.
  - Climb onFrame: mean 1678 → 1325 µs, p95 5433 → 3554 µs.
- Not done (design calls):
  - the per-frame descent corridor (about 6k queries per 4 s of descent);
  - time-slicing or lowering the 1024-query placement budget (the spike frames);
  - about 0.4 ms per frame of movement arithmetic while hanging.

## BeamFX alpha.15
- `shared/verlet.lua` is now the 1.2.0 default. Verlet 1.11 lives in `shared/verlet_advanced.lua`.
  - It matches my alpha.14 contact-path build except for 2 capability flags (surface, shading).
  - verlet_diff: 7/7 scenarios bit-identical.
  - BeamFX's own tests: 64 passed.
- RopeArrow (45ed439) loads `verlet_advanced` when the file exists and falls back to `shared.verlet` (alpha.14 and older). The bundle now carries alpha.15. Publication still requests API minor 12 (surface and shading), so no publication change is needed.
- Hookshot uses only basic chain fields, so the 1.2.0 default solver serves it. No change.
- Engine runs with alpha.15:
  - shader `beamfx_tiled_v11` loaded, no rejected publications;
  - ra_rebuild 10/10, ra_flowmantle 7/7, ra_interop 25/26;
  - the one interop failure is phase 7, whose own shot misses the wall top. It has failed on every build since the scenario was written.
- Rope appearance: same simulation (bit-identical) and same surface/shading fields. The only render change is alpha.15's intended joint coverage (fewer seams where the rope bends). Rope publication was 0.43 ms/update vs 0.29–0.40 on alpha.14, which is within noise.

## LeaveRope build (follow-up, same day)
- The upload `RopeArrow_bundle_2026-12-11_climbcore_leaverope_1.zip` is the 12-11 rebuild-handler build plus the other session's work: `climb_core.lua`, `RopeArrow_LeaveRope_v1`/result events, and the anchor-event round trip in global.lua. BeamFX and Arrow Stick are unchanged. The README differs only in line endings.
- Committed as base 24f1dad on branch `leaverope-2026-12-16`. Today's 4 commits cherry-picked cleanly (7bb011e, 5ba5e10, e724da9, 3fb96cf).
- Fix f78a158: `Controller.new` exceeded the 200-locals limit (the upload's `climbCore` local plus `flowMantle`). `climb_core` is now required at file scope.
- Engine results:
  - hs_leaverope 6/6 (same as the base);
  - ra_flowmantle 7/7;
  - ra_rebuild 10/10;
  - ra_perf 5/5, with CLIMBQ and hang figures matching the a15 build;
  - ra_interop 22/24. Both failures are in phase 7, where the scenario's own shot is unreliable.
- Deliverable: `RopeArrow_bundle_2026-12-16_leaverope_flowmantle_climbperf_bfx-a15.zip`. It supersedes the no-LeaveRope 12-16 bundle.

## Unfinished upgrades
- ~~Hookshot's leave_rope needs RopeArrow's LeaveRope commits~~: done in the LeaveRope build above.
- ra_interop phase 7's shot misses the wall top. The scenario needs a fixed aim or arrow placement.
- The rope never sleeps (no friction/sleep). guidesRest + publication cost about 0.6 ms per update even when nothing moves.
- Pushing to Hookshot-Redux is still blocked: the Claude GitHub App is not installed on that repo.

## Builds
- RopeArrow branch `leaverope-2026-12-16` (f78a158): the LeaveRope upload plus flow-mantle, climb-perf ×2, BeamFX alpha.15 and the locals fix. (`beamfx-a15-2026-12-16` is the same work without LeaveRope.)
- FLOW 2ef6a64.
- Hookshot 7323adf.
- Harness branch `ropearrow-flowmantle-hs-a15-2026-12-16`, pushed as PR #21: ra_flowmantle, hs_oldz plus its seed mod, ra_perf HANG/CLIMBQ/FRAMEWORST, config variables FLOW=/BFX=/HS=, `realdata/ropearrow/run_suite.sh`, and `history/` (this report and the four before it, 12-10 to 12-16, with an index).
