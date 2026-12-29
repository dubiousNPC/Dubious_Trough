# The climbing mechanic across FLOW, Hookshot Redux and Rope Arrow: how it developed (to 2026-12-28)

This report pulls together the climbing work from 10 to 28 December 2026: the engine facts it rests on, the design as it stands now, how each state got there, the animation contract, performance, testing, and what is still open. It is based on the session reports in the project (named in §10) and the engine runs behind them.

---

## 1. Summary

The three mods began with three unrelated ways of climbing:
- **FLOW:** backend tweens, a teleport every frame.
- **Hookshot:** a teleporting rappel and a teleport pull.
- **Rope Arrow:** a native traversal with its own orbit camera.

By 28 December they share one mechanic:

| Pillar | What it means | Where it came from |
|---|---|---|
| **The engine moves the body** | Levitate holds the player up. Each frame the actor is pitched and yawed along the wanted velocity and `movement`/`sideMovement` are written. Engine collision applies, with no teleports. | Rope Arrow's native traversal (`climb_core.lua`), then Hookshot's rappel (12-11), FLOW's ladder (12-22), FLOW Climb (12-26), FLOW hang/shimmy and the Hookshot pull (12-27/28) |
| **Full-body looped clips** | One clip owns every bone, looped, at playback = speed ÷ the clip's root speed | Hookshot rappel root motion (12-12), Rope Arrow pw clips (12-17), FLOW ladder (12-22), everything else (12-28) |
| **"Player movement ignores animation" on** | FLOW's recommended setting. The engine sets the speed and the clip is only the pose. Every state still runs with it off, through a per-session fallback. | Owner decision, 12-28 |
| **The look split** | The state owns the body's pitch and yaw; the mouse moves a separate look, shown through the camera's extra pitch and yaw. No forced perspective. | SahJop's levitate free-look research (12-26), FLOW `core/view_split.lua` (12-27), copied into Hookshot and Rope Arrow (12-28) |
| **First person = hands** | `.1st` clips need no root motion; the engine sets the speed | Owner decision, 12-28 |
| **Cooperation** | FLOW's yield registry (`I.Flow.yield/resume`), the holder gates, `standDownFor` | 12-10 to 12-28 |

**Where it stands (engine runs, OpenMW 0.52.0, all three mods loaded, setting on):**

| State | Full body | Movement | Free look | Checks |
|---|---|---|---|---|
| Hookshot go | ✓ | Levitate, ~1 750 u/s | ✓ | 15/15 |
| Hookshot rappel | ✓ | Levitate, 400 u/s, CV ≈ 0.2 | ✓, no Static camera | 15/15 |
| FLOW Ledge Hang | ✓ | flown in, then a Levitate hold | ✓ | pass |
| FLOW Shimmy | ✓ | sideways Levitate flight, 55 u/s | ✓ | pass |
| FLOW Ladder | ✓ | Levitate, ~110 u/s | ✓ (scripted turn-up and peer) | 33/33 third person, 36/36 first |
| FLOW Wall Climb | ✓ (default) | Levitate, ~110 u/s | ✓ | 24/25 (the fail is the test probe) |
| Climb top-out | ✓ two-part pull-up | flown | ✓ | third person |
| Rope Arrow rope | ✓ both views | Levitate, 85 u/s (stop-go) | ✓ first person; orbit camera in third | 18/22 (arena) |

**Still open:** FLOW's Mantle is still a teleporting tween. Rope Arrow forces its orbit camera in third person. A deployed Rope Arrow rope costs milliseconds of Lua per update. Several clips need re-exports (§6.4).

---

## 2. Engine facts the design rests on

These were measured or read from the OpenMW 0.52 source during the work. They decide almost every choice that follows.

### 2.1 Root motion
- **Bone:** movement comes only from the accumulation root, the node named `Bip01` (`animation.cpp`, accumRootNames). Pelvis keys are pose, not motion.
- **Axes:** X and Y only. `setAccumulation(1, 1, 0)` is set for every actor (`character.cpp` ~918), so vertical root motion never moves an actor.
- **When it applies:** whenever "player movement ignores animation" is **off** (the engine default). With it on, the speed is the engine's computed speed and the clip only poses the body.
- **Speed:** a Lua-played clip that owns the root moves the actor at its own root velocity × playback. The engine only speed-matches its own movement group (`adjustSpeedMult`).
- **No root, full body, setting off:** the player moves **0**. A full-body clip with no `Bip01` travel stops all movement. This was found three times: Hookshot 12-11/12, FLOW Climb 12-26, FLOW shimmy.
- **Direction:** the clip's travel is turned toward the *movement animation's* direction (`character.cpp` ~2470, `getAnimationMovementDirection`).
  - A Back command on a forward-travelling clip still goes forward. Hookshot's first rappel run went **up** 70 on S because of this.
  - So with the setting off, either climb **forward-only** (face up to climb, face down to descend), or author descents that travel −Y. FLOW's ladder does the latter.
  - Strafe states rotate by ±π/2, so a sideways clip must itself travel sideways (vanilla `walkright` +112.6 X).
- **First person:** root motion comes from the `.1st` skeleton's clips. With no root there and the setting off, a full-body first-person clip doesn't move.
- **`playQueued` never moves anyone;** only `playBlended` does.

### 2.2 Levitation
- **Direction:** a flying actor moves along its own facing, pitch included (`movementsolver.cpp`). Vertical input is zeroed while flying (`character.cpp`), so the only way up is to pitch the body.
- **Fly speed:** `(fMinFlySpeed + 0.01·(Speed + Levitate)·(fMaxFlySpeed − fMinFlySpeed)) × (1 − fEncumberedMoveEffect·encumbrance)`. Each mod solves this for the Levitate magnitude that gives its target speed (`rappelLevitation`, `levitateFor`, `Hull.computeNativeFlySpeed`).
- **Controls:** `controls.movement` above 1 adds nothing (`mSpeedFactor = min(len, 1)`).

### 2.3 Controls, the camera, frame order
- **Mouse turn:** once a script writes `controls.pitchChange`/`yawChange`, its value replaces the mouse's turn, and the engine hands the mouse turn back in those same fields (`actors.cpp` `updateLuaControls`), one frame behind.
- **The view:** in first and third person the view is the actor's pitch and yaw plus the camera's extra pitch and yaw (`camera.cpp`).
- **First-person arms:** they turn by actor pitch × (0.75 + 0.25·aimingFactor) (`npcanimation.cpp`).
- **Extras reset:** the built-in `camera.lua` zeroes the extras every update.
- **Frame order:** input → **onFrame** → mechanics and physics → camera update → **onUpdate** (worker) → render. Control and camera writes therefore belong in **onFrame**, where they are the last word for that frame. Writes made in onUpdate apply a frame late, and the built-ins (`move360.lua`) can overwrite them.

### 2.4 Animation files
- **Load order:** OpenMW adds a skeleton folder's `.kf` files in sorted lowercase path order. A group is taken from the **last** file that defines it.
- **Data directories:** the same relative path in a later data directory replaces the earlier file.
- **Blending rules:** a `.yaml` applies only to the `.kf` of the same base name.
- **Consequence:** shared `pw*` group names across mods are a load-order contest (§6.3).

### 2.5 Other limits (12-11 engine-restrictions survey)
- No Lua velocity, inertia or bone-transform API. Teleporting the player zeroes inertia.
- `self.controls` on NPCs must be written every frame.
- Lua cannot read "player movement ignores animation". Mods must find it out by watching (§3.4).

---

## 3. The consolidated design

### 3.1 Drive: Levitate plus steering
Every climbing state works the same way:
1. **Hold up:** acquire Levitate (an owned effect), sized for the state's speed.
2. **Steer each frame (onFrame):** turn yaw and pitch toward the wanted velocity and write `movement`/`sideMovement` scaled by speed ÷ native fly speed.

The steering code:
- **Rope Arrow and Hookshot:** `climb_core.lua` (`traversalFrame`, `Climb` stepper, `forwardOnly`). The two copies are identical; the shared core is from 12-11.
- **FLOW:** `core/climb_drive.lua` (`Drive.apply`, `Drive.toward`), from the BOTW Climbing mod.
  - It aims at the exact wall tangent.
  - A spring holds the hull a fixed gap off the wall.
  - An optional first-person tilt cap points the body 30–45° off the wall, so the arms stay in view.
  - It is reused by `core/hang_drive.lua` for the hang and shimmy.

### 3.2 Pose: full-body looped clips
- **Ownership:** a climbing clip owns every bone group, at a priority above Movement (FLOW `FLOW_MAJOR`; Hookshot `FULLBODY_PRIORITY`; Rope Arrow's Full body profile).
- **Looping:** it loops with `forceLoop`.
- **Playback:** speed ÷ the clip's root speed (FLOW `CLIMB_ROOT`/`LADDER_ROOT`, Hookshot `HANG_LOOP_ROOT_SPEED` 202.3 and `HOOKGO_ROOT_SPEED` 345, Rope Arrow `ROOT_TRAVEL`).
  - With the setting on, this only keeps the hands and feet in step with the travel.
  - With it off, the root motion moves the body at the same speed.
- **The Levitate magnitude** is also set for that speed, so the two settings give the same speed.

### 3.3 View: the look split (`view_split.lua`)
Each frame:
1. **Read** the mouse turn from the controls (`ViewSplit.read`) **before** the state writes its own.
2. **Write** the body's controls.
3. **Show** the look through the camera's extra pitch and yaw (`ViewSplit.show(bodyPitch after this frame's write)`).

Details:
- **Other camera scripts:** the split *adds* its part to the extras that are already there (CamTilt, head bob), and takes it back out only if nothing zeroed it since.
- **Modes left alone:** Preview, Vanity and Static.
- **Body yaw:** `yawFollow` (Hookshot and Rope Arrow copies) takes the body's own yaw turn back out of the look, so a body turning toward a target doesn't turn the view.
- **On exit:** the body turns to the look (pitch clamped), so the view doesn't jump.
- **Ownership:** FLOW owns the original. Hookshot and Rope Arrow carry marked copies.

This replaced, in order:
- FLOW's forced Preview (`cam_hold.lua`, climbing branch 12-26);
- the ladder's fixed camera (12-22);
- the ladder's onUpdate extras (12-23);
- Hookshot's Static orbit (`hang_camera.lua`, 12-11 → 12-28);
- Rope Arrow's first-person "the steering is the view".

Rope Arrow's third-person orbit is the one forced camera left.

### 3.4 The setting off: per-session latches
Lua cannot read the setting, so each state watches its first fraction of a second and latches a fallback for the session:

| Mod / state | Watches | Latch |
|---|---|---|
| FLOW Climb | commanded > 50 u/s, actual < 10 for 0.45 s | Hybrid clips (legs on the engine's walk) |
| FLOW Ledge Hang | no progress flying in for 0.3 s | snap entry (`FLOW_SnapTo`) |
| FLOW Shimmy | < 3 units in 0.2 s | backend glide (`FLOW_Glide_Start`) |
| FLOW Ladder | a descent seen to rise | descent on the upper body over the engine's walk-back legs |
| Hookshot pull (`pullLatch`) | speed over 0.05–0.15 s | "levitate" (setting on), "root" (play at speed ÷ 345), "upper" (no root, e.g. kna) |
| Rope Arrow | no progress over its fallback window, per view | Hybrid for third person (`fullBodyFallback`) or first person (`fullBodyFallbackFirstPerson`), each with its own "moved" proof |

### 3.5 Cooperation between the mods
- **`I.Flow.yield(owner)` / `resume`:** FLOW stands down to Idle while any holder holds the player.
  - Hookshot yields while it holds the player: hang, swing, handoff, self-pull, safe descent, movement override. Since 12-28 it also yields through a deliberate drop until 0.25 s after landing, so the drop doesn't end in Stumble.
  - Rope Arrow yields while mounted.
- **`I.Flow.standDownFor(owner)`** (interface v7, 12-28): a state that only plays out a landing (Stumble) ends at once for another mod's one-off action. Hookshot calls it on draw and on fire.
- **Holder gates:**
  - Hookshot `heldByAnother()` refuses draw and fire while Take a Seat, Rope Arrow (`holdsPlayer()`) or a FLOW registry holder has the player.
  - Rope Arrow `RopeArrow_LeaveRope_v1` lets a Hookshot hang leave a rope on the dart.
- **FLOW's slope** stands down while yielded (12-17). Without that, a Rope Arrow grab read as walking uphill and FLOW's lean clip took the torso.

---

## 4. How each state developed

### 4.1 Hookshot rappel
| Date | Step | Result |
|---|---|---|
| ≤ 12-10 | Teleport rappel | 120 µs still / 235 µs climbing |
| 12-11 | **climb_core rappel**: a two-point path, the engine moves the player, Levitate raised (97 for 400 u/s), legs at Jump under the walk; Static orbit camera (`hang_camera.lua`); safe descent; owned effects | `hs_beta` 19/19; 289 / 406 µs (camera collision ray) |
| 12-12 | Split animation files. Exports 1–2 put travel on the Pelvis, so a full-body clip moved 0. Export 3: `Bip01` +202.3/loop. **Full-body root-motion rappel**: playback = speed ÷ 202.3, `forwardOnly`, Levitate 1. kna travel moved onto `Bip01` with `kf_root_transfer.py` | 19/19; S 404 down, W 216 up |
| 12-28 (assessment) | Measured: root speed CV 0.50–0.60 (pulsing curve); Static camera forced in first person | |
| **12-28 (consolidation)** | Levitate raised for the Rappel Speed with the setting on; view split instead of Static; steering moved to onFrame | 15/15; **400 u/s, CV 0.19–0.25**; view held while the body pitches ±90° |

### 4.2 Hookshot go (self-pull)
| Date | Step | Result |
|---|---|---|
| ≤ 12-27 | Teleport sequence (`ragdollTeleport`, 6-ray cage) | per-frame speed ±15–25%, CV 0.5; two zero frames before the handoff |
| 12-27 | **Native pull prototype**: Levitate (≈690 for 2 000 u/s), facing and pitch toward the target, `traversalFrame`; arrival, decel, stuck window, timeout. Root drive tested and rejected (±25%, no first-person movement). Recommended upper-body hookgo | 2 000 u/s, CV 0.16 |
| 12-28 (assessment) | Found **why hookgo isn't full body**: `onPullStarted` plays it full body, then `startNativePull` → `playPullUpper()` puts it back on the torso; the legs were `walkforward` | |
| **12-28 (consolidation)** | hookgo full body and looping. `pullLatch` for the setting off. playPose cancels and replays on a mask, priority **or speed** change (the engine kept the old state). Arrival check capped at 1/30 s (a slow frame ended pulls 200 short). onFrame steering with the view split | 15/15 setting on (1 690–1 800 u/s), 15/15 setting off (1 650–2 260) |

### 4.3 Rope Arrow rope
| Date | Step | Result |
|---|---|---|
| ≤ 12-10 | Native traversal (`mountedController.lua`, ~6 000 lines), Static orbit camera, Hybrid clips | climbing 1.46 ms per frame; **a deployed rope 17–26 ms per update** (BeamFX Verlet contact path, a rope that never sleeps) |
| 12-10/11 | Verlet contact path −25–45% (bit-identical); climb_core extracted and shared with Hookshot; leave-rope contract; AnimRefresh retired | deployed rope 8–11 ms |
| 12-16 | BeamFX alpha.15 build | |
| 12-17 | **pw clips with root motion** (`pwropeup/2/dwn` +200/loop); Full body default in third person; `forwardOnly`; **first person keeps first person** (no orbit) but plays Hybrid | 22/22, third person ±218 per 2.5 s |
| 12-28 (assessment) | First person: legs on walk, mouse overwritten by the steering; root CV 0.6 | |
| **12-28 (consolidation)** | First person full body with its own fallback; first-person view split; files renamed so FLOW's clips win; `ra_*` duplicates removed | 18/22 (arena rope too short, as on the baseline); first-person view held |

### 4.4 FLOW Ladder
| Date | Step | Result |
|---|---|---|
| ≤ 12-18 | Backend tween, `pwladder*` | |
| 12-18 | Probe: `xrootCLIMB.kf` (`dbsladder*` +100/loop) under the Rope Arrow/Hookshot mechanic. Rules confirmed: forward-only or −Y descent, pitch to the ladder's tilt, the camera is the cost | |
| 12-22 | **Root-motion ladder prototype**: Levitate for 110 u/s, pitched to the ladder's own tilt (90°/60°/45°), full-body clip at 110 ÷ root, descent "move back" with a reversed-root clip or the upper-body fallback; tilt matching (gap kept at the feet, longer probe reach on leaning ladders, top from the box, step out past the foot when letting go); fixed camera | 24/24; plane spread 0 on all three ladders |
| 12-23 | v2: **no forced camera** (extras, mouse read back); first-person root climb with a 0.3 s turn-up; descent peer (yaw −20°, roll 10°, first person); short side hop; manifest yaml; beast file out | 33/33 third person, 36/36 first |
| 12-27 | Merged with Climb; writes moved to `frame()` with `view_split` | 33/33, 36/36 |
| 12-28 (assessment) | The upload had **no third-person ladder clips**: tween mode with `idle`; fails on tilted ladders | 11/29 |
| **12-28 (consolidation)** | New `pwladder*` in `CLIMBroot` (linear, descent −Y) used for third-person root mode; `dbsladder*` stays in first person; entry snap replaced by a 0.15 s glide | **33/33, 36/36**; 106–113 u/s; entry peak 440–708 u/s (was 2 750–4 575) |

### 4.5 FLOW Wall Climb
| Date | Step | Result |
|---|---|---|
| 12-26 | **Climbing branch** (from the BOTW Climbing mod): Levitate steering (`Drive`), a five-ray sphere fan, corners, overhangs, top-out (hang → Mantle, or its own way over), jump grab, fatigue grip, save/load; **forced Preview**; Hybrid default (`botw_*` on the torso, the engine walk on the legs); Full body needs the setting on | 21/21; 110–112 u/s; 0.88–1.07 ms per update |
| 12-26 | Free-look research assessed: engine claims correct, method cheap; drop Preview | |
| 12-27 | **Merged**: view split, no Preview; cheaper (bounds cached, fan built once, 10 Hz fan while still, its 3 `pcall`s gone); `botw` copied to `.1st`; First Person Body Tilt option | 25/25 ×4; **−20 to −44%** cost |
| **12-28 (consolidation)** | **Full body default**; third-person up alternates `pwclimb1r` → `pwclimb1l` (each at speed ÷ its root); **two-part pull-up top-out** (`pwclimbvault1` rising, `pwclimbvault2` stepping in) flown by the climb itself, in place of the teleporting Mantle | 24/25 each view; 102–113 u/s, CV 0.14–0.24; ~385 µs per update |

### 4.6 FLOW Ledge Hang and Shimmy
| Date | Step | Result |
|---|---|---|
| ≤ 12-28 | Hang = one `FLOW_SnapTo`, then a Levitate 200 hold; Shimmy = a 30-unit backend glide per step; mouse look turns the body, and FLOW re-snaps the facing at every state change | entry 2 700–3 600 u/s in one frame |
| 12-28 (assessment) | Root-motion shimmy clips **shadowed** by `MANTLE2.kf`; no free look | |
| **12-28 (consolidation)** | `core/hang_drive.lua`: hang flown in (≤ 450 u/s); shimmy is sideways flight paced to 0.5 s; view split; new names `pwwallhangidle1`, `pwshimmyl2/r2`; latches for the setting off | entry peak 330–540 u/s; shimmy 55 u/s, CV 0.26; free look ✓ both views |

### 4.7 FLOW Stumble and the other mods
- **12-28:** a Hookshot rope drop no longer ends in Stumble: 626 Stumble frames → 0 in the Hookshot test.
- `standDownFor` covers a Stumble that is already running.

---

## 5. State-by-state, as of 28 December

| | Ledge Hang | Shimmy | Ladder | Wall Climb | Top-out | Rope Arrow | Hookshot go | Rappel |
|---|---|---|---|---|---|---|---|---|
| Third-person clip | pwwallhangidle1 | pwshimmyr2/l2 | pwladderup/dwn/idle | pwclimb1r↔1l, botw_* | pwclimbvault1→2 | pwropeup/dwn/idle | hookgo | hookhangup/dwn/hang |
| First-person clip | pwwallhangidle | pwshimmy1r/1l | dbsladder* | botw_* | — (Mantle) | pwrope* (.1st) | hookgo (.1st) | hookhang* (.1st) |
| Drive | Levitate 200 hold, flown entry | Levitate sideways | Levitate, pitched to the tilt | Levitate, Drive | flown | Levitate, forward-only | Levitate (`pullLatch`) | Levitate at the Rappel Speed |
| Steers in | onFrame | onFrame | onFrame | onFrame | onFrame | onFrame | **onFrame** (was onUpdate) | **onFrame** (was onUpdate) |
| View | split | split | split + turn-up/peer | split | split | split (first person) / orbit (third) | split | split (was Static) |
| Speed (setting on) | — | 55 u/s | 106–113 | 102–113 | ~160 | 85 (stop-go) | 1 700–1 800 | 400 |
| Teleports left | none (snap only as the fallback) | none (glide only as the fallback) | 0.15 s entry glide | none | none | none | none | none |

**Still teleporting:**
- FLOW **Mantle**: the backend tween, ~300 u/s with spikes to 3 000. It runs on the Ledge Hang climb-up, in first-person top-outs, and wherever the climb has no way over.
- FLOW **Vault**.
- The ladder's let-go step-out and the ledge kick (`FLOW_SnapTo`).

---

## 6. The animation contract

### 6.1 Rules (from §2)
1. **Root travel on `Bip01` X/Y only.** Forward = +Y. The Pelvis nets 0 over a loop.
2. **Linear root curves.** A per-frame root speed CV near 0 (pulsing curves gave CV 0.4–0.6).
3. **Loops have `start`, `loop start`, `loop stop`, `stop`.** Outros add no backward root travel.
4. **Descents:** −Y for FLOW's ladder convention (face the ladder, move back), or forward +Y for forward-only climbers (Hookshot, Rope Arrow).
5. **Sideways clips** travel ±X.
6. **First-person clips show the hands.** No root needed.
7. **One owner per group name.** If two mods ship a group, either the content is identical or one file sorts first deliberately.
8. **The `.yaml` base name matches the `.kf`.**
9. **kna travel goes on `Bip01`,** like the human set (vanilla kna `walkforward` is `Bip01` +105 Y).

### 6.2 Inventory (28 December)

| Group | Owner / file | Third person (Bip01 per loop, speed, linearity) | First person |
|---|---|---|---|
| pwwallhangidle1, pwshimmyl2/r2 | FLOW `MANTLE1` | still (shimmy root removed) | pwwallhangidle, pwshimmy1l/1r (`MANTLE.1st`) |
| pwladderup / dwn / idle | FLOW `CLIMBroot` | +200 / −198 per 2.83 / 2.67 s, **linear** (70.6 / 75.0 u/s) | pwladder* (.1st, still); dbsladder* (`xrootCLIMB`, +100, CV 0.44) |
| pwrope* | FLOW `CLIMBroot` (wins) | up +148.5 / dwn −154 per 1 s, ~linear | pwrope* (.1st) |
| pwrope*, pwropeup2 | Rope Arrow `CLIMB0ropearrow` | +200 per ~2 s, CV 0.42 | — |
| pwclimb1r / 1l | FLOW `CLIMBING1root` (previous upload) | +100 per 0.666 / 0.5 s (150 / 200 u/s) | — (botw) |
| pwclimbvault1 / 2 | same | pelvis only; 0.667 / 0.833 s | — |
| botw_climb* | FLOW `botwclimb` | still | copies in `.1st` |
| pwmantle1-3, pwvault1-3, pwboost*, pwwalljump1 | FLOW `MANTLE1` (wins); Rope Arrow `MANTLE0ropearrow` (only when installed alone) | still | `.1st` |
| hookgo | Hookshot `GO` | +229.6 per 0.666 s, **linear** (345 u/s); kna on the Pelvis | still |
| hookhangup / dwn | Hookshot `RAPPEL2` | +200/202 per 1 s, **CV 0.43–0.45** | identical 0.333 s clip for both |
| hookhang | Hookshot `RAPPEL2` | still (kna Pelvis drifts) | still |
| hsfalling | Hookshot | +200 per 1.43 s (on a falling clip) | — |

### 6.3 Clashes resolved
- **12-17:** Rope Arrow's `xRopeArrowCLIMB.kf` was named to sort after FLOW's `xParkourwind2CLIMB.kf`, so Rope Arrow's `pwrope*` won.
- **12-28:** FLOW now ships linear `pwrope*`. Rope Arrow's `MANTLE2` was overriding FLOW's different mantle, vault and boost clips (`pwboostbkl` pelvis 22.6/8.0 against −0.1/−7.1). Both Rope Arrow files were renamed `…0ropearrow` so FLOW's win when both are installed. Rope Arrow installed alone keeps its own.
- **12-28:** the shadowed root shimmy (FLOW `CLIMBING1root` against Rope Arrow `MANTLE2` with the same names) was resolved by the user's renames (`l2/r2/idle1`).
- **12-28:** Rope Arrow's `ra_*` set was unused and duplicated `pw*` (0–2.8° apart), so it was removed.

### 6.4 Re-exports still needed
1. **`pwclimb1r/1l` and `pwclimbvault1/2` are missing from the latest `Flow_animations.zip`.** The build uses the previous upload's `CLIMBING1root.kf`, with its stale `pwshimmyl1/r1/pwwallhangidle` renamed to unused `xx*` names. Export the four groups on their own.
2. **Linearise** `hookhangup/dwn` and Rope Arrow's `pwrope*`. This only matters with the setting off.
3. **First-person duplicates:** `hookhangup` and `hookhangdwn` are one clip; Rope Arrow's `.1st` `pwboostbkl` and `pwboostbkr` are identical (the mirror is missing).
4. **kna:** `hookgo`, `pwladder*` and `pwrope*` travel on the Pelvis. The kna shimmy/hang pairs duplicate Rope Arrow's.
5. **Missing per skeleton:** `pwclimb*`/vault have no `.1st` or kna copies; there is no `.1st` `hsfalling` or `pwropeup2`.
6. **Names:** kna `xParkourwind2RUNkna.yaml` has no `.kf`; `xParkourwind2BRUNkna.kf` has no `.yaml`.
7. **`hsfalling`** has forward root travel on a falling clip.
8. **Pair timing:** `pwclimb1r` and `pwclimb1l` loops differ in length (0.666 / 0.5 s). The code plays each at its own rate.

---

## 7. Performance history

Lua time per update of the mod's PLAYER script, harness (llvmpipe, shared CPU). The machine and method changed over time, so compare within a row.

| State | Earlier | 12-26/27 | 12-28 consolidated |
|---|---|---|---|
| FLOW Wall Climb, moving | 1.02–1.11 ms (12-26 branch) | 0.59–0.82 ms (merged) | 0.38–0.39 ms |
| FLOW Climb, still | 0.76–0.88 ms | 0.43 ms | — |
| FLOW Ladder | 3 rays per frame (old tween) | 0.17–0.25 ms | 0.14–0.15 ms |
| FLOW Ledge Hang / Shimmy | ~0.16 ms | — | 0.14 ms |
| Hookshot rappel still / moving | 0.12 / 0.24 ms (teleport) → 0.29 / 0.41 (12-11, orbit camera) | 0.29 / 0.45–0.51 | 0.22 / 0.36 ms (no orbit camera) |
| Hookshot pull | teleport + 6-ray cage | — | 0.14–0.16 ms |
| Rope Arrow climbing | 1.46 ms per frame | — | 1–2.7 ms per frame (onFrame) |
| **Rope Arrow deployed rope, not held** | **17–26 ms** (12-10) → 8–11 ms (12-11, Verlet opt) | 10–20 ms | **2–4 ms, max 54–71 ms**. Still the largest cost in the suite |

**Levers already pulled:**
- bounds cached;
- the fan built once and sampled at 10 Hz while still;
- `pcall`s removed from the climb;
- the orbit camera's collision ray dropped;
- control writes moved into onFrame.

**Levers left:**
- Rope Arrow rope sleep (static friction, or a sleep rule for a rope pooled on the floor; 12-10 doc §5);
- batching BeamFX `projectContacts`;
- FLOW Climb's moving fan vector maths and its 10 Hz top check.

---

## 8. Testing infrastructure (test-env-harness)

- **Engine:** OpenMW 0.52.0 release (`bootstrap --engine 0.52.0|rc4|rc1`).
  - `realdata/run.sh` defaults `GALLIUM_OVERRIDE_CPU_CAPS=avx`: llvmpipe's JIT traps on AVX-512 hosts.
  - `IGNOREANIM=1` turns "player movement ignores animation" on.
- **Load order:** `mods-climb28.conf` = drvlook → FLOW → BeamFX → Hookshot → Arrow Stick → Rope Arrow.
- **Scenarios:**
  - `flow_ledge` (with `LEDGE_HEIGHTS`), `flow_ladder`, `flow_climb` (`CLIMB_ANIM`, `FIRST`);
  - `climb28_hs` (pull and rappel, both views);
  - `ra_rootmotion`;
  - older: `hs_beta`, `hs_check`, `hs_save`, `hs_leaverope`, `ra_interop`, `ra_flowmantle`, `ra_rebuild`, `ra_perf`, `levfl`.
- **`climb28/` tools:**
  - **`prefix.lua`:** per-frame `TR` trace (state, camera, position, body/extra angles, LowerBody and Torso groups, speed, Levitate) and the `LOOK` free-look probe through `drvlook` (a mouse turn the mods read from `self.controls`).
  - **`seg.py`:** segment speed, CV, zero frames, travel.
  - **`mkbench.sh` + `bench.py`:** handler timing labelled by state.
  - **`anim_audit.py`:** every group per skeleton, the winning file, root travel and linearity.
  - **`anim_dupes.py`:** groups within 3° of another group.
  - **`kf_rename_groups.py`:** same-length text-key renames.
- **Results:** in `history/2026-12-28_climb28/` (the assessment and the consolidated builds) and earlier `realdata/results/2026-12-*`.
- **Blind spots:**
  - raw-mouse readers (`input.getMouseMoveX`) can't be driven by the probe;
  - real mouse and controller look are untested in the harness;
  - Hookshot's unit tests don't run under the harness's LuaJIT shim.

---

## 9. Open items and next steps

| # | Item | Why it matters | Suggested step |
|---|---|---|---|
| 1 | **FLOW Mantle and Vault are backend tweens** | the last teleports in normal climbing (a 3 000 u/s spike) | route the Ledge Hang climb-up and first-person top-outs through the climb's flown vault; then the free Mantle and Vault onto `Drive` |
| 2 | **Rope Arrow's third-person orbit camera** | a forced camera mode (the perspective stays third person) | the view split in third person, as Hookshot did |
| 3 | **Rope Arrow stop-go steering** (CV 0.4, 8–10 zero frames per climb) | uneven climb | look at the alignment holds in `traversalFrame` while the setting is on |
| 4 | **Rope Arrow deployed-rope cost** | 2–4 ms per update, spikes to 70 ms | rope sleep / friction (Rope Arrow physics call) |
| 5 | **Animation re-exports** (§6.4) | the climb clips aren't in the latest zip; first-person and kna gaps | export `pwclimb*`/vault on their own; linearise; fill in `.1st`/kna |
| 6 | **The 230-unit ledge grab** passes 1 in 3 (3/3 on the baseline) | grab reach at the edge | check the reach against frame timing; nothing in the grab path changed |
| 7 | **Untested:** kna skeletons, save/load mid-split, controller look | | harness scenarios |
| 8 | **Shared `view_split` copies** in three mods | drift | a version guard, or one owner interface (FLOW) |
| 9 | **First-person tilt cap** (FLOW) is off by default | the arms on steep walls | play on uneven walls before making it the default |
| 10 | **Ladder entry** is a 0.15 s glide | still a short backend move | fly it in like the hang |

---

## 10. Sources (project docs)

- `claude/hookshot-ropearrow-shared-2026-12-11.md`: the shared climb_core, the climb_core rappel, the orbit camera, the holder gates
- `claude/engine-restrictions-assessment-2026-12-11.md`: engine limits
- `claude/beamfx-verlet-contact-path-2026-12-11.md`, `claude/ropearrow-fixes-perf-shared-design-2026-12-10.md`: rope cost
- `claude/hookshot-rappel-root-motion-2026-12-12.md`: the root-motion rules, the rappel clips, the kna root transfer
- `claude/ropearrow-pw-rootmotion-2026-12-17.md`: Rope Arrow pw clips, forward-only, first person kept
- `claude/ladder-rootmotion-probe-2026-12-18.md`, `claude/flow-ladder-prototype-2026-12-22.md`, `claude/flow-ladder-prototype-v2-2026-12-23.md`: the ladder
- `claude/flow-climbing-branch-levitate-freelook-2026-12-26.md`: the Climb state and the free-look research
- `claude/flow-merged-climbing-ladder-2026-12-27.md`: the merge, `view_split`, climb cost
- `claude/hookshot-native-pull-assessment-2026-12-27.md`: the native pull
- `claude/climbing-consolidation-assessment-2026-12-28.md`, `claude/climbing-consolidation-v2-2026-12-28.md`: the three-mod assessment and the consolidation
