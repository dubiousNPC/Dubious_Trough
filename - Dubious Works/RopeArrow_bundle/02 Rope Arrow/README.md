# Rope Arrow

Rope Arrow is an in-progress OpenMW 0.51 mod that will deploy a persistent,
collision-aware BeamFX rope from a dedicated arrow and let the player climb
and retrieve it safely.

## This repository

Rope Arrow's own repository since 2026-10-09. Before that it lived in the
BeamFX workspace as `mods/Rope Arrow`.

- **Layout.** The repository root is the mod: `RopeArrow.omwscripts`,
  `RopeArrow.omwaddon`, `scripts/` and `l10n/`. `docs/` holds the plan, the
  tracker, the designs, the reviews and the handoffs; `tests/` the
  deterministic tests; `tools/` the LuaLS checks, the content builder and the
  Standing Probe test mod (`tools/standing-probe/`).
- **It needs BeamFX and Arrow Stick beside it,** in the workspace:
  `../BeamFX` and `../Arrow Stick` (or set `ROPE_ARROW_BEAMFX` and
  `ROPE_ARROW_ARROW_STICK`). At runtime Rope Arrow uses BeamFX (API 1.10 or
  newer) and the compatible Arrow Stick build, and the tests and the LuaLS
  check load their sources from there. Neither is in this repository.
- **The installed copies.** Since 2026-10-11 the game loads Rope Arrow from
  `J:/OMWMods/Rope Arrow` (`RopeArrow.omwscripts`, `RopeArrow.omwaddon`,
  `scripts/` and `l10n/`) and, while it is tested, the Standing Probe from
  `J:/OMWMods/Standing Probe`.
  - `python tools/install.py <branch>` installs a pushed branch there (add
    `--mods standing-probe` for the probe) and checks every file.
  - Each folder's `installed-from.txt` names the branch and commit, and
    `python tools/install.py --check` says whether the folder still matches.
- **Commands,** from the repository root:
  - the tests: `python tests/run_lua.py tests/run.lua` (the old
    `tests/run_consumers.lua` still works). For one test, set
    `BEAMFX_TEST_FILTER` to part of its name;
  - LuaLS: `python tools/check_rope_arrow.py --output .tmp/<task>/static`.
- **Older documents.** The paths in documents written before 2026-10-09 were
  rewritten for this layout: `mods/Rope Arrow/` is now the root, and
  `mods/Standing Probe/` is `tools/standing-probe/`. Their evidence under
  `.tmp/` is now in the workspace's history folder: in those documents, read
  `.tmp/...` as `../rope-arrow-history/beamfx-tmp/...`. The history folder's
  README, [`../rope-arrow-history/README.md`](../rope-arrow-history/README.md), maps the other old
  paths and lists what the evidence holds. New evidence goes in this
  repository's `.tmp/`, which Git ignores.
- **Branches and issues.** `main` holds what is installed and confirmed live.
  Each change is built on its own branch, installed with the owner's OK, and
  merged after its live checks. The GitHub issues hold the open bugs and
  features; a fix's commit says `Fixes #N`, and `docs/ROPE_ARROW_TRACKER.md`
  keeps the evidence.
- **Sessions.** Each Claude Code or Codex session starts in this folder, from
  [`AGENTS.md`](AGENTS.md) and [`docs/SESSION_STATE.md`](docs/SESSION_STATE.md).
  `AGENTS.md` holds the rules and the checkpoint routine.

## Current state (2026-10-09)

The plan of record is
[docs/ROPE_ARROW_IMPLEMENTATION_PLAN.md](docs/ROPE_ARROW_IMPLEMENTATION_PLAN.md).
Open bugs, feature requests and known limitations are in the
[Rope Arrow tracker](docs/ROPE_ARROW_TRACKER.md). The current
handoff is
[the 2026-10-09 testing handoff](docs/NEXT_SESSION_ROPE_ARROW_MANTLE_TESTING_2026-10-09.md).
The sections below are per-change records, oldest first.

- **Done and confirmed live in OpenMW:**
  - **Step 1**, the climbing lurch: "October 2 lurch fix".
  - **Step 2**, GLOBAL's rejection reply: "October 2 GLOBAL rejection reply".
  - **Step 3**, the speed estimate: object scale, and the race-weight option
    ("October 2 speed estimate").
  - **Step 4**, one settings snapshot per attachment and rope length fixed at
    deployment ("October 2 settings follow-ups").
  - **Step 5**, no weapon or spell while holding a rope, with the
    invisible-weapon fix of 2026-10-03 ("October 2 weapon and spell stance").
- **Built, captures pending:** step 6 Phase 0, the stop recorder ("October 2
  stop recorder").
- **Built and installed 2026-10-06; live testing in progress:** step 7, the
  mantle ("October 6 mantle" and the sections after it). Group R (roofs) is
  done; the narrow-ledge landing, its edge direction, "Ledge reach" and the
  rise headroom are installed and working live. The remaining tests are in
  the 2026-10-09 testing handoff.
- **Done and confirmed live (2026-10-03):** step 10 Part 1, anchor presence
  and the rope's range ("October 3 persistence, Part 1").
- **Done and confirmed live (2026-10-04):** the pick-up fix, so that
  Activate on the rope's arrow no longer grabs the rope ("October 3 pick-up
  fix").
- **Installed 2026-10-04; live check 1 FAILED (2026-10-04 and 2026-10-05):**
  step 10 Part 2 ("October 4 persistence, Part 2"). A save made while holding
  a rope detached on load; the SlowFall fallback worked.
- **Two fixes, 2026-10-06:** "October 6 re-attach fix". Both are installed.
  **Live checks 1 to 6 and 8 to 12 PASSED (owner, 2026-10-06).**
  - **The cause:** every OpenMW 0.51 load sends the player's scripts
    `onInactive`, then `onActive`. The mod released on any `onInactive`.
  - **The fix (owner's choice, fix A):** an `onInactive` before the first
    `onActive` is ignored and counted. This is the persistence design's
    section 8.2 rule; design revision 6 corrects its engine facts.
  - **The second cause** (owner's live check, 2026-10-06): the saved rope is
    slightly stretched under gravity, and the solver refused to rebuild it
    (`invalid_spec`). Fixed in the same file.
  - **Live check 1 passed** in three places: two locations at different
    heights, and a sloping rope draped over a house roof. Each rope came back
    as saved, and the player stayed attached.
  - **Live check 2 (`--load-savegame`) passed:** the player was attached
    after the load.
  - **Checks 3 to 6 passed.** In check 5 the descent was jerky; that is not
    investigated now (owner).
  - **Check 7 not run** (owner's decision): no old save made while holding a
    rope was kept.
  - **Check 8 passed:** a save made while drifting down was still drifting
    down after the load.
  - **Check 9 passed:** ropes not held at the save unfurled again and were
    climbable, both a straight one and one draped over a slanted roof.
  - **Check 10 passed:** after loading far from a rope and walking back, the
    rope appeared.
  - **Check 11 passed:** after picking up a rope's arrow, the rope stayed
    gone through a save and load.
  - **Check 12 passed:** a save made while sinking with levitation disabled
    re-attached with both effects owned, and no damage was taken.
  - **Found in check 12:** while sinking attached, the climbing camera stays
    at the re-attach height. It follows the climbing position on the rope,
    not the body. Changing perspective brings it back.
  - **Deferred** (owner, 2026-10-06), with design notes in the
    [Rope Arrow tracker, B3](docs/ROPE_ARROW_TRACKER.md#b3-losing-flight-while-attached-a-jerky-sink-and-a-stuck-camera), along with check 5's jerky sink.
  - **Step 10 Part 2's required live checks are done.** Check 7 was not run,
    Optional check 13 is closed (owner, 2026-10-06), covered by what checks
    5 and 12 showed.
- **The Climbing menu group** now holds:
  - **Climbing speed** and **Descending speed**, both maximums;
  - **Grab distance**;
  - **Race weight affects climbing speed** (Off / On);
  - **Ready weapon or spell after letting go** (Off / On);
  - **Activating the rope's arrow** (Pick up / Ask).
- **Formats.**
  - PLAYER save schema 6 (Part 2). It still loads schemas 4 and 5. The
    2026-10-06 fix does not change any format.
  - GLOBAL save schema 1 (Part 2); descriptor schema 2.
  - Mount result schema 2: the mount result carries the climb limits.
- **Validation.** 852 tests pass, and LuaLS is clean for the Rope Arrow
  files (2026-10-09, in this repository). The save/load
  harness now sends the engine's load order, `onInactive` before `onActive`.
  Before, it never sent `onInactive`, so the tests missed the detachment.
- **Ropes and attachments across a save and load:** built and installed
  2026-10-04 (Part 2). Re-attaching after a load failed live at first;
  the fixes of 2026-10-06 (above) passed the live checks. Before Part 2,
  after loading, every deployed rope was gone, and a player saved while
  holding a rope fell.
  - This is Milestone 5 work.
  - **Owner decision (2026-10-03):** a player saved while attached is
    re-attached to the rope after loading, to prevent fall damage or death.
  - **The design is done** (2026-10-03): saved ropes, re-attachment, and a
    safe SlowFall drift down when re-attaching fails. It went through five
    revisions and four reviews by Astra:
    [persistence design](docs/ROPE_ARROW_PERSISTENCE_DESIGN_2026-10-03.md).
  - Implemented 2026-10-03 and 2026-10-04 in three parts: Part 1, the
    pick-up fix, and Part 2 (see their sections).

[Visual and physical contact research](<C:/Users/pc/Documents/Codex/OpenMW-Workspace/rope-arrow/docs/RENDER_RAY_CONTACT_RESEARCH.md>)
records the current ray behavior, verified OpenMW API constraints, and proposed
implementation strategy. The first [registered arrow impact prototype](docs/RENDER_IMPACT_PROTOTYPE.md)
is implemented and **user-confirmed working in OpenMW on 2026-09-26**.
It remains disabled by default in source. The separate
[combined rope-contact prototype](docs/RENDER_CONTACT_PROTOTYPE.md) is implemented and
**user-confirmed working in OpenMW on 2026-09-26**, with its functionality gate
accepted. It remains opt-in. It adds bounded onFrame visual/physical contacts across construction,
solving, guides, publication and mounted routes, with separate certification age.
Deterministic tests and an isolated OpenMW tree-contact smoke run are recorded;
individual results for the broader visual/climbing/lifecycle/performance matrix
are not recorded by this general user confirmation.

The [runtime/performance follow-up](docs/RENDER_CONTACT_VALIDATION.md) now records
matched exterior captures, native mounted/lifecycle checks and four tree models.
It fixes removed anchors that remained resolvable, bounds exact query reuse to
one frame, and records 407 passing consumer tests plus clean LuaLS for 23 modules.
Query reuse reduces engine calls; measured handler timing varies across runs.
The report separates completed checks from remaining projectile, landing,
appearance and full-traversal observations. Both prototypes remain opt-in.

After receiving both opt-in commands, the user again confirmed **"confirmed it
works"** on 2026-09-26. This confirms the enabled setup in general gameplay;
individual remaining checks are listed in the validation report. This note
changes documentation only and does not change defaults or rerun validation.

The earlier Milestone 4 checkpoint passed 387 deterministic Lua 5.1 tests,
but **Milestone 4 remains incomplete until its OpenMW live exit gate passes**.
ROPE-10 now uses [close, verified mounting](docs/ROPE_ARROW_MOUNT_FIX.md):
Attach compares grab heights before adding distance and holds movement through
the initial teleport. Climbing starts only after placement and acknowledgement
agree and proximity/clearance are rechecked. 66 new mount regressions pass.
The user confirms **"confirmed it works and is much better"** on 2026-09-16;
ROPE-10's reported symptom is resolved. Broader camera/geometry/remount checks
remain in Milestone 4. The loaded policy is `closest_verified`. This confirmation
changes documentation only; the verification counts above are unchanged.
The user confirms disappearance and chasm attachment are solved with the current
collision-only policy. Live profiles identify long publication holds; clear
sections can now advance while an obstructed section stays back. This change
improved the first live result, with distracting pauses remaining. A
subsequent timing fix keeps steady 30 Hz sample deadlines and reduces test-roof
holds to 33–50 ms. The user then confirmed **"that works better."** Broader
geometry/recovery/climbing checks remain; the 33–50-ms figures are test results,
not a new in-game timing capture.
[Optional profiling](docs/ROPE_ARROW_PERFORMANCE.md) distinguishes update
cost from held fallback poses; timing is off by default.
ROPE-2 now searches for supported walkable terrain toward the original firing
position when nearby steep ground would shorten deployment. It measures a swept
route and uses full configured length when no endpoint can be verified. See
[terrain sizing and live checks](docs/ROPE_ARROW_TERRAIN_DEPLOYMENT.md).
Update Arrow Stick and Rope Arrow together and fully restart for new shots.
The user confirms terrain sizing works. ROPE-3 now adds checked mounting offsets
and standing-height grabs for slopes/tapered trunks, plus checked outward/inward
clearance adjustment while climbing around obstructions. Impossible grabs show
a brief explanation. [Climbing clearance](docs/ROPE_ARROW_CLIMB_CLEARANCE.md)
has deterministic coverage; its in-game acceptance checks remain pending.
The latest [clearance decision correction](docs/ROPE_ARROW_CLEARANCE_DECISIONS.md)
requires a complete route before moving outward, retracts during clear descent,
and avoids forcing maximum spacing at a rope tip without a landing. Optional
decision tracing is available for live retesting. [Native corridor refinement](docs/ROPE_ARROW_CLEARANCE_REFINEMENT.md)
now checks smaller body regions when a broad sphere would stop an otherwise clear
climb. `I.RopeArrowPlayer_v1.clearanceTraceText()` prints readable recent evidence.
The user reports this is working better. The accepted clearance guards remain;
broader climbing acceptance checks are still open.
The user rejected the native walking-suppression trial. Automatic adjustments
and rejoining now use [checked attached teleports](docs/ROPE_ARROW_TELEPORT_ADJUSTMENTS.md),
with neutral controls and unchanged facing. One checked leg executes at a time;
ordinary climbing and orbit remain native. The animation hook is removed and
its experimental engine-setting override has been restored to the prior default.
Fully restart, then confirm `I.RopeArrowPlayer_v1.status().clearanceRecovery`
returns `checked_teleports`. Live movement/camera acceptance remains pending.
The [sloped-descent facing fix](docs/ROPE_ARROW_FACING.md) keeps body yaw
toward the rope while signed native movement follows its path. Large orientation
changes align before moving. Fully restart and confirm `I.RopeArrowPlayer_v1.status().traversalFacing`
returns `rope_relative`. Descent, reversal and orbiting have deterministic
coverage. The user confirms the player now continues facing the rope during
descent; broader reversal/orbit/clearance/cleanup checks remain open.
The [camera-release correction](docs/ROPE_ARROW_CAMERA_RELEASE.md) preserves
the current view by aligning the player's native look before restoring the
original camera mode. Movement and owned Levitate release immediately; the
camera alignment wait is bounded to 0.25 seconds with interruption/reload cleanup.
After a full restart, `I.RopeArrowPlayer_v1.status().cameraReleasePolicy` should
return `aligned_view`. The user confirmed the reported shoulder-directed twist
fixed in-game on 2026-09-15; broader Milestone 4 release checks remain open.
The [ROPE-6 attachment/timing corrections](docs/ROPE_ARROW_DETACH_FIX.md)
preserve the selected attachment on shallow/horizontal rope spans and validate
bounded movement while progress reports are in transit. Fully restart and check
`attachmentRecovery == "continuous_candidates"` and
`progressValidation == "bounded_frame_travel"` in PLAYER status. If an unintended
release remains, `I.RopeArrowPlayer_v1.detachTraceText()` prints the retained
pre-cleanup state. These corrections pass deterministic acceptance. Subsequent matching live traces exposed
a clearance rejection near radius 96. Checked moves now confirm the exact lift
corner before crossing; after restarting, also confirm
`clearanceCornerPolicy == "confirmed_waypoint"`. Detach traces include confirmed
and requested radii. The user confirms the corner fix worked, with one remaining
ground/bottom case. [Descent now stops while staying attached](docs/ROPE_ARROW_BOTTOM_STOP.md)
at the lower end or supporting ground. Holding Down or releasing it keeps the
player stationary; Up resumes climbing and Activate detaches. Automatic bottom
release is removed. The user confirmed **"Yeah that works"** on 2026-09-15.
ROPE-6 is resolved for the reported symptoms, alongside ROPE-7/8/9; the wider
Milestone 4 matrix remains open. The loaded policy is
`bottomStopPolicy == "hold_attached"`. See [today's session record](docs/SESSION_2026-09-15_ROPE_ARROW.md).
The current [contact experiment](docs/ROPE_ARROW_CONTACT_EXPERIMENT.md)
temporarily disables persistent corner guides and automatic resting by default
to investigate unwanted attachment across a chasm. Normal collisions, gravity,
the arrow pin and climbing remain active. `setContactMode("awake")` enables
guides without resting; `setContactMode("baseline")` restores prior behavior.
Switch while detached. The user confirms the chasm outcome is resolved; the
individual roles of guides and automatic rest were not isolated in that report.
The newest accepted anchor deploys a collision-aware rope with 2-32 active
links at nominal 37.5-unit spacing, terrain length selection, and an opaque non-glowing light-tan
BeamFX material. Activate mounts a nearby visible segment after distance,
line-of-sight, and clearance checks; forward/backward input climbs or descends
the stabilized rope path through native Levitate movement and non-teleport
GLOBAL progress validation; and Jump or Activate releases everything through
one cleanup path. Automatic distance adjustments and recovery require checked
teleport routes and engine confirmation. The mounted camera
retracts immediately around geometry and recovers outward smoothly. Descent
holds at the bottom or ground until manual release; top dismount tests clearance.
Native input scales with the actor's modified Speed, total Levitate, and
encumbrance to stay within climb and orbit limits. Mount validation handles
inclined and horizontal rope sections, and camera sweeps accept OpenMW's native
vector values. Construction checks nearby world geometry separately from
terrain length selection so particles start above interior floors and roofs.
In baseline/awake modes, Verlet **1.11.0** separates world-space bends from material particles. Hanging
weight can draw material over the edge while masses and rest lengths remain
unchanged. Fixed-rate feeding and exact particle bend pins are retired.
Discovery verifies both corner faces and incident links, and publication checks
the entire visible path. A resting rope keeps checking its route and supports
and wakes when they change. See [the implementation and live checklist](docs/ROPE_ARROW_SLIDING_GUIDES.md).
The user reports that rope behavior is **"much much improved."** The full
settling and climbing matrix remains open. See [current bugs and refinements](docs/ROPE_ARROW_BACKLOG.md)
for the solved disappearance report, implemented and user-confirmed steep-terrain length selection,
extra climbing clearance at ledges, solved chasm attachment and remaining
pause/recovery validation.
A [publication-continuity mitigation](docs/ROPE_ARROW_PUBLICATION_CONTINUITY.md)
now rechecks the last clear pose during blocked deployment so it can stay
visible. The user confirms disappearance is solved. The fallback can still
hold obstructed sections; separate pose-age and whole-pose-hold diagnostics
now distinguish partial progress from a completely unchanged visual.
The earlier near-vertical yaw fix and smoother native movement passed focused
live checks. The user now also confirms the sloped-descent facing symptom is
resolved. Broader live regressions remain open. Custom rope-climbing animation assets
remain a later enhancement.
With forward/backward released, left/right input faces the actor toward the
rope and uses native collision-resolved strafe to orbit around it. The selected
side becomes the preferred top-dismount direction. Focused live testing
confirmed this interaction works correctly.
Bounded particle and link sphere sweeps keep checking untouched spans as well
as current contacts. Material points slide through verified bends; a grounded
tail can retain slack instead of being forced through by a fixed feed rate.
On construction, the first four free rope points also receive a rapidly fading
one-time impulse opposite the recorded firing direction. This makes the rope
unfurl back toward the shooter and away from the impact surface before gravity
takes over.
The rope's fixed point is 38 units behind the true impact along the arrow
shaft, placing it about one third of the vanilla Iron Arrow's length forward
from the feathered tail. The arrowhead remains at the impact and top-dismount
placement still uses the real struck surface. Live testing confirmed the
attachment looks correct and that moving it away from the impact site helps
keep the upper rope clear of nearby geometry.
Rope simulation now uses approximately `-627.12` world units per second squared of downward
acceleration, matching OpenMW's native gravity scale, while retaining drag
`1.5`. This replaces the gentler `-300` BeamFX example preset; the faster
descent is deterministic-tested and a live OpenMW retest confirmed that it
looks much better.
At sharp roof drop-offs, cached contact planes now constrain the direction of
adjacent rope-length corrections. A supported node can still slide along or
separate from the roof, but the length solver no longer pushes it back through
the same surface for collision projection to undo. This contact-aware solve is
deterministic-tested and awaits a focused live retest.
Retrieval, multiple simultaneous visual ropes, and anchor save/load
reconstruction remain out of scope until Milestone 5.

## Milestone 4 remaining live validation

- Retest the implemented publication recovery on taller objects and changing obstructions.
- Retest the implemented walkable-terrain endpoint selection on steep hills and mountains.
- Retest the implemented checked clearance teleports around ledges and close geometry.
- Standstill mount and immediate climbing without a run/jump workaround.
- Complete gravity cleanup coverage across every detach/reload path; the basic
  ownership, idle stability, detach, and balance checks passed live.
- Native Levitate traversal and camera restoration in both starting camera
  modes, including curved ropes and nearby geometry.
- Same-rope remount after manual detach, including from the bottom stop.
- Terrain, roof/ledge, interior, and no-terrain adaptive-length cases.
- Link-level ledge draping, including a ledge lying entirely between two rope
  particles; confirm the rope remains climbable above and below the bend.
- Initial shot-direction expulsion at head-on and shallow impact angles; confirm
  the upper rope clears the impact wall without excessive swinging.
- Opaque non-glowing appearance under representative lighting and fog.
- Finish the 1.11.0 sharp-roof checks: visible settling, hanging-tail slack
  removal, grounded tails, clear fresh samples and correct guide release.
- Curved-rope adherence, obstruction safety, top dismount, bottom stop/manual release, and the full
  death/teleport/cell/reload cleanup matrix.

## Requirements and order

- OpenMW 0.51.0 or newer;
- BeamFX API 1.10 or newer;
- the compatible Arrow Stick build (`../Arrow Stick` in the workspace, not
  in this repository);
- for the climbing animations, OpenMW's **Use Additional Animation Sources**
  (Launcher > Settings > Visuals > Animations; `use additional anim sources`
  in `settings.cfg`). Without it OpenMW does not load `animations/`, so the
  clips are missing: Rope Arrow prints one `Rope Arrow:` line, plays no clip,
  and climbing works as it does without animations;
- OpenMW Impact Effects is optional.

Enable the manifests in this order, with Impact Effects before Arrow Stick if
it is installed:

```ini
content=RopeArrow.omwaddon
content=beamfx.omwscripts
content=ArrowStick.omwscripts
content=RopeArrow.omwscripts
```

`RopeArrow.omwaddon` must be loaded after `Morrowind.esm` and requires a full
OpenMW restart when first added. The scripts must remain after Arrow Stick so
the registration interface exists when Rope Arrow loads.

Milestone 4 adds `scripts/RopeArrow/shared/climbing.lua`. Fully restart OpenMW
once after updating from Milestone 3 so the new loose file enters the VFS
index; `reloadlua` cannot discover files created after process startup.

The ammunition is not yet distributed through shops or leveled lists. For the
Milestone 1 smoke test, add it from the game console:

```text
player->additem "ropearrow_arrow_01" 10
```

The stable contracts and current smoke tests are documented in
`docs/ROPE_ARROW_CONTRACTS.md`, `docs/ROPE_ARROW_MILESTONE_1.md`,
`docs/ROPE_ARROW_MILESTONE_2.md`, `docs/ROPE_ARROW_MILESTONE_3.md`, and
`docs/ROPE_ARROW_MILESTONE_4.md`. The sharp-edge
solver research, online references, attempted fixes, and live diagnostic history
are in `docs/ROPE_ARROW_VERLET_COLLISION_RESEARCH.md`.

## Credits and license

Rope Arrow is free software under GPL-3.0-or-later (see `LICENSE`). It began
in the GPL-3.0-or-later BeamFX repository. The Arrow Stick
adapter retains its original credits. The ladder documents are design
references only and no code is copied from them.

The rope climbing animations are DubiousNPC's, from Parkourwind (the Flow
Moveset Framework), and Rope Arrow distributes them with permission (the
owner, 2026-10-14, #17). `animations/xbase_anim/RopeArrow_rope.kf` and
`animations/xbase_animkna/RopeArrow_rope_kna.kf` are Parkourwind's normal and
beast KFs with only their text keys changed: `pwropeidle`, `pwropedwn`,
`pwropeup` and `pwropeup2` are renamed `ra_rope_idle`, `ra_rope_down`,
`ra_rope_up` and `ra_rope_up2`. The mantle and ledge-hang groups are kept under
new names (below), and the other groups' keys are dropped.
`tools/derive_rope_clips.py` makes them from the owner's 2026-10-20 source
files, and `tools/derive_rope_clips.json` records the source and derived hashes.

Under **Climbing animation > Climbing up animation**, **Ascent 1** plays
`pwropeup` and **Ascent 2** plays `pwropeup2`. Ascent 1 is the default. A
change takes effect on the next grab; it also selects the ascent used on a
mantle's approach and a slope finish. Both use the existing speed rule with
their own cycle lengths (1.0 s and about 1.167 s).

The mantle and ledge-hang animations are DubiousNPC's too, from the same
Parkourwind KFs: `pwmantle1` to `pwmantle3` are renamed `ra_mantle1` to
`ra_mantle3`, and `pwwallhangidle` is renamed `ra_ledge_hang` (F2 stage 2,
#17). Parkourwind's licence is now the GNU AGPL v3. Whether the permission
given for the rope clips covers these clips is being confirmed with
DubiousNPC (O17, #17); until it is, they are not distributed.

**Root-motion climbing (2026-12-17).** The rope now plays Parkourwind's own `[pw]` groups from the owner's tweaked climb, which carries root motion, in place of the `ra_` set:

- `animations/<skeleton>/xRopeArrowCLIMB.kf` (`xRopeArrowCLIMBkna.kf` for beasts) holds `pwropeidle`, `pwropedwn`, `pwropeup` and `pwropeup2`. Each moving loop advances `Bip01` about 200 units forward per loop (up 1.967 s, up2 2.333 s, down 1.933 s). The ladder groups' text keys are dropped, so FLOW's ladder keeps FLOW's own clips. The file name sorts after FLOW's `xParkourwind2CLIMB.kf`, whose `pwrope*` groups have no root motion: the engine takes a group from the last KF it added, and it adds a folder's KFs in sorted order.
- The mantle and ledge hang play `pwmantle1` to `pwmantle3` and `pwwallhangidle` from `xParkourwind2MANTLE2.kf`, the same file FLOW ships. The start-up sweep no longer cancels them, since FLOW plays them too.
- **Full body** (now the default) gives the legs and the root to the moving loop in a third-person view, at the climbing speed divided by the loop's root speed, so the clip moves the body with or without OpenMW's "Player movement ignores animation". The climb then travels only forward, facing up to climb and down to descend (`climb_core`'s forward-only steering): the engine carries a forward clip forward whatever the command's sign. The idle, the ledge hang, the mantle's clips and every first-person clip keep the legs below Movement, as Hybrid does, so circling the rope, a mantle's finish and a first-person climb move on the engine's walk.
- A first-person grab keeps first person: no switch to the orbit camera. Third person still uses it. In first person, Ascent 2 plays Ascent 1 (the first-person set has only `pwropeup`).
- `RopeArrow_rope.kf` and `RopeArrow_rope_kna.kf` (the `ra_` set) are no longer used.

AnimRefresh is retired from Rope Arrow (design 6.6, 2026-12-11): a model rebuild is seen through `I.AnimationController`'s playBlended handlers (`presenter.watchRebuilds`), as FLOW v1.3e and Hookshot's beta do, and the unused AnimRefresh subscription is removed. Rope Arrow no longer ships or loads it.

## September 21 audit implementation

The four audit findings are implemented: valid Cod3x contexts, one smoothing pass per inverse candidate, reuse of matching actual-corridor checks within a controller call, and lease renewal for unchanged published geometry. PLAYER sampling remains at 30 Hz. Mounting, native movement, clearance, camera ownership and schema-4 restoration now live in `scripts/RopeArrow/player/mountedController.lua`; the PLAYER entry point owns simulation and sample publication. Rope appearance conversion lives in `shared/visualPublication.lua`.

See [implementation results](docs/ROPE_ARROW_AUDIT_IMPLEMENTATION_RESULTS_2026-09-21.md) and [profiling](docs/ROPE_ARROW_PERFORMANCE.md). Standalone validation passes; the new live OpenMW matrix remains pending. New loose Lua modules require a full OpenMW restart after installing this build.

The [current-source audit follow-up](docs/ROPE_ARROW_CURRENT_AUDIT_IMPLEMENTATION_2026-09-21.md)
adds camera-query failure cleanup, position-only smoothing probes and preparation
reuse within individual movement/progress decisions. The sample event protocol
is unchanged; optional `sampleEvent` timing isolates its send boundary for native
profiling before considering a compact heartbeat. These changes still require
the live camera, movement and performance acceptance checks.

## September 29 performance implementation

The [2026-09-29 performance plan](docs/ROPE_ARROW_PERFORMANCE_IMPLEMENTATION_PLAN_2026-09-29.md)
is implemented; see the [results](docs/ROPE_ARROW_PERFORMANCE_IMPLEMENTATION_RESULTS_2026-09-29.md).
The mounted inverse search evaluates distance only between full candidates:
bit-identical results, about 4.6 times faster and 17 KiB instead of 503 KiB per
canonical lookup. In the opt-in combined prototype, the frozen mounted route is
recertified every 1/30 second instead of every frame (16 instead of 32 rendering
rays per mounted frame at 60 Hz), while supports and the anchor are still checked
every frame. Build failures now report the real witness reason, load and new
ropes clear `lastBuildFailure`, and toggling the prototype while profiling no
longer fails the frame. Retired particle-pin and fixed-rate helpers are deleted.
**436 consumer tests pass** and LuaLS is clean for 23 modules. Native captures
were repeated on the final source; the live gameplay checks in the results
report remain pending.

## September 30 settings menu

Options → Scripts now lists a **Rope Arrow** page. `scripts/RopeArrow/menu.lua`
registers the page; `scripts/RopeArrow/settingsGlobal.lua` registers its groups
in permanent global storage, so both PLAYER and GLOBAL read the same values.
The groups therefore appear once a game is loaded, not on the main menu.
Definitions, ranges and validation live in `shared/configuration.lua`; text is in
`l10n/RopeArrow/en.yaml`.

| Group | Setting | Range | Default |
| --- | --- | --- | --- |
| Climbing | Climbing speed | 16–512 | 160 |
| Climbing | Descending speed | 16–512 | 200 |
| Climbing | Grab distance | 32–256 | 96 |
| Rope | Rope length | 256–2048 | 1200 |
| Rendering rays | Rope contacts | Physics rays / Rendering and physics rays | Physics rays |
| Rendering rays | Arrow impact | Physics rays / Rendering and physics rays | Physics rays |

A stored value outside its range keeps the default and prints a
`Rope Arrow: ignoring setting …` line to the log. Changes made while holding a
rope apply after letting go: PLAYER keeps its settings for the whole attachment,
and GLOBAL judges an accepted climb by the speeds recorded when it accepted the
mount. Without that, lowering the climbing speed mid-climb rejected the next
progress report and dropped the player (covered by `tests/rope_arrow_settings.lua`).
Options for the attachment-list features (maximum distance from the rope, ledge
climbing, push-off) are added with those features.

The two **Rendering rays** choices switch the opt-in
[combined rope-contact prototype](docs/RENDER_CONTACT_PROTOTYPE.md) and Arrow Stick's
[render-impact prototype](docs/RENDER_IMPACT_PROTOTYPE.md) for the rope arrow. They
replace the console commands `setRenderContactPrototype` and
`setRenderImpactPrototype`, which still work but last only until the next load.
PLAYER applies the stored choices at startup, again after every load (loading
used to switch both prototypes off), and when the menu changes them. A rope
contact change rebuilds the current rope, so it waits until no rope is held. A
prototype halted by a scene-query failure stays halted until the next load
unless its choice is changed. The arrow impact choice needs the Arrow Stick
build included with Rope Arrow; otherwise PLAYER logs that it cannot apply it.

**442 consumer tests pass** and LuaLS is clean for the 21 Rope Arrow files.
The two scripts and the `l10n` folder are new files: fully restart OpenMW after
installing. **The owner confirmed the menu works in OpenMW on 2026-09-30,
with the Rendering rays group installed.** Which individual options were
exercised was not recorded.

## September 30 straight-span jerking fix

The owner's [live trace](docs/ROPE_ARROW_STRAIGHT_SPAN_TRACE_2026-09-30.md)
of an ascent on a straight span recorded 43 rejoin teleports and 33 authority
clamps in about a second of climbing, with GLOBAL rejecting nothing. Height
samples show native ascent at 180–245 units/second against the 160 limit and
a 4.4-unit step back down while Up was held. Native movement outran the
arclength GLOBAL had approved; the controller clamped its target behind the
player, and at 12 units of error a rejoin teleport pulled the player back. The
descent in the same trace changed none of these counters.

`player/mountedController.lua` now:

- measures the distance each native traversal command actually moves the
  actor, between two frames of similar length, and slows later commands in
  that direction when the engine is faster than the fly-speed formula. This
  compensates for the observed mismatch; why native movement exceeds the
  formula is still unexplained. The correction only ever slows commands.
- holds traversal once the actor reaches the farthest arclength GLOBAL
  currently accepts. A command can still overshoot within one frame (while the
  speed is being measured, or across a hitch); the controller does not correct
  that backward, it waits until GLOBAL's reach catches up.
- observes the actor's own arclength when recovery lags behind it in the
  direction of held input. Recovery prefers an authority-admissible candidate,
  so an actor just past GLOBAL's reach used to observe as the last confirmed
  position, up to 32 units behind it.
- never lets a rejoin pull the actor back along the rope, against held
  climbing input, while GLOBAL's reach can still catch up with the actor on the
  rope. Sideways rejoins, recoveries beyond the farthest reach GLOBAL can grant,
  and overshoot past the rope's top still teleport.

The padded ascent pre-check is unchanged. The trace showed it blocking only at
the overhang where the climb ended. The current detour planner needs advance
clearance detection, because its conservative body envelope rejects routes
planned after contact; removing the pre-check broke outward ledge detours.

`tests/rope_arrow_straight_span.lua` climbs a clear straight span with the
fixture engine 1.5 (Speed 100) and 2 (Speed 50) times faster than the estimate,
in both camera modes at 10, 15, 30, 60 and 144 FPS, in runs of varying frame
times with a 0.15-second hitch, and with frame times changing every frame. Six
further cases disable the speed correction so the hold and the deferred rejoin
act alone. The original controller fails 33 of these cases by stepping back
down (Speed 100 at 1.5x: 11 steps of up to 28 units, 136 units climbed in two
seconds). The first version of this fix failed 18 of them; Astra's review found
the 15-FPS case, a 30-unit step back down. With the current fix no case steps
back down or rejoins. After a 0.15-second hitch the climb pauses about 0.1
seconds, because the next check sees GLOBAL's reach advance only by the next,
shorter frame.

The crest top-dismount cast baseline changed from 6226 to 5830 casts with the
same radii: the observation now follows the actor to the rope top, so the rejoin
that pulled it back before dismounting is no longer needed. The dismount
completes on the same frame. The other cast baselines are unchanged.
**478 consumer tests pass**; LuaLS is clean.

Live retest, after a full restart: `I.RopeArrowPlayer_v1.status()` should report
`authorityPacing == "measured_speed"` and `climbObservation == "follows_actor"`.
Repeat the trace; `realignmentTeleportsSent` and `climbObservationClamps`
should stay near 0 on a straight span, and `nativeSpeedScaleClimb` reports how
much faster the engine climbs than the formula.

**Owner retest, 2026-09-30:** the second revision reported `measured_speed`,
`follows_actor`, a speed scale of 1.0004, and no rejoins, clamps, deferred
rejoins or authority holds; GLOBAL rejected nothing. The steps back down are
gone. The climb was "much better but still somewhat stilted"; see the next section.

## September 30 near-vertical animation fix

After the retest above, the owner reported that the movement animation is
interrupted and restarts while climbing a straight rope, but plays through on a
rope stretched along a slope.

**Cause.** The controller faces the rope and turns the rope's direction into
pitched forward/backward movement plus strafe. On a nearly vertical rope the
forward part is tiny and its sign follows the rope's kinks. A positive sign
means walking forward while looking up, a negative one walking backward while
looking down; both climb. Each kink therefore flipped the pitch by about half a
turn, held movement for a frame while it turned over, and switched OpenMW 0.51
between WalkForward and WalkBack (`character.cpp` picks them from the sign of
forward movement while flying). On a slope the forward part is large and keeps
its sign. The existing tests used perfectly vertical ropes, where the sign never
changes. In the fixture, kinks of only 0.25 units toward and away from the
climber caused 23 animation changes in three seconds and a 6% slower climb.

`shared/climbing.lua` and `player/mountedController.lua` now:

- keep the pitch side (looking up, or looking down) while the rope is within
  about 14.5° of vertical, so climbing walks forward and descending walks
  backward, as on a perfectly vertical rope;
- steer toward the body target over the 24-unit lookahead instead of following
  each kink. A sideways component the held side cannot produce is dropped, so the
  command never exceeds the speed limit;
- change the side, once, where the rope genuinely bends beyond that band, where
  the rope over the next 96 units leans against the held side by more than about
  2.3° (so a tilted rope gets the matching side at once), or where drift the held
  side cannot correct reaches 6 units, half the rejoin threshold.

Slopes and ropes leaning beyond the band are followed exactly, as before.
`status()` reports `traversalPitch == "held_near_vertical"`, the current
`traversalPitchSide`, and the counters `traversalPitchSideChanges` and
`traversalAlignmentHolds` (frames held to turn before moving).

In the fixture, kinked hanging ropes (0.25 to 3 units) now play one movement
animation for the whole climb and descent at 15, 60 and 144 FPS, with and
without delayed turning, in both camera modes, and climb at full speed. The
trade-off is drift: the actor no longer copies every kink, and stays within
0.3–1.7 units of its target on 0.25–1-unit kinks and within 4.9 units on 3-unit
kinks (before: 0.25–2.9 units). Straight ropes, ropes tilted 5°, and 35°, 60°
and 80° slopes are unchanged.

`tests/rope_arrow_straight_span.lua` adds 30 cases and
`tests/rope_arrow_facing.lua` two unit tests. With the previous controller in
place all 32 fail: every kinked-rope case on its movement-animation assertions,
the two tilted-rope cases only because their status fields are new.
Three existing assertions changed, each with a comment: two command magnitudes
in `rope_arrow_milestone1.lua` may now be slightly below the limit (by 0.002%);
the ledge-crossing cast baseline keeps its count, radii, spans and four
clearance teleports at the same frames, but its digest changed because positions
shift by a few units; and at 15 FPS the ordered ledge crossing now needs one
clearance teleport instead of five, because the drift that triggered the
retract-and-outset cycle no longer occurs. **513 consumer tests pass**; LuaLS is
clean for the 21 Rope Arrow files. Evidence and the probes are in
`.tmp/rope-arrow-traversal-animation-2026-09-30/`.

Changed runtime files: `shared/climbing.lua`, `shared/constants.lua` and
`player/mountedController.lua`; no new files.

**Owner retest, 2026-09-30:** the problem persisted, and where the player could
not move because of obstacles the player spun uncontrollably. See the next section.

## September 30 spinning fix and motion recorder

**Cause.** Dropping a lean, and every exactly vertical rope, commanded a pitch of
exactly ±π/2. OpenMW 0.51 stores actor pitch as a float clamped to `±osg::PI_2f`,
and Lua's `rotation:getYaw()` does not return the stored yaw: it rotates the
forward axis by the actor quaternion and takes `atan2` of the horizontal part
(`objectbindings.cpp` `toQuat`, `utilpackage.cpp`, `Misc::toEulerAnglesXZ`).
Pitched straight up that part is only float rounding, so the yaw read back was
noise, up to 177 degrees wrong. The controller saw a misalignment that did not
exist, held movement and turned to correct it, every frame. Blocked, it never
moved again, so it spun. Climbing, it stopped on those frames, so the
animation kept restarting. The fixture had returned yaw directly, so no test saw it.

`tests/rope_engine_rotation.lua` now reproduces the engine's float storage,
clamp, quaternion and read-back (it returns ordinary angles exactly, and at
pitch π/2 reads yaw up to 177 degrees wrong), and the climb fixture can use it
(`engineRotation = true`). With it, the build installed after the previous
section turns 9,090 degrees in three seconds climbing a rope with 0.25-unit
kinks, and 16,020 degrees in place when an exactly vertical climb is blocked.

**Fix.** Traversal pitch now stops `CLIMB_TRAVERSAL_PITCH_MARGIN` (0.002
radians, 0.11°) short of vertical, where the yaw reads back within 0.0001
radians. Vertical travel leans by the same 0.002 toward the held side: at most
about 2.4 units over the longest (1,200-unit) rope, below the 6-unit side error,
and steering returns it after a reversal. With it the same cases
turn 0 degrees, play one movement animation, and climb at full speed.

**Motion recorder.** Asked for by the owner: it counts how often the movement
animation starts, stops and restarts, as OpenMW reports it, and why the
controller stopped. Enable it, climb, then print:

```
luap
I.RopeArrowPlayer_v1.setMotionTracing(true)
exit()
```

```
luap
print(I.RopeArrowPlayer_v1.motionTraceSummary())
print(I.RopeArrowPlayer_v1.motionTraceText(40))
exit()
```

Each mounted frame records the commanded native controls, the actor's yaw and
pitch as read, the lower-body animation group from `animation.getActiveGroup`
with its time and completion, and which controller counters rose. The summary
reports animation changes, movement-animation starts and stops, restarts
(the time jumping back before 85% completion; a later jump is an ordinary
loop), stops while input is held with their reasons (`turning`,
`waiting_for_authority`, `waiting_for_progress`, `teleport_pending`,
`clearance_blocked`, and so on), and total turning. Counts cover every frame
since enabling, which clears the record; frame lines keep the last 900 frames.
The recorder is `shared/motionTrace.lua` (new file); `openmw.animation` is
required when tracing is first enabled.

**Validation.** **518 consumer tests pass**; LuaLS is clean for the 22 Rope
Arrow files. The kinked-rope tests now use engine rotation and the motion
recorder, and fail on any turning or stop once moving; four new tests hold
climbs and descents blocked by the engine on vertical and kinked ropes. With
the margin set to 0, 24 tests fail: the kinked climbs on their animation,
the kinked descents by spinning in place, and three blocked cases. The margin
changed some exact values, each updated with a comment: the
ledge-crossing and crest-dismount cast baselines (same teleports on the same
frames; the crest takes 20 more refinement casts), a rope-tip position (0.015
units), and four facing assertions about exactly vertical pitch and travel.

Changed runtime files: `shared/climbing.lua`, `shared/constants.lua`,
`player/mountedController.lua`, and the new `shared/motionTrace.lua`; fully
restart OpenMW after installing.

**Owner retest, 2026-09-30:** the spinning is fixed. The owner's first motion
trace (606 frames) showed no animation restarts, but OpenMW played `turnleft1h`
or `turnright1h` for 410 frames, against 181 of `walkforward1h`, and the frame
lines it printed were all recorded while the console paused the game. Near the
top, the owner saw the player teleported far from the rope, and not brought
back close enough while descending again. See the next section.

## September 30 still-hanging turns and distance diagnostics

**Turning while hanging still.** OpenMW 0.51 plays a turning animation for any
yaw change while the actor is not moving, and keeps it for 0.05 seconds
(`character.cpp`, `effectiveRotation`, `mTurnAnimationThreshold`). Holding still,
the controller re-aimed at the rope every frame, by rounding-sized amounts once
facing it. It now corrects the facing only beyond the alignment tolerance (0.1
radians), which traversal already keeps. A new test holds still on a rope with
engine rotation and requires no yaw change after the first turn; without the
change it fails.

**What pushes the player away near the top.** It is not the arrow: OpenMW 0.51
gives weapons, arrows included, no physics object (`MWClass::Weapon` overrides
only `insertObjectRendering`; `MWWorld::Class::insertObject` is empty), and the
clearance checks query only World, Door and HeightMap collision. The geometry
the arrow is in is what blocks the 160-unit-tall body, whose head is 64 units
above the rope point. Two existing rules then explain the report:

- Near the top, a top exit searches outward in 12-unit steps for the first
  radius from which a checked route reaches a landing on top, up to 192 units
  with up to 120 units of lift. In the fixture crest (a wall with a ledge top),
  the recorder shows `top_exit ... goal=168`: the player is moved to 192 units
  from the rope, then lands on top.
- Moving back in uses the full teleport guard, 96 units wide (the native
  corridor is 48). Beside a wall, every radius whose guard reaches the wall is
  refused, so the player stays out until the rope leaves the wall. In the
  fixture the retraction to 24 is refused at the wall face (`retractHit=interior`).

The planned maximum distance from the rope (attachment list items 2 and 3,
owner default 96) would cap the first. With that cap, lips that need more than
96 units need the ledge climb (item 5) instead. The second is the conservative
teleport guard, kept since a narrower one let a teleported actor overlap the
tapered trunk in the fixtures (September 21 clearance tuning).

**Recorder additions.** Paused frames (console open) are no longer recorded.
Each frame line now shows the body offset, the position error, and the actor's
horizontal distance and height from the arrow impact (`arrow=`). Each new
clearance decision is shown with its goal, the chest-to-rope distance, and the
blocker and retraction blocker with their distances from the arrow
(`hitFromArrow`, `retractHitFromArrow`). The summary adds the body offset range,
clearance and rejoin teleports, and the impact position.
`motionTraceEvents(count)` prints only frames where something happened.
**520 consumer tests pass**; LuaLS is clean for the 22 Rope Arrow files. Not
yet tested in OpenMW.

## September 30 obstacle-check settings

The owner finds the obstacle checks far too strict: near walls and objects the
player often cannot move. At the owner's request their sizes are now menu
settings, group **Obstacle checks (experimental)**, so the owner can find out
which values are needed. The defaults are the sizes used before, so nothing
changes until a value is changed. Changes apply the next time a rope is
grabbed. The values are PLAYER-only: GLOBAL repeats no collision query, and they
stay out of the validated settings table (`shared/configuration.lua`,
`constants.defaultClearanceSettings`).

| Setting | Range | Default | What it controls |
| --- | --- | --- | --- |
| Body height | 96–256 | 160 | Height of the checked box above the feet. The fixture's actor is 133 tall. |
| Unchecked height at the feet | 0–64 | 0 | The lowest part of the box, ignored by the checks. |
| Climbing width | 4–64 | 24 | Half-width of the box checked during native climbing, refined near obstacles. |
| Repositioning width | 8–96 | 48 | Half-width of the box checked for every teleport: grab, outset, retraction, rejoin, top exit. |
| Extra width when moving back in | 0–48 | 6 | Added to the repositioning width for retraction. |
| Look-ahead distance | 8–96 | 24 | How far along the rope the climbing check sweeps ahead; steering keeps its own 24. |
| Repositioning check precision | Coarse / Precise | Coarse | Coarse is the check used before; Precise refines its rejected cells as the climbing check does. |
| Minimum size | At least your character's size / These values exactly | At least | Whether the character's collision box (pathfinding bounds) still raises smaller values, as before. |

The box is square and axis-aligned in the world, so its two sides are always
equal. Left and right cannot differ.

**Minimum size.** With the default, a value smaller than the character is raised
to the character's collision box: the repositioning width to its horizontal
half-diagonal plus 2, the climbing width to half of that, and the height to the
box height plus 2 (about 42, 21 and 135 for a box like the fixture's). To try smaller values, choose
"These values exactly". Teleport checks are the only guard against placing the
body inside geometry, so a repositioning box smaller than the character can
place the player partly inside walls.

**Coarse checks.** The coarse teleport check sweeps spheres down and along each
column of the box. A sphere that sweeps into geometry outside the box still
rejects it; that is mainly the floor up to about 24 units below the feet. A
sphere that starts overlapping a wall reports nothing (Bullet sweeps do not
report starting overlaps), which is why the box is also crossed by interior rays.
So beside a wall the coarse check reaches only the repositioning width.
"Precise" refines rejected cells down to the box, at the cost of more collision
queries near obstacles. It also lets the unchecked height at the feet apply to
teleports.

**Evidence.** `tests/rope_arrow_settings.lua` adds six tests:
- the sizes are read, validated (invalid values keep the default and are
  logged) and default to the old profile;
- the minimum-size rule raises values to the body unless set exactly;
- the unchecked height ignores a 20-unit curb in climbing checks, and in
  teleport checks only when precise;
- a rope hanging 40 units from a wall, approached along the wall, cannot be
  grabbed at 48 or 40 units (the interior rays reach the wall) but is grabbed
  and climbed at 32;
- below a shelf, a 16-unit shorter look-ahead climbs about 15 units closer and
  a 20-unit shorter body about 19 higher;
- every value reaches the next grab's profile, not the rope being held.

Every existing test passes unchanged, including the cast baselines.
**526 consumer tests pass**; LuaLS is clean for the 22 Rope Arrow files.

While mounted, `I.RopeArrowPlayer_v1.status()` reports the sizes in force:
`clearanceHeight`, `clearanceFootAllowance`, `clearanceHalfWidth` (climbing),
`clearanceMoveHalfWidth`, `clearanceRetractMargin`, `clearanceLookahead`,
`clearanceMovePrecise`, and `clearanceBodyHalfExtents` (the character's
collision half-extents). Known risk to watch: with a short look-ahead, moving out
around a ledge may fail, because the detour planner needs the player stopped
before contact. Not yet tested in OpenMW.

Changed runtime files: `shared/configuration.lua`, `shared/constants.lua`,
`shared/climbClearance.lua`, `player.lua`, `player/mountedController.lua` and
`l10n/RopeArrow/en.yaml`.

## October 2 GLOBAL rejection reply

Step 2 of the [implementation plan](docs/ROPE_ARROW_IMPLEMENTATION_PLAN.md#step-2-global-rejection-reply).

**Before.** When GLOBAL refused a grab, a progress report, a clearance or
rejoin teleport, or a top exit, it only recorded the refusal. PLAYER found out
by waiting: 0.75 s for a grab (`mount_timeout`), 0.35 s for a report or a
clearance teleport (`climb_progress_timeout`, `clearance_teleport_timeout`),
and a top exit stayed pending until its 0.35 s expiry. A refused request
looked the same as one never carried out.

**Now GLOBAL answers.** A refused request gets the event
`RopeArrow_MovementRejected_v1`: rope ID, climb generation, sequence, which
request it was (`mount`, `progress`, `clearance`, `dismount`), and the reason
code. GLOBAL first checks the request's identity (schema, keys, source, rope
ID, whole-number generation and sequence), before judging the rope or the
sample, so a request refused for an old sample or an unpublished rope is still
answered. It replies only to the current player and only when that identity
checks out; anything else is recorded as before and not answered. The reply is
sent without a protected call: it repeats values GLOBAL already checked, so a
failure would be a bug and is reported as one.

`stale_sample` covers several causes, so the reply also names which check
failed (`detail`): `no_descriptor`, `no_sample`, `unpublished` (the rope is not
currently published through BeamFX), `invalid_anchor`, `descriptor_space`,
`sample_rope`, `sample_space`, `sample_expired`, or `sample_identity` (the
request named a sample GLOBAL had already replaced).

**What PLAYER does.** It first matches the reply to its pending request by rope,
generation and sequence. A reply to an older request is ignored. A matching
reply that fails validation releases the rope (`rejection_reply_invalid`).
Then, by request and reason (the reason classes are in
`shared/contracts.lua`):

| Refused request | Brief or disagreeing reason | Broken attachment |
| --- | --- | --- |
| Grab | Let go at once, no 0.75 s wait | Let go |
| Progress report | Keep the confirmed position; retry as a new request (fresh sample, new sequence) at the normal 0.1 s report interval | Let go |
| Clearance or rejoin teleport | Cancel the plan, skip that distance from the rope for 1.2 s, hold; a second plan refused for a disagreement lets go | Let go |
| Top exit | Back to climbing at once; the next 0.25 s attempt retries | Let go |

The release reason is `global_rejection`, and the detach snapshot records the
request, the reason, its class and the detail. The same matching now applies to
the existing success replies: a grab or progress result for an older request is
ignored instead of releasing the rope (`mount_result_rejected` and
`climb_progress_rejected` remain for a matching result that fails its checks).

**Retries never extend the deadline** (owner decision, 2026-10-02). The 0.35 s
limit counts from the first refused report. While a retry is outstanding the
usual pending-report rules apply: climbing continues within the reach of the
unchanged confirmed position and stops just before the deadline; rejoins,
clearance teleports and top exits wait. If the retry's answer never arrives,
the player lets go at the original deadline (`climb_progress_timeout`, with the
earlier refusal in the snapshot). If no retry could be sent in time, the reason
is `global_rejection`. A second `future` reason in a row lets go at once: a
clock disagreement does not fix itself.

**Diagnostics.**

- PLAYER `status()`: `rejectionHandling = "identity_first"` (this build),
  `lastMovementRejection` (request, reason, detail, class, sequence, and the
  action taken: `detached`, `retrying`, `held` or `returned`),
  `climbProgressRejections`, and the counters `movementRejectionsReceived`,
  `movementRejectionsHandled`, `movementRejectionsIgnored`,
  `movementRejectionsUnidentified`, `movementRejectionReplyFailures`,
  `climbProgressRetriesSent`, `climbProgressRetriesAccepted`,
  `climbProgressRetriesExpired`, `clearanceRejectionHolds`,
  `mountResultsIgnored` and `climbProgressResultsIgnored`.
- `detachTraceText()` ends with `rejection=request/reason/class detail=...
  rejections=...`.
- GLOBAL `rejectionTraceText()` adds `detail=` and `replied=`; its status adds
  `movementRejectionsSent`, `movementRejectionsUnanswered` and
  `forcedRejections`.
- **Live-check aid.** `I.RopeArrowGlobal_v1.forceNextRejection(request,
  reason)` makes GLOBAL refuse the next request of that kind with that reason
  and answer it as any refusal. It accepts only known requests and reasons,
  lasts until used, and a load clears it.

**Live check** (pending). Close the console before climbing; the game is paused
while it is open.

1. A brief refusal is retried and the climb continues. Arm it:

   ```
   luag
   I.RopeArrowGlobal_v1.forceNextRejection("progress", "stale")
   exit()
   ```

   Grab a rope, climb for a few seconds, then print:

   ```
   luap
   local s = I.RopeArrowPlayer_v1.status() local r = s.lastMovementRejection or {} print(s.rejectionHandling, s.mounted, r.request, r.reason, r.class, r.action, s.climbProgressRetriesSent, s.climbProgressRetriesAccepted)
   exit()
   ```

   Expected: `identity_first true progress stale transient retrying 1 1`, and
   no visible interruption while climbing.
2. A broken refusal names its reason. Arm `forceNextRejection("progress",
   "wrong_space")` the same way, grab and climb: the player lets go at once.
   Then `print(I.RopeArrowPlayer_v1.detachTraceText())` in `luap` should show
   `reason=global_rejection` and `rejection=progress/wrong_space/broken`.
3. A refused grab. Arm `forceNextRejection("mount", "too_far")`, then press
   Activate at a rope: no grab, and no short hang first. `detachTraceText()`
   shows `rejection=mount/too_far/disagreement`.

In each case `print(I.RopeArrowGlobal_v1.rejectionTraceText())` in `luag`
ends with `replied=true`.

**Owner's live check, 2026-10-02** (the seven changed files installed on
`J:`):

1. Passed: `identity_first true progress stale transient retrying 1 1`.
2. Passed on the rerun: `reason=global_rejection phase=mounted ...
   pending=progress/climb sequence=2 age=0.0167 ...
   rejection=progress/wrong_space/broken detail=nil rejections=0`. The first
   report after the grab was refused, and the player let go one frame (at
   60 FPS) after sending it, about 4 units into the climb. The first attempt
   was not recorded: the trace was printed after a later release by Activate,
   which replaced it.
3. Passed: `reason=global_rejection phase=mount_pending ...
   rejection=mount/too_far/disagreement`; GLOBAL `reason=too_far ...
   sequence=1 ... replied=true`, handled in the frame the request was sent
   (`at` equals `requestedAt`).

**Validation.** `tests/rope_arrow_rejection.lua` adds 22 tests: the header,
reply identity, reason classes and payload contract; GLOBAL answering (with the
`stale_sample` causes) and never answering a request without a valid identity;
a refused grab; a brief progress refusal retried; repeated disagreement ending
at the original deadline; a repeated `future`; a broken refusal; a lost retry
answer; old and invalid success results; old and invalid refusals; a clearance
leg refused once and then twice; a broken clearance refusal; a refused top
exit; and the live-check aid. With the previous sources all 22 fail, and with
only the previous PLAYER the grab, retry, clearance and top-exit cases fail on
their behavior (still pending, timed out, or still `dismount_pending`).
**548 consumer tests pass**; LuaLS is clean for the 22 Rope Arrow files.
Evidence: `.tmp/rejection-reply-2026-10-02/`. Not yet tested in OpenMW.

Changed runtime files: `global.lua`, `player.lua`,
`player/mountedController.lua`, `shared/contracts.lua` and
`shared/constants.lua`; no new runtime files, and no save data changed.

## October 2 stop recorder (fewer false stops, Phase 0)

Step 6, Phase 0 of the [implementation plan](docs/ROPE_ARROW_IMPLEMENTATION_PLAN.md#step-6-fewer-false-climbing-stops):
measure why climbing stops before changing any check
([design](docs/ROPE_ARROW_LEADING_CLEARANCE_PLAN_2026-09-30.md#phase-0-measure-first-recorder-only)).
**Climbing behavior does not change.** The motion recorder
(`setMotionTracing`) now also records:

- **Which hold stopped each frame**, named by the controller at the place it
  stopped, instead of guessed from counters: `turning` (alignment, including
  the one-frame pitch toward the rope when a climb starts),
  `waiting_for_authority` (GLOBAL's reach), `waiting_for_progress` (a pending
  report near its deadline), `long_frame`, `progress_limit` (a report held
  back by its own pre-check), `teleport_pending`, `top_exit`,
  `descent_stopped`, `clearance_blocked`, `clearance_unknown`,
  `clearance_adjusting`, `plan_invalidated`, `step_blocked` (the per-frame
  step check), `rejoin_gate` (12 units off the rope), `speed_unreadable`,
  `alignment_failure`, `orbit_facing` and `mounting`.
- **The first failed body check** of each frame and where its hit lies: which
  check (`descent`, `step` or the `planner`'s current route), the probe, the
  hit's height above the feet (`h`), its horizontal distance from the line
  through the feet (`r`), and a direction relative to the checked box: `ahead`
  (above the box while climbing, below it while descending), `above`,
  `below`, `beside` (outside the footprint) or `inside` (within the box).
  Compare `h` and `r` with your own body (about 133 tall and 28.5 from centre
  by default) to tell a real obstruction from a box-only one.
- **The planner's answer, separately**: a clear route, a detour (rejoin,
  outset, top exit), a retraction, no route, unknown, or an invalidated plan.
  For no route, which check refused the first route tried: a teleport `leg`,
  the `wide_continuation` (`climbClearance.lua` line 264), the
  `narrow_continuation` (line 269) or the `landing`. Each decision line shows
  it as `routeStage=` with the refusing hit.
- **Physical progress**: how far the actor actually moved along the rope each
  frame (`progress=`), next to what was commanded. A commanded frame that
  moved less than a tenth of the commanded distance is marked `pushing`.
  Teleported distance is excluded.
- **Context** for the speed analysis, once per grab: camera mode, Speed,
  Levitate, encumbrance and capacity, object scale, and the race-weight option
  (`no_option` until step 3 adds it).

A **stop** is a run of frames with Up or Down held and no movement commanded.
The summary counts stops by their first obstruction's direction and the
planner's answer: the first decision made during the stop, else the one in
force when it began. New summary lines:

```
holds: clearance_blocked=234 step_blocked=1 turning=1
progress: alongRope=9.7 commanded=9.7 pushingWithoutProgress=0 frames 0.00s teleports=0
stops=2 by first obstruction and planner: ahead[no_route=1] none[clear=1] noRoute: wide_continuation=1 obstructionFrames=25
context: camera=third speed=50.0 levitate=10.0 encumbrance=0.0/500.0 scale=- raceWeight=no_option
```

That example is the test fixture climbing into a ceiling: the check holds the
player before contact (no pushing), the first obstruction is ahead, and no
route exists because every route's continuation reaches the ceiling. The
`none[clear=1]` stop is the one-frame pitch when the climb starts. The fixture
has no object scale (`scale=-`); in OpenMW it is a number.

**Capturing a route** (for the owner). Enable before climbing; enabling clears
the record. Close the console to climb.

```
luap
I.RopeArrowPlayer_v1.setMotionTracing(true)
exit()
```

Climb the troublesome route, then print the summary and the frames where
something happened:

```
luap
print(I.RopeArrowPlayer_v1.motionTraceSummary())
print(I.RopeArrowPlayer_v1.motionTraceEvents(60))
exit()
```

**Known limits.** The direction is relative to the checked box, which is
square to the world, not to your body. Physical progress compares positions
read one frame apart: with OpenMW's background physics the position Lua reads
can be a physics batch late, so a single frame's progress can belong to the
frame before. The obstruction comes from the mod's own checks; frames the
engine blocks without a failed check show only as `pushing`.

**Validation.** `tests/rope_arrow_stop_recorder.lua` adds 8 tests: the
obstruction placement and planner grouping; the route stage and the planner's
separate current-route blocker; stop, hold, progress and pushing accounting
from synthetic frames; a stop under a ceiling (a hold before contact, ahead,
no route at the wide continuation); pushing counted when the engine blocks
movement the check allowed; travel, context and the long-frame hold while
climbing freely; and a ledge crossing run with and without recording whose
positions, angles, queries and teleports are identical. All 8 fail on the
previous sources. **556 consumer tests pass**, the cast baselines unchanged;
LuaLS is clean for the 22 Rope Arrow files. Evidence:
`.tmp/phase0-recorder-2026-10-02/`. Not yet run in OpenMW.

Changed runtime files: `player/mountedController.lua`,
`shared/motionTrace.lua` and `shared/climbClearance.lua`; no new runtime
files.

## October 2 lurch fix: facing while moving, and a loop-aware recorder

Step 1 of the [implementation plan](docs/ROPE_ARROW_IMPLEMENTATION_PLAN.md#step-1-item-1-retest),
changes 1 and 3 of the
[fix proposal](docs/ROPE_ARROW_STEP1_LURCH_FIX_PROPOSAL_2026-10-02.md)
(revision 3, reviewed twice by Astra).

**The owner's report.** "It felt fine, but the animations seem to lurch and
restart often" (step 1 retest, first person).

**Cause.** OpenMW 0.51 moves the player by the walk animation's root motion,
and in flight its sideways sway (about 3 units either way per one-second loop,
measured from `xbase_anim.kf`) moves the player around the rope. That swung
the facing error past the 0.1 rad tolerance. The controller then stopped for
one frame to turn. OpenMW played a turn animation for that frame (the mod's
Static camera means the engine does not treat the player as first person), and
the walk restarted from its first frame. The restart replayed the same partial
sway, so it happened every 0.75 s in the capture, and the speed correction cut
the command for a few frames each time. The diagnosis, Astra's asset
measurements and Claude's re-checks are in the
[lurch review](docs/ROPE_ARROW_STEP1_LURCH_REVIEW_2026-10-02.md).

**Change 1: facing while moving** (`player/mountedController.lua`
`driveNativeTraversal`, `shared/climbing.lua` `traversalFacingTurn`).

- **No yaw-only stops while moving.** Inside the 0.1 rad tolerance nothing
  turns, as before. Beyond it, the facing is clamped to the edge of the
  tolerance while the climb continues, instead of stopping a frame to turn.
  OpenMW plays no turn animation while moving, so the walk keeps playing.
- **One resolution.** The controls are resolved once, in the facing actually
  commanded. OpenMW applies the rotation before it queues the frame's
  movement, so travel goes where it is aimed.
- **Holds kept:**
  - a pitch change beyond the tolerance (climb start, pitch-side switch,
    reversal) still holds one frame;
  - a rope in the actor's rear half-plane (a facing error of 90° or more)
    turns fully while holding, with the new hold name `facing_inverted`;
  - the largest turn made while moving is therefore just under 84°, which is
    rare.
- **Scope.** Designed and validated for `smooth movement = false`, OpenMW's
  default and the owner's setting. With smoothing on, OpenMW blends the command
  in the pre-turn facing, so that configuration is not validated. The mod does
  not change the setting.
- **Status.** `status().traversalFacing == "clamped_while_moving"`. New
  counters: `traversalMovingTurns` (moving facing corrections) and
  `traversalInversionHolds`.

**Change 3: recorder** (`shared/motionTrace.lua`). Recording only.

- **Loop-aware restarts** from OpenMW's remaining loop count:
  - `loopWraps` counts ordinary loops and never counts as a restart;
  - `resets` counts time going back with comparable counts and no loop used;
  - `unclassified` counts a backward jump without comparable counts;
  - `reentries` counts a walk active again after another group within one
    input episode (one held direction on one attachment), with its cause, the
    intervening group and the hold (`reentryCauses: turnleft/turning=…`);
  - `restarts` is now `reentries + resets`.
- **A new summary line:**
  `facing: movingTurns=… largestMovingTurn=… largestMovingResidual=…
  largestPreTurnError=… reentryCauses: …`.
- **New frame-line fields:**
  - `loops=` (remaining loops);
  - `facing=pre/turn/residual` (`/held` on a holding frame);
  - `xy=(actor)/(rope centre)`;
  - `around=` (the angle around the rope since the grab);
  - `scale=` (measured speed scale);
  - `nextProgress=` (renamed from `progress=`: travel to the next recorded
    frame).
- **Quieter decisions.** A planner decision is printed only when it changes.
- **A log dump.** `I.RopeArrowPlayer_v1.logMotionTrace(mode, count)` writes the
  summary and all retained frames (`mode` `"all"`, the default) or only events
  (`"events"`) to `openmw.log`, through the script's own `print`. A console
  `print` reaches only the console.
  - It is not limited to 120 lines; the recorder keeps the last 900 frames.
  - The first line states how many frames were retained and overwritten; the
    last is `Rope Arrow motion trace: end`.

**Validation.** **604 consumer tests pass** (48 new in
`tests/rope_arrow_walk_sway.lua`); LuaLS is clean for the 22 Rope Arrow files.
Evidence: `.tmp/lurch-fix-2026-10-02/`.

- **The test fixture.** `tests/rope_animation_world.lua` gains optional
  OpenMW-like group timing: Start, Loop Start, Loop Stop, loop counts and
  restart at Start. `tests/rope_arrow_climb_fixture.lua` gains:
  - a synthetic root-motion sway (`rootSway`): a sinusoid, and a
    piecewise-linear profile with the measured extremes and steepest slopes.
    No animation data is copied;
  - an optional one-frame position lag (`publicationLag`).
- **The sway matrix (30 cases).** A covering selection over:
  - three commanded speeds (16, the owner's 137, and 512), set in the menu
    before the grab;
  - climb and descent;
  - five frame schedules (15, 60, 144 FPS, alternating 1/15 and 1/144 s, and
    seeded random);
  - lag on and off, five initial facing offsets, both camera modes and both
    profiles.

  **Required in every case:**
  - the moving residual is at most 0.1;
  - no `turning` hold beyond the climb start;
  - no turn animation;
  - no walk re-entry caused by facing;
  - travel never reverses;
  - the commanded speed matches.

  Uninterrupted runs must also complete two loops and stay within the sway's
  sideways envelope.
- **Other new tests:**
  - the facing rule's boundaries and wrapping;
  - errors just under and over π/2 and past π while climbing;
  - a large turn beside a wall;
  - a horizontal span with disturbed positions;
  - each recorder classification;
  - decision deduplication;
  - the log dump past 120 lines, and its argument checks.
- **Regression proof.**
  - With the previous facing logic, only the status label changed, all 30
    sway cases fail ("only the climb-start pitch holds"), as do the facing,
    wall and horizontal-span cases: 39 failures.
  - With the previous recorder, every recorder case fails: 40 failures.
  - Existing tests unchanged except two, each updated with a comment: the
    facing tests' status label, and the synthetic recorder test, which now
    supplies loop counts.
  - The cast baselines are unchanged.

**Finding for the speed round (step 1, change 2).** With very uneven frame
times (random 7–100 ms), the existing authority pacing pauses the climb
(`waiting_for_authority`) about every half second. Each pause restarts the
walk and replays the start of its sway, so the player drifts around the rope.
These pauses are not facing holds. They do not occur at a steady frame rate,
and the owner's capture had none.

**Live check** (pending). Fully restart OpenMW after installing.

1. Grab a straight rope, then in `luap`:

   ```
   luap
   print(I.RopeArrowPlayer_v1.status().traversalFacing)
   I.RopeArrowPlayer_v1.setMotionTracing(true)
   exit()
   ```

   The first line must print `clamped_while_moving`.
2. Close the console. Hang still about 3 s, hold Up about 5 s, hang still about
   3 s, hold Down about 5 s.
3. Write the capture to the log:

   ```
   luap
   print(I.RopeArrowPlayer_v1.logMotionTrace())
   exit()
   ```

   It prints the number of lines written to `openmw.log`, which Claude reads
   directly.

**Expected on a clear straight span with steady input:**
- no `turnleft`/`turnright` frames while moving;
- `reentries=0`, or only causes other than `turning`;
- `largestMovingResidual` at most 0.1;
- `loopWraps` about one per animation second of walking;
- the walk animation no longer restarting.

**Still expected:**
- the sway itself;
- a short speed dip at the start of each press (change 2 is not built).

Changed runtime files: `player/mountedController.lua`,
`shared/motionTrace.lua` and `shared/climbing.lua`; no new runtime files and
no save data changes.

**Owner's live check, 2026-10-02: passed.** "I can confirm that animation
while climbing is fixed. The lurching is gone."

- **Setup.** First person; the three files installed on `J:` and matching the
  workspace; `traversalFacing` printed `clamped_while_moving`.
- **The log route works.** `logMotionTrace()` wrote 912 lines to `openmw.log`:
  900 of 1,096 recorded frames, 15 s.
- **The summary:**
  - `changes=4 movementStarts=2 movementStops=2 loopWraps=8 reentries=0
    resets=0 unclassified=0`;
  - no turn-animation frames;
  - `movingTurns=150 largestMovingTurn=0.015 largestMovingResidual=0.100`;
  - `turning=2` holds (the two climb starts) and `descent_stopped` at the same
    bottom stop as before.
- **Compared with the first capture,** which had 8 turn frames, 8 walk
  re-entries and 6.5° turns, every yaw-caused interruption is gone.
- **Speed.** About 135 units/s up and 140 down, against the 137 the 0.8 cap
  allows. The climb command never dipped. The descent command dipped to 0.48
  for about 0.2 s at the press start: the backward walk's fast introduction
  (change 2, not built).
- **Sway.** The angle around the rope ranged over about 0.26 rad (about
  6 units at 24), as the walk's sway predicts.

Evidence: `.tmp/lurch-fix-2026-10-02/capture-2-owner-log.txt`.

## October 2 speed estimate: object scale, a race-weight choice, maximum speeds

Step 3 of the [implementation plan](docs/ROPE_ARROW_IMPLEMENTATION_PLAN.md#step-3-speed-estimate).
The owner settled its choices on 2026-10-02: an Off / On select, the menu text
below, the factors applied at the caller, and a reset of the measured
correction when the race weight changes.

**Why.** OpenMW 0.51 multiplies the movement it queues by the object's scale,
and by the race's weight unless the `normalise race speed` setting is on
(`character.cpp:1981-1988, 2503-2504`, after `Npc::getMaxSpeed`). The mod's
estimate of native speed had neither factor. A smaller character therefore
climbed below the configured speed for good, and a larger or heavier one
overshot it until the measured correction caught up. Lua cannot read
`normalise race speed`, so the player states it in the menu.

**What changed** (`player/mountedController.lua`):

- **The estimate.** `nativeMovementMagnitude` multiplies the fly-speed formula
  (`climbing.levitationSpeed`, unchanged: it stays the engine's `getMaxSpeed`)
  by `self.scale`, read every frame, and by the race weight. Climbing,
  descending and the orbit around the rope all use it; the orbit's 0.6 input
  cap usually binds before the estimate matters.
- **The race weight** is read at each grab, and only when the choice is On:
  `types.NPC.races.record(race).weight.male` or `.female`. With the choice On
  and a race record that cannot be read, the grab is refused with
  `lastMountFailure = "race_weight_unreadable"`.
- **The measured correction** (`nativeSpeedScale`, slow-only, kept across
  grabs) is a ratio of the engine to the estimate, so a grab whose race weight
  differs from the one it was measured under resets it to 1. Without the
  reset, the first climb after switching the choice would start slow: 74
  against a setting of 100 for a male Orc, back to 98 within five frames.
- **Diagnostics.** `status()` adds `speedEstimate = "scale_and_race_option"`,
  `climbRaceWeight` (the choice at the last grab) and `raceWeight` (the factor
  in force). The recorder's `context:` line shows `raceWeight=off` or, for
  example, `raceWeight=on:1.35`, instead of `no_option`.

**The menu** (Climbing group, `shared/configuration.lua`, `l10n/RopeArrow/en.yaml`):

- **Race weight affects climbing speed: Off / On, default Off.** It is
  PLAYER-only. It is stored with the other menu choices, outside the validated
  settings table, so GLOBAL, the settings schema and
  `contracts.validateSettings` are unchanged: GLOBAL limits arclength, not the
  fly-speed formula. Like the other climbing settings it applies at the next
  grab.
- **Climbing speed and Descending speed** are now described as maximums.
  Native commands are capped at 0.8 input and the mod adds 10 Levitate (owner
  decision, 2026-10-02: both stay). With the default GMSTs, 160 needs Speed plus
  Levitate of about 66 and 200 about 83, unencumbered.

| Launcher: Settings → Gameplay → Racial Variation in Speed Fix | Choose |
| --- | --- |
| Unticked (OpenMW's default, `normalise race speed = false`) | On |
| Ticked (`normalise race speed = true`, the owner's setting) | Off |

**A mismatch** (race weights from the `Morrowind.esm` RACE records):

- Heavier than 1 are male Orc 1.35, male Imperial and Nord 1.25, and male
  Redguard, male Argonian and female Orc 1.10. Lighter are female Dark Elf,
  Breton and Wood Elf 0.90, and male Wood Elf, female Imperial and female
  Khajiit 0.95. Everyone else weighs 1.00, where the choice changes nothing.
- **The engine is faster than the estimate:** a heavy race with the choice Off
  and the fix unticked, or a light race with the choice On and the fix ticked.
  The climb overshoots at first, and the measured correction brings it to the
  setting within a few frames (a male Orc: 135 for the first frames, then 100).
- **The engine is slower than the estimate:** a light race with the choice Off
  and the fix unticked, or a heavy race with the choice On and the fix ticked.
  The climb stays below the setting, because the correction only slows. That
  costs up to 10% (female Dark Elf, Off) or 26% (male Orc, On), and only when
  the configured speed is below what the character can reach.
- **Default Off:** its worst case is the smaller one. The step 3 plan first
  said a mismatch with Off only makes the engine faster; that holds for
  weights of 1 or more only (corrected in the plan).

**For the owner's character** (male Dark Elf 1.00, scale 1.000, fix ticked)
nothing changes with either choice; Off is the matching one.

**Validation.** **624 consumer tests pass**; LuaLS is clean for the 22 Rope
Arrow files. Evidence: `.tmp/step3-speed-estimate-2026-10-02/`.

- **The fixture engine** (`tests/rope_arrow_climb_fixture.lua`) now applies
  scale and race weight as OpenMW does, root motion included, with the race,
  sex and `normalise race speed` as options (`raceId`, `isMale`,
  `normaliseRaceSpeed`, `scale`) and NPC and race records from
  `Morrowind.esm`. The fixtures' `self` now reports `scale = 1`, as OpenMW
  always does.
- **`tests/rope_arrow_speed_estimate.lua` (18 tests),** at a setting of 100,
  below the fixture's 0.8 cap:
  - scale 0.8 and 1.25, climbing and descending, both camera modes: every
    frame at most the setting, the mean at the setting, no correction needed;
  - the choice On for a male Orc, a female Dark Elf, and a scale 0.9 Orc: the
    same;
  - the three mismatches the menu text describes, with their numbers;
  - the reset when the weight changes (the first moving frame is at the
    setting), and the correction kept when it does not (an unexplained 1.5x
    engine, male Dark Elf);
  - the owner's case: Speed 50, the default 160, both choices, at the cap
    (0.8 × 182), with the recorder's context;
  - the refused grab for an unreadable race.
- **`tests/rope_arrow_settings.lua` (2 tests):** the choice reads Off by
  default, accepts On, rejects other values with a log message, and stays out
  of GLOBAL's table; a change while holding a rope reaches the next grab.
- **The stop recorder's** integration test now expects `raceWeight = "off"`
  (commented). Every other existing test passes unchanged, including the cast
  baselines.
- **Regression proof.**
  - With the previous controller copied back, 18 of the 20 new tests fail,
    the speed cases on speed: overshoots of 125, 135 and 121.5 against 100,
    and means of 80 and 90. The configuration test fails with the previous
    `configuration.lua`. The female Dark Elf mismatch documents unchanged
    behavior.
  - With only the reset removed, its test fails at 74 against 100.

**Live check** (pending). Install the four changed files below, then fully
restart OpenMW (the text file changed).

1. Options → Scripts → Rope Arrow, Climbing group: **Race weight affects
   climbing speed** shows Off, with its text; Climbing and Descending speed now
   say they are maximums. Leave it Off.
2. Grab a straight rope, then:

   ```
   luap
   local s = I.RopeArrowPlayer_v1.status() print(s.speedEstimate, s.climbRaceWeight, s.raceWeight)
   I.RopeArrowPlayer_v1.setMotionTracing(true)
   exit()
   ```

   The second line must print `scale_and_race_option off 1`.
3. Close the console. Hang still about 3 s, hold Up about 5 s, hang still about
   3 s, hold Down about 5 s.
4. Write the capture to the log:

   ```
   luap
   print(I.RopeArrowPlayer_v1.logMotionTrace())
   exit()
   ```

   Claude reads `openmw.log`. Expected: `context: … scale=1.000
   raceWeight=off`, and the climb at about 135 units/s up and 140 down, as
   before.
5. Optional: set the choice On, let go, grab again and repeat step 2:
   `scale_and_race_option on 1`, and the same speeds. Then set it back to Off,
   which matches the ticked fix.

Changed runtime files: `player/mountedController.lua`, `player.lua`,
`shared/configuration.lua` and `l10n/RopeArrow/en.yaml`. No new files and no
save data changes.

**Owner's live check, 2026-10-02, choice Off: passed.**

- **Installed.** `J:` matches the workspace for every Rope Arrow file.
- **Status.** `status()` printed `scale_and_race_option off 1`.
- **The recorder.** `logMotionTrace()` wrote 786 lines to `openmw.log`: 774
  frames, 13 s. The context line reads `camera=first speed=50.0 levitate=10.0
  encumbrance=39.3/200.0 scale=1.000 raceWeight=off`, where the previous
  capture had `raceWeight=no_option`.
- **Speed unchanged.** The climb averaged 134.9 units/s and the descent 140.1,
  against 135 and 140 before step 3. With scale 1 and the choice Off, the
  estimate is multiplied by exactly 1, so the commands are the same as before.
- **Animation.** `reentries=0 resets=0`; the largest moving residual is 0.100,
  as after the lurch fix.
- **Stops.** The climb reached the rope's top and stopped there (no landing,
  `clearance_blocked`), and the descent stopped near the ground
  (`descent_stopped`, query budget): both seen before. The four
  `alignment_failure` frames just before the top stop are not from step 3. The
  step 1 capture, taken before any step 3 code, had one beside the same top
  stop.
- **Menu and the choice On, confirmed the same day.** The owner confirmed the
  option and its text, and that both speeds now say they are maximums. With
  the choice On, `status()` printed `scale_and_race_option on 1`, and the climb
  felt the same, as expected for a weight of 1.00. Off matches the owner's
  `normalise race speed = true`. **Step 3 is done.**

Evidence: `.tmp/step3-speed-estimate-2026-10-02/capture-1-owner-log.txt` (the
trace, prefix stripped) and `capture-1-openmw.log`.

## October 2 settings follow-ups: one snapshot per attachment, rope length at deployment

Step 4 of the [implementation plan](docs/ROPE_ARROW_IMPLEMENTATION_PLAN.md#step-4-settings-follow-ups).

**The settings snapshot.** PLAYER copied the menu settings only while idle, and
GLOBAL read its own copy when it accepted a grab. A change landing between the
grab request and its acceptance left PLAYER climbing at the old speed against
GLOBAL's new limit. GLOBAL rejected the reports, and the player was dropped
(`global_rejection`).

- The mount result (schema 2) now carries `limits = {climbSpeed,
  descentSpeed}`, the speeds GLOBAL recorded in the new authority.
  `contracts.validateMountResult` requires them, in the settings' ranges.
- PLAYER uses them, not its own copy, for every mounted limit: the speed
  command, GLOBAL's reach, the progress and clearance pre-checks, and the
  recovery bounds. Reading them before the mount result is a broken invariant
  and fails loudly.
- Progress results keep their keys, under `contracts.validateClimbProgressResult`.
- `limits` is a table so that later values (maximum distance, grip height,
  drift limit) can join it in a later schema.
- Grab distance is unchanged: each side judges a grab once, with its own
  current value. A mismatch is refused with its reason (step 2).
- `status()` adds `settingsSnapshot = "mount_result"` and `climbLimits`.

**Rope length at deployment.** `buildChain` read the menu's rope length at
every rebuild: after leaving and re-entering the rope's space, after a teleport
reset, and after the rope-contact choice. A menu change therefore changed an
existing rope. Now the length in force when a rope is first built is kept for
every rebuild of that rope (`deployedRopeLength`). A new descriptor (a new
shot) or a load clears it. `status()` adds `deployedRopeLength`;
`configuredRopeLength` is still the menu value.

**Tests** (`tests/rope_arrow_settings.lua`, 2 new):

- a climbing speed changed to 40 between the grab request and GLOBAL's
  acceptance: the climb continues at 40 with no rejected report. With the
  previous code the player was dropped with `global_rejection`;
- a rope rebuilt after leaving its space keeps its first length (1200 after a
  change to 700). The next shot uses 700. With the previous code the rebuilt
  rope was 700.
- The tests that build mount results by hand now include `limits`, and the
  contract test covers missing, out-of-range and extra limits.

## October 2 weapon and spell stance

Step 5 of the [implementation plan](docs/ROPE_ARROW_IMPLEMENTATION_PLAN.md#step-5-item-7-weapon-and-spell-stance)
(item 7). Drawing a weapon or readying a spell is blocked while holding a rope.
This also fixes a bug: a rope arrow fired while attached replaced the rope and
dropped the player.

**What happens** (`player/mountedController.lua`):

- **At the grab.** If a weapon or spell is out, the grab puts it away first
  (`types.Actor.setStance`, which acts at once). Only then does it take the
  shared combat override (`I.Controls.overrideCombatControls`) and write "no
  attack" (`controls.use = ATTACK_TYPE.NoAttack`).
  - The order matters for a drawn bow. Lowering the stance cancels the draw,
    because OpenMW checks for unequipping before releasing an attack
    (`character.cpp:1381-1384` before `1724-1728`). Releasing the attack
    command with the bow still readied would fire it (`actors.cpp:386`).
- **During a committed swing or cast,** which OpenMW cannot interrupt, the grab
  is refused at once: "Finish your attack before grabbing the rope."
  (`lastMountFailure = "attack_in_progress"`). Press Activate again afterwards
  (owner decision).
- **While the grab is pending and while attached,** every frame writes "no
  attack". With the override on, the built-in controls script stops writing
  it, so a held attack would otherwise stay Any (Astra's F1). Every frame also
  puts away a weapon or spell that a quick key readied: quick keys bypass the
  override, in C++. A quick key still changes the equipped item or selected
  spell; it is put away, not blocked.
- **At release,** the override is released and the attack command stays "no
  attack". The stance held at the grab is readied again:
  - always after a grab that failed before completing;
  - after letting go, when **Ready weapon or spell after letting go** is On
    (Climbing group, default Off). The choice applies at the next grab;
  - never after death.

  Every way a hold ends goes through the same release: Activate, Jump, a
  teleport, going inactive, a lost anchor, death, and a failed grab.
- **On load,** the override is not touched: OpenMW re-creates the player's
  scripts on load, and the built-in override is not saved, so it is already
  off. Releasing it could clear another mod's override.

**Saves (schema 5).**

- `ownedLevitate` stores the Levitate the mod still owns as a number. It
  replaces schema 4's `restoreGravitySuppression = true`, which still loads as
  10, so step 9's boost needs no second change.
- `restoreStance` ("Weapon" or "Spell") is the stance a release would ready at
  the moment of saving. After loading, it is readied on the first frame of the
  loaded game.
- A malformed saved value is ignored with a `Rope Arrow: ignoring saved …` log
  line.

**Diagnostics.** `status()` adds `combatBlock = "stance_then_no_attack"`,
`combatOverrideOwned`, `stanceToRestore`, `restoreStance` (the choice at the
grab) and `ownedLevitate`, and the counters `stanceRepairs`, `stanceRestores`
and `attackRefusals`.

**Tests** (`tests/rope_arrow_stance.lua`, 35 new):

- **The fixture** (`tests/rope_arrow_climb_fixture.lua`) gains a reduced
  OpenMW combat model:
  - the stance, with `setStance` refused during a committed attack;
  - the built-in script writing `use` unless overridden;
  - an attack that winds up, fires on release, and is cancelled by a stance
    change in the same frame;
  - quick keys.

  One test pins that model against the engine order.
- **The cases:**
  - every hold ending, attached and pending, with the choice Off and On;
  - a spell;
  - nothing out at the grab;
  - a grab while drawing a bow (no shot), then Use while attached (no shot,
    still attached);
  - a refused grab during a committed swing, and the grab after it;
  - quick keys during a pending grab and while attached;
  - a grab that times out;
  - saves while attached (choice On and Off) and while pending;
  - a schema 4 save, a numeric Levitate amount, and malformed values;
  - the choice reaching the next grab only.
- **Regression proof.** With the step 4 controller (no stance code), 32 of the
  35 new tests fail. The three that pass test behavior that is unchanged:
  nothing out at the grab, a schema 4 load, and the fixture model check. The
  three existing tests that read schema 4's `restoreGravitySuppression` were
  updated, with comments.

**Validation (steps 4 and 5).** **661 consumer tests pass**; LuaLS is clean for
the 22 Rope Arrow files. Evidence: `.tmp/steps4-5-2026-10-02/`.

**Live checks** (pending). Install the changed files, then fully restart
OpenMW (the text file changed).

Step 5 first:

1. **A weapon out at the grab.** Draw a weapon, grab a rope. It is put away.
   While attached, press attack, Ready Weapon and Ready Magic: nothing happens.
   Then:

   ```
   luap
   local s = I.RopeArrowPlayer_v1.status() print(s.combatBlock, s.combatOverrideOwned, s.stanceToRestore, s.restoreStance)
   exit()
   ```

   Expected: `stance_then_no_attack true Weapon off`. Let go: the weapon stays
   away (the option is Off).
2. **The option On.** Set **Ready weapon or spell after letting go** to On.
   Draw the weapon, grab, let go: it is readied again. Repeat with a spell
   readied.
3. **A drawn bow.** Hold attack with a bow until the arrow is drawn, and press
   Activate on a rope while still holding. The draw is cancelled, no arrow
   flies, and you can climb. Release attack while attached: nothing fires.
4. **Mid-swing.** Swing a melee weapon and press Activate during the swing.
   Expected: "Finish your attack before grabbing the rope." Activate after the
   swing grabs.
5. **A quick key while attached.** Press a quick key bound to a weapon or a
   spell. It may start to come out and is put away on the next frame. Report
   whether that flicker is acceptable.
6. **Firing while attached.** Try to fire a rope arrow while holding a rope:
   nothing fires, and you stay on the rope.
7. **Optional: a save while attached** with the option On and a weapon out at
   the grab. After loading, the weapon is readied.

Then step 4 (optional):

8. **Speed change while attached.** Grab a rope, change Climbing speed to 40 in
   the menu, and keep climbing. The speed is unchanged, and
   `print(I.RopeArrowPlayer_v1.status().climbLimits.climbSpeed)` (in `luap`)
   prints the old value. Let go, grab again: the climb is slow and it prints
   40. Set it back to 160.
9. **Rope length.** Shoot a rope over a long drop and let go of it. Change
   Rope length to 300. Then switch **Rendering rays → Rope contacts** to the
   other value and back: each switch rebuilds the current rope. The rope keeps
   its length. In `luap`:

   ```
   local s = I.RopeArrowPlayer_v1.status() print(s.activeRopeLength, s.deployedRopeLength, s.configuredRopeLength)
   ```

   Expected: the long length, the old setting (1200), then 300. A new rope is
   short. Set Rope length back to 1200.

Changed runtime files: `player/mountedController.lua`, `player.lua`,
`global.lua`, `shared/contracts.lua`, `shared/constants.lua`,
`shared/configuration.lua` and `l10n/RopeArrow/en.yaml`. No new files. Saves
move to schema 5; schema 4 saves still load.

**Owner's live check, 2026-10-03.**

- **Passed:** 1 (the weapon is put away; attack, Ready Weapon and Ready Magic
  do nothing), 3 (no arrow from a drawn bow), 4 (the mid-swing refusal, then
  the grab), 5 (the quick-key flicker is acceptable), 6 (no firing while
  attached) and 8 (step 4: a speed change waits for the next grab).
- **Bug, check 2:** with the option On, the weapon came back invisible (it
  still worked) until put away and drawn again. Fixed the same day; see below.
- **Check 7:** after loading a save made while attached, the weapon came back,
  but the rope was gone and the player fell. Ropes do not survive a load yet
  (Milestone 5).
- **Check 9:** not run.

**Fix: ready the weapon after the view has settled** (2026-10-03,
`player/mountedController.lua` `readyPendingStance`).

- **Cause** (from the 0.51.0 source; derived, not reproduced in game). The
  release readied the weapon at once, while the camera was still in the
  climb's Static mode. A few frames later the camera release switched back to
  first person with `camera.setMode(mode, true)`. `Camera::setMode` normally
  queues a first-person change until the upper body is ready ("Changing the
  view will stop all playing animations"); `force = true` skips that. The view
  change rebuilds the player's animation (`NpcAnimation::setViewMode` →
  `rebuild` → `clearAnimSources`) and forces the upper body to "equipped"
  (`forceStateUpdate`). So the draw animation's "equip attach" key, which
  shows the weapon, never runs. Third person has no view change, so it is not
  affected.
- **Now** a release records the stance to ready (`pendingStanceRestore` in
  `status()`). It is readied once the camera release has finished and a whole
  frame has passed, so the engine has already applied the view change. A
  release can also finish the camera at once, as an unexpected teleport does,
  outside the frame loop; the extra frame covers that. A load uses the same
  rule. A grab before the stance is readied carries it into that grab.
- **Tests:** 664 consumer tests pass, 3 new. The climb fixture now models the
  drawn weapon: drawing takes 0.6 s, and a change into or out of first person
  meanwhile leaves it hidden. The new tests check a visible weapon after
  letting go in first and third person, and the extra frame after an
  unexpected teleport. With the installed controller, the first-person case
  ends with the weapon hidden and the third-person case with it visible, as
  the source predicts. Existing stance tests now wait for the release to
  settle. LuaLS is clean.

Changed runtime file: `player/mountedController.lua`. Evidence:
`.tmp/stance-visibility-2026-10-03/`.

**Owner's retest, 2026-10-03: passed.** With the fix installed (`J:` matches
the workspace): "check 2 is fixed". Check 9 also passed. After changing Rope
length and rebuilding the rope through the Rope contacts choice, the existing
rope kept its length, and a new rope obeyed the new maximum. **Steps 4 and 5
are done.** Rope persistence across a save and load remains Milestone 5.

## October 3 persistence, Part 1: anchor presence, rope range, query bound

Step 10, Part 1, of the
[persistence design](docs/ROPE_ARROW_PERSISTENCE_DESIGN_2026-10-03.md)
(revision 5, sections 10.1 and 10.2). Ropes still do not survive a save and
load: saving and re-attaching are Part 2, built after this live check (owner's
choice, 2026-10-03).

**What changes in game.**

- **A picked-up, moved or removed arrow ends its rope (N1).** GLOBAL and PLAYER
  share one check (`shared/ropePresence.lua`). The arrow counts only while it
  is valid, has a count above 0, is in a cell, is in the rope's space, is the
  rope arrow record, and is within 1 unit of its impact.
  - Before, an arrow picked up into a new inventory stack kept its rope
    visible and climbable.
  - Now GLOBAL removes the visual and drops the rope and its selection, once.
    PLAYER lets go and forgets the rope.
  - Putting the arrow back does not bring the rope back.
- **Exterior ropes are live only near the player (N2).** Measured on each
  horizontal axis from the player to the knot: a rope stops beyond 4096 units
  (half an exterior cell) and comes back within 3584. Interiors are live as a
  whole.
  - While not live, a rope is not simulated, published or climbable, and
    makes no collision queries. GLOBAL refuses its samples and movement
    requests (`stale_sample`, detail `not_live`). When the rope goes out of
    range, GLOBAL clears its samples and movement authority.
  - Coming back rebuilds the rope; it unfurls again.
  - **A rope shot from more than 3584 away on an axis** appears only once the
    player comes within 3584 of it: GLOBAL sends it to PLAYER then.
- **Collision queries stay inside the active area** (exteriors only): both
  endpoints, padded by the query's radius, within 6912 of the player on each
  axis. OpenMW keeps everything within 7168 of the player loaded.
  - **Rope queries:** the first query outside latches a failure for its whole
    operation. No further query reaches the engine, nothing is published, a
    held rope is let go, and the chain is reset. It is rebuilt after 0.25 s.
  - **Rendering-ray mode only:** a rope whose original firing position is more
    than about 6900 from the player on an axis is not built until the player
    comes closer to where it was shot from. It is never built from a shortened
    approach (Astra's U1). The default physics mode is unaffected.
  - **The controller's own rays** (grab and body clearance, the climbing
    camera, the camera release) are refused the same way. Each caller treats
    that as an unknown result: a refused grab, a released camera.

**Diagnostics.**

- PLAYER `status()`: `ropeLive`, `lastAnchorAbsence`, `droppedDescriptors`,
  `ropeLivenessExits`, `queriesOutOfExtent`, `failedRopeOperations`,
  `lastRopeOperationFailure`, `lastQueryOutOfExtent`,
  `controllerRaysOutOfExtent`.
- GLOBAL `status()`: `ropeLive`, `descriptorDeliveryPending`, `droppedRopes`,
  `ropeLivenessExits`, `notLiveSamples`, `lastAnchorAbsence`.

**Tests.** 694 consumer tests pass, 30 of them new
(`tests/rope_arrow_presence_range.lua`). LuaLS is clean for the 24 Rope Arrow
files.

- **The new tests** cover:
  - every way an anchor can go, the 1-unit tolerance, and a left space;
  - the 4096 / 3584 edges on each axis and the diagonal;
  - a sample and requests queued in the frame the player leaves range;
  - deferred delivery, and no anchor read on PLAYER while out of range;
  - a solve whose sweep leaves the area, in both ray modes: no engine ray
    after the first refused query, and nothing published;
  - the far render seed, and Astra's box that a clipped seed would certify;
  - the render-contact cache, which cannot answer a refused query;
  - oversized actor bounds, a displaced camera and a far tracked camera.

  Every engine ray is also checked against a model of OpenMW's exterior grid
  (3x3 cells, recentred at 5120).
- **Regression proof.** With the old `global.lua`, `player.lua`,
  `player/mountedController.lua`, `shared/contracts.lua` and
  `shared/renderContacts.lua`, 28 tests fail. 26 fail on behavior. Two guard
  behavior that was already right (the 1-unit tolerance, an interior at any
  distance) and fail only on the new status fields. The files were restored
  and compared byte for byte.
- **Existing tests updated.**
  - Three hand-made anchors in `tests/rope_arrow_milestone1.lua` gained the
    count, cell and position the check reads, and one fake `self` gained a
    position.
  - The milestone 1 lifecycle test and "Removed resolvable anchors" in
    `tests/rope_arrow_render_contacts.lua` expected a returning arrow to
    bring its rope back. They now expect the rope to stay gone.
  - The publication fixture takes `cell` and `playerPosition`; the climb
    fixture passes them on, and takes `agentHalfExtents`.

Evidence: `.tmp/persistence-part1-2026-10-03/`.

**Not proven by the tests** (engine behavior, derived from source):

- **The arrow's placement.** Arrow Stick places the arrow up to exactly 1 unit
  from the reported impact, and floats round. A borderline case could drop a
  new rope at once. The rendering-ray mode already relies on the same
  tolerance and has worked live.
- **The new stack.** Picking up the arrow into a new stack leaves its handle
  valid, with count 1 and no cell (design E17).
- **The grid.** OpenMW recentres the exterior grid in the same frame, before
  Lua runs (design 10.2).

**Live checks** (pending). Install the changed and the new files, then fully
restart OpenMW (new Lua files).

- Changed: `global.lua`, `player.lua`, `player/mountedController.lua`,
  `shared/contracts.lua`, `shared/constants.lua`, `shared/renderContacts.lua`.
- New: `shared/activeArea.lua`, `shared/ropePresence.lua`.

Status lines for the console (`luap` and `luag` are separate):

```
luap
local s = I.RopeArrowPlayer_v1.status() print(s.ropeId, s.ropeLive, s.active, s.lastAnchorAbsence, s.droppedDescriptors, s.ropeLivenessExits, s.queriesOutOfExtent, s.controllerRaysOutOfExtent)
exit()
```

```
luag
local s = I.RopeArrowGlobal_v1.status() print(s.selectedRopeId, s.ropeLive, s.published, s.droppedRopes, s.ropeLivenessExits, s.lastAnchorAbsence)
exit()
```

1. **Ordinary use, outdoors.** Shoot a rope, grab it, climb, let go. Nothing
   should feel different. Expected: PLAYER `ropeLive` true, the out-of-extent
   counters 0.
2. **Walk away and back, outdoors.** Shoot a rope, then walk (or run) well
   past half a cell away in a straight line. The rope stops being drawn.
   Expected: both `ropeLive` false, `ropeLivenessExits` 1, `published` false.
   Walk back: the rope unfurls again and can be climbed.
3. **Pick up the arrow with no unequipped rope arrows in your inventory**
   (equipped ones are fine: an equipped stack never takes a picked-up arrow,
   so it starts a new stack). Aim until the arrow's name shows, then press
   Activate. The rope disappears at once. Expected: GLOBAL `droppedRopes` 1,
   both `lastAnchorAbsence` "no_cell", PLAYER `ropeId` nil. Drop the arrow
   again: no rope.
   - The same press still starts a grab attempt (the pick-up fix comes
     next). It should fail once the arrow is gone. Report whether you were
     moved onto the rope, even briefly, and `lastDetachReason` and
     `lastMountFailure` from PLAYER `status()`.
4. **Pick up the arrow with unequipped rope arrows in your inventory** (it
   merges into that stack). The rope disappears. Report `lastAnchorAbsence`.

**Owner's live check, 2026-10-03: passed.** With Part 1 installed (`J:` matches
the workspace):

1. Climbing works as before.
2. A rope disappears at a far distance and reappears when moving closer.
3. Picking up the arrow into a new stack makes the rope vanish.
4. Picking it up into a merged stack does too.

Status values and the grab attempt on the same press (check 3's note) were not
reported. **Part 1 is done.**

## October 3 pick-up fix: Activate on the rope's arrow

**The problem (owner's report, 2026-10-03).** Pressing Activate (Space by
default) on a stuck rope arrow attached the player to its rope instead of
picking the arrow up.

- **The mod tried a grab on every Activate press while not on a rope,**
  whatever was aimed at.
- **OpenMW picks up an item only when it is under the crosshair** (its name
  shows) within activation distance: `iMaxActivateDist`, 192, plus Telekinesis
  and the third-person camera distance (`World::getFocusObject`, 0.51.0).
- So a press either only grabbed (the thin arrow was not in focus), or did
  both. Before Part 1 the rope outlived the pick-up, so the player ended up on
  it anyway.
- The rope's own visual cannot block the crosshair: BeamFX draws it in
  post-processing.

**Owner decision (2026-10-03).** A Climbing menu setting with both behaviors,
built after Part 1's live check and before Part 2.

**What happens now.**

- **While not on a rope, a press aimed at any rope arrow belongs to the
  arrow; the mod grabs nothing.** The mod repeats OpenMW's crosshair test: a
  rendering ray from the camera through the screen centre, as far as OpenMW
  reaches, ignoring the player. Activate triggers run while OpenMW processes
  input, where rendering rays are allowed (`castRenderingRay` checks
  `isProcessingInputEvents`; the built-in `actionbindings.lua` fires triggers
  from `onInputAction`).
- **Activating the rope's arrow** (Climbing group, new setting):
  - **Pick up** (default): OpenMW picks the arrow up as any item, and its rope
    goes with it (Part 1). Aim at the rope instead to climb.
  - **Ask:** GLOBAL holds OpenMW's pick-up of the rope's own arrow, through
    OpenMW's Activation interface (a handler that returns false). PLAYER opens
    a small window, "Climb rope" / "Pick up arrow". It pauses the game, and
    Escape closes it.
    - The choice is carried out once the game runs again. "Pick up arrow" asks
      GLOBAL, which activates the arrow again (`activateBy`) and lets that one
      activation through, so OpenMW's own pick-up runs.
    - The window opens only for a press PLAYER itself saw aimed at that arrow
      while not on the rope. Activate on the rope still lets go, and no window
      follows.
- Pressing Activate while on a rope is unchanged: it lets go.

**Files.**

- New: `player/arrowActivation.lua`.
- Changed: `global.lua`, `player.lua`, `player/mountedController.lua`,
  `shared/configuration.lua`, `shared/constants.lua`, `shared/contracts.lua`,
  `l10n/RopeArrow/en.yaml`.
- New events: `RopeArrow_ArrowChoice_v1` (GLOBAL to PLAYER) and
  `RopeArrow_ArrowPickUp_v1` (PLAYER to GLOBAL), both carrying only
  `{ropeId, generation}` (`contracts.validateArrowChoice`).
- The window's labels are hard-coded, like the mod's other messages; the menu
  text is in l10n.

**Diagnostics.**

- PLAYER `status()`: `arrowChoiceOpen`, `arrowChoicePending`, and the counters
  `arrowActivationPresses`, `arrowChoiceWindows`, `arrowChoicesMade`,
  `arrowChoicesCancelled`, `arrowChoiceRequestsIgnored`, `arrowChoicesDropped`.
- GLOBAL `status()`: `heldArrowActivations`, `arrowPickUps`,
  `arrowPickUpsRefused`.

**Tests.** 705 consumer tests pass, 11 of them new
(`tests/rope_arrow_arrow_activation.lua`). LuaLS is clean for the 25 Rope Arrow
files.

- **The climb fixture now models** OpenMW's activation (type handlers, then
  the pick-up), the crosshair ray during input processing, and a reduced UI
  (modes, `UiModeChanged`, clicking a box).
- **Regression proof.** With the Part 1 `global.lua`, `player.lua`,
  `player/mountedController.lua`, `shared/contracts.lua` and
  `shared/configuration.lua`, 9 of the 11 new tests fail on behavior. Two
  guard behavior that is unchanged: a press aimed elsewhere still grabs, and
  the default leaves OpenMW's activation alone. The files were restored and
  compared byte for byte.
- **Existing test fixtures updated.**
  - Trigger callbacks now run in an input phase
    (`tests/rope_arrow_input_fixture.lua`).
  - Two hand-made fixtures gained the camera, ray, Telekinesis and
    `iMaxActivateDist` values the crosshair test reads
    (`tests/rope_arrow_milestone1.lua`, and one stub in
    `tests/rope_arrow_mount.lua`).

Evidence: `.tmp/pickup-fix-2026-10-03/`.

**Not proven by the tests** (engine and UI behavior):

- that the mod's crosshair ray hits the same object as OpenMW's focus;
- how the window looks, and that it takes mouse clicks;
- the pause and unpause around it.

**Live checks** (pending). Install the files above, then fully restart OpenMW
(a new Lua file and changed text).

```
luap
local s = I.RopeArrowPlayer_v1.status() print(s.arrowActivationPresses, s.arrowChoiceWindows, s.arrowChoicesMade, s.arrowChoicesCancelled, s.mountAttempts, s.mountPhase)
exit()
```

```
luag
local s = I.RopeArrowGlobal_v1.status() print(s.heldArrowActivations, s.arrowPickUps, s.arrowPickUpsRefused)
exit()
```

1. **The default, Pick up.** Aim at the stuck arrow until its name shows and
   press Activate: you pick it up and are not attached; the rope vanishes.
   Shoot another rope, aim at the rope below the arrow and press Activate: you
   grab it as before.
2. **Ask.** In the menu (Rope Arrow, Climbing), set **Activating the rope's
   arrow** to **Ask**. Aim at the arrow and press Activate: a window shows
   "Climb rope" and "Pick up arrow", with the game paused.
   - **Climb rope:** you grab the rope.
   - **Pick up arrow:** the arrow goes into your inventory, and the rope
     vanishes.
   - **Escape:** the window closes, and nothing else happens.
3. **Ask, while on the rope.** Climb to the arrow and press Activate with the
   arrow under the crosshair: you let go, no window opens, and the arrow
   stays.
4. **The menu text.** Read the new setting's name and description and say
   whether to change the wording.

**Owner's live check, 2026-10-04.** Installed (`J:` matches the workspace).

1. **Passed.** The default picks the arrow up without grabbing.
2. **Passed, with one problem.** The Ask window, Climb rope, Pick up arrow and
   Escape all work. But picking the arrow up with Ask still showed "No clear
   place to grab the rope. Try another side or a higher section." It should
   not appear when Activate is picking up the arrow.
3. **Passed.** Activate on the rope lets go, and no window opens.
4. **The menu text is fine for now;** its clarity can be improved later.

**The message: cause not found yet.**

- It is the only grab message the mod has, and it appears only when a grab
  attempt fails.
- In the code, a press that the crosshair test sees on the rope's arrow
  attempts no grab, and neither does "Pick up arrow".
- So it came from another grab attempt. There are two candidates:
  - an earlier attempt, such as "Climb rope" next to the wall, whose message
    was still on screen. Messages do not count down while the window pauses
    the game;
  - a press on which the mod's crosshair test did not see the arrow.
- A repeat with the status counters tells the two apart.

**Resolved, 2026-10-04.** The owner repeated the Ask pick-up on a fresh rope,
without choosing "Climb rope" first: no message. The first report most likely
saw a message left over from an earlier failed grab, kept on screen while the
window paused the game. This was not proven: the status counters were not
printed. **The pick-up fix is done.**

## October 4 persistence, Part 2: ropes survive a load, and re-attaching

Step 10, Part 2, of the
[persistence design](docs/ROPE_ARROW_PERSISTENCE_DESIGN_2026-10-03.md)
(revision 5, sections 5 to 9 and 13). Part 1 and the pick-up fix are done.

**What changes in game.**

- **Deployed ropes survive a save and load.** GLOBAL saves its rope registry
  (save schema 1): each rope, oldest first, with its arrow, and the selection.
  - A rope whose arrow is gone is not saved; one whose arrow is gone in the
    loaded world is dropped once the world is restored.
  - The selected rope is sent to PLAYER once it is in range, and unfurls again.
- **Each rope's length is fixed when GLOBAL accepts its arrow** (descriptor
  schema 2). Before, it was fixed at the rope's first build; both read the
  same menu value.
- **A player saved while holding a rope is re-attached after the load**, with
  no teleport (owner decision, 2026-10-03).
  - The saved Levitate keeps the player hovering through the load. A
    protective SlowFall is added at once.
  - PLAYER takes the controls in its first frame, before the first physics
    step, and restores the held rope from its saved route and particles.
  - It then sends a re-attach request carrying its exact pose
    (`RopeArrow_Reattach_v1`). GLOBAL checks the pose against the published
    route with the climbing curve, checks the player is within 48 of it, and
    accepts it without a teleport. Normally this takes a few frames.
  - Activate and Jump are ignored while re-attaching (D4).
- **The protection lasts the whole re-attached climb** (D5).
  - Letting go on purpose (Activate, Jump, or a completed top exit) removes
    both the Levitate and the SlowFall, as with any climb.
  - Any other end drifts the player down under SlowFall, with no fall damage.
- **When re-attaching fails, the player drifts down** (D2).
  - The SlowFall is always secured before the mod's Levitate is removed.
  - The SlowFall is removed only after the Levitate is gone and the player has
    stood or swum for 0.25 s.
  - The message is "The rope could not be restored. You drift down safely."
    after a failed restoration, or "The rope can no longer hold you. You drift
    down safely." when a re-attached climb is lost later (D6).
  - A new grab is refused until that cleanup is done.
- **Older saves made while holding a rope** (schemas 4 and 5) drift down
  instead of falling (D3). So do a save made during a grab and a saved
  attachment that cannot be restored.
- **A load no longer releases any Controls override** (OpenMW does not save
  them) and no longer releases the mod's Levitate.

**Saves.** PLAYER save schema 6 adds `ownedSlowFall` and, while holding a rope,
`attachment`: the confirmed pose, the limits it was accepted with, the frozen
route, the chain's particles, how the rope resumes after letting go, and the
stance obligation. Schemas 4 and 5 still load. GLOBAL accepts saves with no
data.

**Removing the mod.** Let go of the rope and land before saving if you plan to
uninstall: a save made while holding a rope or drifting keeps the mod's
Levitate or SlowFall, which nothing would then remove.

**Diagnostics.**

- PLAYER `status()`: `persistence` ("reattach_v4"); `reattach` (`state`,
  `ropeId`, `attempts`, `reason`, `lastFailure`); `protected`, `ownedSlowFall`,
  `protectionPending`, `cleanupPending`, `driftSettling`; counters
  `chainRestores`, `reattachRequestsSent`, `reattachesCompleted`,
  `reattachInputsIgnored`, `driftsStarted`, `driftsCompleted`.
- GLOBAL `status()`: `restoredRopes`, `droppedRopes`, `malformedSavedRopes`,
  `anchorAuditPending`, `reattachWindowOpen`, `reattachRequestsAccepted`,
  `reattachRequestsRejected`.
- Live-check aid: `I.RopeArrowPlayer_v1.refuseNextReattach(true)` refuses the
  next re-attachment, as a failed one would be. It is kept for the game
  session, so it survives loading a save without restarting.
- `openmw.log` lines starting "Rope Arrow:" (added 2026-10-04 after live check
  1 failed with nothing in the log). Each is printed once per event, not per
  frame:
  - GLOBAL: how many saved ropes a load restored; each restored rope dropped
    by the anchor audit, with the arrow's absence reason; each new reason for
    refusing a re-attach request; each accepted re-attachment.
  - PLAYER: whether a load re-attaches or drifts down; a saved rope that could
    not be rebuilt, with the reason; a failed re-attachment, with its reason,
    GLOBAL's last refusal, the number of requests, the time spent, and which
    steps were reached; a completed re-attachment; a restored climb that ends
    other than on purpose.

**Tests.** 749 consumer tests pass, 43 of them new
(`tests/rope_arrow_persistence.lua`). LuaLS is clean for the 25 Rope Arrow
files.

- **The save/load harness** (`tests/rope_arrow_save_fixture.lua`):
  - a serializer copy that keeps game objects by identity and rejects
    functions and deep nesting; an `onSave` that raises saves nothing;
  - re-created scripts; the engine state a load keeps and resets;
  - both load schedules: normal, and `--load-savegame`;
  - real event batches;
  - a falling model with separate Levitate and SlowFall, disabled levitation
    and Paralyze, gravity, ground, swimming and fall height.

  Every physics step without flight or SlowFall counts as unprotected, and
  every landing records its fall height.
- **The cases:**
  - contracts; descriptor schema 2;
  - GLOBAL's round trip, malformed data and the anchor audit;
  - re-attachment under both schedules, at a bent rope's offsets 24, 96 and
    192, with a 32-unit residual (admitted) and 60 (too far);
  - without flight (disabled levitation, Paralyze): no unprotected step;
  - letting go on purpose; losing the climb later; a camera that cannot start;
  - every failure in the release-path audit, death, and a transient retry;
  - effect bookkeeping through repeated saves, another mod's Levitate, and a
    SlowFall that cannot be added;
  - schemas 4 and 5, unknown and malformed saves;
  - how the rope resumes, paused frames, repeated descriptors, a second save;
  - rendering rays under both schedules, and a far firing position;
  - the stance after a drift down, and a top exit.
- **Regression proof.** With the Part 1 `global.lua`, `player.lua`,
  `player/mountedController.lua` and `shared/contracts.lua`, 54 tests fail;
  every new persistence test fails, mostly on behavior. Without flight, for
  example, the old code lets the player fall unprotected for 504 physics
  steps. The files were restored and compared byte for byte.
- **Existing tests updated** (they encoded the old load behavior, which this
  step changes):
  - loads while climbing now expect a re-attachment;
  - a load during a grab, or of an attachment that cannot be restored, now
    expects a drift down;
  - a load never releases a saved movement override;
  - the climb fixture models separate effects, and ground and swimming.

Evidence: `.tmp/persistence-part2-2026-10-04/`.

**Not proven by the tests** (from source, design section 15):

- the hover through the load, and the order of the first frames;
- third person after loading a first-person climb;
- the SlowFall's speed and feel in your physics configuration;
- what the controller does while a re-attached player sinks without flight.

**Owner's live check, 2026-10-04 and 2026-10-05: check 1 FAILED.** The five
files were installed 2026-10-04, and the diagnostic log lines (above) on
2026-10-05.

- **A save made while holding a rope does not re-attach on load: the player
  is detached.** It failed in several places, including one with no nearby
  objects, and on loads from the main menu and in game.
- **The fallback works.** The player drifts down under the mod's SlowFall
  and takes no fall damage.
- **What `openmw.log` shows** (2026-10-05, both loads the same):
  - PLAYER's `onLoad` read the attachment and started re-attaching, before
    any cell had loaded.
  - GLOBAL's `onLoad` restored the rope and selected it, 0.4 s later.
  - In the same frame the re-attachment ended with reason `inactive`, after
    0.00 s, before any descriptor or request.
- **`inactive` comes only from the player script's `onInactive` handler**
  (`player.lua:1647`, `player/mountedController.lua:3881`). So OpenMW sends
  the player `onInactive` after a load.
  - This contradicts the design's engine facts E21 and E9, and its load
    schedule (section 7).
  - The design treats `onInactive` as a release only after `onActive`
    (section 8.2); the code releases on any `onInactive`.
  - The save/load harness never sends `onInactive`, so the tests passed.
- **Ruled out:** the saved data (decoded; both records pass the mod's own
  checks), the geometry, and the delivery of the saved data (the log lines
  above).
  - **Corrected (Astra, 2026-10-06):** the geometry figure of 0.17 units came
    from decoding files that do not match the archived save. The archived
    save gives **1.05 units**, still well inside the 48-unit admission
    distance.
- **Solved 2026-10-06:** see "October 6 re-attach fix" below.
- **Live checks 1 to 6 PASSED on 2026-10-06** after the two fixes
  ("October 6 re-attach fix"), and checks 8 to 12 too. Check 7 was not
  run. Optional check 13 is closed, covered by checks 5 and 12.
- Evidence: `.tmp/persistence-part2-2026-10-04/live-check1-failure/`.

**Live checks.** Checks 1 to 6 and 8 to 12 passed on 2026-10-06. Check 7
was not run (no old attached save kept). Check 13 (optional) is closed,
covered by checks 5 and 12 (owner, 2026-10-06). Install the five
changed files, then fully restart OpenMW: `global.lua`, `player.lua`,
`player/mountedController.lua`, `shared/contracts.lua`, `shared/constants.lua`.
Before each restart, let Claude read `openmw.log`; each start overwrites it.

Status lines (`luap` and `luag` are separate):

```
luap
local s = I.RopeArrowPlayer_v1.status() local r = s.reattach or {} print(s.persistence, s.mountPhase, s.protected, s.ownedLevitate, s.ownedSlowFall, s.cleanupPending, s.lastDetachReason, r.state, r.reason, r.lastFailure, s.inactiveBeforeActiveIgnored)
exit()
```

```
luag
local s = I.RopeArrowGlobal_v1.status() print(s.restoredRopes, s.droppedRopes, s.selectedRopeId, s.published, s.reattachRequestsAccepted, s.reattachRequestsRejected)
exit()
```

Note your health before each load, and check it after landing.

1. **Re-attach.** Save while holding a rope mid-way, then load it. You stay
   where you were, with no fall and no jump, and can climb within a moment.
   Expected: `reattach_v4 mounted true 10 10 false`, state `completed`, and
   `1` at the end (the load's `onInactive`, ignored; `nil` means the old
   `player.lua` is still installed).
   Climb, then let go: both effects end (`0 0`).
2. **`--load-savegame` (required).** Quit OpenMW and start it on that save:
   `openmw.exe --load-savegame "<path to the .omwsave>"`. It re-attaches the
   same way.
3. **A weapon.** With **Ready weapon or spell after letting go** On, draw a
   weapon, grab, save, load, let go: the weapon comes back, visible.
4. **First person.** Grab in first person and save. The load shows third
   person; after letting go, the view is first person again.
5. **Protection after re-attaching.** Re-attach, then type `DisableLevitation`
   in the ordinary console (not `luap`). You sink slowly and land without
   damage. Then `EnableLevitation`.
6. **The forced fallback.** In `luap`:
   `I.RopeArrowPlayer_v1.refuseNextReattach(true)`, then load an attached
   save. "The rope could not be restored. You drift down safely." You drift
   down and land unharmed.
7. **The old save.** Load the save made on 2026-10-03 while attached (step 5
   check 7), if you kept it: you drift down instead of falling.
8. **Save while drifting down**, then load that save: the drift continues to
   the ground.
9. **A rope you were not holding** after a load: it unfurls again and is
   climbable.
10. **Load far away from a rope** (more than half a cell outdoors), walk back:
    the rope appears.
11. **Pick up a rope's arrow, save, load:** the rope stays gone.
12. **Flight lost before the load.** Re-attach, run `DisableLevitation`, save
    while sinking, then load that save. Report the effect amounts and whether
    you took damage.
13. **Optional, a re-attached climb losing flight** (check 5, longer): report
    whether you are held, pulled back, or released while sinking.

## October 6 re-attach fix: a load's `onInactive` is part of the load

Fixes Part 2's live check 1 (owner's choice, fix A, 2026-10-06). Research:
[re-attach on load research](docs/ROPE_ARROW_REATTACH_ON_LOAD_RESEARCH_2026-10-06.md).
Astra verified it independently:
[review brief](docs/ROPE_ARROW_REATTACH_ON_LOAD_REVIEW_BRIEF_2026-10-06.md).
The [persistence design](docs/ROPE_ARROW_PERSISTENCE_DESIGN_2026-10-03.md)
is now at revision 6.

**The cause.** Every OpenMW 0.51 load sends the player's scripts
`onInactive`, then `onActive`, one after the other, in the load frame.

- `World::setupPlayer` removes the player from the Lua scene after the save
  has given it new scripts, then adds it back.
- PLAYER treated any `onInactive` as losing the rope. While re-attaching,
  that is the protected release, so the player drifted down.
- **Also found:** PLAYER's `onLoad` runs inside the load itself. The
  inventory window's armor rating asks the player's scripts, which loads them.

**What changes in game.**

- **A save made while holding a rope should now re-attach on load,** with no
  fall and no teleport (live check 1).
- An `onInactive` that arrives before the first `onActive` is ignored and
  counted. An `onInactive` after `onActive` still releases as before;
  OpenMW 0.51 sends none.
- **Ordinary loads** no longer run a pointless release and chain reset.
- No format, setting or message changes.

**Diagnostics.** PLAYER `status()` gains `inactiveBeforeActiveIgnored`.
After any load it is `1`; `nil` means the old `player.lua` is still
installed. The Part 2 status line now prints it last.

**Tests.** 759 consumer tests pass, 10 of them new; LuaLS is clean for the
25 Rope Arrow files.

- **The save/load harness now loads as OpenMW 0.51 does:**
  - PLAYER's `onLoad` first;
  - then GLOBAL's `onLoad`, events, PLAYER `onInactive`, then `onActive`.

  It has three schedules: `request` (quickload), `dialog` (the Load
  dialog) and `cli` (`--load-savegame`). Each can also have a paused load
  frame.
- **New tests:**
  - a save made while attached re-attaches under each schedule, with and
    without a paused load frame (6 tests);
  - an ordinary load ignores the early `onInactive`, with no chain reset;
  - a fresh script instance (the mod added to an existing save) ignores it
    too, and releases on a later one;
  - `reloadlua`'s order re-attaches.
- **Regression proof.** With the old `player.lua`, 43 of 759 fail,
  including all 8 regression tests. They fail as live check 1 did:
  `inactive`, phase `idle` instead of `reattach_pending`.
  `reloadlua`'s test passes on both versions.
- Evidence: `.tmp/reattach-fix-2026-10-06/`.

**Install.** One changed file: `scripts/RopeArrow/player.lua`. It is now
SHA-256 `b0f45f02`, with the second fix below. Then fully restart OpenMW, and run **all 13 live checks**
in "October 4 persistence, Part 2", including `--load-savegame` (check 2).
Let Claude read `openmw.log` before each restart.

- **Expected after a load while holding a rope:**

  ```
  Rope Arrow: the save holds rope ropearrow:N; re-attaching.
  Rope Arrow: restored 1 saved ropes; selected ropearrow:N.
  Rope Arrow: accepted re-attaching to ropearrow:N.
  Rope Arrow: re-attached to ropearrow:N after K requests.
  ```

  The "accepted" line comes from GLOBAL, and GLOBAL may also log one
  transient refusal, `stale_sample unpublished`. There should be no
  "re-attaching … failed" line.

**Not proven by the tests:** the engine's real order in a running game. The
source and the 2026-10-05 log agree with the harness line for line, and the
live checks confirm it.

### Second fix, same day: a settled rope is slightly stretched

**Owner's live check, 2026-10-06, with the first fix installed.** Saves made
in two places, with ropes of 951 and 650 units, still did not re-attach.

- **The `inactive` failure is gone.** The descriptor now arrives, and the
  restore runs.
- **The restore then fails:**

  ```
  Rope Arrow: the saved rope could not be rebuilt: invalid_spec.
  Rope Arrow: re-attaching to ropearrow:4 failed: reattach_restore_failed (GLOBAL's last refusal: nil nil; 0 requests in 0.02 s; descriptor true, rope rebuilt false, route sent false, rope live true).
  ```

- **After the failure** the player drifts down, and the rope is rebuilt from
  its descriptor and unfurls again. That is the movement the owner saw.

**The cause.** A rope hanging under gravity settles slightly longer than its
rest length.

- In the owner's two saves, the free end is **1.86** and **0.04** units
  farther from the knot than the rest length. The links are stretched by up
  to 0.46%.
- The rope solver's constructor (`verlet.newChain`) refuses a rest length
  shorter than the straight-line distance between its ends.
- The restore passed the saved free end as that end, so every settled rope
  was refused, whatever its length or place.
- The tests missed it: the fixture's solver does not integrate, so its saved
  ropes were never stretched.

**The fix** (`player.lua`, `restoreChain`). The constructor's end point only
seeds a layout that the restore replaces at once with the saved particles.

- The seed is now placed on the same line, inside the rest length (at 0.99 of
  it).
- **The saved particles and the rest length are restored exactly.** The held
  rope comes back as it was saved, without moving.

**Tests.** 760 consumer tests pass; LuaLS is clean for the 25 files.

- **New test:** a rope saved stretched past its rest length is restored with
  every particle in place (to within 1e-9 units), and re-attaches with no
  teleport. On the previous `player.lua` it fails exactly as the game did,
  with `invalid_spec` and then `reattach_restore_failed`.
- **The fixture's `verlet.newChain` hook now returns a refusal** as the real
  module does, instead of raising, so the script's own failure path runs.
- **Both of the owner's saves** were decoded and their chains run through the
  restore steps. Both fail with the old seeding and restore exactly with the
  new.
- Evidence: `.tmp/reattach-fix-2026-10-06/live-2026-10-06/` (the log, today's
  save, the decoded data, `chord_check.lua`, `real_restore_probe.lua`).

**About ropes you are not holding.** Those are rebuilt from their descriptors
after a load, and unfurl again, by design (persistence design section 6).
Saving and restoring their settled shape too would be a design change for
the owner to decide.

**Owner's live check, 2026-10-06, with both fixes installed: check 1
PASSED.**

- **Three places:**
  - two locations, with the rope at different heights;
  - a sloping rope draped down and over the roof of a house.
- **The owner's report:** every rope was rebuilt correctly on load, and the
  player stayed attached.
- **`openmw.log` (four loads; one place was loaded twice):**
  - each load logged "the save holds rope …", "restored N saved ropes",
    one transient refusal (`stale_sample unpublished`, the expected wait for
    publication), "accepted re-attaching", then "re-attached … after 2
    requests";
  - about 0.6 s from the start of the load to the re-attachment;
  - no failure line.
- Installed `player.lua`: `b0f45f02`.
- Log copy:
  `.tmp/reattach-fix-2026-10-06/live-2026-10-06/openmw-2026-10-06-check1-passed.log`.
- **Pending:** Part 2 checks 2 to 13, including the required
  `--load-savegame` (check 2).

**Owner's live check, 2026-10-06: check 2 (`--load-savegame`) PASSED.**

- **A first attempt went through the main menu, not the option.** Its log
  shows the title music 3 s before the save was read, and OpenMW plays that
  music only on the main menu (`engine.cpp:998-1008`). It counts as one more
  pass of check 1.
- **The real run used PowerShell:** `& "C:\Program Files\OpenMW
  0.51.0\openmw.exe" --load-savegame "<path to attached.omwsave>"`.
  - The log has no title music, and the save is read straight from start-up.
  - Rope Arrow logged the same sequence as check 1: "re-attached to
    ropearrow:7 after 2 requests", 0.66 s after the load.
  - The owner was attached.
- **OpenMW's company-logo video still plays first** (Escape skips it). It
  plays at every start, while the game data loads, unless `--skip-menu` is
  given (`engine.cpp:889-894`). It is not related to the mod.
- Log copies in `.tmp/reattach-fix-2026-10-06/live-2026-10-06/`:
  `openmw-2026-10-06-check2-attempt.log` (the main-menu load) and
  `openmw-2026-10-06-check2-passed.log`.
- **Pending:** Part 2 checks 3 to 13.

**Owner's live checks, 2026-10-06: checks 3 to 6 PASSED.**

- **3, a weapon:** worked as expected.
- **4, first person:** worked as expected.
- **5, protection after re-attaching:** worked. The descent under SlowFall
  was **"weirdly jerky floating down … starting and stopping, or maybe an
  animation hiccup"** (owner). The owner chose not to investigate it now.
  - **Not diagnosed.** The `openmw.log` kept covers one re-attachment
    (10:35) and check 6. It has no "the restored climb ended" line after
    10:35.
  - If check 5 ran in that session, the climb was never released, so the
    player sank while still attached. The design predicts this (section 15,
    "flight lost during a protected climb"): the climbing controller may
    hold, or pull the player back to the rope, while the SlowFall sinks them.
    That would look like starting and stopping.
  - Live check 13 (optional) is meant to observe this.
- **6, the forced fallback:** worked, and the messages appeared. The log
  shows `re-attaching to ropearrow:4 failed: reattach_refused_for_check`,
  after the rope was rebuilt and the route sent, as designed.
- OpenMW was restarted at 10:34, so the log for any earlier session was
  overwritten. Checks 3 to 5 are recorded from the owner's report. Log copy:
  `.tmp/reattach-fix-2026-10-06/live-2026-10-06/openmw-2026-10-06-checks3-6.log`.
- **Pending:** Part 2 checks 7 to 13.

**Check 7 (an old save made while holding a rope): not run** (owner's
decision, 2026-10-06).

- **No suitable save was kept** (decoded 2026-10-06):
  - `newest_save` (2026-10-03, schema 5) owns no Levitate, so it was not
    saved while holding a rope;
  - `testing_step_5` was saved over on 2026-10-06 and is now schema 6;
  - the only schema 4 save made while holding a rope is a September 26 copy
    in `.tmp/rope-contact-validation-2026-09-26/`. It belongs to another
    character in an isolated test setup, and needs a test-only content file.
- **The tests cover it:** "older saves made while attached, and unrestorable
  ones, drift down" (schemas 4 and 5).
- **The drift down itself** is the routine check 6 exercised live; only the
  trigger at load differs.

**Owner's live check, 2026-10-06: check 8 (save while drifting down)
PASSED.**

- **Setup:** check 6's one-shot refusal started the drift down (10:48:49).
  The owner saved `step 8 part 2` while drifting (10:49:00, and again at
  10:50:00 after repeating the setup).
- **On loading `step 8 part 2`, the player was still drifting down**
  (owner).
- **The log is as designed.** The load shows GLOBAL restoring its ropes, and
  no PLAYER line. That is the quiet path for a save holding only the
  protective SlowFall, with the Levitate already removed: the drift and its
  landing cleanup resume.
- The refusal appears twice in the log (10:48:49, 10:49:55). The flag is
  cleared on use (`mountedController.lua:2919-2925`), so it was set twice.
- Log copy:
  `.tmp/reattach-fix-2026-10-06/live-2026-10-06/openmw-2026-10-06-check8.log`.
- **Pending:** Part 2 checks 9 to 13.

**Owner's live check, 2026-10-06: check 9 (a rope you were not holding)
PASSED.**

- **Two saves:**
  - one where the rope hung essentially straight;
  - one where it draped over a slanted roof.
- **On load, each rope unfurled again, was rebuilt correctly, and was
  climbable** (owner).
- **The log:** three loads, each with GLOBAL's "restored N saved ropes;
  selected …" line. There is no PLAYER re-attach line (no rope was held),
  and no dropped or failed rope.
- Log copy:
  `.tmp/reattach-fix-2026-10-06/live-2026-10-06/openmw-2026-10-06-check9.log`.
- **Pending:** Part 2 checks 10 to 13.

**Owner's live check, 2026-10-06: check 10 (load far from a rope, walk back)
PASSED** (owner's report).

- **The log:** the save `step 10`, then its load, with GLOBAL's "restored 3
  saved ropes; selected ropearrow:7" and no dropped rope.
- Walking back into range is not logged: GLOBAL holds the rope's delivery
  until the player is near.
- Log copy:
  `.tmp/reattach-fix-2026-10-06/live-2026-10-06/openmw-2026-10-06-check10.log`.
- **Pending:** Part 2 checks 11 to 13.

**Owner's live check, 2026-10-06: check 11 (pick up a rope's arrow, save,
load) PASSED** ("works as expected").

- **The log:** the save `step 11`, then its load, with "restored 3 saved
  ropes; selected nil".
- That fits picking up the selected rope's arrow:
  - GLOBAL drops that rope and clears the selection (design 10.1);
  - a rope whose arrow is gone is left out of the save.
- Log copy:
  `.tmp/reattach-fix-2026-10-06/live-2026-10-06/openmw-2026-10-06-check11.log`.
- **Pending:** Part 2 checks 12 and 13 (13 optional).

**Owner's live check, 2026-10-06: check 12 (flight lost before the load)
PASSED.**

- **Setup:** re-attached (11:04:32), ran `DisableLevitation`, saved
  `step 12` while sinking (11:05:07), then loaded it (11:05:31).
- **The log:** "re-attached to ropearrow:6 after 2 requests", and no "the
  restored climb ended" line. The player stayed attached while sinking.
- **The status line after the load:**
  `reattach_v4 mounted true 10 10 false nil completed nil stale_sample 1`.
  - Re-attached and protected, with the owned Levitate 10 and SlowFall 10.
  - `stale_sample` is the one transient refusal before publication.
  - `1` shows the new `player.lua` is installed.
- **Health:** low before and after; it did not change (owner). No fall
  damage.
- **Found: the camera stayed at the re-attach height** while the player sank
  (owner). Changing perspective brought it back to the player.
  - **Cause, from source:** while attached, the climbing camera's focus is the
    climbing target on the rope (`cameraTargetPosition`,
    `player/mountedController.lua`: the orbit target at the desired or
    confirmed arclength), not the player's body.
  - Without flight, the body sinks under SlowFall while that target does not
    move.
  - Changing perspective takes the camera out of Static mode, which ends the
    climbing camera.
  - **Owner's suggestion:** the camera should follow the player again in this
    case.
- **Probably the same root as check 5's jerky descent:** a re-attached climb
  that has lost flight. The design's section 15 calls this derived and
  untested, and proposes no detector, since Lua cannot read the flight flag.
  **Deferred** (owner, 2026-10-06). Possible designs are recorded in the
  [Rope Arrow tracker, B3](docs/ROPE_ARROW_TRACKER.md#b3-losing-flight-while-attached-a-jerky-sink-and-a-stuck-camera).
- Log copy:
  `.tmp/reattach-fix-2026-10-06/live-2026-10-06/openmw-2026-10-06-check12.log`.
- **Pending:** optional check 13.

**Check 13 (optional): closed by the owner, 2026-10-06.** What it was meant
to observe, a re-attached climb losing flight, was seen in checks 5 and 12:

- the player stays attached and protected while sinking under SlowFall;
- the sinking is jerky;
- the climbing camera stays at the rope target.

Follow-up: [Rope Arrow tracker, B3](docs/ROPE_ARROW_TRACKER.md#b3-losing-flight-while-attached-a-jerky-sink-and-a-stuck-camera). **All of Part 2's live checks are now
settled.**

## October 6 mantle (step 7): climbing over ledges

Implements the [mantle design](docs/ROPE_ARROW_MANTLE_DESIGN_2026-10-06.md),
revision 8, with every owner decision of 2026-10-06 and Astra's H1
correction. Built and tested in the workspace, then installed by the owner
the same day. The first live try found walkable roofs that did not mantle:
see "October 6 mantle, first live try: roofs" below. Section 23 of the
design lists where the build refines it.

**What changes in game.**

- **Climbing over ledges** (Climbing menu): **Prompt** (default),
  **Automatic**, **Off**.
  - **A ledge that stops the climb, or the rope's top** (situation A).
    Prompt stops the climb and shows "Press Up to climb over the ledge."
    once; release Up (the offer stays) and press it again. Automatic climbs
    over at once.
  - **A ledge beside a clear climb** (situation B). Hang still and look at
    it: "Press Up to climb onto the ledge."; a press of Up takes it. Never
    automatic. It is withdrawn by turning the camera 30 degrees away, Down,
    Left, Right, or moving 16.
  - **Off:** no search at all; climbing and the top exit as before.
- **The move is native levitating flight:** if a shelf is overhead, out from
  under it first (at most 64); straight up until the feet clear the edge by
  24; then over. No teleport.
- **A surface you can stand on** (flatter than 46 degrees): you let go on it,
  after a check that support is still under you.
- **A surface you would slide on:** you climb over and keep holding the rope,
  hovering clear of the slope, and can climb on (slopes to about 65
  degrees).
- **A steep top with no rope beyond its edge:** no mantle, and "It's too
  steep to climb." once, unless the top exit can still place you.
- **The mantle comes first at the top; the top exit is the fallback**
  (decision 3).
- **Ledge distance from the rope** (Climbing menu, 48 to 192, default 96):
  how far from the rope a ledge's edge may be. A ledge must also be within
  96 of your chest. Like the climbing speeds, it is taken at the grab and
  kept for the whole attachment.
- **A failed mantle never drops you.** A blocked rise that kept its height
  goes back onto the rope; anything else drifts you down under the mod's
  SlowFall, then shows "You could not climb over the ledge. You drift down
  safely."
- **Activate or Jump during a mantle lets go, as on the rope.**
- **A save during a mantle** saves no attachment; after the load you drift
  down (decision 8).

**How it works.**

- PLAYER searches only on the clearance planner's pass (every 0.15 s): for
  A with Up held when the corridor ahead fails or within 32 of the knot,
  before the rejoin, outset and top-exit searches; for B while hanging still.
- `shared/mantleSearch.lua` (new) finds the edge with a height profile of
  11 downward rays along the search direction (the rope's bend, the arrow's
  wall, the camera), refines at most 3 edges, classifies the landing with
  3 sweeps, and checks every leg with the climbing corridor check. An
  unanswered query, or the 2048-query budget, is never clear.
- `shared/mantle.lua` (new) holds what GLOBAL checks with the same function:
  the local rope interval, hand reach, the rope-to-edge distance, the
  route's shape and bounds, and one duration rule (PLAYER's limit twice the
  planned time plus 1 s, GLOBAL's expiry 1 s later).
- **GLOBAL's mantle mode** (`RopeArrow_Mantle_v1`, answered by
  `RopeArrow_MantleResult_v1` or the mount result): a start sets the climb
  authority aside, a cancel restores it exactly, a slope finish or a return
  to the rope commits a pose, and a release or the expiry clears it. GLOBAL
  never teleports during a mantle and refuses progress reports meanwhile.
- **Every mantle phase is protected:** the mod's SlowFall is held from the
  start, so lost flight sinks safely. A completed stand removes both
  effects; a return to the rope keeps only the climb's Levitate (a restored
  climb keeps its protection).

**Format changes.**

- The mount result goes to **schema 3**: its `limits` add `mantleRopeGap`.
  Both sides changed together; a schema 2 result is refused.
- **Saved attachments do not change:** they keep the two climbing speeds, so
  schema 6 saves made while holding a rope still re-attach. PLAYER's save
  schema stays 6.
- The validated settings table gains `mantleRopeGap`.

**Diagnostics.**

- PLAYER `status()`: `mantleMode`, and `mantle` with `state` (none, offered,
  pending, outward, rising, crossing, finishing, aborting, cancelling),
  `situation`, `direction`, `finish`, `reach`, `gap`, `outward`, `edges`,
  `continuations`, `unknownColumns`, `queries`, `offer`, `lastRefusal`,
  `lastFailure`, `lastOutcome`, `lastLapse`, `lastGlobalRefusal`. Counters:
  `mantleSearches`, `mantleOffers`, `mantlesStarted`, `mantlesStood`,
  `mantlesOnRope`, `mantleReturns`, `mantleDrifts`, `mantleCancels`,
  `mantleRefusals`, `mantleSteepMessages`.
- GLOBAL `status()`: `mantleMode`, `mantleModeExpiresIn`,
  `mantleRequestsReceived`, `mantlesAccepted`, `mantlesRejected`,
  `mantleCancels`, `mantleFinishesAccepted`, `mantleAbortsAccepted`,
  `mantleReleases`, `mantleExpiries`.
- `openmw.log`, once per event: GLOBAL's acceptance and refusals, the start,
  stood, back on the rope, the failure (with its reason and leg), the
  cancel.
- The motion recorder's holds name `mantle_offered` and `mantling`.
- Live-check aid: `I.RopeArrowGlobal_v1.forceNextRejection("mantle", "too_far")`
  refuses the next mantle request.

**Tests.** 786 consumer tests pass, 26 of them new
(`tests/rope_arrow_mantle.lua`); LuaLS is clean for the 27 Rope Arrow files.

- **New:** the search on the prototype's geometry with fixture rays and
  engine-like rays that hit back faces (every `edge_probe_v4.lua` case,
  H1's unknown samples, the refinement cap, continuations), slope finishes
  at the arithmetic's radii, directions, the shared plan check and duration
  rule, the settings and contracts; and in the climb fixture with the real
  PLAYER and GLOBAL: Prompt, Automatic and Off at a crest, a refused start,
  a lost start reply (cancel), a lost cancel, Activate, a blocked rise
  returning to the rope, lost flight (sinking), a save mid-mantle, a ledge
  beside a clear climb, a slope finish that climbs on, and the steep
  message.
- **Existing tests changed:** hand-built mount results carry
  `mantleRopeGap` (schema 3). Seven tests of the top exit and the pinned
  cast sequences now run with the mantle **Off**, which leaves their
  behavior and cast digests exactly as before; with Prompt a crest now
  offers a mantle (decision 3).
- **Regression proof.** With the old `global.lua`, `player.lua` and
  controller, all 13 integration tests fail; the other 13 test the new
  modules, which the old sources cannot load.
- Evidence: `.tmp/mantle-implementation-2026-10-06/`.

**Install** (with the owner's OK). Nine files, two of them new; then fully
restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/shared/mantle.lua` (new) | `6deb626b` |
| `scripts/RopeArrow/shared/mantleSearch.lua` (new) | `37f01b9a` |
| `scripts/RopeArrow/player/mountedController.lua` | `3f5e2c18` |
| `scripts/RopeArrow/player.lua` | `f1b1dda2` |
| `scripts/RopeArrow/global.lua` | `0550cae1` |
| `scripts/RopeArrow/shared/contracts.lua` | `8ed5a501` |
| `scripts/RopeArrow/shared/constants.lua` | `223bf2f1` |
| `scripts/RopeArrow/shared/configuration.lua` | `f0efc57e` |
| `l10n/RopeArrow/en.yaml` | `0cd3b478` |

**Live checks:** the design's section 11 (20 checks), recording the mode,
the `status().mantle` line and `openmw.log`. Start with 1 (a flat roof,
Prompt), 2 (Automatic), 9 (Off), 4 (a balcony beside a clear rope), 6 (a
roof under and over 46 degrees), 10 to 12 (Activate, `DisableLevitation`, a
quicksave), and 20 (too steep).

**Not proven by the tests:**

- how native flight crosses an edge in game (step-up and slide), and how it
  feels with the walk animation;
- how Bullet treats sweeps that start overlapped, and back faces of open
  meshes (live checks 17 and 19);
- the vertical bob of the walk while rising, against the 12-unit sinking
  rule;
- query cost at a real ledge;
- whether 96, 64 and 128 feel natural, and the rope-to-edge distance at 48,
  64 and 96 (live check 5).

## October 6 mantle, first live try: roofs (step 7)

The owner installed the mantle build (`J:` matched the hashes above) and
reported: "there are pitched roofs that the player can walk on that you
cannot climb up ... The player gets stuck with the roof edge about halfway
up their body. Maybe we can have tests that show the reason why it was
rejected." Built and tested in the workspace; **not installed, not yet
checked live.** Design section 23 records it as I17 to I21.

**What was wrong** (found in the climb fixture; which of these the owner's
roofs hit is not known yet: the new log lines will say):

- **A flush eave left the climb's check ahead without an answer.** At the
  corner of wall and eave the check spends its 1024 queries refining.
  Unknown is never clear, so the planner held the climb, and situation A
  did not search on an unknown answer: the player hung under the eave with
  no offer. On the installed build 4 of 5 flush eaves (20 to 45 degrees)
  stuck this way, the edge about 95 above the feet.
- **Stepped roof tiles were refused** (`too_narrow`). Each tile's lower end
  stands proud of the next, so 49 past the eave the landing sat 6 above the
  eave tile's plane, beyond the 4-unit own-surface rule (design 5.6). None
  of 20 tiled roofs climbed.
- **On a 45-degree tiled roof the crossing's end was blocked.** 24 above the
  landing (5.10) was derived for a flat top; on a slope the checked body's
  uphill side stands that much higher.
- **Not reproduced, now guarded:** OpenMW's actor body (an axis-aligned box,
  half-width about 29) is wider than the climbing check's column (24). An
  eave can stop the body while the check passes, and nothing then started a
  search.

**What changes in game.**

- **Situation A also searches** when the check ahead has no answer, and when
  the engine stops the climb while the check passes: under 2 units of
  travel in 0.5 s of climbing with Up held. The stop ends as soon as the
  body moves 2 again. The mantle's own checks still treat no answer as not
  clear.
- **A walkable landing may sit up to 16 above the edge's plane** (stepped
  tiles, a kerb). Below the plane, and for a surface you would slide on,
  the rule stays 4; a stair's 40-unit riser is still refused.
- **A stand on a slope crosses higher:** 24, plus what the plane rises across
  the checked half-width (24 at 45 degrees; at most 32). The completion
  check allows the same extra drop, and GLOBAL's bound for a stand's
  crossing rises from 88 to 120 above the edge. Flat tops are unchanged.
- **Every refusal says why** (below).

**Diagnostics.**

- `openmw.log`: each refusal of situation A, once per change (again after
  5 s; a search that only skipped remembered edges is not logged). For
  example, a tiled roof on the installed build's rule:

  ```
  Rope Arrow: no mantle here (unknown, feet at 46, 0, 120): too_narrow.
  Rope Arrow:   edge 45.0 along bend, top 98.6 above the feet (reach 45.1, rope 0.0): too_narrow (centre landing sweep 48.8 past the edge: hit 6.0 off the edge's plane, allowed -4.0 to 4.0; normal z 0.9, at least 0.3)
  ```

  The first line names the trigger (`top`, `blocked`, `unknown`, `stalled`)
  and the feet. Each further line (up to four) is one refused edge: where
  it is along which direction, its top above the feet, its reach and rope
  distance, the refusal, and the measured value with the limit it broke.
  An edge refused before refinement reads like "edge 32.0 to 48.0 along
  wall, top up to -31.2 above the feet: too_far (estimated at least 135.9,
  limit 96.0)"; a direction with no edge, like "along camera: no_top (0 of
  11 columns found a top, 0 edges estimated)"; a query without an answer
  names the query.
- PLAYER `status().mantle` adds `trigger` and `reasons` (those lines);
  counter `climbStalls`.
- `I.RopeArrowPlayer_v1.mantleTraceText(count)` returns the last searches
  (up to 32, default 5) with their reasons; `logMantleTrace(count)` writes
  them to `openmw.log`.

**Which value each refusal names** (all constants in `shared/constants.lua`
unless a menu setting):

| Refusal | Value |
| --- | --- |
| `too_far` | `MANTLE_REACH` 96, from the chest |
| `gap` | the menu's ledge distance from the rope (default 96) |
| `too_narrow` | `MANTLE_SAME_SURFACE` 4, `MANTLE_LANDING_STEP` 16 (walkable, above the plane), a top's normal (70 degrees) |
| `no_landing` | `MANTLE_LANDING_RANGE` 64 from the edge's height |
| `outward_too_long` | `MANTLE_MAX_OUTWARD` 64 |
| `rise`, `crossing`, `outward` | the menu's climbing width (Obstacle checks); `MANTLE_CROSS_CLEARANCE` 24; `MANTLE_SLOPE_RISE_LIMIT` 32 |
| `no_top`, `no_edge` | the scan band (`MANTLE_SCAN_ABOVE_CHEST` 148), `MANTLE_MIN_EDGE_RISE` 16 |
| `too_steep` | no rope past the edge (decision 7) |

**Tests.** 791 consumer tests pass, 5 of them new; LuaLS is clean for the
27 Rope Arrow files.

- Every kind of refusal says why, with its numbers and the limit (reach,
  rope distance, a top 8 wide, an outward leg of 93, a broad ceiling,
  stairs 32 and 64 deep, an unanswered sweep and column).
- Stepped tiles at 20 to 45 degrees land as one surface. With the old
  tolerance put back for one search, the test shows the old refusal:
  "hit 6.0 off the edge's plane, allowed -4.0 to 4.0".
- A stand on a slope (0 to 45 degrees) crosses 24 plus the rise, its
  completion allows the drop, and GLOBAL's shared check accepts it; 2 over
  the new bound is refused.
- **A roof matrix in the climb fixture with the real PLAYER and GLOBAL:** 40
  walkable roofs (smooth and tiled; 20, 30, 35, 40 and 45 degrees; the eave
  flush or 16, 32 or 48 past the wall). Each is climbed with Up held, the
  offer taken, and must end standing on the roof; a failure prints the
  outcome, the climb's last decision and the mantle trace with reasons.
- A climb the engine stops (the fixture's stop switch): from the bottom it
  searches with trigger `stalled` and logs "no_top"; within reach it is
  offered by the stall and ends on the balcony.
- **Regression proof.** Against the installed build, all 5 new tests fail.
  The roof probe on the installed build: 16 of 20 smooth roofs climb (the
  4 flush eaves stick), 0 of 20 tiled; on this build 20 and 20.
- Evidence: `.tmp/mantle-roof-2026-10-06/` (`roof_probe.lua` with its
  variants, `evidence/`, `before/` = the installed files).

**Install** (with the owner's OK). Four files; then fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/shared/mantleSearch.lua` | `c18f3107` |
| `scripts/RopeArrow/player/mountedController.lua` | `df0219bf` |
| `scripts/RopeArrow/shared/mantle.lua` | `0c0b0cdc` |
| `scripts/RopeArrow/shared/constants.lua` | `4509d0d7` |

**Live check:** the roof that stuck, with Prompt. Hold Up at the eave. If
no offer comes, copy the `Rope Arrow: no mantle here` lines from
`openmw.log` (or `I.RopeArrowPlayer_v1.mantleTraceText(8)`): the refusal and
its numbers say which value to dial in.

**Not proven by the tests:**

- which of the causes the owner's roofs hit;
- whether the engine stops the body at an eave while the check passes (the
  stall is tested only with the fixture's stop switch);
- the tiles are a fixture model (3-unit lips every 20); real roof meshes may
  differ;
- how the higher crossing and the longer drop (up to 56) on a 45-degree roof
  look and feel.

## October 6 mantle, second live try: Seyda Neen's Nord roofs (step 7)

The owner installed the roof fixes (`J:` matched) and tried again in Seyda
Neen: "still got some failures and tested to make sure I could in fact walk
on the roof and was able to." Built and tested in the workspace; **not
installed, not yet checked live.** Design section 23 records it as I22 to
I24.

**What the log showed** (`openmw.log`, 18:22 to 18:24):

- Seven climbs refused `too_narrow`, each the same way: "centre landing sweep
  48.8 past the edge: hit -19.4 off the edge's plane ... normal z 0.8". The
  landing was walkable roof, about 20 below the plane the edge predicted.
- Twice the climb then went on up the rope and hung at the knot on the roof,
  searching every 0.15 s ("too_far", the only tops about 30 below the feet).
- One ledge under the tall Imperial house's 53-degree roof was refused for
  headroom: the rise met the roof's eave 177 above the ledge. Correct as
  designed: 24 above the ledge plus the 160-tall check needs 184.

**Why: the roof's collision mesh.** The positions are on `ex_nord_house_01`
and its neighbours. Its `RootCollisionNode` (30 triangles, read from
`Morrowind.bsa`) is, across the ridge in model units: the wall's top
(191, 256); the eave's lip 17 out and 42 up (208, 298); a **59-degree band**
24 in and 40 up (184, 338); then the **37-degree roof** to the ridge
(1, 476). The search takes the lip as the edge, and the edge's plane is the
band's. 49 past the lip the landing is on the flatter roof: 60 above the
lip, but 22 below the band's plane. The rule "within 4 of the edge's plane"
read a roof that turns flatter as a ledge that ends.

**What changes in game.**

- **A walkable landing below the edge's plane is this ledge's top while it
  is not below the edge itself** (within 4). A steep band that turns into a
  flatter roof is climbed over. A drop behind a parapet, flat or sloped, is
  still refused. Above the plane, the 16 of the first fix stays.
- **The stand's extra crossing height comes from the landing's slope**, not
  the edge's: on the Nord roof 18 (37 degrees), not the band's 32.
- **The log says more:** a `too_narrow` line now gives the edge plane's
  normal and the hit's height above or below the edge, and every refusal
  ends with the column profile of each direction searched, for example
  `columns along bend (offset:top/normal z): -64:- ... 32:68/0.52 48:83/0.80 ...`.
  Up to 8 lines per refusal.

**Not changed: the top exit on a pitched roof.** At the knot the top exit
places the player 32 above the ground it finds, and checks a box of
half-width 48 there. On a 37-degree roof that box's uphill side is inside
the roof, so the top exit never succeeds, and the climb hangs at the knot.
Activate or Jump lets go onto the roof. Tracker B13: the fix (raising the
landing by the slope, as for the mantle) moves GLOBAL's top-exit bound and
waits for the owner's decision. With this build the eave's offer comes
first, so the climb should not reach the knot on these roofs.

**Tests.** 793 consumer tests pass, 2 of them new; LuaLS is clean for the
27 Rope Arrow files.

- The Nord roof's profile in the search, with both ray models: a stand,
  crossing above the roof; a parapet with a drop behind, sloped or flat, is
  still `too_narrow`, its line saying how far below the edge.
- The Nord roof in the climb fixture with the real PLAYER and GLOBAL: climbed
  with Up held from the bottom of the rope, the offer taken, standing on the
  roof past the band.
- **Regression proof.** On the installed build both fail; the climb fails
  as the live session did: `too_narrow` at the eave ("hit -26.7 off the
  edge's plane"), then hanging at the knot with `too_far`. The earlier roof
  matrix (smooth, tiled, thick, rope 8 clear) still climbs 20 of 20 each.
- Evidence: `.tmp/mantle-roof-live-2026-10-06/` (the log, `esm_refs.py`,
  `nif_mesh.py`, `world_probe.py`, `grid.py`).

**Install** (with the owner's OK). Three files; then fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/shared/mantleSearch.lua` | `add2aa8e` |
| `scripts/RopeArrow/player/mountedController.lua` | `1119ee01` |
| `scripts/RopeArrow/shared/constants.lua` | `9ee23722` |

**Live check:** the same Nord roofs, with Prompt: Up at the eave should
offer "Press Up to climb over the ledge."; release and press, and you stand
on the roof. If not, the `no mantle here` lines now carry the edge's slope
and the column profile.

**Not proven by the tests:** the fixture has the Nord house's profile, not
its 3D mesh (the gable ends, a diagonal approach); the other Nord houses
(`ex_nord_house_02`, `_03`) were not read and may differ.

## October 6: the top exit on pitched roofs (B13), and the mantle's tuning in the menu

The owner, after the second roof fix: "let's fix b13 and make those tuning
values available in the mod menu". Built and tested in the workspace; **not
installed, not yet checked live.**

**The top exit on a pitched roof (tracker B13).**

- **Before:** at the knot on a walkable pitched roof the climb hung. The top
  exit placed the player 32 above the ground it found and checked a box of
  half-width 48 there; on a 20- to 45-degree roof that box's uphill side was
  inside the roof, so every attempt failed (in the climb fixture, 67 to 69
  attempts a climb, none succeeding).
- **Now:** the landing also rises by what the ground rises across the box's
  half-width: `48 (abs(nx) + abs(ny)) / nz` from the ground's normal, at most
  72 (`TOP_LANDING_RISE_LIMIT`). 36 on a 37-degree roof; 0 on flat ground, so
  every flat top exit is unchanged. GLOBAL's bound for a top-exit target, 48
  above the arrow, gains the same 72 (`climbing.matchesTopLanding`, shared).
  After the teleport the player drops onto the roof: about 68 on 37 degrees.
- **Still not covered:** with the mantle Off, a rope lying flat across a
  flat roof far from its edge leaves the body hanging outside the edge; the
  path from there to the landing crosses the edge, and the top exit refuses.
  With Prompt or Automatic the mantle climbs over that edge first.

**The mantle's tuning in the menu.** A new group, **Climbing over ledges,
tuning (experimental)**. Like the obstacle checks these are PLAYER's: they
apply the next time you grab a rope, and GLOBAL does not read them.

| Setting | Default | Range | What it does |
| --- | --- | --- | --- |
| Landing step | 16 | 4 to 48 | How far above the ledge's own surface a landing you can stand on may be (roof tiles, a kerb). 4 is the first build's rule; above about 40 the next step of a staircase counts |
| Extra height over slopes | 32 | 0 to 64 | The most the crossing over a sloped landing rises above 24. 0 crosses as over a flat top |
| Landing height range | 64 | 32 to 128 | How far from the edge's height the landing may be. Try 3's `ex_nord_house_03` refusal was 66.6 |
| Highest crossing above the edge | 120 | 24 to 216 | A plan crossing higher above the edge is refused, as `too_high` |

- **GLOBAL's own bound** for a stand's crossing is the widest the menu can
  reach: 24 + 128 + 64 = 216 above the edge (`MANTLE_CROSSING_LIMIT_MAXIMUM`).
  PLAYER refuses anything above the menu value before asking.
- **New refusal `too_high`:** "the crossing would be 104.0 above the edge,
  limit 96.0". A `no_landing` line now also gives its limit.

**Tests.** 796 consumer tests pass, 3 of them new; LuaLS is clean for the 27
Rope Arrow files.

- Each tuning value changes the search and its refusal names it: tiles
  refused at a step of 4 and taken at 8; a slope rise of 0 against 32 on a
  37-degree roof; the Nord roof refused with a landing range of 48
  (`no_landing`, limit 48) and a crossing limit of 96 (`too_high`).
- The menu's value reaches the search: a landing step of 4 set while idle,
  then a grab, refuses a tiled roof with "up to 4.0" in the reason.
- B13: the landing height on flat ground, on 37 degrees and capped;
  GLOBAL's bound at 120 above the arrow and one past it; and in the climb
  fixture with the mantle Off, roofs of 20, 30, 37 and 45 degrees end with
  the top exit at the first attempt, above the roof.
- GLOBAL's stand bound at 216 without a menu value, and at the menu's 120.
- **Regression proof.** On the installed build all 3 new tests fail; the B13
  probe hangs at the knot on every roof (`.tmp/b13-tuning-2026-10-06/`:
  `b13_installed_off.txt` against `b13_after_off.txt`).

**Install** (with the owner's OK). Seven files; then fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/shared/climbing.lua` | `5a92f76e` |
| `scripts/RopeArrow/shared/constants.lua` | `054fff0b` |
| `scripts/RopeArrow/shared/configuration.lua` | `9d1e324a` |
| `scripts/RopeArrow/shared/mantle.lua` | `6d4b8e6f` |
| `scripts/RopeArrow/shared/mantleSearch.lua` | `b17ac086` |
| `scripts/RopeArrow/player/mountedController.lua` | `146ef691` |
| `l10n/RopeArrow/en.yaml` | `cabbcce7` |

**Live checks:**

1. **B13:** with the mantle Off (or without taking the offer), climb to the
   knot of an arrow high on a Nord roof: the top exit puts you on the roof.
   A flat top exit (a wall's top) behaves as before.
2. **The menu:** the new group shows four numbers with their text; a change
   applies at the next grab. On `ex_nord_house_03` where try 3 refused
   (`no_landing` 66.6), set Landing height range to 80: offered.

**Not proven by the tests:** the drop after a top exit on a steep roof (68
on 37 degrees, up to 104 on a steeper one) and how it looks; GLOBAL accepts a
top-exit target up to 120 above the arrow, which nothing in game has
exercised.

## October 6 mantle, fourth live try: B13 and the tuning installed

The owner installed the B13 fix and the tuning menu (`J:` matches the
workspace for every Rope Arrow script and the l10n file) and tested in
Seyda Neen, 20:50 to 21:12: **"It's working much better for most roofs."**
No code changed after this try.

**From the log** (`.tmp/mantle-live-2026-10-06-try4/openmw.log`; the save
`SEYDA_NEED_SCREWING_AROUND`, Prompt, tuning at its defaults):

- **8 mantles started, 8 finished, none stopped:** 5 stood on the roof or
  ledge, 3 climbed over onto a slope and held the rope (slope finishes, at
  arclengths 135.8, 141.5 and 103.9). 4 of the 8 were ledges taken while
  hanging still (situation B).
- **The top exit (B13) probably worked:** each burst of searches at a rope's
  top ends within a second; in the second try they repeated for 6 s while
  the player hung at the knot. A completed top exit writes no log line, so
  the log cannot show it.
- **42 refusals,** in five groups (buildings found with the mesh tools):
  - **20 at a rope's top** (`too_far`: the only tops are below the feet),
    each burst followed by the top exit.
  - **`ex_common_tower_thatch`** (4, near -10027, -70917 and -9957,
    -71123): a 12-sided cone of thatch at 64 to 70 degrees (normal z 0.35 to
    0.45) in tiers. Nowhere to stand; the landing falls on the next facet or
    tier, 9 to 19 below the edge's plane (`too_narrow`).
  - **A tall house's ledge above `ex_nord_house_03`** (7, near -10382,
    -71849): a flat strip at z 849 with a 66-degree roof right behind it
    (`too_narrow`, the landing 42 above the strip on the steep roof).
    Correct: nowhere to stand.
  - **`ex_nord_house_03`, near -11143, -68017:** `no_landing`, the landing
    65.6 from the edge's height, the default limit 64, the same spot as the
    third try. Raising "Landing height range" should take it (not tried).
  - Single refusals near the tall Imperial house and its skywalk (`outward`
    blocked by a face 160 above, `rise`, `no_edge`) and elsewhere.

**Roof profiles read from `Morrowind.bsa`** (model units, the eave's lip
first):

| Model | Long sides | Ends |
| --- | --- | --- |
| `ex_nord_house_01` | lip, 59-degree band 24 in and 40 up, then the 37-degree roof | gables |
| `ex_nord_house_02` | lip, 54-degree band (normal z 0.59), then a 36-degree roof | sloped ends of the same profile |
| `ex_nord_house_03` | lip, 62-degree band 22 in and 40 up, then the 37-degree roof | **hipped: a 71-degree band (not a top), then a 46.5-degree roof, just past walkable** |
| `ex_common_tower_thatch` | a cone of 64 to 70 degrees in tiers | |

`ex_nord_house_03`'s hipped ends explain the third try's `no_finish` with
"0 hovering poses": the roof is too steep to stand on by half a degree, and
the slope finish found no pose. Open for the next session.

**The owner's answers** (2026-10-06, to the testing handoff's questions):

- **B13 is confirmed live:** in the fourth try the top exit put the player
  on the roof ("Yes"). A log line for a completed top exit is wanted
  ("Yes").
- **Roofs you would slide on keep you on the rope:** "In steep roofs that
  would cause the player to slide the player should remain attached to the
  rope as they would in real life." No tolerance near walkable: the
  46.5-degree hipped ends should end on the rope too ("let's keep the player
  attached to the rope after mantling"). So the refusals at the hipped ends
  (`no_finish`), on the thatch tower and at the ledge with a 66-degree roof
  behind it (`too_narrow`) are not the wanted behavior. On the thatch tower
  and the tall house the owner was "just seeing how mantling behaved", not
  trying to walk there. Tracker B14.
- **The feel:** "The flying up over the edge feels unnatural. The drop back
  down doesn't really strike me as unnatural." Tracker B15.
- **No review by Astra** of I17 to I26 ("I think we're good").
- **Testing order:** group R (roofs) first, then T2, then the design's live
  checks (group D), then group S.

**Next:** extensive live testing per the
[mantle testing handoff](docs/NEXT_SESSION_ROPE_ARROW_MANTLE_TESTING_2026-10-06.md).

## October 6 mantle testing, group R: roofs

Live tests of the installed build (the fourth try's), in Seyda Neen with the
tuning at its defaults. Logs are in
`.tmp/mantle-live-testing-2026-10-06/<test>/openmw.log`.

### R1: the Nord houses' eaves, Prompt (21:42 to 21:46)

- **6 mantles started, 6 stood, none failed:** 4 in situation A (2 along
  the arrow's wall, 2 along the rope's bend), 2 in situation B (along the
  camera). Each took 3.4 to 4.6 s. The start line gives no position, so the
  houses of these 6 are not known (a position is being added to it).
- **3 climbs had no mantle:**
  1. **`ex_nord_house_03` at (-11880, -70899), its hipped end** (the
     owner's report: "There was one roof where I tried on the house side
     where the roof was too steep to stand and I could climb past the eave.
     I think that was because the mantle couldn't fully execute with that
     little rope from the impact point to the eave."). The search ran with
     trigger `top`, within 32 of the knot: `no_finish`, "0 hovering poses",
     twice, then `no_top` 31 higher. The cross-section from the feet toward
     the house: a 71-degree band (normal z 0.32) to z 536, the
     46.5-degree hip roof (normal z 0.69) from z 557 to 647 along the
     section, then the 36-degree long-side roof.
  2. **`ex_nord_house_03` at (-10453, -71858), its hipped end:** trigger
     `top`; `too_narrow`. The edge's plane is the hip roof (normal z 0.7);
     the right landing sweep, 48.8 past the edge, hit a face of normal z 0.4
     4.2 below the edge (not read from the mesh; probably the next face
     at the hip's corner).
  3. **The same house's long side, near (-10479, -71481):** the climb went
     past the eave with Up held and no search, hanging about 49 out from
     it: a ledge beside a clear climb is searched only while hanging still
     (design 5.1). At the first search (`blocked`, feet at 463) the edge
     was 10 above the feet and 99.0 from the chest: `too_far` (limit 96).
- **The owner's explanation of the hipped end holds** (Measured in fixture:
  the hipped end built from the mesh). The hip roof is only 129 deep from the
  band to the ridge. A pose hovering clear of a 46.5-degree slope needs
  radius 120, with its grip far up the slope. From a knot on the hip, the
  rope runs only 93 to 117 past the edge, so every pose tried is less than
  32 past the edge or under 24 above it. With the knot on the ridge beyond
  the hip, the same roof ends holding the rope. Tracker B14.

### R2: the houses' ends (2026-10-07, 11:46 to 11:47)

The owner installed the three log lines (`J:` matches: `mountedController.lua`
`a2afda57`, `mantleSearch.lua` `d2008446`) and tried the ends of the roofs
("I assumed you meant the more steeply pitched sides of the roofs").

- **3 ropes, 2 mantles started, 2 stood:**
  - **`ex_nord_house_02` at (-10788, -69959),** the end of a wing: first
    `too_far` (reach 97.8, limit 96), then, 25 higher, a stand along the
    arrow's wall (reach 88.1).
  - **`ex_nord_house_01` at (-10380, -70667),** its gable end, below the
    ridge: a stand along the camera (reach 80.4).
- **`ex_nord_house_03` at (-11880, -70899), its hipped end** (R1's house):
  4 `no_finish` with trigger `blocked`. The new line says why: "0 hovering
  poses of 135 tried at arclength 101.0 to 5.0, the rope reaching 61.8 past
  the edge: 133 less than 29.4 past the edge, 2 under 24.0 above the edge".
  The climb went on to the knot (`too_far`: the only tops below the feet)
  and the top exit placed the player **on the 46.7-degree hip roof:** "left
  the rope at its top (landing at -11928.1, -70716.0, 730.7; ground slope
  46.7 degrees, normal z 0.69; landing raised 58.0 for the slope)". A slope
  you slide on, against the owner's rule (tracker B7, B14). The owner did
  not slide: "at the very peak of the roof there is a walkable surface. If
  I had left that and gone on the pitched roof I would have slid."
- **The three new log lines work live:** the start's feet, the `no_finish`
  counts and the top exit.
- (29.4 is the climbing half-width plus 8: this profile's half-width is
  21.4, not the fixture's 24.)
- **Not run: a rope at a slant across the eave** (the second half of R2).
  The owner: the rope is designed to hang straight up and down, so this is
  an extremely unlikely scenario, and the code is not changed for a test.
- **Automatic still showed "Press Up to climb" sometimes** (the owner had
  Automatic on for these tests): tracker B16. Offers are not in the log, so
  this log cannot say which message or why.

### R6: flat tops, Automatic (2026-10-07, 12:57 to 13:04)

The offer and settings log lines were installed first (`J:` matches:
`mountedController.lua` `b8e2fb0b`, `player.lua` `e7dc5d4b`). The owner:
"I had automatic climbing enabled and still got the 'press up to climb up'
several times."

- **3 mantles started, 3 stood** (stand finishes):
  - **the docks' end** (`ex_de_docks_end`), climbed from the water:
    situation A, at once (reach 53.9);
  - **two Dunmer shacks' flat roofs** (`ex_de_shack_02` at (-13470, -71703)
    and at (-13689, -70902)): one in situation B, offered in Automatic as
    "Press Up to climb onto the ledge." and taken 0.9 s later; one in
    situation A, at once.
- **Refused, each correctly:**
  - **The docks' centre** (`ex_de_docks_center`, near the boat): a rope
    railing stands on the dock's edge (`Furn_De_Rope_06_UNIQUE`, its
    collision from z 146 to 175, 55 to 84 above the dock). A landing sweep
    hit its top 83.8 above the edge (`too_narrow`), and the crossing met it
    (`crossing`).
  - **A platform by the lighthouse** (`ex_common_plat_cent` with a door
    frame, `ex_com_dframe_lthus`, near (-12127, -74545)): 7 refusals. The
    crossing's column met something 80 above the crossing (headroom: the
    check is 160 tall), and `too_far` at 96.5 to 103.4 (limit 96).
  - **Higher at the lighthouse** (feet at -12301, -74585, 870): `too_far`
    (100.4).
- **B16, from the log** (Measured live): this session showed **exactly one**
  "Press Up" message, the situation B offer above, with mode automatic.
  The mod shows its two "Press Up" prompts only from the offer code, which
  now logs each one (`mountedController.lua`, `makeMantleOffer`); no other
  loaded mod has such a message. Situation B is an offer in Automatic by
  design (5.1).

### R6 rerun: the messages noted (2026-10-07, 13:12 to 13:20)

The owner reran with Automatic and noted the messages: "the messages were
'Press Up to climb onto the ledge.'" Log:
`.tmp/mantle-live-testing-2026-10-06/r6-rerun/openmw.log`.

- **B16, settled from the log** (Measured live): 10 offers, all `situation
  B, mode automatic, ... trigger still`, all "Press Up to climb onto the
  ledge.", each taken 0.1 to 0.9 s later. The one situation A mantle
  started at once. So Automatic behaves as designed; whether it should also
  take a ledge beside the rope is the owner's decision.
- **11 mantles started, 9 stood, 2 failed, both drifting down** (the first
  failures in these tests; the owner did not mention them):
  - **Rope 21, a Dunmer shack's 20-degree roof** (`ex_de_shack_02` at
    (-13689, -70902); feet at -13520, -70662, 326; situation B): "the
    mantle stopped: blocked during crossing", then "the mantle failed
    (mantle_blocked, crossing); drifting down." The plan's checks had
    passed. Three seconds earlier a search at the same spot refused a
    crossing "blocked by endpoint at (-13641.5, -70728.5, 436.3)". Not
    known why the engine stopped the body: the start line does not give the
    crossing's ends, and the failure line does not give where the body
    stopped. A possible cause (Derived, not shown): the engine's body
    (half-width 29.28) is wider than this profile's checked column
    (half-width 21.4). **The owner:** the arrow stuck in tree foliage, not
    the shack's chimney it was aimed at ("We have arrows set to impact on
    hitting rendering rays"); the failure message showed, and after
    touching the roof the SlowFall ended and movement was normal again.
  - **Rope 30, by the tall Imperial house** (`ex_common_house_tall_02`
    and its platforms; feet at -12059, -70532, 451; situation B): "the
    mantle failed (mantle_completion, crossing); drifting down." It arrived,
    but the support check under the feet failed; the line does not say
    which sweep missed or what it hit. The owner did not notice it.
- **Refusals:** 9 `no_top` at a rope's top by a shack (nothing above), 3
  `too_narrow` and 2 `crossing` high at the lighthouse, 2 `rise`, 1
  `too_narrow` and 1 `too_steep` by the tall Imperial house.

### R7: a steep roof with the rope running up it, Automatic (2026-10-07, 13:38 to 13:39)

On the tall Imperial house by the census office (`ex_common_house_tall_02`
at (-9887, -71547), its 53-degree roof), one rope climbed twice. Log:
`.tmp/mantle-live-testing-2026-10-06/r7/openmw.log`.

- **The mantle did what R7 expects, twice:** over the eave onto the slope,
  holding the rope above it: "climbed over the ledge and holds the rope at
  arclength 135.0" (situation A, at once) and "... at arclength 125.0"
  (situation B, offered, taken). The first slope finishes since the
  fourth try, and the first with the start lines' details.
- **Then, climbing on, the top exit placed the player on the 52.8-degree
  roof,** both times: "left the rope at its top (landing at -9848.2,
  -71541.1, 1112.5; ground slope 52.8 degrees, normal z 0.60; landing raised
  72.0 for the slope)". The player slid back down. The owner: "Kind of
  terrifying pressing forward/up and climbing towards the arrow impact and
  then automatically detaching and flying straight back down the way you
  climbed up."
- **The owner's proposal:** "Maybe we shouldn't detach the player
  automatically on roof/surface where the player cannot stand, but will
  slide when they reach the arrow and rope's end. Maybe that should just be
  the limit they can travel until they press the detach key." Tracker B7.
- 4 refusals: 2 `rise` (the rise met the eave above) and 2 `too_far` at the
  rope's top.

Diagnostics asked for during live testing (the owner: "Yes" to the top
exit's line). No search, plan or move changes. Built and tested in the
workspace; **not installed, not yet checked live.**

- **A completed top exit is logged** (testing handoff, section 3, item 3):
  `Rope Arrow: left the rope at its top (landing at -174.0, -0.0, 431.0;
  ground slope 37.0 degrees, normal z 0.80; landing raised 36.2 for the
  slope).` The rise is B13's (`climbing.topLandingHeight`); 0.0 on flat
  ground.
- **A started mantle names the feet,** as the refusal lines do, so the log
  shows which building it was: `Rope Arrow: mantle started (situation A,
  feet at 64, 0, 280, direction wall, stand finish, reach 67.6, rope
  distance 3.4, outward 0.0).`
- **A slope finish that finds no pose says why.** Before: "0 hovering poses;
  the first one's body check: nil nil at -". Now each pose tried is counted
  by the first rule it broke, with how far the rope runs past the edge:
  `no_finish (0 hovering poses of 180 tried at arclength 141.2 to 9.2, the
  rope reaching 93.1 past the edge: 168 less than 32.0 past the edge, 12
  under 24.0 above the edge)`. The other counts are "without a pose",
  "below the feet", "over 128.0 above the edge" and "with a corner under the
  edge's plane"; only those that dropped a pose are listed. When poses
  exist but are blocked: `no_finish (3 hovering poses, 2 by the body check
  and 1 by the continuation; the first one's body check: ...)`.

**What the probe showed** (`.tmp/mantle-live-testing-2026-10-06/probes/`;
Measured in fixture, from the meshes in `Morrowind.bsa`):

- **`ex_nord_house_03`'s hipped end:** the eave's lip, a 71.6-degree band
  (normal z 0.31), then the 46.5-degree hip roof (normal z 0.69) to the
  ridge, only 129 deep in plan. With the knot on the hip, every search ends
  `no_finish`: the rope runs 93 to 117 past the edge, and of 180 to 225
  poses tried, most are less than 32 past the edge and the rest under 24
  above it. The one usable pose on that slope has radius 120. With the knot
  on the ridge beyond the hip, the climb ends holding the rope.
- **Then the top exit** placed the fixture's player on the 46.4-degree hip
  roof ("landing raised 50.5"), a surface they would slide on: it accepts
  ground up to 60 degrees (tracker B7).
- **`ex_common_tower_thatch`** (in cross-section): the eave's lip, a
  69.4-degree tier, a 63.1-degree tier, then the cap at 65 to 68 degrees.
  Its 69-degree tier gets no slope finish either: of 330 poses, 312 are
  less than 32 past the edge and 14 over 128 above it. The live
  `too_narrow` lines are side sweeps landing on the next facet of the
  12-sided cone, which the 2D fixture cannot model.

**Tests.** 799 consumer tests pass, 3 of them new; LuaLS is clean for the 27
Rope Arrow files. Against the installed build all 3 new tests fail, the
hipped end with the live line's "nil nil at -"
(`regression_before.txt`). The pinned cast sequences are unchanged.

**Install** (with the owner's OK). Two files; then fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/player/mountedController.lua` | `a2afda57` |
| `scripts/RopeArrow/shared/mantleSearch.lua` | `d2008446` |

**Live check:** a top exit (the mantle Off, or no offer taken) writes the
"left the rope at its top" line; a started mantle's line gives the feet; a
`no_finish` refusal lists its counts. **Installed by the owner 2026-10-07**
(`J:` matched); all three lines seen live in R2.

## October 7 mantle testing: offer and settings log lines

The owner, with "Climbing over ledges" on Automatic: "I still sometimes saw
the 'press up to climb' messages. Sometimes I didn't see those messages.
This must be a bug and should be flagged. We probably need more detailed
logging to see what is happening and why." (Tracker B16.) Diagnostics only:
no search, plan, move or settings change. Built and tested in the
workspace; **not installed, not yet checked live.**

**Two causes the source allows** (Derived, not yet seen in a log):

- **Situation B is never automatic** (design 5.1): hanging still and looking
  at a ledge offers "Press Up to climb onto the ledge." in Automatic too.
- **A menu change applies at the next grab:** PLAYER applies settings only
  while not holding a rope, so a mode changed on the rope stays as it was
  until you let go. Only then can "Press Up to climb over the ledge."
  (situation A) show in Automatic.

**New lines in `openmw.log`:**

- Each offer, with the mode in effect and the message shown:
  `Rope Arrow: mantle offered (situation B, mode automatic, feet at 28, 0,
  112, direction camera, stand finish, reach 33.9, rope distance 56.8,
  trigger still): "Press Up to climb onto the ledge."`
- Each withdrawal, with its reason (input, moved, aim, refused, geometry,
  or detached: <why>):
  `Rope Arrow: mantle offer withdrawn (situation A, reason input, after
  0.3 s).`
- The start says the mode and whether an offer was taken:
  `Rope Arrow: mantle started (situation A, mode automatic, at once, feet
  at 64, 0, 280, ...)` or `(situation B, mode automatic, offer taken, ...)`.
- Settings: `Rope Arrow: a settings change waits until you let go of the
  rope (now mounted).` once while holding a rope, then
  `Rope Arrow: settings applied: mantleMode prompt -> automatic.` with every
  changed key.
- The steep message: `Rope Arrow: showed "It's too steep to climb." (feet
  at 64, 0, 297).`

**Tests.** 802 consumer tests pass, 3 new and 2 extended; LuaLS is clean for
the 27 Rope Arrow files. Against the installed build those 5 fail, and only
those. The pinned cast sequences are unchanged. Evidence:
`.tmp/mantle-live-testing-2026-10-06/` (`regression_before_offers.txt`,
`suite_offers_verify.txt`, `offers_*.diff`, `offers-baseline/`).

**Install** (with the owner's OK). Two files; then fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/player/mountedController.lua` | `b8e2fb0b` |
| `scripts/RopeArrow/player.lua` | `e7dc5d4b` |

**Live check:** with Automatic, every "Press Up" message has a matching
"mantle offered" line naming its situation and mode; a mode change made on
the rope logs the wait, then "settings applied" after letting go.
**Installed by the owner 2026-10-07** (`J:` matched); used in R6 and its
rerun.

## October 7 mantle testing: failure details in the log

For tracker B17: two mantles failed safely in the R6 rerun after their
checks passed, and the log could not say why (the owner's OK for the
logging). Diagnostics only: no search, plan, move or query change on any
successful path. Built and tested in the workspace; **not installed, not
yet checked live** (installed with the two sections below).

- **The route** follows each start line: `Rope Arrow:   route: feet (63.6,
  0.0, 279.6) -> rise top (63.6, 0.0, 424.0) -> finish (-48.2, 0.0, 424.0);
  crossing height 424.0, planned speed 145.6, limit 4.5 s.` An outward leg
  adds its end; a slope finish names its arclength and radius.
- **A stopped or failed mantle says what the move rules saw:** the leg, the
  body against the leg's target, the progress in the last window, the
  highest point and the drop below it, the distance off the leg's line, and
  the time against the limit (before the legs: which reply PLAYER was
  waiting for). For example: `Rope Arrow:   crossing (leg 2 of 2): body at
  (8.0, 0.0, 423.4), target (-48.2, 0.0, 424.0), 56.2 to go; 0.0 closer in
  the last 0.52 s (at least 2.0 per 0.50 s); highest 423.4, 0.0 below it
  (sinking at 12.0); 0.6 off the leg's line (limit 24.0); 2.03 s of 4.52 s.`
- **A blocked leg names what is in the way:** after the decision, three thin
  rays along the leg from the feet, middle and head, 48 past the target,
  give each hit's distance, position, normal and object (`recordId` when
  the engine gives one).
- **A failed completion check lists its three sweeps** (hit or not, height
  below the feet, normal) and the rule broken with its limit, e.g.
  `completion failed: the highest support is 43.9 below the feet, more than
  the 32.0 allowed`. Sweeps after the first failure are cast for the log
  only; the verdict is computed exactly as before.
- An unconfirmed finish or abort, a reply that does not validate, and
  GLOBAL's refusal detail add a reason line.

Tests: 805 (3 new, 3 extended); against the installed build exactly those
6 fail. Evidence: `.tmp/mantle-live-testing-2026-10-06/`
(`regression_before_failure.txt`, `failure_*.diff`, `failure-baseline/`).

## October 7 mantle testing: Automatic takes a ledge beside the rope after a second

The owner's decision (tracker B16, option 2, 2026-10-07), after the R6
rerun showed every Automatic "Press Up" message was a ledge beside the rope
(situation B), which design 5.1 had kept a prompt in both modes. Built and
tested in the workspace; **not installed, not yet checked live.**

- **Automatic, a ledge beside the rope:** no message. After hanging still
  facing it for 1 s (`MANTLE_AUTOMATIC_WAIT`), it is taken exactly as a
  press of Up would take it: the whole plan is checked again first. Up
  pressed during the wait takes it at once.
- **Cancelled by the offer's existing rules:** Down, Left or Right; moving
  more than 16; turning the camera more than 30 degrees; the ledge no
  longer found; letting go. Each is logged as a withdrawal.
- **Prompt and situation A:** unchanged.
- **The log:** `mantle offered (situation B, mode automatic, ..., trigger
  still): no message; taken after 1.0 s unless withdrawn.`; the start says
  `taken after the wait`, `offer taken` (pressed) or `at once`.
- **The menu text** of "Climbing over ledges" says so.

Tests: 808 (3 new, 1 changed); against the failure-detail build exactly the
3 Automatic tests fail. Evidence: `regression_before_option2.txt`,
`option2_*.diff`, `option2-baseline/`.

## October 7 mantle testing: no top exit onto ground you would slide on

Live test R7: past a slope finish the climb went on to the knot, and the
top exit placed the player on the 52.8-degree roof; they slid back down.
The owner: "Maybe we shouldn't detach the player automatically on
roof/surface where the player cannot stand ... Maybe that should just be the
limit they can travel until they press the detach key." No message ("No
message. They'll figure it out the hard way."). Tracker B7. Built and tested
in the workspace; **not installed, not yet checked live.**

- **The top exit lands only on ground you can stand on** (under 46 degrees,
  the mantle's stand rule), in PLAYER's attempt at the knot and in the
  planner's landing check. On steeper ground there is no top exit, no
  outset or lift for one, and no rejoin: the climb holds at the rope's end
  until Activate or Jump.
- **Unchanged:** where a descent stops (`TOP_MIN_GROUND_NORMAL_Z` 0.5),
  GLOBAL's landing bound, and every top exit onto ground you can stand on
  (B13's 20 to 45 degrees).
- **Every reason the top exit finds no landing is in `openmw.log`** (for
  tracker B18 too), once per kind and position (again after moving 32 or
  letting go): a summary, then one line per landing column (no ground, too
  steep, too steep to stand on, outside GLOBAL's bound, no body clearance
  with the blocker, a dismount that could not be sent), and GLOBAL's
  refusal of a dismount. For example:
  `Rope Arrow: no top exit: the ground at the top is too steep to stand on
  (slope 52.8 degrees, normal z 0.60; you can stand on under 46 degrees);
  holding at the rope's end.`
- Decision 7's "It's too steep to climb." can now show at a steep knot when
  the mantle's refusals there are all `too_steep`, since no top exit moves
  the player any more.

Tests: 810 (2 new: a 46.7-degree roof with the mantle Off, and R7's
52.8-degree roof in Automatic after a slope finish; both hold at the knot,
log once, and let go on Activate). Against the option 2 build both fail:
its top exit lands on the steep roof. Evidence:
`regression_before_topexit.txt`, `topexit_*.diff`, `topexit-baseline/`.

**For all three:** 810 consumer tests pass; LuaLS is clean for the 27 Rope
Arrow files; the pinned cast sequences are unchanged.

**Install** (with the owner's OK). Four files, carrying all three changes;
then fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/player/mountedController.lua` | `221a07a4` |
| `scripts/RopeArrow/shared/mantleSearch.lua` | `aecbbe5b` |
| `scripts/RopeArrow/shared/constants.lua` | `dcf12f86` |
| `l10n/RopeArrow/en.yaml` | `5fd54057` |

**Live checks:**

1. Automatic: hang still beside a ledge facing it: after about a second you
   climb onto it with no message; turning away or moving first cancels it.
2. A steep roof (over 46 degrees) with the arrow on it: at the rope's end
   you stay on the rope until you let go; the log has the "no top exit"
   line once. A walkable roof's top exit as before.
3. B18: an arrow in the edge of a flat ledge (not foliage), climbed to the
   top: read the `no mantle here` and `no top exit` lines.
4. Any failed mantle is followed by its detail lines.

### Installed and tried, 2026-10-07, 14:05 to 14:18

The owner installed the four files (`J:` matches the workspace for every
Rope Arrow script and the l10n file) and played with Automatic on; the
"Ledge distance from the rope" was raised from 96 to 140 ("settings
applied: mantleRopeGap 96 -> 140"). Log:
`.tmp/mantle-live-testing-2026-10-06/checks-0107/openmw.log`.

- **14 mantles started: 12 stood, 1 blocked rise went back onto the rope
  (the next try stood), 1 failed and drifted down.**
- **No top exit onto ground you would slide on (B7): works live.** At
  63.5 and 66.2 degrees: "no top exit: the ground at the top is too steep
  to stand on (...); holding at the rope's end." Top exits onto walkable
  roofs still happen (28.1, 35.9 and 39.7 degrees).
- **Automatic's ledges beside the rope (B16, option 2):** 9 offers, all
  "no message; taken after 1.0 s unless withdrawn". 7 were taken by a
  press of Up within 0.1 to 0.5 s ("offer taken"); 2 were withdrawn
  (`input` after 0.1 s, `geometry` after 0.2 s). None was taken by the
  wait itself.
- **The failure details work.** Two new cases for tracker B17:
  - **A rise judged blocked at its start** (near the lighthouse's upper
    shack, feet at -12350, -73839, 765): "1.2 closer in the last 0.50 s (at
    least 2.0 per 0.50 s)", 0.52 s into the rise, and "in the way ...:
    feet (+8): clear; middle (+80): clear; head (+152): clear". It went
    back onto the rope ("back on the rope at arclength 7.0"), and the
    mantle started again 0.7 s later and stood.
  - **A failed completion check at `ex_nord_house_02`** (by its door, feet
    at -10951, -70343, 597): it arrived 4.8 short of the finish, the centre
    sweep hit 64.7 below the feet (normal z 0.81), the right sweep hit
    nothing, the left 45.6 below (normal z 0.96): "the right sweep found no
    walkable support". It drifted down.
- **B18, the top exit at a ledge by the arrow.** Several "no top exit
  (...): none of the 9 landing columns passed", every column "no ground".
  The columns start at the arrow and run along the player's side of the
  rope (`climbing.topLandingColumns`; its comment: "The mounted player's
  current radial side is the intended ledge side"). For an arrow in a
  wall's face at a ledge's edge the player hangs out from the wall, so the
  columns probe open air. At the same spots the mantle's search found the
  ledge and refused it:
  - by the tall Imperial house's platforms (feet at -12033, -70533, 449): a
    flat top 145 above the feet, its edge 37 along the arrow's wall, reach
    61: `no_landing` ("left landing sweep 48.8 past the edge hit nothing");
  - by a tall chimney near the skywalk (feet at -9852, -71924, 1050): a flat
    top 155 above the feet, its edge 71 along the camera: `no_landing` (the
    right sweep);
  - beside the tall Imperial house by the census office (feet at -10050,
    -71424, 399): `rise` (the rise met something 310 above the feet).

### The standing probe: how much of the body must be on a ledge (2026-10-07)

For tracker B18, with the owner's OK: a separate test mod (`mods/Standing
Probe`, installed at `J:/OMWMods/Standing Probe`, not part of Rope Arrow)
placed the player across the walkway of the tall Imperial house by the
census office, every 2 units, for 1 s each (Measured live, OpenMW 0.51, the
owner's rotating box; `.tmp/standing-probe-run1/openmw.log`):

| Facing the edge | Box reach toward the edge | Held down to | Fell |
| --- | --- | --- | --- |
| Squarely (0 degrees) | 28.5 (depth 57) | 0.4 of the box over the walkway (centre 28.1 past the edge) | at 0 overlap |
| 45 degrees | 40.8 (depth 81.7) | 0.7 over the walkway (centre 40.1 past) | at 0 overlap |

No placement slid off the edge: on this flat walkway any part of the box
over it holds the player still, as OpenMW's source says (the whole box is
swept down). The first three 45-degree placements were pushed up to 7.4
units by something behind the start, not off the edge. The mantle's
landing rule (the body's centre 49 past the edge, all three sweeps on the
ledge) is therefore far stricter than the engine.

**The release run** (after Astra's review of the narrow-ledge proposal
asked for it; `.tmp/standing-probe-run2/openmw.log`): dropped from 24
above, the player held down to 0.6 of the box over the walkway and fell
only at no overlap. Turning +-90 degrees after landing never moved the
player; turning +-45 degrees near the wall pushed them up to 7.8 toward the
edge, still standing. Tracker B18 and the proposal's section 4 have the
details.

## October 7 narrow-ledge landing (tracker B18)

The owner's report: at the rope's end beside the walkway of
`ex_common_house_tall_02` there was no way onto it. The walkway is about 35
deep with a wall behind it, and today's stand puts the body's centre 49 past
the edge. The standing probe (above) showed the player stands with almost
none of the body box over a ledge. Built from
[proposal revision 4](docs/ROPE_ARROW_NARROW_LEDGE_LANDING_PROPOSAL_2026-10-07.md),
approved by Astra after four reviews; the footing of 16 is the owner's.
Built and tested in the workspace, then **installed by the owner
2026-10-07** (`J:` matches the workspace for every Rope Arrow file); **not
yet checked live.**

- **A narrow pass, only after the whole search found no plan.** It tries
  this search's refused stands in order (`too_narrow`, `no_landing`, or a
  stand's `crossing`) on the same 2048-query budget. The first unknown
  answer ends it with no mantle. A search that succeeds today returns the
  same plan with the same casts (138 searches compared cast by cast).
- **Only for the tested body:** OpenMW's rotating box at scale 1 with the
  default half extents (29.28, 28.48, 66.5), and only on ledges within about
  10 degrees of flat. Otherwise everything is as before.
- **The ledge is measured from the edge:**
  - thin rays every 2 units, each boundary refined to 0.5;
  - anything more than the landing step above the ledge is an obstruction;
  - nine rear rays find a wall;
  - the body goes to half the depth, held back so the yaw envelope stays 3
    from the wall (1 including the skin);
  - the footing must be at least the setting at both ends of the arrival
    radius (6 short and 6 long);
  - two side rays check the ledge to the body's sides.
- **The crossing** uses today's body check turned to the ledge and trimmed
  12 at the back, plus 357 thin rays over the last 14 units: sampled
  coverage, which can miss an object narrower than 4 or thinner than 8.
  Today's rise and outward checks run first, unchanged.
- **At arrival** the support is scanned again under the body's actual
  position: no unbroken run of at least the setting, a missing side, or no
  answer means the protected drift down.
- **New menu setting:** "Climbing over ledges: tuning" > "Minimum footing on
  a narrow ledge" (4 to 56, default 16), read at the grab.
- **Log lines:**
  - the mantle start adds `narrow ledge: depth ..., wall ..., body centre
    ... past the edge in [..., ...], footing ... at 6 short, ... at 6 long,
    yaw envelope ... from the wall, ... including the skin`;
  - each narrow refusal names the limit that refused it;
  - the arrival writes `narrow arrival: ... along u, ... along the edge;
    footing ...: supported; yaw error ... degrees.`

**Where the build differs from the proposal:**

- the crossing height follows today's stand rule (24 above the edge plus the
  slope rise; the same on flat ledges);
- the support rays run from the plane plus 24 plus the check height plus 8
  down to 64 below it;
- after a narrow success, refusals within 32 of its edge are dropped from
  the search's memory, so Prompt's re-checks do not skip the offered edge;
- when every narrow candidate is refused, the search still returns today's
  first refusal; the narrow lines are added to the log.

**Watch for live:**

- **64-deep stairs** now get a stand on the step, the next riser counting as
  the wall behind it (today: refused as `crossing`);
- **query cost:** about 560 queries per search on the walkway, repeated at
  each re-check (every 0.15 s) while a Prompt or Automatic offer stands; no
  frame-time measurement yet;
- **the climb fixture arrived 4.1 short**, leaving the body's centre 2.7
  past the edge over the drop with 26.4 of footing: a pose the standing
  probe supports, not yet seen in a real mantle.

**Tests.** 825 consumer tests pass, 15 new (`tests/rope_arrow_narrow_ledge.lua`;
the prototype's box world ported as `tests/rope_box_world.lua`); LuaLS is
clean for the Rope Arrow files. 14 of the 15 new tests fail on the previous
build (the 15th checks the test world itself). Every accepted plan passes
its own arrival at -6 to +6 along and +-6 across. Evidence and baselines:
`.tmp/narrow-ledge-implementation-2026-10-07/` (`case-table.md`,
`compare_casts.py`, `run_before.lua`).

**Install** (with the owner's OK). Six files; then fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/shared/mantleSearch.lua` | `87fb9631` |
| `scripts/RopeArrow/shared/climbClearance.lua` | `d9c5a600` |
| `scripts/RopeArrow/player/mountedController.lua` | `be5cd2cd` |
| `scripts/RopeArrow/shared/constants.lua` | `66c5b139` |
| `scripts/RopeArrow/shared/configuration.lua` | `beac184a` |
| `l10n/RopeArrow/en.yaml` | `747593aa` |

**Live checks:**

1. The census office walkway between beams, in Automatic and in Prompt:
   you stand on it; note the `narrow ledge` and `narrow arrival` lines.
2. The docks walkway between beams.
3. A beam end is refused (a side ray).
4. A wide flat roof and a Nord roof behave as before.
5. After a real narrow mantle, turn continuously; note your position, any
   drift and whether you stay on the ground.
6. Any stutter while an offer stands at the walkway (the query cost).
7. Separately: the headroom setting experiment (proposal 5.13).

**Next:** group R (roofs) is done through R7. The next session runs these
narrow-ledge checks first, then the rest of the mantle tests (the tuning
group, the design's live checks, the new triggers):
[the 2026-10-07 testing handoff](docs/NEXT_SESSION_ROPE_ARROW_MANTLE_TESTING_2026-10-07.md).

## October 7 narrow-ledge live checks (N1, N2)

Live, 2026-10-07, Automatic, "Ledge distance from the rope" at 140, tuning at
its defaults. Logs: `.tmp/mantle-live-testing-2026-10-06/n1-n2/openmw.log`
(18:55 to 18:59) and `n1-retry/openmw.log` (19:23 to 19:30). Each position
was placed on the houses' collision meshes (`locate.py`, `probe_a.py`,
`headroom.py`, `n1-retry/locate2.py` there).

- **The owner, after the first try:** the docks house's walkway let the
  player climb up; the census office house's never did: "No message or
  prompt, just stopped at the ledge." In Automatic a refused ledge and the
  hold at the rope's end write only to the log.
- **N2, the docks house** (`ex_common_house_tall_02` at (-12136, -70368)):
  the log shows narrow mantles completed at 18:57:53 and 19:30:10 ("climbed
  over the ledge and let go"), and at 19:30:30 across a beam from its side
  (26.3 deep and long: revision 4 allows it; a beam end met end-on stays
  refused). One failed at arrival (18:57:25, below).
- **N1, the census office house** (`ex_common_house_tall_02` at (-9887,
  -71547)): in the first try every spot was under something overhead. A
  skywalk (`ex_common_skywalk_01`) passes 149 above the walkway over about
  200 of its length (model y -4 to 200), and the roof's eaves are 169 to 179
  above at both ends; a stand's crossing needs 184 (24 plus the 160 check
  height). A side ray that hit the skywalk 172 up counted as an obstruction,
  and the rise hit it at 180. **After the owner's retry beside the skywalk,
  the log shows two narrow mantles completed** (19:24:12 and 19:27:04), both
  starting in the clear stretch of the second bay (model y about 206 to
  294).
- **N7, the arrivals:** 4.7 to 6.0 short of the target along u, never long;
  -1.7 to +0.2 along the edge; the yaw error 5.7 degrees (the traversal's
  tolerance) in five of six, 1.4 once.
- **The failed arrival (18:57:25):** "refused: the side sample 29.5 along the
  edge, 1.0 past it, is drop". Its search direction (the camera) was 2.3
  degrees off square to the walkway. The narrow pass takes the search
  direction as the edge's normal; the arrival checks the ledge 29.28 to
  each side at 1 past the edge, which falls outside a real edge more than
  1.96 degrees off, while planning checks the sides only mid-footing. The
  five that completed were 0.0 to 1.2 degrees off. Reproduced on the fixture
  (`.tmp/narrow-ledge-oblique-2026-10-07/oblique_probe.lua`: at 2.0 to 3.0
  degrees every arrival pose from -6 to +6 is refused). **Proposed, for
  Astra's review (the owner's choice), not built:**
  [edge-direction proposal](docs/ROPE_ARROW_NARROW_LEDGE_EDGE_DIRECTION_PROPOSAL_2026-10-07.md).
- **Also in these logs:**
  - a wide stand failed at completion (19:25:17, census office, camera
    direction): its columns grazed a beam's side, the landing ended where the
    beam meets the walkway's edge, and a completion sweep touched that
    edge's corner (normal z 0.58). Tracker B17.
  - many `too_far` refusals at 96.4 to 107: the fixed reach of 96 from the
    chest, separate from the menu's "Ledge distance from the rope".
  - two rises blocked by a beam's side 33 along the walkway: today's rise
    box on the world's axes, at 45 degrees to the census office house
    (revision 4, 5.15).
- **Not reported yet:** N3 (a beam end met end-on), N4, N5 (turning after a
  narrow mantle), N6 (stutter while an offer stands); how the second session
  looked.

## October 7 narrow-ledge landing: the edge's own direction (B18 follow-up)

The live failure at the docks house (18:57:25, section above): the narrow
pass took the search direction as the edge's normal, so with the camera 2.3
degrees off square the arrival's side sample at 1 past the edge fell off the
real edge, a plan its arrival could never pass. Built from
[the edge-direction proposal, revision 2](docs/ROPE_ARROW_NARROW_LEDGE_EDGE_DIRECTION_PROPOSAL_2026-10-07.md),
approved by Astra after two reviews; the owner chose A and B together, the
five-pose preflight and the nominal reach of about 22 degrees. **Built and
tested in the workspace; not installed.**

- **The edge's line is measured** where the side rays go: at the body's half
  width either side of where the search met the edge, the boundary between
  the drop and the ledge, bisected to 0.25 (18 thin rays).
- **The landing goes square from the feet** on that line, measured again
  there when it lies more than 2 along the edge from the first measurement
  (18 more rays; if the ledge cannot be measured there, the candidate is
  refused). The scan, the route and the plan use the measured normal, so the
  body crosses square to the ledge and faces it, and a standing offer's
  re-check (every 0.15 s, along the plan's direction) finds the same edge.
- **Not measured** (the edge more than about 22 degrees off, or the ledge
  ending within the body's half width): the search's own frame, as before.
- **A sampled arrival preflight:** before a plan is accepted, the arrival's
  own check must pass at the target and 6 along and across it. It samples
  five poses; it does not prove every pose within the arrival radius. The
  real arrival check and the protected drift down stay.
- **What changes in play:** narrow mantles from the camera or the rope's bend
  on edges up to about 22 degrees off square, where the 2-to-3-degree band
  failed at arrival and anything more was refused; within about 35 of a
  walkway's end, or at a corner, fewer narrow offers (the across poses fall
  past the end). Non-narrow mantles are unchanged (the narrow pass runs only
  after the whole search found no plan).
- **Log lines:** the narrow start line and each narrow refusal add "edge N
  degrees off the search direction" (with ", landing N along it, measured
  again there") or "edge not measured (...)"; new refusals: "the edge could
  not be measured at the landing point, ..." and "its own arrival at +0
  along, +6 across: narrow arrival: ...". A mantle taken from a standing
  offer starts from its last re-check, which searched square: its start line
  reads about 0 degrees.
- **Cost:** about 675 queries per narrow candidate on the walkway (692 when
  measured twice), after the search before it (before: 545); repeated at each
  re-check while an offer stands. No frame-time measurement yet.

**Tests.** 831 consumer tests pass (6 new; 3 updated to the measured values,
each run complete: the body's centre is now measured from the measured edge
point, while the physical target stays 0.74 / 1.44 past the real edge and 3
off the wall). The new ones fail on the installed build: an oblique search
(2.3 to 22 degrees, world angles 0, 45, 90, plus the live scene and arrival),
repeated re-checks from the same feet (within 0.2, `sameEdge`), the walkway's
end, the house's corner, a beam end and side, the reach, unknown edge rays,
the preflight (Astra's hole refused at the target; the transverse strip as
the stated limit; an unknown pose), and in the climb fixture a Prompt offer
from a camera 5, 8 and 20 degrees off square kept through about ten re-checks
and taken after release and press, and an Automatic situation-B offer at 8
degrees taken after the wait (the first plan measured off square, every
re-check square on the same edge). LuaLS is clean for the Rope Arrow files.
Evidence: `.tmp/narrow-ledge-edge-direction-implementation-2026-10-07/`
(baselines, the suite, the tests against the installed build, LuaLS); the
prototype and its checks: `.tmp/narrow-ledge-edge-direction-revision2-2026-10-07/`.

**Install** (with the owner's OK). Two files; then fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/shared/mantleSearch.lua` | `c5865cfe` |
| `scripts/RopeArrow/shared/constants.lua` | `119a5a78` |

**Live checks:**

1. The docks walkway with the camera a few degrees off square (as at
   18:57:25): it stands; note the `narrow ledge` and `narrow arrival` lines.
2. Prompt at a walkway with the camera 5 to 20 degrees off square: the offer
   stands while Up is held, and a fresh press takes it.
3. Both walkways from the wall direction: as before.
4. A beam end met end-on, and the walkway's end: refused.
5. Any stutter while an offer stands (N6), and turning after a narrow mantle
   (N5).

### Installed and tried, 2026-10-07 (20:57 to 21:05)

The owner installed both files (`J:` matches) and ran around Seyda Neen in
Automatic (`.tmp/mantle-live-testing-2026-10-06/edge-direction-2/openmw.log`;
an earlier run's log was overwritten by a restart):

- **11 mantles started, 11 completed** ("climbed over the ledge and let go"),
  none failed. **6 narrow:** 3 on the census office house's walkway, 3 at the
  docks house (one across a beam from its side again); 5 ordinary stands
  elsewhere.
- **Arrivals:** 4.2 to 5.5 short of the target, -2.1 to -0.9 along the edge,
  all supported.
- **Situation B from the camera:** 5 offers taken by pressing Up (none by the
  wait). Their start lines show the last re-check's square search (0.0 to
  0.2 degrees); the angle the camera first found the ledge at is not logged.
- **The preflight refused one plan** (20:58:35, census office): the arrival
  6 across would put a side sample under the skywalk ("is end"); an offer
  from a slightly different place 1.5 s later stood.
- **Offers withdrawn:** twice by Down, Left or Right during the wait
  (`input`), once by a re-check that found no matching plan while the
  player drifted near the reach limit (`geometry`), re-offered 7 ms later.
- **Cost seen live:** 844 to 876 queries per accepted narrow candidate (the
  crossing check costs 646 to 678 on the real meshes, 475 on the fixture);
  one refused candidate 1080.
- **Refusals:** 32 of 61 were `too_far` (the fixed 96 from the chest), 25
  `no_top`.
- **Not yet shown:** a mantle known to start from a camera off square (checks
  1 and 2 need the offer's angle in the log); N5 and N6.

## October 8 mantle reach setting (tracker F9)

The owner thought "Ledge distance from the rope" was the reach. It is the
edge's distance from the rope, and it works ("settings applied:
mantleRopeGap 96 -> 140"); the hand reach from the chest was the fixed 96, and
it refused most ledges (32 of 61 refusals on 2026-10-07 evening). Built from
[the reach setting proposal](docs/ROPE_ARROW_MANTLE_REACH_SETTING_PROPOSAL_2026-10-08.md);
the owner chose the range, default and group, and to build it without
Astra's review. **Built and tested in the workspace; not installed.**

- **New menu setting** "Climbing" > **"Ledge reach"** (`mantleReach`), beside
  "Ledge distance from the rope": how far from your chest the edge of a ledge
  may be, in a straight line; **64 to 128, default 96** (unchanged behavior
  at 96). Applies the next time you grab a rope; a change while holding one
  waits until you let go, and the log names it ("settings applied:
  mantleReach 96 -> 112").
- **GLOBAL enforces it** from the grab's snapshot, like the rope distance: the
  mount result's limits carry it (schema 4); PLAYER's search and GLOBAL's
  plan check both use that copy.
- **Bounds that follow it:** the highest top the search keeps (chest +
  reach), where the downward scan starts (52 above that), how far out the
  columns go (the reach rounded up to 16), and the crossing's longest
  horizontal travel (reach + 64). At 96 they are 192, 148 above the chest, 96
  and 160, as before.
- **Saves do not change:** a saved attachment keeps only the two climbing
  speeds; after a load the re-attachment takes the current settings.
- **Watch:** a larger reach means a longer flight up and over the edge (B15),
  and more ledges to check per search (L3).

**Tests.** 834 consumer tests pass (3 new, all failing on the previous
build; the mount-result, settings and search tests updated to carry the
reach). At 96, 138 search scenes are identical to the previous build, cast by
cast (`.tmp/mantle-reach-setting-2026-10-08/compare_casts.py`). The new tests:
the setting (range, default, menu group and place, rejection); the bounds at
112 and 128 (an edge 100 out found only at 112, a top 124 above the chest
kept only at 128, a crossing of 165 allowed at 128), GLOBAL's check following
its snapshot, the reach required in the search and the check; and in the
climb fixture a crest 77 from the rope, refused at 96 (the columns end at 96)
and climbed at 112 (reach 103.9, GLOBAL accepted), and a grab at 112 then 96
chosen while held still climbing. LuaLS is clean for the Rope Arrow files.
Evidence and baselines: `.tmp/mantle-reach-setting-2026-10-08/`.

**Install** (with the owner's OK). Eight files; then fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/shared/constants.lua` | `ab7bb66c` |
| `scripts/RopeArrow/shared/configuration.lua` | `d53cbb15` |
| `scripts/RopeArrow/shared/contracts.lua` | `8b7be0d1` |
| `scripts/RopeArrow/shared/mantle.lua` | `7d4e1049` |
| `scripts/RopeArrow/shared/mantleSearch.lua` | `a35a4c07` |
| `scripts/RopeArrow/global.lua` | `8a0cf946` |
| `scripts/RopeArrow/player/mountedController.lua` | `78655302` |
| `l10n/RopeArrow/en.yaml` | `320ade5b` |

All eight together: PLAYER and GLOBAL must agree on the mount result's
schema (4).

**Live checks:**

1. The menu shows "Ledge reach" (default 96) under "Ledge distance from the
   rope".
2. At 96: as before (`too_far` lines say "limit 96.0").
3. At 112 (or your value): spots that logged `too_far` 96 to 107 (the census
   office house's ends, the docks house's side) are offered or refused for
   another named reason; the `too_far` lines say "limit 112.0".
4. The flight over the edge at the larger reach: how it looks (B15).
5. Changing the setting while holding a rope: the old value holds until you
   let go.

### Installed and tried, 2026-10-08 (15:14 to 15:27)

The owner installed the eight files (`J:` matches) and ran around Seyda Neen
in Automatic, then Prompt
(`.tmp/mantle-live-testing-2026-10-06/reach-1/openmw.log`):

- **The setting works:** "settings applied: mantleReach 96 -> 128" at
  15:21:01. Before it, `too_far` lines said "limit 96.0" (7); after it,
  "limit 128.0" (4, edges 128.8 to 133.8 away).
- **Three mantles beyond the old 96** after the change, all accepted by
  GLOBAL and completed: 15:21:12 (situation B, reach 99.4), 15:22:31
  (situation A, 110.9), 15:24:08 (situation B, 100.1).
- **21 mantles started, 19 completed, 2 failed** (both at 96, before the
  change, neither about reach; tracker B17); 6 narrow, all supported; 8 top
  exits; Prompt's "Press Up to climb over the ledge." and "Press Up to climb
  onto the ledge." shown; GLOBAL accepted all 21 and rejected none.
- **The failures:**
  - 15:16:24, a wide stand on a roof (feet at -10326, -70992, 578): arrived
    5.9 short; the left completion sweep found no support (the landing near
    the roof's end), as in B17's earlier roof-end case.
  - 15:17:33, a narrow mantle onto the docks house's beam from its side
    (feet at -12166, -70437, 436): the rise stopped 17 up with nothing on the
    leg's rays. From the mesh (Derived): the feet were 26.6 out from the
    walkway's front edge, and turned toward the beam the body's box reaches
    29.28 sideways, under the walkway; its top stopped 0.4 below the walkway
    slab's underside. Today's rise check uses the climbing column (21.4 wide
    each side for the owner's settings), which passed. The retry 11 s later,
    35 out, stood.

## October 8 mantle rise headroom (tracker B17)

The 15:17:33 docks failure above: the rise was checked only by the climbing
column (21.4 each side, on the world's axes), narrower than the body's box
(29.28 to the side), so an underside beside the rise stopped the body while
the check passed. Built from
[the rise headroom proposal](docs/ROPE_ARROW_MANTLE_RISE_HEADROOM_PROPOSAL_2026-10-08.md),
revision 3, which Astra reviewed three times and accepted. The owner chose
all three recommendations (grid spacing 8, no outward retry, the skip inside
today's square) and to build. **Built and tested in the workspace; not
installed.**

- **After today's rise check passes**, thin rays go straight up on a grid
  over the body's outline:
  - The grid is no more than 8 apart, inset 0.5, edges and corners
    included.
  - Each ray runs from the top of the head at the rise's start to the top of
    the head at its end, plus 2.
  - Points inside today's square are skipped, since its own volume check
    already cleared them. So are points past the ledge's face.
  - The default body costs 42 rays square to the world, and 38 to 40 at
    other angles.
- **Any hit refuses the rise.** It does not try an outward leg instead. An
  unanswered ray or a spent query budget refuses as unknown, as every other
  query does.
- **Every mantle's rise** gets the check, wide and narrow, including the rise
  after an outward leg.
- **The outline** follows OpenMW 0.51.0's bounds:
  - A rotating box turns with the rise, an axis-aligned box keeps the
    world's axes, and a cylinder is a circle.
  - Indoors the bounds are already scaled. Outdoors they are the settings'
    defaults, times your scale.
  - The box is taken as centred on you and resting on your feet, as both
    vanilla skeletons' boxes are. Another skeleton is approximated.
- **What it misses, by design:** anything thinner than the grid's spacing
  that lies between two grid lines, beyond today's column; and the 0.1-radian
  yaw tolerance of the traversal.
- **The log:**
  - A refused rise names it: `... is blocked by headroom at (x, y, z), a thin ray`.
    In the narrow pass the line reads `refused by the rise (the body's headroom)`.
  - Every "mantle started" adds a body line, for example:
    `body: RotatingBox, half extents 29.3 x 28.5 x 66.5, scale 1.00, bounds read indoors (already scaled); outline 29.3 across x 28.5 along, 133.0 tall.`
- **What you see:** at the docks house, a rope close beside the walkway
  (about 25 to 29 out) gives no mantle onto the beam's side; from about 30
  out it climbs as before. Mantles that rise clear are unchanged.

**Tests.** 843 consumer tests pass: 9 new (`tests/rope_arrow_rise_headroom.lua`)
and 3 updated.

- **The new tests:**
  - The docks scene at world angles 0, 90 and 45.
  - The sampling guarantee and its stated misses.
  - The ray counts and the skip's premise, with a blocker inside today's
    square and one grazing it.
  - An unanswered ray, and a spent budget.
  - The rise after an outward leg, and no outward retry.
  - The shapes and scale.
  - The outline's rules and the body line's text.
  - In the climb fixture, with the owner's climbing width 16:
    - An overhang over the body's back refuses the mantle, and 2 farther
      back it stands (GLOBAL accepts).
    - The body line names the indoor, outdoor and missing bounds.
- **On the installed build**, the fixture's overhang scene starts the mantle
  from the same place, and it never completes (GLOBAL lets it expire).
- **The updated tests:**
  - Two narrow-ledge query bounds, which grow by the rise's 30 rays (32 at
    45).
  - One same-casts comparison, whose control profile now closes the narrow
    pass with a missing shape rather than an axis-aligned box (that would
    turn the outline).
- **The recorded scenes:** all 138 keep their outcome and finish, and their
  casts equal the reviewed prototype's, cast by cast.
- **LuaLS** is clean for the Rope Arrow files.
- **Evidence and baselines:** `.tmp/mantle-rise-headroom-implementation-2026-10-08/`
  and `.tmp/mantle-rise-body-2026-10-08/`.

**Install** (with the owner's OK). Install all three files together:
`mantleSearch.lua` uses the new constants, and the controller uses the
search's body text. Then fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/shared/mantleSearch.lua` | `8cd95b1f` |
| `scripts/RopeArrow/shared/constants.lua` | `89f56806` |
| `scripts/RopeArrow/player/mountedController.lua` | `cb839962` |

**Live checks:**

1. **The docks house.** Mantle onto a beam's side from a rope close beside
   the walkway, about 25 out. Expected: no mantle, and the "no mantle here"
   lines name headroom. From about 35 out, it stands.
2. **The bounds' rule in the engine:**
   - In the console, enter `player->setscale 1.2`.
   - Make one mantle outdoors and one indoors.
   - Expected body lines:
     - Outdoors: half extents 29.3 x 28.5 x 66.5, bounds read outdoors,
       outline 35.1 across x 34.2 along.
     - Indoors: half extents 35.1 x 34.2 x 79.8, bounds read indoors, the
       same outline.
   - Afterwards, `player->setscale 1`.
3. **The roofs and walkways that worked** work as before.
4. **Watch for stutter** while an offer stands (about 40 more queries per
   check).

### Installed and tried, 2026-10-08 (19:31 to 19:32)

The owner installed the three files (`J:` matches) and said it was "a lot of
fun". After a full restart they tried "the house near the walkway" and could
not mantle (`.tmp/mantle-live-testing-2026-10-06/headroom-1/openmw.log`).

- **This was the census office house, not the docks house.** The feet were
  at model y 188 to 241 on its front walkway, the N1 spot
  (`locate_today.py`). The skywalk lies 149 above that walkway over model y
  -4 to 200. The B17 spot is the docks house's beam side.
- **The new check did not refuse anything:** no `headroom` line appears. No
  mantle started, so there is no body line either.
- **The refusals were the house's known limits:**
  - Under and near the skywalk's end: a side sample or the first sample hit
    the skywalk, 149 to 184 above the walkway.
  - At y 233: the crossing's end reached into the skywalk (a block at model
    z -175.6, y 197.7).
  - Once, the walkway was 34.3 deep there, 0.01 too shallow for the body.
  - The wide search found the walkway too narrow.
- **A mantle was offered** at y 241, in the clear stretch past the
  skywalk's end, in Prompt mode. It was withdrawn 1.1 s later when Activate
  let go of the rope.
- **No Rope Arrow script errors.**
- **Still to do:** the headroom live check at the docks house (about 25 and
  about 35 out beside the walkway), and the body lines at
  `player->setscale 1.2` indoors and outdoors.

### Tried again, 2026-10-08 (19:44 to 19:45)

At the house by Arrille's Tradehouse (the B17 house), after a restart
(`.tmp/mantle-live-testing-2026-10-06/headroom-2/openmw.log`;
`locate_today.py` maps the positions). The house faces south: its walkway's
front edge is at world y -70410. The three beams stick out 86 south of it;
the westernmost, nearest Arrille's, spans world x -12241 to -12215.

- **No `headroom` line.** Neither rope set up the B17 case.
- **The first rope** hung west of that beam, past the walkway's west end. Its
  searches were refused by other checks:
  - Today's rise check hit the house's overhang 183 above the walkway.
  - A side sample hit an obstruction.
  - The landing was too narrow.
  - The top exit found no ground.
- **The last rope** hung 47 south of the walkway, at B17's east-west spot.
  Prompt offered situation B ("Press Up to climb onto the ledge."). The
  narrow mantle went north onto the walkway itself and stood. The walkway
  was ahead, not beside the rise.
- **The body line, first seen live:** `body: RotatingBox, half extents 29.3
  x 28.5 x 66.5, scale 1.00, bounds read outdoors (unscaled); outline 29.3
  across x 28.5 along, 133.0 tall.` That is the outdoor branch, as expected.
- **The B17 case** (15:17:33): the rope hung from the westernmost beam's east
  face, 27.7 from it. The feet were 27 south of the walkway's front edge.
  The mantle went west onto the beam's top, with the body's north side under
  the walkway slab.

### The beam checks, 2026-10-08 (19:49 to 19:53)

The owner tried the beam spot at all three beams of the house by Arrille's
(`.tmp/mantle-live-testing-2026-10-06/headroom-3/openmw.log`, Prompt). The
walkway slab's front edge is at world y -70409.6 to -70410.3, and its
underside at z 585.9.

- **The headroom check works live:**
  - **West beam:** refused at 26.7 from the slab's edge ("refused by the
    rise (the body's headroom) ... blocked by headroom at (-12132.4,
    -70407.5, 585.9), a thin ray"). From 42.1 it stood.
  - **East beam:** refused at 28.7 and 28.0.
  - **Middle beam:** stood from 35.6 and 38.1.
- **But at the east beam a rise stopped again**, four times (19:51:06 to
  19:51:11):
  - The first start was 32.4 from the edge. It rose 42 and stopped with its
    top 0.4 under the slab, 1.0 off the leg's line toward it.
  - Three retries from there stopped at once. Each time the same mantle was
    offered again within 0.02 s.
  - From 46.3 it stood.
- **Cause** (Contract and Derived): the traversal holds the body's facing at
  the edge of its 0.1-radian tolerance while it moves (`driveNativeTraversal`,
  to avoid turn animations).
  - Every narrow arrival today logged "yaw error +5.7 degrees".
  - Turned that much, the box reaches 31.98 sideways, not 29.28. With the 1.0
    drift, its corner went about 0.6 under the slab.
  - The headroom grid is laid out at the unturned facing (28.78 with the
    inset). The proposal named this limit (the yaw tolerance is not
    covered).
  - The narrow pass's crossing already uses this envelope (31.98 to the
    side, 31.26 along).
- **Every attempt checked against a turned outline plus a margin of 2 (to
  33.98):** it would refuse the stuck start (32.4) and keep every mantle
  that stood (35.6 and more).
- **Also seen:** the top exit, the middle beam's `today's check` refusals and
  the area past the east end (no ledge in reach, or too far) behaved as
  before.

## October 9 mantle rise headroom: the turned body and the hold (tracker B17)

The beam checks above found one rise the headroom check missed. The
traversal holds the body turned 0.1 radians off the planned direction, so its
corner reaches 31.98 to the side instead of 29.28, and it drifted 1 toward
the walkway. Built from
[the rise headroom proposal](docs/ROPE_ARROW_MANTLE_RISE_HEADROOM_PROPOSAL_2026-10-08.md),
revisions 4 and 5 (sections R4 and R5). The owner chose the ring with the
open-air rule, a margin of 2, and hold H2. The review of revision 5 accepted
the design for implementation. **Built and tested in the workspace; not
installed.**

- **The ring.** After today's rise check and the headroom grid (unchanged),
  thin upward rays go on a ring around the body:
  - The ring lies on the body's envelope over its 0.1-radian turn, plus 2
    for drift: 33.3 along the climb and 34.0 to the side.
  - An axis-aligned box or a cylinder does not turn, so it gets the 2 only.
  - Ring points are no more than 8 apart.
- **The open-air rule.** A ring ray's hit counts only if a sideways ray at
  head height, from the body's own outline out to that point, is clear.
  Something solid there is a wall the turned corner slides along, not an
  overhang it rises into.
- **What it misses, by design:** anything thinner than 8 between the body's
  own outer grid line and the ring, and anything with something solid
  beneath it at head height.
- **Cost:** 74 to 78 upward rays per checked rise (38 to 42 before), plus one
  sideways ray for each ring hit.
- **The hold after a blocked rise (H2).** After "the mantle was blocked; back
  on the rope", that ledge is not offered again until your feet are 8 units
  away from where the return left them.
  - Every frame on the rope checks the distance, and the check counts any
    movement: climbing, sliding, or moving around the rope.
  - Letting go, or loading a save, clears the holds.
  - Refused starts keep their 1.2 s memory.
- **The log:**
  - The return line adds "; not offered again until you move 8 units away."
  - A search that skips a held ledge says "N edges held after a blocked
    rise, until the feet move 8 units away".
  - The body line adds the ring, for example "; checked to 34.0 across x
    33.3 along".
- **What you see:**
  - At the east beam, about 32 out from the walkway's edge, no mantle (the
    log names headroom). From about 36 out it climbs.
  - Ropes beside walls are offered as before.
  - After a blocked rise, no new offer until you move.

**Tests.** 852 consumer tests pass: 9 new and 8 updated.

- **The new tests:**
  - The live beam distances: refused at 26.7 to 32.4, planned from 35.6,
    at both logged heights and your reach of 128.
  - Walls beside the rise, and an unanswered open-air ray.
  - Overhangs in the ring, and the stated miss.
  - The search's held and timed skip lines.
  - Five tests for H2:
    - A rise that climbed 38.8 before the block is held where it returned.
    - Released at the first frame 8 or more away.
    - Released after a trip away and back with no search in between.
    - An unread position keeps the hold, and exactly 8 releases it.
    - Letting go and loading clear it.
- **The updated tests:**
  - The geometry that now falls inside the ring.
  - The ray counts, and two narrow-ledge query bounds (739 to 743, and 777
    to 778).
  - The body line's text.
  - The docks scene, corrected to the house's mesh: open under the slab's
    front edge.
- **The recorded scenes:** all 138 keep their outcomes, and their casts equal
  the reviewed prototype's, cast by cast.
- **LuaLS** is clean.
- **Evidence and baselines:** `.tmp/mantle-rise-r5-implementation-2026-10-09/`
  and `.tmp/mantle-rise-yaw-2026-10-09/`.

**Install** (with the owner's OK). Install all three files together, then
fully restart OpenMW.

| File | SHA-256 |
| --- | --- |
| `scripts/RopeArrow/shared/mantleSearch.lua` | `8267c108` |
| `scripts/RopeArrow/shared/constants.lua` | `4b1d7a5d` |
| `scripts/RopeArrow/player/mountedController.lua` | `bedc164a` |

**Live checks:**

1. **The east beam:** from about 32 out, no mantle, and "no mantle here"
   names headroom. From about 36 out, it climbs.
2. **A rope close beside a wall** running the same way: the mantle is still
   offered.
3. **The hold:**
   - After a blocked rise, the log line says "not offered again until you
     move 8 units away", and no new offer appears while you hang there.
   - Move a little (climb, slide, or around the rope) and the offer can
     return.
4. **Timing**, before (now, on the installed build) and after, at the east
   beam about 36 out with the offer showing (the proposal's R5.5):
   - Type `luap`, then `assert(I.RopeArrowPlayer_v1.setFrameProfilingEnabled(true))`.
   - **Close the console** and wait about 15 s without moving.
   - Reopen it and at once type
     `assert(I.RopeArrowPlayer_v1.setFrameProfilingEnabled(false))`.
   - Then paste the two report lines from R5.5.
5. **The scale check** (still open from October 8): `player->setscale 1.2`,
   then one mantle outdoors and one indoors, and compare the body lines.

### Installed and tried, 2026-10-09 (11:53 to 11:59)

The owner installed the three files (`J:` matches: `8267c108`, `4b1d7a5d`,
`bedc164a`) and played in Prompt mode
(`.tmp/mantle-live-testing-2026-10-06/headroom-4/openmw.log`).

- **5 mantles started, 5 climbed over and let go, none stopped.** Three were
  at the house by Arrille's: the west beam, the middle beam, and the walkway
  itself. Two were at the Census Warehouse house: a beam, and the clear
  stretch of its walkway.
- **The ring refused where the turned body would have reached the walkway
  slab** (its edge at world y -70409.6):

| Time | Beam | Feet from the slab's edge | Result |
| --- | --- | --- | --- |
| 11:53:45 | West | 33.5 | refused: headroom (the ring, 33.98) |
| 11:53:47 | West | 50.4 | stood |
| 11:54:06 | Middle | 32.0 | refused: headroom, along the wall and along the camera |
| 11:54:09 | Middle | 30.8 | refused: headroom, both directions |
| 11:54:10 | Middle | 44.4 | stood |

  Each hit was at z 585.9, the slab's underside, with the ring point under
  the slab's edge. Revision 3 would have planned the 30.8 and 32.0 starts,
  where the stuck east-beam rise began (32.4).
- **The body lines** read "checked to 34.0 across x 33.3 along" outdoors.
- **Arrivals:** yaw error +5.7, -5.7 (three times) and -3.7 degrees. The body
  sits at the tolerance's edge on either side.
- **Searches:** no unknown and no spent budget. The largest narrow candidate
  used 922 queries.
- **No blocked rise happened,** so the hold (H2) was not exercised.
- **No Rope Arrow script errors.**
- **Still to do:**
  - The east beam's own spot (about 32 and 36 out).
  - A rope beside a wall.
  - The hold, if a rise is ever blocked.
  - The timing check, before and after (R5.5). The installed build is now
    the "after".
  - The scale check.

## October 11 clearance probe, and the probes with every collision shape (tracker B19, B20)

The owner's B20 report: moves around obstacles put the player far from the
rope. Their checks keep a box of half-width 48 clear, while the body is
about 29 each side. A second probe in the Standing Probe test mod now
measures how close OpenMW lets each collision shape come to walls and
ceilings. With it, both probes ran with the cylinder (shape 2), the
axis-aligned box (shape 0, OpenMW's default) and the rotating box (shape 1).
**Not part of Rope Arrow; nothing in the mod changed.**

- **The clearance probe:** `I.StandingProbe.clearance("walk")`, `"fly"`,
  `"ceiling"` or `"overlap"`, from the console (`luap`). It walks or flies
  into a wall (squarely and at 45 degrees), rises into a ceiling, or is
  placed overlapping a wall by 0 to 16. It logs each gap against the shape's
  reach. The README of `tools/standing-probe` has the steps.
- **Tests:** 18 geometry tests (6 new), and 7 that run the probe's own
  scripts in a simulated room.
- **Installed** 2026-10-11 with `tools/install.py`, at
  `J:/OMWMods/Standing Probe`. The owner keeps it in the launcher for later
  tests.

### The clearance runs, 2026-10-11

On the ground floor of Arrille's Tradehouse in Seyda Neen (an interior, so
the probe reads the body's own half extents, 29.28, 28.48, 66.50). The gap
is how far the shape stopped from the surface (Measured live; logs in
`.tmp/live-testing/2026-10-11-*`):

| | Cylinder | Axis-aligned box | Rotating box |
| --- | --- | --- | --- |
| Walk into a wall, square | 0.40 | 0.40 | 0.40 |
| Walk into a wall, 45 degrees | 0.40 | 0.40 | 0.40, corner first |
| Fly into a wall (32 up) | 0.40 (0.39) | 0.40 | 0.40 |
| Rise into a ceiling | 0.40 | 0.40 | 0.40 |
| Placed 1 to 16 inside a wall | pushed out to 0.20 clear (once, 1 stayed) | stayed inside | stayed inside |

- **The 0.4 is the engine's margin,** twice `sCollisionMargin` in OpenMW's
  movement solver. So a body needs its reach toward a surface plus 0.4, and
  the moves keep about 18 more than that square-on, about 7 more for a box
  at 45 degrees.
- **The engine does not reliably fix an overlap.** Both boxes stayed inside
  the wall. On the census walkway (below), the axis-aligned box placed in
  the air with its back inside the wall hung there, reported on the ground:
  the engine treats an actor it finds stuck as standing on flat ground. A
  move must never end with the body overlapping anything.
- **The flight** ran at 32, not 64, because the room's rafters hang below its
  ceiling. While levitating within 64 of the floor the engine still reports
  the player on the ground (its ground test reaches 2 + 62 down).

### The standing probe with every shape, 2026-10-11

On the census walkway (44 degrees off the world's axes) and the walkway of
the house by Arrille's (square to them), placed every 2 units, and dropped
from 24 with turns after landing (`run("release")`):

| Walkway | Shape | Reach toward the edge | Held up to | Fell at |
| --- | --- | --- | --- | --- |
| Census | rotating box, square (2026-10-07) | 28.48 | 28.1 | 30.1 |
| Census | rotating box, 45 degrees (2026-10-07) | 40.84 | 40.1 | 42.1 |
| Census | cylinder | 29.28 | 28.1 | 30.1 |
| Census | axis-aligned box | 40.82 | 40.1 | 42.1 |
| By Arrille's | axis-aligned box | 28.48 | 27.1 | 29.1 |

- **Every shape stands while any part of it is over the ledge,** placed or
  dropped. The cylinder and the axis-aligned box never turn, so turning
  after a landing never moved them.
- **The axis-aligned box cannot stand on the census walkway with its centre
  over it:** it needs about 41 from the wall, and the walkway is 35 deep.
  The wall pushed it to 5.5 past the edge.
- **The owner skipped one run:** the clearance probe against a wall 44
  degrees off the axes for the axis-aligned box. The census walkway's
  pushes put that wall where the house's mesh has it, within half a unit.

**Next:** two proposals for the owner and Astra. One for the narrow-ledge
landing per shape (B19): each shape sized by its own reach toward the edge.
One for the move and climbing widths per shape (B20, with the retract
margin, B11).

## October 11 narrow ledges for every collision shape (tracker B19)

The owner's B19 report: narrow beams stopped working with the other
collision shapes. Built from
[the per-shape proposal](docs/ROPE_ARROW_NARROW_LEDGE_PER_SHAPE_PROPOSAL_2026-10-11.md)'s
build specification (R4.3), with the owner's decisions D1 to D7, after three
of Astra's reviews. Branch `b19-narrow-per-shape`; **installed and tried
live; merging waits for the owner.**

- **All three shapes.** The narrow-ledge landing now runs for the rotating
  box, the axis-aligned box and the cylinder, at any scale. Only a shape the
  engine does not name keeps it off. Each body is sized by its own reach
  toward the edge: the axis-aligned box on the world's axes (40.84 at 45
  degrees), the cylinder its radius.
- **The centre may finish outside the edge,** for every shape: the footing
  behind it is what keeps the player standing. GLOBAL accepts a stand
  finish up to exactly 25 outside the edge; a rope finish keeps 1.
- **A walkway with a wall 27.8 to 34.26 behind its edge,** refused before,
  now takes the rotating box, held 3 from the wall with its centre outside
  the edge. Kerbs and rails behind the edge count as walls the same way.
- **A scaled body** checks its own height in the crossing, and its
  ledge-width samples grow with it.
- **The axis-aligned box and the cylinder** refuse a rise that would meet a
  thin ledge's underside. The rotating box keeps the installed limit.
- **The log:** the narrow plan line names the shape and its sizes, for
  example "narrow ledge: Aabb (support 40.84, reach 40.84, side 40.84;
  checked 160.0 tall)", and says "body 3.00 from the wall" for the shapes
  that do not turn. A side sample's refusal says how high the obstruction
  is (added at the owner's request during the live checks).

**Tests.** 870 consumer tests pass, 18 of them new, and LuaLS is clean. The
build reproduces the reviewed prototype's results exactly. New PLAYER and
GLOBAL tests run at 45 degrees and the owner's climbing width of 16.

### Installed and tried, 2026-10-11 (16:43 to 18:08)

The owner installed `867af10`, then `28ee8b3` (the side refusals' heights),
and played with each shape set in the launcher, at a climbing width of 16
(logs in `.tmp/live-testing/2026-10-11-b19-*`).

| Check | Axis-aligned box | Cylinder | Rotating box |
| --- | --- | --- | --- |
| Census walkway (44 degrees off the axes) | centre 8.42 and 8.45 **outside** the edge (Prompt, Automatic) | 3.08 and 2.94 onto it | 1.10 onto it |
| Walkway by Arrille's | 3.64 | 2.95 failed in the crossing (below); 3.16 | 0.92 and 0.86 |
| A beam's end | refused | refused | refused |
| A beam's side | landed (centre 13.0 on a 26-deep beam) | landed | landed |

- **Every narrow mantle that started stood and let go, except one.** The
  arrivals came 4.8 to 6.0 short of the target, with 22.3 to 27.5 of
  footing.
- **The axis-aligned box** turned on the spot after landing 8.42 outside the
  edge and stayed standing (the owner).
- **Scale (rotating box, outdoors):** 1.2 on the census walkway landed 5.16
  outside the edge, "checked 161.6 tall"; 1.5 by Arrille's landed 14.72
  outside, "checked 201.5 tall", and the owner stayed on the walkway after
  going back to 1. On the census walkway at 1.5 nothing was offered: the
  body's 44 to each side met something on the walkway's clear stretch.
- **Timing** (the mod's frame profiler, an offer standing): the frame time
  stayed at the 60 fps cap (at most 17.7 ms). The frame that searches the
  offer again, every 0.15 s, took at most 12.1 ms at scale 1.5 and 8.2 ms
  for the axis-aligned box at 44 degrees, of which world queries 3.9 and
  3.3 ms.
- **The one failure** was the rope's own check: a cylinder crossing at
  Arrille's ended with `uncertified_stabilized_rope` and drifted down. The
  log does not say which rope ray failed. It is B21 (#36).
- **No blocked rise, and no Rope Arrow script errors.**
- **Still to do:** a walkway with a wall 28 to 34 behind its edge (the
  rotating box and the cylinder landing outside it, then a turn), and the
  scale check indoors. No such place is known yet.

## October 12 obstacle moves sized by the collision shape (tracker B20, B11), and the log lines (B22, B24)

The owner's B20 report: moves around obstacles put the player far from the
rope. Built from
[the widths proposal](docs/ROPE_ARROW_CLEARANCE_WIDTHS_PER_SHAPE_PROPOSAL_2026-10-11.md)'s
R6.4 with R7, after the first build's live check found the moves still too
wide and the owner set the rule: "All the system has to do is check that the
player's collision shape is not hitting an obstacle to it's sides, back, or
front." Branch `b20-move-widths`, with the log lines on `b22-detach-log`,
`b24-grab-log` and `b20-move-log` on top; **installed and tried live;
merging waits for the owner.**

- **Each move checks the body's own shape** plus 2, in the pose's frame: the
  rotating box at its facing, the axis-aligned box on the world's axes, the
  cylinder turned to the move. No room is kept for a turn (the engine's).
  The width is 31.28 for every shape; the rotating box's was 42.85.
- **The climb must be able to go on from the new spot,** checked with the
  body's own shape, as high as the climbing check looks.
- **The checked height is the body's own plus 2** (135, not 160): the climb
  now stops 28 above the head, not 53.
- **After the first radius found, one 6 nearer** is tried on a budget of 384
  queries, for the moves and the grab.
- **The retract margin only when moving back in** (B11), as its menu text
  says. **Moving back in, a radius the check cannot decide is skipped,**
  never taken (the owner's decision).
- **The log says why** (no behavior change): every detachment names its
  reason (B22); a refused grab, a grab landing beyond 24 and a grab
  abandoned on arrival name the check that refused (B24); a move out that
  skips nearer radii names what refused each one.

**Tests.** 911 consumer tests pass, 13 new for revision 6 and 7 for the log
lines, and LuaLS is clean. The build reproduces the reviewed prototype's
numbers exactly.

### Installed and tried, 2026-10-12 (09:50 to 20:19)

The owner installed `0c257a3`, then the log lines (`4e100be`, `3e456df`,
`e2b2ce6`), with "Climbing over ledges" Off and a climbing width of 16, each
shape set in the launcher (logs and notes in `.tmp/live-testing/2026-10-12-*`).

| Check | Rotating box | Cylinder | Axis-aligned box |
| --- | --- | --- | --- |
| Census walkway, the first move | 36 (the first build: 96); about 10 from the edge | 36 | 48; 96 from the beam's side, where the beam lies along the move |
| A rope 35 to 40 from a wall | grabbed at 24 | grabbed (24 to 36) | grabbed at 36 (its corner reaches a wall at 45 degrees) |
| Out, past the walkway, back in | 24, 36, 48, back to 36 | 24, 36, 48, back to 24 | 24, 48, back to 72 (the skywalk above) |

- **No stall:** the climb went on past the walkway every time.
- **Timing** (the rotating box, the mod's frame profiler): `handlerMs` p99
  1.372 ms (1.911 before; the limit 2.911), maximum 2.079 ms (3.297 before;
  the limit 8).
- **The axis-aligned box's 96** is the census walkway's beam: from its side
  the beam's underside refused every radius from 24 to 90 along the move's
  line. The owner saw it with the collision boxes shown.
- **Found on the way, now issues:** pausing under a ledge, the body goes out
  and back in repeatedly (B5, #5); moving around the rope against an
  obstacle slides the body away and can freeze the climb (B23, #39); a grab
  right beside the rope can be refused or abandoned (B24, #40).
- **Not run:** a ledge's corner or a beam end (no place found).

## October 13 and 14 the rope's lighting, set in the menu (tracker F17)

The owner's F17: the rope glowed at night and looked flat. Built from
[the F17 proposal](docs/proposals/F17-rope-lighting/PROPOSAL.md) (revision 4,
decisions O1 to O10 on #41) in Rope Arrow and BeamFX, branches
`f17-rope-lighting`; **installed, accepted live, and merged with the owner's
OK** ("Record it, merge (Recommended)").

- **A "Rope appearance" group after "Rope":** Lighting **Scene** (the
  default: the sun or moon and the room's light, as on the walls), **Fixed**
  (a set light; Shading strength and Highlight width, defaults 70 and 50,
  greyed out otherwise) or **Off** (unlit, as before). A change applies at
  once, even while holding the rope; gameplay settings still wait until
  letting go.
- **BeamFX 1.12** (protocol 7, shader ABI 10, package `0.1.0-alpha.14`): a
  segment `shading` field, the rope's image mapped onto a round surface, a
  new fibres-only image, and the light. Rope Arrow needs it.
- **An older or missing BeamFX** draws no rope and, by B12 (#9), allows no
  climbing; GLOBAL now says so once: "Rope Arrow: BeamFX API 1.11 is older
  than the 1.12 this Rope Arrow needs; the rope is not drawn and cannot be
  climbed."
- **Limits:** lamps and torches do not light the rope (O5; the owner: "it's
  fine for now"). Brightness under Fixed is F20 (#44).

**Tests.** 931 Rope Arrow tests pass, BeamFX's 348 Lua tests and its GPU
suites (shading 168 checks with 29 mutations), and LuaLS is clean.

### Installed and tried, 2026-10-13 and 2026-10-14

BeamFX `d424bbf` (later `0395cd3`, the same game files) and Rope Arrow
`c6b656b`, then `8bd453b` (logs and notes in
`.tmp/live-testing/f17-step3b/` and `f17-step5-*`).

| Check | Result |
| --- | --- |
| Day, night, an interior, distances, changes while held | "looks good"; at night "the rope is dark like the walls" |
| A lantern or torch | darker than the lit wall (O5), accepted for now |
| The failure matrix (image missing or corrupt, a core without the shading array, F16's shaders left beside, post-processing off and on, recovery) | as designed; climbing worked throughout |
| BeamFX 1.11 with the new Rope Arrow | no rope and no climbing (B12); the line above corrected to say so |
| Saves: hanging, held, an interior and back, quick ropes, Fixed, `step_12` | "All steps worked as you described" |
| In-game budget (O10), VSync off, Scene, Fixed and Off against F16 merged | passed: frame medians within 0.04 ms, p99 within 0.03 ms or lower; Off's GPU p99 +0.031 ms accepted as noise |

- **Found on the way:** the first timing run was capped at 60 Hz by VSync
  (now off, and recorded with each run); the circling detach B1 (#1) was
  seen with its refusal named for the first time.
- **Open, on F19 (#43):** the in-game cost of re-sending the shading array,
  which happens only beside another BeamFX producer with a moving camera.

## October 14 the climbing animations, stage 1: the rope (tracker F2)

The owner's F2, stage 1: the player is animated on the rope with
DubiousNPC's clips from Parkourwind. Built from
[the animation design](docs/ROPE_ARROW_ANIMATION_DESIGN_2026-10-06.md) as
[the F2 proposal](docs/proposals/F2-animations/PROPOSAL.md) amends it
(revisions 2 to 5; the owner's decisions are on #17), on the branch
`f2-stage1-rope`; **installed, accepted live, and merged with the owner's
OK** ("Record it, merge (Recommended)").

- **A "Climbing animation" group** with **Animation profile**: **Hybrid**
  (the default: the rope pose, with the walking legs while you climb),
  **Full body** (the rope pose and climbing moves throughout; it needs
  OpenMW's "Player movement ignores animation") or **Off** (as before). A
  change applies at the next grab.
- **The clips:** hanging still; climbing up, at the climbing speed divided
  by 145 units per cycle and at most 1 (its known seam ships as it is, O5);
  climbing down, at 1 in Full body and a held pose in Hybrid. A short stop
  freezes the clip, and a longer one goes back to hanging. During a
  mantle's flight the clips are released, as before (stage 2 is the
  mantle).
- **It needs** OpenMW's "Use Additional Animation Sources". Without it there
  are no clips and one `Rope Arrow:` line, and climbing works as before.
- **The safety fallback:** Full body without OpenMW's setting freezes the
  climb. Rope Arrow notices within about 0.25 s, switches to Hybrid with a
  message, and stays Hybrid for the game session until the profile is
  changed.
- **Hits and blocks** no longer count as a stalled climb, so they cannot
  start a "stalled" ledge climb (O3, "Stall path only"). Reaching the top, a
  blocked or unknown route and an offer already showing work as before.
- **Interruptions:** a torch (O4), the storm brace, hits, knockdowns and
  death layer over the rope. Another owner on the same bones, a lost clip
  nobody announced, or a skipped request stops the animation for that climb,
  with one `Rope Arrow:` line. A model rebuilt during the climb (a grab from
  first person, or one AnimRefresh reports) is played again once.
- **New files:** `animations/` (made by `tools/derive_rope_clips.py`),
  `scripts/AnimRefresh/AnimRefresh_v5.lua` (bundled unchanged; v6 since 2026-12-10), and
  `scripts/RopeArrow/player/climbAnimation.lua`,
  `player/reactionObservation.lua` and `shared/climbPresentation.lua`.
  Restart OpenMW fully after installing, so the new files are found.

**Tests.** 985 Rope Arrow tests pass, and LuaLS is clean
(AnimRefresh's own three warnings are recorded, not fixed).

### Installed and tried, 2026-10-14 and 2026-10-15

Rope Arrow `edc2d95`, then `64fcbe0` and `3a14566` (logs and notes in
`.tmp/live-testing/f2-stage1/`; the owner's words are on #17).

| Check | Result |
| --- | --- |
| Hybrid and Full body | both healthy; Full body "looked better with the legs not walking" |
| Full body's speed | up 98.8 u/s and down 134 to 137, as before stage 1; climbing up plays at 0.68 |
| A grab from first person, and with a weapon or spell drawn | failed, fixed (below), and passed in every combination |
| The cost per frame | about 15 µs a climbing frame for the reaction check and the presenter together |
| `reloadlua`, a quickload, a load, a grab right after a load | the clips came back each time |
| The mantle | standing finishes passed; the walk carries the flight, as planned |
| A torch, a knockout | the torch arm shows; the grip held through the knockout |
| Hits, in Prompt and Automatic | the grip and pose held, and a hit's pause never counted as a stalled climb |
| Without "Use Additional Animation Sources" | one `Rope Arrow:` line, and climbing as before |
| The Full body fallback | fired within 0.7 s; its latch held across re-grabs and a quickload until the profile changed |
| Catches while falling, in Hybrid | failed sometimes, fixed (below), and passed |
| The looks | the hanging pose "good enough for now"; the climbing-up seam "definitely needs to be fixed"; the fit "needs work" (F12, #30) |

- **Found and fixed live,** each with a failing test first:
  - **a grab from first person** looked for the clips in the first-person
    model, which never has them, and stopped the animation (`fee5aec`);
  - **a grab with a weapon or spell drawn:** the engine's own put-away was
    taken for another mod's animation (`fee5aec`). The owner chose to start
    the rope pose at once ("At once");
  - **a catch while falling, in Hybrid,** sometimes stopped it: the jump's
    landing ties the hybrid's legs and wins on its name (`a9f4dd4`).
- **Not run:** shield blocks (the owner's choice), the storm brace, a slope
  finish, several frame rates.
- **Opened from the looks:** F21 (#45), a climb that follows the hand
  holds.

## October 15 the climbing animations, stage 2: the mantle (tracker F2, B25)

The owner's F2, stage 2: in Full body a mantle climbs to the ledge on the
rope's clip, hangs on the ledge for a moment, then finishes quickly with one
of Parkourwind's mantle clips. Built from revision 10 of
[the F2 proposal](docs/proposals/F2-animations/PROPOSAL.md), which the owner
called final, with the owner's decisions O11 to O19 (#17), on the branch
`f2-stage2-build`. Installed on 2026-10-15 (`c2fa71d`) and tried live on
2026-10-16 (below).

- **M2, in Full body only** (O11), for a mantle that ends standing:
  - **the approach:** climbing up on the rope's clip at the climbing speed,
    to where the ledge hang's hands reach the edge (118 units below it, 126
    for a beast race, scaled by the race's height and the actor's scale),
    when that is more than 16 above the start;
  - **the hang:** 0.4 s on the ledge-hang clip (O13);
  - **the finish:** the rest of the rise and the move over the edge at the
    finish speed, with one of three mantle clips chosen at random (O14),
    played once and held at its end;
  - **the release** waits until the body has settled, and until the clip
    has ended (O19), at most 0.5 s past the clip's planned end.
- **"Mantle finish speed"** in the Climbing animation group: 150 to 400 u/s,
  300 by default (O12). A climb faster than it finishes at its own speed. A
  slower one gets a temporary boost to the climb's own Levitate, removed when
  the mantle ends; a blocked rise that returns to the rope keeps only the
  climb's own.
- **Hybrid, Off, and every mantle M2 cannot serve** keep today's mantle,
  with its clips released as before. In Full body, a slope finish (one that
  ends on the rope) shows the rope's clips (O16).
- **Today's mantle gains the finish's arrival rules too** (O18, B25, #46):
  a rise arrives once the feet reach its top less 2, each leg slows by the
  travel the physics has not reported yet, and the body settles before the
  completion check. In a model of OpenMW's physics, today's rise could fly
  past its top at low frame rates under async physics; the tests now
  reproduce that and pass. Today's time limits grow by 4 s.
- **The log** names the choice: an "M2:" line at the start (the hang, the
  finish's distance and speed, any boost, the clip's rate), the hang's and
  the settle's times, or "mantle as today (M4)" and why.
- **The clips:** `ra_mantle1` to `ra_mantle3` and `ra_ledge_hang`, added to
  the two KFs by `tools/derive_rope_clips.py` (credits above; O17 is
  pending).
- **New files:** `scripts/RopeArrow/shared/mantleFinish.lua`. Restart OpenMW
  fully after installing.

**Tests.** 1044 Rope Arrow tests pass, and LuaLS is clean (AnimRefresh's
own three warnings are recorded, not fixed). The climb fixture now models
OpenMW 0.51's physics stepping and publication, and the animation double
holds a finished one-shot as the engine does.

### Installed and tried, 2026-10-16

Rope Arrow `c2fa71d` (`f2-stage2-build`). Logs and notes are in
`.tmp/live-testing/f2-stage2/`; the owner's words are on #17. Climbing speed
100, finish speed 300, Full body unless noted.

| Check | Result |
| --- | --- |
| M2 with a hang | 14 hangs of 0.40 to 0.42 s; the approach, hang and clip "works perfectly" |
| M2 with no hang | "they looked okay"; the owner would like a hang every time |
| The finish speed by eye (200, 300, 400) | 300 stays: "Not too fast and works well with the mantle animation" |
| Hybrid and Off | today's mantle, silent; "no drop on landing" |
| A slope finish in Full body (O16) | works as built, but "very very silly": the rope clips play 108 units from the rope |
| A let-go at the hang (Activate, Jump) | an ordinary fall each time |
| A quicksave during the finish, then a quickload | a safe drift from the edge to the ground |
| Narrow landings, the scaffolding by Arrille's | every one stood |
| 30 fps | M2's finish about 0.7 s longer than planned; B25's check (Hybrid, 160) stood |
| 15 fps | all stood, slowly: M2's finish about 2.4 s longer, today's about 1.7 s; B25's check stood |
| The cost per frame | the presenter 0.0088 ms a call on average (0.0084 in stage 1), at most 0.18 ms |

- **Found:**
  - **B26 (#47):** a mantle after a catch while falling got a boost of 38
    Levitate points, not about 74, and ran about 1.35 times slow. At 15 fps
    two mantles got 44. The climb's speed correction is the likely cause.
  - **B27 (#48), stage 1's code:** a sloping roof stopped a Full body climb,
    and the full-body fallback took that for a frozen climb and switched to
    Hybrid.
- **For after the live tests** (the owner's remarks):
  - a stand lands 48.9 past the edge, deeper than a narrow landing's 31 to
    41, and the owner prefers the narrow travel;
  - the body floats on after the clip ends: the fast finish runs about 0.2
    s past its plan at 60 fps;
  - a hang on every mantle;
  - a slope finish's look;
  - at low frame rates the waits cost about twice the model's estimate.
- **Not run:** a blocked rise during the approach (no place for it).

## October 16 two fixes from the stage 2 live tests (tracker B26, B27)

Found in the live tests above, each reproduced in a failing test first, on
`f2-stage2-build`.

- **B26 (#47), the mantle's boost:** a mantle after a catch while falling,
  or at 15 fps, got a Levitate boost of 38 or 44 instead of about 74, and
  ran about 1.35 times slow. The climb's speed correction misread async
  physics: the travel Lua reads between two frames comes from the command
  before last, and with uneven frames the correction rose. A reading now
  allows for both pairings, and the correction follows the second highest
  of the last four readings, so it learns a really faster engine and
  ignores one stray push (`7351e62`).
- **B27 (#48), the Full body fallback:** a roof that stopped a Full body
  climb that had been moving switched the profile to Hybrid, as if "Player
  movement ignores animation" were off. That setting is fixed for a
  session, so once Full body has moved the body 2 units, the fallback is
  off until OpenMW restarts, and one `Rope Arrow:` line says so
  (`235694c`; the owner's choice, "Proof of movement"). Astra reviews it.

### Installed and tried, 2026-10-16 (14:08 to 14:13)

Rope Arrow `328c274`. The log is in `.tmp/live-testing/f2-stage2/check-b26-b27/`.

| Check | Result |
| --- | --- |
| B27: a Full body climb into the roof by Arrille's | no fallback; the outset took the body out from under the roof, and the owner climbed on to the scaffolding: "This still provides the player with a more mobility for climbing" |
| B26: two catches while falling, each straight into a mantle | boosts of 74 and 74; "didn't notice any weird speed issues" |

## October 16 the mantle's landing and its clip (tracker F2)

Two of the owner's design items from the stage 2 live tests, built on
`f2-stage2-build`, each with a failing test first.

- **The landing depth** (the owner: "The sooner the fly over of the
  ledge's surface the better"; the choice, "Body's own size + 8"): a stand
  lands at the collision shape's reach along the landing direction, plus
  the arrival's 6 and 2. A cylinder of radius 29.3 lands 37.3 past the
  edge, not 48.9; an unknown shape keeps 48.9. The surface sweeps stay at
  48.9, so the same ledges stand, slope or go to the narrow pass
  (`2636450`).
- **The float** (B15's verdict: "the floating once the player has finished
  the mantle is a little unnatural"; the choice, "Clip follows the
  travel"): the mantle clip's speed is set each frame of the finish so it
  keeps pace with the body, pausing when the body pauses at the top of the
  rise and ending as it arrives, at any frame rate (`12ed011`).
- **Found live and fixed:** on roofs of about 40 degrees the nearer
  landing is lower than the sweeps' point, and the completion check refused
  4 of 19 stands; its allowed drop now adds what the slope falls over the
  distance moved nearer (`f3940a5`).

### Installed and tried, 2026-10-16 (14:57 to 15:22)

Rope Arrow `12ed011`, then `6cf3475`. Logs in
`.tmp/live-testing/f2-stage2/check-landing-float/` and `check-roofs/`.

| Check | Result |
| --- | --- |
| The landing and the clip, 19 mantles | "I think it looks great"; the clip ended before every release; 4 stands onto 40-degree roofs failed (fixed below) |
| The roofs again, with the fix | 19 of 19 stood, 11 of them onto the roofs that failed |

## October 16 a hang on every mantle (tracker F2)

The owner, after live test 2: "I think I prefer the ledge grab pause though
(as the player would be hoisting themselves up after already exerting
themselves through rope climbing. I think it add a bit of weightiness to the
system)". The choice: "Hang where you are". Every Full body mantle now
hangs on the ledge for 0.4 s before the fast finish. With room below the
hang point it still climbs up into the hang first; taken close to the
ledge, the body hangs where it is (`27a8776`).

### Installed and tried, 2026-10-16 (15:56 to 15:58)

Rope Arrow `f7cc78a`. The log is in `.tmp/live-testing/f2-stage2/check-hang/`.

| Check | Result |
| --- | --- |
| 7 mantles, near chest height and from lower down | all stood, each after a 0.4 s hang, 5 of them in place: "I think it looks great" |

## October 16 circling the rope no longer detaches (tracker B1)

The owner (2026-10-14): "Once a player does a 360 degree move around the
rope or more the player detaches after releasing the movement direction
key". Circling faced the rope and stepped sideways; a sideways step follows
the tangent, and under async physics the facing came from a position a
frame or two old, so the body spiralled out, from 24 to 50 to 72 in two to
four seconds. Letting go of the key then put it back at its radius, and
GLOBAL refused the move as too far. Now the circling step leans in by the
distance it has drifted, and the radius holds (`41f105e`; failing test
first).

### Installed and tried, 2026-10-16 (16:32 to 16:35)

Rope Arrow `cfb7ac9`. The log is in `.tmp/live-testing/check-b1/`.

| Check | Result |
| --- | --- |
| Several full turns both ways, in open air and beside a wall, then letting go of the key | "Done, never detached. It works great." No refusal in the log; only Activate let-gos |

## October 17 the rope-creation log (tracker B28)

The owner's report (2026-10-17): "There are many instances where an arrow is
fired, impacts, visually remains in the scene (arrow stick), but no rope is
created", with logging asked for "to verify that it is triggered whenever a
rope arrow is fired, why it rejects certain arrow impacts, etc." Branch
`b28-rope-creation-log`, here and in Arrow Stick. Arrow Stick has its own
private repository since 2026-10-17, `davurphy/arrow-stick` (the owner:
"Its own private repo (Recommended)"). **Installed 2026-10-17 (14:27),
tried live 2026-10-18** (Rope Arrow `547ae07`, Arrow Stick `9ac5174`;
below). No behavior changes.

- **Each step of a shot logs once:** Arrow Stick's release, impact and
  placement ("Arrow Stick:"), then Rope Arrow's acceptance, the delivery to
  PLAYER, the build, the first sample and the drawing ("Rope Arrow:"). A
  shot that makes a rope logs nine lines.
- **Each refusal says why.** Arrow Stick names the check, and what each
  camera ray hit and how far. Rope Arrow names the contract's reason, the
  range ("the player is 5062 from its knot on an axis, beyond 3584"),
  BeamFX's refusal, or the build's reason. With rendering rope contacts it
  adds the unknown contact a `blocked_initial_origin` hides, and how far the
  firing position is from the knot.
- **A failure that repeats is logged once.** The build, retried every
  0.25 s, logs again only when its reason changes, and once when it
  succeeds ("after 6 failed attempts"). A drawn rope that stops being drawn
  (no sample for 0.5 s), and its drawing again, log once each.
- **At startup,** a failed registration with Arrow Stick is logged, in
  GLOBAL and in PLAYER.
- **`python tools/install.py <branch> --mods arrow-stick`** installs Arrow
  Stick into `J:/OMWMods/BeamFX/mods/Arrow Stick`, the folder the game
  loads. The first install needs `--replace-unmarked`.

**Tests.** 1071 pass, 11 of them new (`tests/rope_arrow_creation_log.lua`,
which also runs Arrow Stick's two scripts). LuaLS is clean, Arrow Stick's
`player.lua` and `global.lua` included.

### Tried live, 2026-10-18 (00:30 to 00:32)

Rope Arrow `547ae07`, Arrow Stick `9ac5174`, both rendering-ray choices on.
The log is in `.tmp/live-testing/b28/`.

| Check | Result |
| --- | --- |
| Shots at houses, a chimney and rocks until one stuck without a rope | 7 shots: 4 made ropes, and 2 hit nothing, so no arrow stuck. `ropearrow:10`, shot over a low rock: "An arrow stuck without a rope". Its last line names the step: `blocked_exterior_seed`, the build's proof of open air |

The proof sweeps from the feet to the knot. From the game's data, that line
went 7.4 into the low rock (`terrain_rock_bc_17`), which the camera's line,
the arrow's, cleared by 9.3. A fix is designed, not built, for Astra's
review: [`docs/proposals/B28-rope-for-every-shot/`](docs/proposals/B28-rope-for-every-shot/).
It has two parts. A checks the arrow's line first, then the feet's. C
builds a rope with physics-ray contacts when rendering rays refuse it, after
the owner's principle: "a rope is always generated, but different
circumstances have different constraints".

## October 18 a rope along the arrow's route (tracker B28, A)

The fix for the live failure above: a shot over low cover made no rope with
rendering rope contacts, because the proof of open air swept from the feet.
Built from the design's revision 2
([`docs/proposals/B28-rope-for-every-shot/`](docs/proposals/B28-rope-for-every-shot/)),
after Astra's review of revision 1. The owner: "Accept all (Recommended)" for
its decisions O1 to O9, and "Build A; Astra reviews C (Recommended)".
Branch `b28-rope-creation-log`, here and in Arrow Stick. **Installed
2026-10-18 (12:00), not tried live yet** (Rope Arrow `e455cbb`, Arrow Stick
`e067d4b`; the owner: "yes, install it. Openmw is closed").

- **Arrow Stick sends `rayOrigin`,** the camera its impact rays left from, in
  the placement request and the anchor event. It is optional, so old payloads
  and saves stay valid.
- **The proof tries the feet's line first,** as before. Only when that line
  is not clear does it try the arrow's route: from the feet up to the
  camera, then along the arrow to the knot. The camera counts only through
  that first line, because a camera inside a mesh with the knot sees nothing
  between them (the review's F1).
- **The route is skipped** when the origin is missing, off the shot line, or
  outside the query area, and a candidate that proves nothing leaves no
  support behind.
- **The build log names each line's answer:** what blocked it, where, and
  how far before the knot. A rope proved along the route says so.
- **A held rope restored after a load** runs the same proof.
- **C**, a physics-ray rope when rendering rays refuse, waits for Astra's
  review of its revised design.

**Tests.** 1085 pass, 12 of them new: the live case built along the route,
the review's closed visual box, a route outside the query area, the
supports, the contracts and save, Arrow Stick's event, and a restore. LuaLS
is clean, Arrow Stick included.

### Tried live, 2026-10-18 (12:07 to 12:14)

Rope Arrow `e455cbb`, Arrow Stick `e067d4b`, rendering rope contacts on. The
log is in `.tmp/live-testing/b28-a/`. The owner: "I tried it all over the
place. It's improved, but I still got some failed rope generations".

| Shots | Result |
| --- | --- |
| 66, around Seyda Neen | 59 ropes. 13 of them were proved along the arrow's route, where the feet's line was not clear |
| `ropearrow:21` | Both lines blocked. The feet's line hit the rock the player stood by, 21 from the feet. The arrow's line passed about 1.24 over a second rock's collision mesh (game data, sampled from rounded log coordinates), inside the seed's 1.5 sweep, which the arrow's thin rays cleared |
| `ropearrow:55` | On a roof: both lines blocked within 9 of the feet, by `ex_nord_house_02`. The domain is not logged; the feet were probably inside the roof's visible thatch (not established) |
| `ropearrow:67`, `:68` | `transient_obstruction` at a tree, retried forever. The log names neither the object nor the step. Two shelf-fungus containers on that tree, 160 to 240 below the knots, are plausible suspects: the contacts treat any non-static as transient |
| `ropearrow:31` | Terrain at short range: `unverified_objectless_render_hit`. Nearby, `ropearrow:30` stuck no arrow (`blocked_surface`): its rendering and physics rays hit the ground 13 apart |
| `ropearrow:53` | Out of range: 4165 from its knot, beyond 3584. It waits, and the next shot replaced it |

C is expected to give 21, 31, 55, 67 and 68 a physics-ray rope, subject to
the physics build's own checks; that is a prediction, not a live result (the
proposal's R4.6).

## October 18 the rest of B28's fix: L2, L1 and C (tracker B28)

Built from the design's revision 4, which Astra's review 04 approved for
implementation; the owner: "once you review it you can start building".
Branch `b28-rope-creation-log` (Rope Arrow only; Arrow Stick is unchanged
since A). **Built and tested, not installed.**

- **L2:** the arrow's route is checked with a ray as thin as the arrow's own
  rays (`ropearrow:21` passed 1.24 over a rock, inside the old 1.5 sweep).
  The feet's line and the rope's own room at the knot keep 1.5.
- **The `enabled` check:** a disabled, removed or cell-less object is never
  a support, and a support that turns into one is dropped, as a moved one
  is.
- **The failure record:** every refusal carries its cause: blocked,
  unknown or a fault, with its ray, object and position. The build's log
  now names the step and the object (`ropearrow:31`, `:67` and `:68` named
  neither).
- **L1, narrowed:** a container or activator, such as a shelf fungus, is a
  definite refusal at the rope's optional checks, never a support.
- **C, a physics-ray rope when rendering rays refuse one:**
  - at the build: at once for a definite rendering refusal; after 2 s for
    an uncertain answer, such as an NPC in the way; never for a fault, or
    for a physical block at the knot's step out, which physics rays meet
    too;
  - for a rope held at a save: restored with physics rays after its saved
    route passes a physical check; otherwise the safe release, as before.
    Blocked saved particles keep the player on the route, and the rope is
    rebuilt at the release;
  - for a rope built but never drawn: after a 2 s grace, unless a physical
    blocker or a fault stopped it;
  - a new shot, a changed contact choice, or a load returns to rendering
    rays; a fallback is never saved, and the menu still shows the owner's
    choice.

**Tests.** 1116 pass, 31 new since A. Each new behaviour was tested to fail
on the code before it, then built. LuaLS is clean.

### Astra's code review, folded in (2026-10-18)

Astra's review asked for eight changes before an install (the proposal's
`reviews/05-astra-code-2026-10-18.md`). Each was reproduced by a failing
test, then made. **Built and tested, not installed.**

- **A failed check stays a failure:** when a ray query fails while a held
  rope is restored, or while a rope's drawing is simplified, the rope is
  released or waits as it would have before, instead of switching to
  physics rays after 2 s.
- **The arrow is checked, every time:** a disabled arrow is never built on,
  and an arrow turned while a held rope waits is refused, not adopted.
- **No pointless switch:** a rope that physics rays would refuse too (a
  physical blocker, a container or activator among them) never switches
  to them before its first drawing. A rope drawn once never switches.
- **The 2 s wait counts only time the rope could have been built:** a long
  gap, a pause, or time out of range adds nothing.
- **A container or activator is at once only at the rope's optional
  checks:** a plant below the knot, as at `ropearrow:67`, now waits 2 s
  before physics rays. A contact moving away from one blocks nothing, as
  with any other object.

**Tests.** 1146 pass, 30 new for the review: the eight changes, and the
cases the review asked for before an install (the starting rope, the query
budget, the three ways a game loads, a held rope near its deadline, a
pause). Astra's 16 review probes pass. LuaLS is clean.

### Astra's re-review, folded in (2026-10-18)

Astra's re-review (the proposal's `reviews/06-astra-code2-2026-10-18.md`)
closed five of the eight changes and found three gaps. Each was
reproduced by a failing test, then fixed. **Installed** (2026-10-18
17:46, Rope Arrow `548b5d7`; Arrow Stick unchanged) for a live test.

- **The strongest reason wins:** when a rope's drawing is refused for more
  than one reason, a failed check or a physical blocker is no longer
  replaced by a later uncertain answer. So the rope does not switch to
  physics rays when they would be refused too.
- **A physical face is always noticed,** even when a visible-only face also
  stops the rope's motion.
- **The 2 s wait counts only time the rope could switch:** time while the
  player's script is inactive, while the rope is held, or while the answer
  is one that never switches, adds nothing. The time counted before is
  kept.

**Tests.** 1154 pass, 8 new. Astra's 26 review probes, from both rounds,
pass. LuaLS is clean.

### Tried live, 2026-10-18 (17:54 to 18:00)

As `548b5d7`, with rendering rope contacts, in Seyda Neen and Arrille's
Tradehouse (the log in `.tmp/live-testing/b28-c/`). The owner:
"I tried it all over the place, check the log. I noticed some slow down
before entering Arille's while I was still in the exterior".

- **Every accepted shot made a rope:** 47 of 47, all drawn. Of the 50
  shots, two hit a silt strider (an Activator, `unsupported_surface`) and
  one hit nothing, so no arrow stuck.
- **Five** were built along the arrow's route (A).
- **Seven in Arrille's Tradehouse were refused by rendering rays and built
  with physics rays at once (C).** Each time the feet stood on a rug,
  `furn_de_rug_big_06`. The rendering ray from the feet met the rug's
  visible surface where it starts, at the feet themselves (0 to 1 unit
  above them), and so did the arrow's route, which starts at the feet too.
  Physics rays do not meet it. The three shots made off the rug used
  rendering rays.
- One first sample waited 0.05 s for a moving point (`ropearrow:49`), then
  was drawn with rendering rays.
- No save or load was made, so the held rope's restore was not tried.
- **The slowdown:** the longest rope of the session (`ropearrow:24`, 1100
  long, 30 links, from the lighthouse) stayed live while the owner walked
  about 18 s to Arrille's door; it went out of range a second before it.
  The log has no frame times, so it cannot say what slowed. From the diff
  (Derived), C adds no ray queries to a drawn rope's frames. OpenMW logged,
  just after the door, that its cell preloader cache was too small for the
  exterior cells.


### Measured live, 2026-10-19 (02:48 to 02:52)

As `548b5d7`, unchanged (the log in `.tmp/live-testing/b28-slowdown/`; the
console's output, which never reaches the log, in `console.txt` there).
One rope, `ropearrow:4`, shot high into the lighthouse from where
`ropearrow:24` was shot. It was built at once (27 links, 986 long) with
rendering rays, and drawn. Then the owner walked to Arrille's door with
Rope Arrow's capture on.

- **The slowdown is Rope Arrow's player script.** Over the last 512 of 594
  frames, Rope Arrow's frame work took a median of 36.3 ms of a 41.5 ms
  frame (about 24 frames a second), with 130 rendering rays a frame (at
  most 213). The slowest frame took 129 ms, 123 of them Rope Arrow's.
- **The rope never draped.** The owner: "I notice the slowdown I think when
  the rope generates, but stays bunched up on a surface. I fired towards
  the top of the lighthouse, but it never draped down and got vertical. In
  earlier builds the rope "wanted" to get straight and would act slide
  across surfaces gently trying to find a way down. I don't know what
  changed there." Why it stays, and whether B28 changed it, is not known
  yet (L6).
- **Not run:** the walk with no live rope, which the capture no longer
  needs, since it measures Rope Arrow's own time; and the two rays at the
  rug. The teleport line given (`player->Position`) sent the owner to an
  exterior cell: for the player it always does. `PositionCell` is the
  right command for an interior.


### Why it stays bunched, 2026-10-19 (B30, B31, F15)

In the fixture, with the lighthouse's own meshes from the game data (the
proposal `docs/proposals/F15-rope-sleep/` keeps the probes), `main` and
this branch behave the same. Neither half of L6 came from B28:
- **The pile (B30):** the rope's starting line is cut at the balcony floor
  198 below the knot, and the solver unfolds it into a flat zig-zag that
  nothing pulls toward the edge. Confirmed live (`ropearrow:5`, "piled on
  the roof"). The owner closed it with no change: "the rope's current
  slidiness already feels good".
- **The cost (B31):** a live rope never rests, so with rendering rays it
  costs about 130 rendering rays a frame. Its fix is F15's rope sleep,
  designed as revision 1 (`f15-rope-sleep`), for Astra.

## October 19 a rope from a rug keeps rendering rays (tracker B28, L5b)

Seven shots in C's test were made standing on a rug, `furn_de_rug_big_06`,
which collides with the camera only. The feet stand 1 above the floor, inside
the rug's visible top, so the rendering ray from the feet met the rug from
behind, and C built those ropes with physics rays instead.

- **The rule (revision 6, from Astra's review 07; the owner's O22 and O23,
  "L5b, narrowed (Recommended)"):**
  - On the two lines that start at the feet (to the knot, and up to the
    camera), a rendering hit is passed through when it is on a Static, met
    from behind by its winding, and within 2 of the feet; at most twice per
    line.
  - The physics check of the line runs once; only the rendering ray goes on,
    0.01 past each pass.
  - Every other check is unchanged.
  - **The accepted limits:** a floor drawn two-sided or clockwise within 2 of
    the feet, irregular meshes, and a face less than 0.01 behind a passed
    one.
- **The log names the pass:** "built rope ropearrow:N: ... (...; open air
  proved from the feet after 1 near-feet back-face pass
  (furn_de_rug_big_06, 0.35 from the feet))". A restore that needed a pass
  says so, and a refused restore logs the passes beside its cause.
- **Built from failing tests** (`9c39a79`). Astra's code review 08 asked for
  three fixes, each made from a failing test (`19df174`):
  - the rendering hit is classified at the line's radius, so a line with
    nothing to pass answers as before;
  - a refused restore keeps the seed's history;
  - the pass names the object's identity.

  1200 tests pass; LuaLS is clean.

### Tried live, 2026-10-19 (08:47 to 08:48)

As `d0066a4` (installed 08:45 with the owner's OK, "Install and test live
(Recommended)"; the log in `.tmp/live-testing/b28-l5b/`). Standing on the
rug in Arrille's Tradehouse with rendering rays. The owner: "Done, every rug
shot made a rope".

- **Nine shots, nine ropes, all drawn with rendering rays.** Each was proved
  from the feet after one pass through the rug, 0.33 to 1.27 from the feet;
  none switched to physics rays. Six were fired from where `ropearrow:26`
  was refused, three from a second spot on the rug. One shot hit the rug
  itself and still made a rope.
- **A save and a load while holding the rope:** the held rope
  (`ropearrow:9`) was restored with rendering rays ("restored rope
  ropearrow:9: open air proved from the feet after 1 near-feet back-face
  pass ...") and re-attached after 2 requests. That was the first live
  check of a held rope's save and load.
- Two first samples waited a moment for a moving point (`ropearrow:4`,
  `ropearrow:10`), then were drawn with rendering rays.

## October 19 a still rope sleeps (tracker F15, stage 1; B31)

A live rope used to run its solver and prove its whole route every frame for
as long as it was live: about 130 rendering rays a frame, 36 ms of a 41.5 ms
frame (B31). Now a rope that has come to rest falls asleep and costs almost
nothing until something could have changed it. The design is
[`docs/proposals/F15-rope-sleep/`](docs/proposals/F15-rope-sleep/README.md)
(revisions 1 to 3, Astra's reviews 01 to 03); the owner's O1 to O7 are quoted
on #28.

- **Where:** in `collision_only` (the default) and `baseline`; never in
  `awake`. `I.RopeArrowPlayer_v1.setRopeSleep(false)` keeps every rope awake
  until it is turned on again or a game is loaded.
- **When it falls asleep (rule C):** every point stays within 3 of where it
  was for 2 s of the solver's time, and each point's mean over a second
  stays within 0.5 of its mean over the second before. A rope over a bare
  edge, whose corner chatters, sleeps; a swinging or sliding rope does not.
  Then, on a frame whose sample is due:
  - the whole route is proven, and every contact plane of those 2 s (at
    most 32) is backed by a surface: the solver's own sphere sweep, or with
    rendering rays the visible surface when physics finds none;
  - the frame's own sample must be proven too (not an older one) and sent.
- **Asleep:**
  - no solver;
  - the unchanged sample goes out every 0.25 s, and GLOBAL renews the
    drawing;
  - an audit re-checks every chord, every support (in the domain that
    backed it) and every guide's faces at least once a second, at most 8
    queries a frame. Anything it finds wakes the rope.
- **What wakes it:**
  - an object placed or enabled near it, or a door, an activator or a
    container used near it (GLOBAL's `onObjectActive` and `onActivate`
    against a box around the rope). Actors and items that can be carried do
    not;
  - a door near it opening or turning, or a container or activator near it
    moving (stamps the audit compares);
  - a grab, the switch, a mode change, or anything that resets the rope as
    before.
  A woken rope carries on from exactly where it slept.
- **A grab of a sleeping rope** proves its whole route first, with physics
  rays too: a blocked route refuses the grab and wakes the rope.
- **The log:** "rope ropearrow:N sleeps (sleep K) after 2.0 s still: ..."
  and "rope ropearrow:N wakes (sleep K) after T s asleep: <reason> (<object>)".
  Refusals are counted in the status line, not logged.
- **Measured in the fixture** (not live; `evidence/sleep-build-2026-10-19.txt`),
  rays a frame:

  | Rope (default mode) | Rays | Asleep after | Asleep | Awake |
  | --- | --- | --- | --- | --- |
  | Free hang | rendering | 6.3 s | 2 rendering, 2 physics | 112, 128 |
  | Free hang | physics | 6.3 s | 2 physics | 128 |
  | Over a flat roof edge | rendering | 11.1 s | at most 2, 2 | 112, 128 (median) |
  | The Seyda Neen lighthouse (B31's rope) | rendering | 10.1 s | at most 2, 2 | 152, 152 (median) |

  Falling asleep costs about one awake frame, once. Two ropes stay awake and
  keep today's cost: the lighthouse with physics rays (its chatter is wider
  than 3) and, in `baseline` with rendering rays, a rope whose end slid into
  a bend.
- **Built** step by step from failing tests (`fd19536` to `28b0e0b`). Astra's
  code review 04 found one fault, fixed from a failing test (`9f62085`): a
  watched door, activator or container that stopped being available threw
  instead of waking the rope. The tests it asked for, the arrow menu's grabs
  and GLOBAL's wakes with rendering rays, were added (`7a899b4`).
- **Installed and tried live** on 2026-10-19 (`fd6d7cd`, then `b144b40`;
  `.tmp/live-testing/f15/`):
  - the lighthouse rope with rendering rays slept 10.3 s after it was
    received, and 8.0 s in a second try;
  - asleep, Rope Arrow's PLAYER frame took a median 0.15 ms (p95 0.30,
    maximum 1.33; a mean of 0.16 ms over 2171 frames) with no rendering ray
    in most frames (at most 1). Awake, B31's rope at the same lighthouse took
    36.32 ms of a 41.51 ms frame with 130 rays. The frame was VSync's 16.77
    ms;
  - 16 of 17 ropes from a run of shots slept, and slept again after each
    grab and let-go. A rope in a tall tree (`flora_bc_tree_04`) stays awake:
    it keeps moving, and it touches more than 32 surfaces (open, #28);
  - a levelled-creature list becoming active woke a sleeping rope; GLOBAL
    now skips them, as it skips actors (`1037c56`, the owner's choice).

### Tried live, 2026-10-20 (10:37 to 10:57)

Stage 1's last live checks, in one session (`b144b40`, Seyda Neen;
`.tmp/live-testing/f15/08-12-one-session/`):
- **A pause:** a sleeping rope stayed asleep with the inventory open. A
  barrel placed beside it while the console was open woke it
  (`object_entered`) once the game ran again. Sleep times are game time: it
  woke after 32 s asleep, over 4 minutes of real time.
- **A container** (the barrel): opening it, moving it 5 and removing it each
  woke the rope (`object_used`, then `stamp_changed` twice), and it slept
  again 2 s later each time. Removing it raised no error: the live check of
  review 04's fix (`9f62085`).
- **A roof edge:** a rope over a Seyda Neen roof slept with 18 support
  witnesses, and woke with `reset` when the house was moved 2 up. While the
  house was up the rope could not be rebuilt and was not drawn: the
  anchor's check, older than sleep, found the roof 2 from where the arrow
  hit (`changed_anchor_surface`). With the house back it was rebuilt and
  slept again.
- **Save and load:** the rope was restored, built again and slept again,
  with no wake left over from the old sleep.
- **Physics rays:** a new rope ("rope contacts: physical rays.") slept, woke
  for a grab, and slept again 2.0 s after the let-go. Changing the setting
  either way reset the rope, which then slept again.

## October 20 updated Parkourwind animations (F2, #17)

Refreshed DubiousNPC's normal and beast climbing, mantle and ledge-hang
animations from the Parkourwind files supplied by the owner on October 20.
Both ascent variants are included, as requested: "put in both files and
we'll test them both in game". The owner also chose "Refresh all bundled
climbing and mantle animations (Recommended)".

The new **Climbing up animation** menu choice selects Ascent 1 or Ascent 2
on the next grab, with Ascent 1 the default. Each uses its source duration
for playback speed. Both groups participate in ownership and cleanup; a
grab requires only the selected ascent. Movement and mantle timing rules
are unchanged. The author's pose tracks are copied unchanged, including
the changes to root and pelvis placement; their fit needs a live look.

The derivation reparses both KFs and verifies that only their text-key
payloads differ from the supplied files. The animation tests cover changing
the selection between grabs, the longer cycle's rate, release, missing
selected assets and mantle approaches. Source snapshots, baseline copies,
offline comparison and validation output are in
`.tmp/parkourwind-update-2026-10-20/`.

Tried live by the owner on October 20 and merged into `main` (`471719a`;
the owner: "Yeah, I live tested it and it can be merged"). The one log left
(14:51 to 14:57, `.tmp/live-testing/f2-animation-update/01-owner-test/`) shows Ascent 2
chosen, grabs, a Full body mantle that hung and stood, and changes of
the climbing speed, with no Rope Arrow error.

## October 21 every still rope sleeps (reliable sleep; tracker F15, F5)

The first step on the road to several ropes (F5, #20). Stage 1 put a still
rope to sleep, but a rope that jittered against a surface never qualified:
in the fixture's census 25 of 80 ropes never slept, and live a tall tree's
rope stayed awake. The owner's rule: a rope whose only motion is the
solver's jitter at rest must sleep within 15 s of time awake and not held;
one that slides, swings freely or is pushed stays awake until it stops. The
design is F15's revisions 7 and 8
([`docs/proposals/F15-rope-sleep/`](docs/proposals/F15-rope-sleep/README.md),
"The build specification"), after Astra's reviews 07 and 08; the owner's
choices are quoted on #20. Built on `reliable-sleep`; not installed yet.

- **A second test, the trend:** every 0.25 s, each point's average over the
  last 2 s against its average over the 2 s that ended 4 s earlier. The rope
  qualifies once four checks in a row find it moved at most 2 (0.5 units a
  second, the owner's choice), with no point of the last 2 s more than 12
  from its average (the owner's choice). Every frame's pose must also stay
  within 12 of the last average, so a rope knocked between two checks never
  sleeps on the old ones.
- **Either test qualifies:** rule C, unchanged, still sleeps a quiet rope
  after its 2 s window; the trend sleeps the jittering ones, 6.75 s after its
  history starts at the soonest. A sleep's end, and a change of contact mode,
  start that history again; the guides' own changes and refusals do not, and
  a held rope's history pauses.
- **The supports** witnessed at a sleep are the contact planes of its last
  0.5 s (at most 32), no longer every plane of rule C's window.
- **`baseline`'s bends no longer catch the rope's end:** a guide that the
  rope's end has reached is released (no query), so the rope drapes over the
  edge instead of hanging in a U from its knot and its own end.
- **Removed:** the old `upstream_slack` rule and its query below the tail.
- **The log:** "rope ropearrow:N sleeps (sleep K) after T s awake, by its
  trend: ..." ("by rule C" when rule C qualified). T is the owner's 15 s
  measure for the live survey. The status line adds `restQualifiedBy`,
  `restAwakeTime`, `restTrendTravel`, `restTrendJitter` and `restTrendHeld`.
- **Measured in the fixture** (not live;
  `docs/proposals/F15-rope-sleep/evidence/build-2026-10-21.md`): the built
  scripts reproduce revision 8's measured package run by run (95 runs).

  | | Before | Built |
  | --- | --- | --- |
  | Asleep within 15 s of the build (80 runs) | 54 (25 never) | 70 (5 never) |
  | Asleep within 15 s of a wake (75) | 52 | 75 |
  | The default mode, ropes that must sleep (38) | 30 | 37 |
  | The default mode with rendering rays (20) | 15 | 19 |
  | `baseline` (38) | 24 | 33 |
  | Sliding roofs asleep (6) | 0 | 0 |

  Past 15 s: the tall tree in `baseline` (accepted; with physics rays it is
  B34, #55), and flat40.6 with rendering rays at 30 fps (15.23 and 15.57 s,
  accepted by the owner). The lighthouse's slide with physics rays stays
  awake, as it should. The rest test costs about 2 to 6 microseconds a frame
  more than rule C alone.
- **Built** step by step from failing tests (`07cffe3` to `5db1423`; the
  acceptance run `af00b3e`); 1310 tests pass. Two older tests had a rope
  whose end caught on its own guide, the defect the release repairs; each
  commit says how they changed.
- **Next, each with the owner's OK:** Astra's code review, the install, the
  owner's live survey with rendering rays, the live tests, and the merge.

### Tried live, 2026-10-21 (09:05 to 09:23)

The owner's first survey of the installed build (`f30e3af`, Seyda Neen and
the coast north of it, the default mode with rendering rays;
`.tmp/live-testing/reliable-sleep/01-survey/`):
- **35 ropes:** 28 asleep within 15 s of time awake, 2 later (15.3 and
  31.3 s), 5 never in the 28 to 75 s each was watched. 14 sleeps by the
  trend, the rest by rule C.
- **The tall tree** (`flora_bc_tree_04`), which stage 1 never slept live,
  slept all five times, in 5.4 to 14.5 s.
- **After a wake:** a mantle's and a grab's let-go, and a levelled list
  becoming active, each slept again in 2.0 to 6.8 s. One rope woken by the
  inn sign's `stamp_changed` stayed awake the 46 s until the next shot.
- **The five that never slept:** three of six ropes at a rock wall below a
  house (`ex_nord_house_02`) kept moving, 3 to 20 between the trend's
  averages where it allows 2; one of them hit the same spot as a rope that
  slept in 13 s. A rope in `flora_bc_tree_02` kept moving too. A rope on a
  rock was nearly still, but its sleep was refused by the route proof, then
  by more than 32 contact planes.
- **The owner:** "Other areas seemed to put the rope to sleep faster/more
  reliably, but there were a couple of regressions." In the default mode the
  build does not change how the rope moves, and rule C is unchanged, so
  `main` would most likely keep these ropes awake too; not tried. The
  owner's idea for a rope past the time limit: freeze its points one by
  one, from the top, the bottom or both ends (open, #20).
- **The rock wall again** (09:46 to 09:48;
  `.tmp/live-testing/reliable-sleep/02-rock-wall-points/`): the rope's last
  two links lay on the ground and rocks, and one of their nodes moved 20 to
  55 units every few seconds, swinging the hang. Rebuilt in the fixture from
  the game data, its end lies in a groove between the wall's collision face
  and a rock. Damping or friction ramps calm it but do not make it sleep;
  frozen still, it is refused by the route proof, since one link rests
  against the wall within the rope's collision radius and one cuts a rock's
  corner (`.tmp/reliable-sleep/rockwall/RESULTS.md`; open, #20).

### The route diagnostic, tried live, 2026-10-21 (12:52 to 12:56)

Built on the branch `settle-past-limit` (`3b51bf2`, not merged): the status
line's `restRouteRefusal` names the link the route proof last refused (its
hit's object, position and normal, where along the link, and the domain),
and `restSupportCount` counts the distinct contact planes at the last
attempt. 1311 tests pass, and the census is unchanged. Installed with the
owner's OK (`01b6655`; `.tmp/live-testing/reliable-sleep/03-route-diagnostic/`):
- **The rock** (`terrain_rock_rm_15`, a rope of 19 links): awake the 83 s it
  was watched. Read eight times: refused once by the trend, five times by
  the route proof (links 4, 13 and 8, each hit partway along by its sweep,
  on the same steep face) and twice by more than 32 contact planes (35 to
  45).
- **The rock wall:** awake the 27 s to the quit ("it also failed"); not
  read.
- **Rebuilt in the fixture** (not live; `.tmp/reliable-sleep/rockwall/`):
  the rock's rope is refused at the same link, at the same point, with the
  same normal. That link bridges a bulge of the face: its centre line passes
  1.3 from the rock, inside the rope's radius of 1.5, so the route proof's
  sphere grazes it. It is not a link through the rock, as the rock wall's
  corner cut is. But in the fixture the rope then sleeps in 10.6 to 11.8 s,
  with 20 to 27 planes, at five frame rates and with varying frame times;
  why the live rope keeps moving more is not reproduced. Today's rock wall
  shot never sleeps in the fixture either: its hang keeps swinging, so the
  route proof is never reached (open, #20).
- **The rock's points** (13:39 to 13:46, the owner's choice "Read the
  points first (Recommended)";
  `.tmp/live-testing/reliable-sleep/04-rock-points/`): a rope from survey
  1's spot (21 links) stayed awake the 135 s to the quit, refused by the
  route proof at links 7, 10 and 17 and by 38 to 50 planes. Its points,
  measured against the game data, rest 1.85 from the rock, exactly as in
  the fixture, and links 7 and 10 lie flat at 1.85 along their whole
  length. Swept through the fixture, those points hit nothing on the rock at
  the route proof's radius of 1.5; at 1.75 to 1.85 they hit where the game
  did. So the game's sweep reports the rock where a sphere about 0.3 larger
  would touch it, or the rope sits closer at the moment of the check (not
  likely: its flat part moved less than 0.1). Two nodes over a bulge kept
  moving 0.4 to 1.5. The rock wall rope read before it was refused by the
  trend each time (open, #20).
- **The game's own sweep from the console** (14:10 to 14:16;
  `.tmp/live-testing/reliable-sleep/05-console-sweep/`): one rope on the rock
  slept in 19.5 s; the next (18 links) stayed awake the 4 minutes to the
  quit, refused by the route proof at link 9 and by 42 to 49 planes. The
  game's sweep of its published links hit nothing at radii 1.0 to 1.5, and
  at 1.75 links 6 and 13 in one pose and nothing in the other. The fixture's
  sweep gives the same answers for the same points, so the game's check is
  exact, and the guess of the check before is wrong. The code explains the
  rest: a sample whose links are not all clear is never published (the rope
  is drawn at its last clear pose), so the points read are always clear.
  The poses the route proof refuses, with a link within 1.5 of the rock,
  are never drawn, and the fixture's rope does not enter them; why the live
  rope does is not known (open, #20).
- **The refused links' ends** (14:31 to 14:34; the status line now also
  gives the refused link's two end points, `69e4e46`, installed as
  `d794476` with the owner's OK;
  `.tmp/live-testing/reliable-sleep/06-refused-ends/`): a rope on the rock
  face (23 links) was refused at links whose one end was pressed into the
  rock, 1.21 to 1.45 from it, inside the rope's radius of 1.5; the
  fixture's sweep on those ends hits exactly where the game did. A rope at
  the rock's foot (16 links) was refused at its last link, which cut the
  ground where its end lay ("no answer": the drawn ground and the physics
  ground disagreed).
- **The cause found in the fixture** (not live;
  `.tmp/reliable-sleep/rockwall/`, `.tmp/reliable-sleep/repair/`): with
  rendering rays, when the contact query for a moving rope point has no
  answer, the solver moves that point unchecked into the surface. With the
  fixture's drawn ground raised 1.5 above its physics ground, the foot rope
  fails exactly as live. At the rock wall the fixture's queries go
  unanswered 4,000 to 6,300 times a minute: the rope's end, wedged between
  the wall and a rock, is pushed out of one face into the other until the
  query gives up. Two probe-only repairs (trust the physics ground when
  the drawn ground disagrees; keep the best correction instead of giving
  up) make every failing scene sleep, the rock wall in 10.8 and 12.2 s.
  The census is unchanged in all 95 runs, but it never reaches either
  repair, so it cannot show their side effects (open, #20).
- **The verlet and rope physics research** (`verlet-rope-research`,
  `3406302`; `docs/proposals/F15-rope-sleep/VERLET_ROPE_RESEARCH.md`): how
  engines, particle and cloth solvers and game ropes simulate a rope and
  handle failed contact. BeamFX's integration matches theirs; its contact
  model differs: no other system leaves a point unchecked when a query has
  no answer, and every one collides with one physics world and puts
  friction on its point contacts. Ranked directions A to G, none decided.
- **The terrain witness's diagonal** (live check 7, about 17:32, the owner's
  console; `.tmp/live-testing/reliable-sleep/07-terrain-witness/`): straight
  down through rope 23's refused last link, the physics ray of radius 0
  (the path Rope Arrow's terrain witness takes) met the ground at 2103.04, a
  sphere of radius 0.1 at 2101.26, and the drawn ground at 2101.19, as the
  research predicted from the land heights. So the drawn and the physics
  ground agree there; Bullet's ray splits each terrain square along the
  other diagonal and meets the ground 1.85 higher, more than the witness's
  1 unit. That is why the foot rope's queries went unanswered and its end
  sank (#20).
- **The terrain witness as a sphere, tried live** (`e3b570a`, installed as
  `eced36d` with the owner's OK; live check 8, 17:50 to 17:52;
  `.tmp/live-testing/reliable-sleep/08-sphere-witness/`): Rope Arrow now
  confirms a hit on the drawn ground with a physics sphere of radius 0.1
  instead of a ray, so the two agree. Five ropes shot at the rock all
  slept, four in 7.5 to 11.0 s. The one hung from almost the knot of check
  6's foot rope (which never slept) slept in 23.5 s; the ground refusal did
  not appear, and its delay came from the support limit (38 planes) and a
  link pressed against the rock face, the two other open items (#20).
- **Two contact fixes, built and checked in the fixture** (F15 revision 10,
  `9174ffd` and `d46e7a4` on `settle-past-limit`; not installed;
  `docs/proposals/F15-rope-sleep/evidence/revision10-build-2026-10-21.md`):
  - where a rope point is wedged in a crease between two surfaces, Rope
    Arrow keeps its best correction instead of letting the point move
    unchecked;
  - the checks that prove a rope's route clear now allow the small
    overlap the solver leaves (0.35 inside the rope's radius), as other
    physics engines do.
  In the fixture the rock wall's ropes, which never slept, sleep in 9.8
  to 15.3 s, and no rope that slept before sleeps later. Astra reviewed
  the design twice. A third part, holding an unanswered point in place,
  is deferred at the owner's choice (#20).
- **Revision 10 tried live, and merged** (installed as `5f4d811` with the
  owner's OK; live check 9, 21:28 to 21:45;
  `.tmp/live-testing/reliable-sleep/09-revision10/`):
  - At the rock wall, where four ropes had never slept, a rope slept
    after 33.0 s.
  - At the rock, a rope near check 8's slept after 8.8 s; check 8's took
    23.5 s.
  - 14 ordinary ropes in new places: 12 slept within 15 s, and 2 after
    16.3 and 21.0 s.
  - One rope, wedged in a crevice of a tall house, never slept. Two on a
    tree were still awake when replaced.

  `main` now holds revision 10 (the owner's OK). The owner's next idea
  is a friction ramp for each rope (#20).
