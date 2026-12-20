# Rope Arrow: root-motion climbing on the [pw] clips, first person kept (2026-12-17)

Input: `RopeArrow.zip` (17 Dec). Its scripts are identical to the 12-16 LeaveRope build (f78a158) and it has no BeamFX folder (BeamFX is now a separate utility). It adds Parkourwind [pw] climb and mantle KFs, including first-person ones, beside the `ra_` set.

## What the clips carry (kfmotion, `Bip01` per loop)

| Group | Travel | Loop | Root speed |
|---|---|---|---|
| pwropeup | +199.8 forward | 1.967 s | 101.6/s |
| pwropeup2 | +199.9 | 2.333 s | 85.7/s |
| pwropedwn | +199.8 (forward too) | 1.933 s | 103.4/s |
| pwropeidle | 0 | | |
| `ra_*` | none | | |

- **kna set:** the travel is on the Pelvis's X, not `Bip01`. Ignored for now, as asked.
- **First-person clips:** no root motion, and no pwropeup2.
- **pwmantle1–3 and pwwallhangidle:** identical to `ra_mantle1–3` and `ra_ledge_hang`.

## Engine rules that decided the design (OpenMW 0.52 source, character.cpp)

- **Root motion is used unless "Player movement ignores animation" is on.** With it off (the default), the speed is the root speed × playback rate, and the controls' magnitude is ignored.
- **The travel is turned toward the movement state's direction.** A backward command (WalkBack) therefore still carries a forward clip forward.
- **The last-added animation source wins,** and a folder's KFs are added in sorted lowercase order. FLOW's `xParkourwind2CLIMB.kf` defines the same `pwrope*` groups without root motion, and it sorted after `xclimbing1.kf`, so FLOW's clips would have won.

## Changes

### Rope Arrow (`aed755c` on the upload)

**Animation files**
- New `xRopeArrowCLIMB.kf` (kna: `xRopeArrowCLIMBkna.kf`), built from the tweaked `xclimbing1.kf`:
  - the `pwladder*` text keys are dropped, and the bone tracks are identical;
  - the name sorts after FLOW's file, so Rope Arrow's `pwrope*` wins;
  - FLOW's ladder keeps FLOW's own clips.
- The mantle and ledge hang play the pw groups from `xParkourwind2MANTLE2.kf`, the same file FLOW ships.
- The start-up sweep cancels only the rope groups, because FLOW also plays the mantle groups.

**Full body (now the default)**
- In third person, the moving loop owns the legs and the root.
- Its rate is the commanded speed ÷ the root speed. It comes from the command, not the observed travel, because the clip now sets that travel.
- The idle, the ledge hang, the mantle clips and every first-person clip keep the legs below Movement, as Hybrid does. So orbiting the rope, a mantle's finish and a first-person climb move on the engine's walk.
- The fallback's message no longer mentions the engine setting.

**Forward-only steering**
- New `steering.forwardOnly` in `climb_core`: the player faces up to climb and down to descend, and movement is never negative.
- A correction or a lean that points behind the facing is dropped for that frame (vertical travel only) instead of flipping the side.
- Used when the presenter reports root motion.
- Hookshot's `Climb` `forwardOnly` option is also copied in. Hookshot's own copy of `climb_core` lacks `steering.forwardOnly`; it doesn't use it.

**Camera**
- A first-person grab keeps first person: no orbit camera.
- The check reads the actual camera mode, because a load always starts in third person.
- Third person still uses the orbit camera.
- In first person, Ascent 2 plays pwropeup.

**Unchanged:** `RopeArrow_rope.kf` (the `ra_` set) is still in the files but no longer used.

### FLOW (`0488087`, on top of the I.Flow v6 commit)

- `Slope.tick` no longer runs while FLOW is yielded, and a yield calls `Slope.reset`.
- Without this, a Rope Arrow grab (the body rises as it moves) read as walking uphill, and FLOW's SlopeLean played `pwleanup` on the torso. Rope Arrow then suppressed its third-person climb animation: "conflict: Torso is played by pwleanup".
- The upload on Hybrid didn't trigger it; Full body did.
- FLOW sim tests all pass. `test_underwater` now expects I.Flow version 6.

## Engine results (harness default: "Player movement ignores animation" off)

**`ra_rootmotion`** (new): 22/22 with Rope Arrow alone, with FLOW (fixed), and with FLOW + Hookshot.

| | Third person (Full body, root motion) | First person |
|---|---|---|
| W, 2.5 s | +215 to +218, pwropeup at rate 0.94, pitch −1.57 (facing up) | +220 to +234 |
| S, 2.5 s | −218, pwropedwn, pitch +1.57 (facing down) | −220 to −235 |
| Still | 0.0 | 0.0 |
| Camera | Orbit (Static) | Stays first person, no proxy |
| Legs | The rope loop (`rootMotion` true) | The walk |

- Rope Arrow logged "full-body climbing moves the body". It logs that only when the rope clip owns the legs and the body still makes progress.
- With the unfixed FLOW, the third-person climb was suppressed at once by the `pwleanup` conflict.

**Regressions**
- ra_flowmantle 7/7 (both FLOWs)
- ra_rebuild 10/10
- hs_leaverope 6/6
- ra_interop 25/26 (phase 7, the scenario's known missed shot)
- ra_perf 5/5 on the rerun (the first run hit the known `query_budget` grab refusal). CLIMBQ up 3957 / down 4038 queries (12-16: 4104 / 4400); hang frame 0.84 ms (0.70, within noise).

## Open

- **kna clips:** travel on the Pelvis, so a beast's Full body climb won't move by root motion. The fallback would switch it to Hybrid with a message.
- **Leaning ropes:** a frame whose route points behind the facing climbs vertically only, under forward-only.
- **First person:** the traversal pitches the view to face the rope's direction, as it pitched the actor before.
- **ra_rootmotion's profile write** (`storage.playerSection(...):set`) doesn't take effect. The upload ran Hybrid, so the scenario relies on Full body being the default.

## Files

- `RopeArrow_2026-12-17_pw-rootmotion.zip` (no BeamFX folder), `RopeArrow_pw-rootmotion_scripts.patch`
- `Flow_1.4-slope-slide_IFlow-v6_yield-slope.zip`, `Flow_IFlow-v6_yield-slope.patch` (both FLOW commits since the 12-16 upload)
- Harness: branch `ropearrow-pw-rootmotion-2026-12-17`, pushed as PR #22: `ra_rootmotion.lua`, `ra_rebuild` accepts the pw names, and this report in `history/`.
