# WhyWalk Mounts

An all-in-one animated creature riding engine for OpenMW 0.51+.

> **2026-11-24: WhyWalk is now Core plus modules.** Riding creatures is the
> `01 Mounts` module; the services every module shares (the settings
> renderers, the rider pin, the pose server, the hull physics) are `00 Core`, which
> Mounts needs loaded first. See `00 Core/CORE_README.md` for the load order.
> Mounts' settings and controls are unchanged; its settings group keeps its
> storage key, so existing settings carry over.

Mount a creature, steer it, and see your character actually sitting on it. One
mod covering every mount type instead of one mod per animal, driven by data
tables rather than duplicated scripts.

**Requires OpenMW 0.51 or newer.** Lua only — no ESP is required to run,
though one unlocks the preferred rider-placement backend (see
[Rider placement](#rider-placement)).

---

## Contents

- [What it does](#what-it-does)
- [Controls](#controls)
- [Performance](#performance)
- [Mount types and animations](#mount-types-and-animations)
- [Free ride](#free-ride)
- [Camera offset](#camera-offset)
- [Rider placement](#rider-placement)
- [Getting on and off](#getting-on-and-off)
- [Camera freedom](#camera-freedom)
- [Configuration](#configuration)
- [File layout](#file-layout)
- [Compatibility](#compatibility)
- [Known limitations](#known-limitations)
- [Silt striders](#silt-striders)
- [Credits and sources](#credits-and-sources)

---

## What it does

- **Mounts creatures.** Look at a rideable creature, hold Run and press
  Activate, and you're on it (2026-12-04; "Mount with" in the settings brings
  back Activate alone). Targeting uses SharedRay, so no extra raycast is issued.
- **Steers them.** WASD with a gallop modifier and a jump. Steering is
  translated into the creature's own movement `controls`, so the engine moves
  it -- with its own gait animation, collision, gravity and step handling.
- **Animates the rider.** Lower-body and torso blended poses per mount type,
  with optional random variation. The lower body carries the seated pose; the
  torso stays at weapon priority so weapons and spells keep working.
- **Adjustable camera**, offset separately per perspective.
- **Rider faces the mount in third person**, so you can swing the camera around
  without the rider swivelling to follow it.
- **Classifies mounts automatically.** Eleven known record IDs read out of the
  shipped riding mods, plus ordered pattern matching for anything else.
- **Falls back gracefully.** Creatures with no packaged animation set get a
  horse rider pose rather than nothing -- tested against the skeleton, so a
  placeholder group name falls through instead of playing silence.
- **Free ride.** Mount any creature at all, with no script added to it.
- **Rides unknown creatures sensibly.** A creature no profile covers gets its
  saddle height measured from its own bounding box, rather than inheriting a
  guar's.
- **Survives saves.** Control locks and levitation are recorded and undone on
  load rather than left dangling.

What it deliberately does *not* do:

- **It does not animate the mount's gait, and it does not move the mount
  itself.** Both are the engine's, reached by writing the creature's
  `controls`. This was not always true: WhyWalk used to teleport the mount to a
  computed position every frame, which meant the character controller was never
  asked to move it, never chose a locomotion group, and the creature rendered
  at bind pose -- the T-pose. Driving the controls is both less code and the
  only way to get the real gait.
- **It does not implement collision, gravity or ground-finding.** It used to
  attempt the third with a heightmap query and skip the first two entirely.
  All three now come from the engine, which is why mounts no longer walk
  through walls or sink on bridges.
- **It does not let you ride indoors by default.** Riding indoors works, but
  Morrowind's interiors are built for a walking player. There is a setting.

---

## Controls

| Input | While unmounted | While mounted |
|---|---|---|
| **Sneak + Activate** (hold Sneak, or toggle it on, then press Activate; settings can make it Run + Activate) | Mount the creature you're looking at | — |
| **Ride hotkey** (unbound until you bind it: key, mouse or controller button) | Mount the creature you're looking at, no chord | Dismount |
| **Activate** (your bound key) | Left to the creature (a companion, a taming mod) | Dismount (not with *Mount and dismount with: the Ride hotkey only*) |
| **Move forward / back** (W / S) | — | Forward / back up, on a creature that has a backward animation (no vanilla one does) |
| **Move left / right** (A / D) | — | Steer: the turn builds while held, gentler at a gallop |
| **Mouse look** | — | Turn in the saddle, up to the look limit (100° by default) |
| **Run** (Shift) | — | Gallop; with **Always run** on, the other way round |
| **Auto move** (Q) | — | The mount keeps going forward; again, or forward/back, stops it |
| **Always run** (Caps Lock) | — | Toggles the pace, as on foot |
| **Sneak / Run** on a flier | — | Climb / dive (p37z's mapping; "inverted" in settings swaps them) |
| **Jump** (your bound key, E by default) | — | Jump (ground mounts only) |
| **X** | — | Dismount |

Movement is read from OpenMW's input actions (2026-11-15), not from the W/A/S/D
keys, so rebound movement keys work while riding.

### Controls, 2026-12-11

- **Sneak + Activate is the default chord**, for controllers: OpenMW 0.52 has
  no Run button on a gamepad (Run there is the left stick pushed past half),
  but Sneak is L3, held or toggled. Held Sneak or *Toggle sneak* on both
  count; Sneak is switched off once you are in the saddle. *Mount with* still
  offers Hold Run + Activate and plain Activate.
- **The Ride hotkey** (`WhyWalk_Ride`, a Lua trigger) mounts what you look at,
  or gets you off, with no chord. Bind it in WhyWalk's Riding settings, to a
  keyboard key, a mouse button or a controller button.
- **Mount and dismount with: the Ride hotkey only.** Activate is then never
  WhyWalk's, on foot or in the saddle: it goes to the game and other mods
  (a taming mod's orders, a companion's inventory, dialogue).
- **No inventory from a WhyWalk press.** A hotkey on a button that also opens
  the inventory (a controller's B) closes the inventory it opened; and a
  mounting press, or Activate on your own mount, never also runs the
  creature's standard activation (a companion's inventory, a script).
  `I.WhyWalk.shouldSuppressInventory()` is there for menu mods that open
  their own inventory on that button.

### Controls, 2026-12-04

Measured in the engine (`ww_ride_controls`, `ww_mount_chord` in the test
harness), guar and kagouti:

- **Mounting is Run + Activate.** A plain Activate on a creature is no longer
  WhyWalk's: it reaches the creature (a companion's inventory, a taming mod's
  orders). "Run" is the key held, whatever *Always run* says. The first plain
  Activate at a rideable creature in a session says "Hold Run and press
  Activate to ride." `I.WhyWalk.claimsActivate` follows the same rule.
  Settings, *Mount with*: Hold Run + Activate (default) / Activate.
- **Steering is gradual.** A/D used to set the full turn rate on the first
  frame and drop it on the frame after release: 149 deg/s on a guar at any
  pace, so every correction was a lurch. Now the turn eases toward the key:
  full in 0.25 s standing, 0.45 s walking, 0.7 s galloping, eases off a
  little quicker, and tops out at 100% / 80% / 55% of the creature's rate.
  Largest change in one frame: 6-29 deg/s (was 149-160); a quick tap while
  moving peaks at 18-20 deg/s. Settings, *Steering*: Gradual / Instant.
- **Backing up needs a backward animation.** No vanilla creature has a
  `walkback` or `runback` group (14 checked), and the engine moves a creature
  by its animation, so S moves nothing on them, and does nothing: no
  scripted slide in its place, and the rider stays idle. A creature WITH a
  `walkback` group (a mod can add one as an extra animation source, in
  `animations/<skeleton>/`) backs up under the engine, and the rider shows
  the reverse pose.
- **The rider turns in the saddle, no further.** Mouse look turned the whole
  body: 450 px of mouse put the rider 101 deg off the heading, riding on
  sideways. In OpenMW the body follows the view, so the view is held: up to
  *Look limit* (default 100 deg) either side of the heading. 180 = free.
  Cost (realdata/perf_ww.sh, 3 runs each): the handler returns at once on a
  frame with no mouse yaw (the ride keeps the rider's angle to the heading),
  and reads the limit only when the setting changes: 3-4 us a frame riding,
  about 9 us while the mouse sweeps constantly, 2 us on foot, timer included.
  The whole of WhyWalk's riding Lua is within run-to-run noise of the
  upload's (110-150 us a frame under the test harness's software renderer).

Activate and Jump are read through OpenMW's trigger system, so they follow
whatever you have those actions bound to. (Jump used to be the literal Space
key, which in Morrowind's default bindings is Activate: pressing it to jump
also dismounted you.) It is ignored while the HUD is hidden, so it won't
fire through menus and dialogue.

---

## Performance

This was the primary design constraint, and it is worth being specific about.

**One per-frame handler in the entire mod.** It lives in
`whywalk_global.lua`, and its first statement is:

```lua
if not session then return end
```

When nobody is riding, WhyWalk costs one nil check per frame. No actor scans,
no raycasts, no storage reads, no allocation.

For comparison, both reference implementations this was built from keep **three**
per-frame handlers alive and do real work in all of them whether or not a ride
is in progress.

Two decisions got it there:

**Input is event-driven.** The references poll WASD every frame and re-send
identical control values sixty times a second. WhyWalk tracks held state from
`onKeyPress`/`onKeyRelease` and sends a control event *only when intent
changes* — a handful of events per journey. The global script integrates
movement from the last known intent. The player script therefore has no
per-frame handler at all.

**One script on the creature, only while it is ridden.** `whywalk_mount.lua`
is registered `CUSTOM` and attached with `addScript` on mount, removed on
dismount, so an unridden creature carries no WhyWalk code whatsoever. While
ridden it runs one `onUpdate` that performs five field writes and no
allocation, no queries and no raycasts -- restating the controls, which is how
the engine consumes them, and that is the floor for a driven actor.

It replaces, per frame: two teleports, a heightmap query and a hand-integrated
gravity step. Devilish Guar Riding's equivalent does nine raycasts.

**What is genuinely irreducible:** there is no API in OpenMW Lua to parent one
object's transform to another. No attach, no `setParent`, and `Actor.setVelocity`
is not part of the documented API. Something has to place the rider every frame.
That is the one `onUpdate`, and everything else — input, targeting, animation,
mounting, dismounting — is event-driven.

**No ground probing at all any more.** `core.land.getHeightAt` is gone with
the movement simulation. It was a cheap heightmap read, which was its appeal,
but a heightmap knows nothing about bridges, floors or anything placed, and
returns nothing at all for interiors -- which is where the unbounded interior
fall came from.

**One-frame rider lag, by construction.** The mount is moved by the engine and
the rider is placed from the mount's actual position, so the rider can be one
frame behind. Handler order within a frame is not specified, so this is not
removable; it is also not visible, because the offset is constant rather than
varying. Devilish Guar Riding has the same split.

---

## Mount types and animations

Nine mount types plus a generic fallback:

| Type | Notes |
|---|---|
| `horse` | Animation groups verified from the shipped mod |
| `guar` | Animation groups verified from the shipped mod |
| `boar` | |
| `nix` | |
| `strident` | |
| `kagouti` | |
| `skyrender` | Flying: no reverse, no jump |
| `netch` | Flying: no reverse, no jump |
| `silt_strider` | Measurements from Immersive Travel; see [Silt striders](#silt-striders) |

Each type maps five rider states — idle, walk, gallop, reverse, jump — to
animation groups in `whywalk_shared.lua`.

**Group values can be a name, a list, or `false`:**

```lua
[S.IDLE]    = { "rideb1", "rideb1_alt" },  -- pick one at random on entry
[S.WALK]    = "rideb2",                    -- always this one
[S.REVERSE] = false,                       -- this mount has NO reverse state
```

`false` and `nil` mean different things. `false` is an explicit "this mount has
no such state" and blocks fallback — it's why a sky render never tries to hop.
`nil` means unspecified and *does* fall back to the generic set, so a mount can
leave an exotic state to the fallback without shipping a bespoke clip.

Variants resolve once on state entry, never mid-state. Re-rolling while a state
runs would restart the animation and produce a visible hitch.

### Vessel stances (WhyWalk Boats)

The same controller poses a boat pilot, from `VESSEL_STANCE` in
`whywalk_shared.lua`: **gondola** poles on `gondola1` and turns on
`gondolar` / `gondolal` (xGondola1.kf, looping between its loop keys),
**stand** uses `idle`, **sit** a floor-sitting group if a pack provides one.

**rowing** is the oared set, from xRowing1.kf (xBeastRowing1.kf on the beast
skeleton): `rowingidle` with the oars shipped, `rowing1` pulling ahead at
speed, `rowslow` pulling gently, and `rowingl` / `rowingr` for one oar when
turning. Turning outranks throttle, because pulling one oar is how an oared
boat turns. There is deliberately no backing stroke: the clip has none, and a
forward stroke played while the hull slides astern is the same mismatch as a
creature walking forward while moving backwards.

The gentle stroke is chosen by a speed BAND the helm event carries, with two
thresholds so the stroke does not swap back and forth around one. A Boats
build that sends no band drives rather than easing off.

Driven by `WhyWalk_AnimVesselStart` / `_AnimVesselHelm` / `_AnimVesselStop`;
see FIXES_2026-10-09.md and FIXES_2026-10-10.md.

### Bone groups and priority

The rider pose is applied to the **lower body and torso**, not the torso alone:

```lua
local RIDE_PRIORITY = {
    [anim.BONE_GROUP.LowerBody] = anim.PRIORITY.Scripted,
    [anim.BONE_GROUP.Torso]     = anim.PRIORITY.Weapon,
}
local RIDE_BLEND_MASK = anim.BLEND_MASK.LowerBody + anim.BLEND_MASK.Torso
```

The lower body is what actually makes the rider look *seated* rather than
standing in mid-air, so it runs at `Scripted` priority. The torso stays at
`Weapon` priority so weapon and spell animations keep control of the upper body,
and the arms are left out of the mask entirely so arm animations play untouched.

Worth knowing if you edit these: `BLEND_MASK` is a **bitmask** (LowerBody 1,
Torso 2, LeftArm 4, RightArm 8) while `BONE_GROUP` is a plain **enum**
(LowerBody 1, Torso 2, LeftArm 3, RightArm 4). Same names, different value
spaces — the mask is summed, the priority table is keyed. They are added rather
than bitwise-or'd because OpenMW runs LuaJIT, which has no `|` operator.

### Classification

Exact record IDs win over patterns, because record names lie. Eleven IDs are
hardcoded, read directly out of the shipped riding mods' ESP and config files:
`ttd_horseride`, `detd_guarride1`, `ttd_boarride`, `detd_boarnoride1`,
`ttd_nixride`, `detd_nixnoride`, `ttd_stridentride`, `detd_stridentnoride1`,
`detd_skybug_riding`, plus placeholders.

Anything unlisted falls through nine ordered pattern groups. Order matters
where substrings nest — `siltstrider` is tested before `strider`.

### The blacklist

Two lists, both consulted, and a creature on either is unmountable — not
steered, and not free-ridden.

**Yours**, in the settings menu under Riding: *"Never ride these creatures"*.
Add record IDs one at a time; case does not matter. Looking at a creature you
listed and pressing Activate says so, rather than doing nothing — silence
there reads as a broken mod. Default is empty.

These are record IDs, not the names shown in game, and the console command
targeting a creature shows the ID. Entries that match nothing are harmless, so
a guess costs nothing.

**The author's**, `BLACKLIST` in `whywalk_shared.lua`, for a mod shipping an
exclusion of its own. Deliberately almost empty: no vanilla creature needs
excluding, and guessing at other mods' quest creatures would be worse than
useless.

The split is on purpose. Settings live in player storage, which a global
script cannot read, so the player's list is enforced in `whywalk_player.lua`
where the message belongs anyway, and the global keeps the code-level list as
the author's backstop. Shipping the whole set along with every mount request
would put one policy in two places and leave them to drift.

### The whitelist, YAML lists, sizes and Free ride (2026-11-15)

- **"Always ride these creatures"** (Riding settings): record IDs that can
  always be mounted: a biped or weapon carrier, a size you switched off, an
  aggressive creature with Free ride off. The blacklist still wins.
- **YAML**: every file in `scripts/WhyWalk/config/` adds to
  `blacklisted_creatures` / `whitelisted_creatures` (Bor's Drop-in Utils
  `yamlFolderParser`, vendored to `scripts/WhyWalk/utils/`). Another mod ships
  its own file there instead of editing yours.
- **"Rideable sizes"**: tiny, small, medium, large, huge (Drop-in Utils
  `multiCheckbox`, vendored and registered as `whywalk_multiCheckbox_V1`).
- **"Free ride"** off: a creature that would attack you from where you
  mount it refuses (Morrowind's own Fight test: Fight + iFightDistanceBase -
  fFightDistanceMultiplier x distance >= 100). Vanilla guar and scrib still
  carry you; wolves, netches, kagouti, alit and cliff racers do not.
- The player's blacklist was never read before this: a table setting read
  with `get()` in a local script is userdata, and the `type() == "table"`
  check returned an empty list every time. It is read with `getCopy` now.

### Tamed creatures (2026-11-24)

With **Lua Beast Tamer** installed:

- A creature you have tamed is exempt from the "Free ride" off test, like one
  on "Always ride these creatures". Tamer already sets a tamed creature's
  Fight to 10, which passes the test anyway; the exemption is what keeps a
  tamed creature rideable when a spell or another mod raises its Fight.
- **"Only tamed creatures"** (Riding settings, off by default): with Free ride
  off, only tamed creatures (and whitelisted ones) carry you. A wild creature
  refuses however docile, with its own message. Without a taming mod the
  setting does nothing, rather than refusing everything.
- **The shared keys (Tamer build 2026-11-24).** Tamer gives the wait / follow
  order on a plain Activate at a tamed creature and pets it (heals) on Run;
  its *Swap actions* setting swaps the two. WhyWalk mounts on Run held +
  Activate, and while riding takes Activate (dismount) and Run (gallop).
  Every one of those presses reaches both mods, and neither can stop the
  other's handler, so Tamer has to ask: one check, `I.WhyWalk.claimsInput(id,
  obj)` (Compatibility, below). Measured without it: mounting a tamed
  creature gives the order, the dismount gives it back, and every Run tap
  while riding pets the mount. With it, all of that stops, and the plain
  keys on foot stay Tamer's. One overlap is left: the chord's own Run press,
  which comes before the Activate, still pets (or, with *Swap actions*, gives
  the order).
- Tamed is read from `I.Tamer.isTamed(obj)` (Tamer's player interface, v1).

### Thrown off, waiting, tooltips (2026-12-12)

- **Thrown when the mount is hit.** Each hit that hurts the mount (melee,
  ranged or spell, through `I.Combat`) rolls to throw the rider:

  `chance = (0.10 + 0.35·load + 0.30·level − 0.15·Acrobatics − 0.10·Luck) ×
  Throw chance × tamed factor`, kept within 0 to 0.95, where
  - *load* = your encumbrance over your own carrying capacity (0 at none, 1
    at full),
  - *level* = creature level over your level (1 at twice yours),
  - *Acrobatics* and *Luck* are yours, over 100,
  - *tamed factor* = 1 for a wild creature, falling to 0 at the Tamer level
    set by **Well tamed at level** (default 6): a creature tamed that long
    never throws.

  You land beside the mount, on the side away from the attacker. With FLOW
  (`I.Flow.thrown`, FLOW interface v5) the fall is FLOW's Stumble, a tumble with high
  Acrobatics; without it the vanilla knockdown plays. Settings: **Thrown when
  the mount is hit** (always / wild creatures only / never), **Throw chance**
  (a multiplier, 0 to 3).
- **A mount that drops under you** throws you off (the hard fall, "goes
  down"): one that dies, and one Best Friends Forever puts down (its
  Immortality), which keeps its AI off until BFF revives it. BFF protects
  followers only: a tamed creature told to wait (Lua Beast Tamer) is not one,
  so ridden from a wait it can die under you.
- **Waiting.** A tamed creature told to wait and then ridden waits where you
  get off, not back where it was told (Tamer patch 2026-12-12,
  `Tamer_WaitHere`). Measured with a 400 wander: before, it walked back to the
  old spot (60 away within 30 s); after, it stayed within 330 of the dismount.
- **Tooltips.** `I.WhyWalk.getRideInfo(obj)` says whether a creature can be
  ridden and why not, with the hint to show. Tamer's card (patch 2026-12-12)
  shows it as a line.

### Placeholders

Group names outside horse and guar are **placeholders**. So are the three
`placeholder_*` creature IDs and the levitation spell ID. They're structurally
correct and clearly marked; replace them with real names from your `.kf` before
shipping. Every group also needs matching start/stop text keys, or
`playBlended` silently does nothing.

**A placeholder no longer means no animation.** It used to: the fallback set
itself named five groups (`ride_generic_*`) that exist nowhere, and because a
recognised mount type always resolved to its own placeholder, the per-state
fallback never fired for it either. Every creature outside horse and guar
therefore rode in bind pose, silently.

`resolveAnim` now tests each candidate against the skeleton with
`animation.hasGroup` and falls through to the **horse set** — the only
straddling rider clip this package actually ships — so a placeholder is a
documented stand-in rather than a dead end. An explicit `false` in a mount's
set still wins, so a netch has no jump and does not borrow the horse's.

`tools/check_anims.py` reports unresolved group names now, which is how this
would have been caught before shipping. It lists them as a warning, because
the fallback covers them; `--strict` makes them a failure.

---

## Free ride

Mount **any** creature, with no ESP edit (`TUNING.freeRideEnabled`, range
`TUNING.freeRideRange`, 400 units). Blacklisted creatures are still excluded.

**Every creature is steered now (2026-11-15).** An untyped creature used to
keep its own AI and ignore W, AutoMove and Run, and a cliff racer flew off
with you. It now takes the mount controller with the default profile, fliers
included. The "Free ride" SETTING is about aggressive creatures (above).

---

## Camera offset

Your chosen perspective is honoured — WhyWalk never switches the camera. Instead
each view gets its own offset, configured under
**Settings -> Scripts -> WhyWalk - Creatures** (also *Riding line in tooltips* and *Hint messages*, both on):

| Setting | Default | Effect |
|---|---|---|
| Adjust camera | on | Turn off to leave the camera exactly as normal |
| First person: vertical | **0** | Negative lowers the view |
| First person: horizontal | **0** | Positive shifts right, negative left |
| Third person: vertical | **-75** | Negative lowers the view |
| Third person: horizontal | **0** | Positive shifts right, negative left |

The two views need separate settings because they need different framing and use
different APIs — `setFirstPersonOffset` takes a 3d vector measured from the
character's head, `setFocalPreferredOffset` a 2d vector from the tracked
position. First person usually needs nothing since the camera already sits at
head height; third person frames from too high without help.

Only the active view is offset and the other is zeroed, so a stale value cannot
survive a perspective change. Vanity and preview modes are third-person-shaped
and take the third person offset. Changing a value in the menu applies
immediately.

The built-in camera script manages the third person offset too, so it is told to
stand down via `disableThirdPersonOffsetControl`, tagged with this mod's name so
it cannot clash with another mod holding its own.

### Rider body orientation

In **third person** the rider's body yaw is forced to the mount's, so the rider
stays seated facing forward however you swing the camera around. In **first
person** it is deliberately left alone: there the body yaw *is* the look
direction, and overwriting it every frame would fight mouse-look.

The perspective is relayed from the player script on change only, riding on the
same `AnimRefresh` notification the animation layer already uses rather than
adding a poll of its own. On the MWScript backend the angle is written every
tick and the gate lives in the script itself, where `PCGet3rdPerson` is free:

The complete script ships as `mwscript/dbs_ww_RiderPos.txt` — use that rather
than the excerpt below, which omits the declarations and assignments and will
not compile on its own:

```
Begin dbs_ww_RiderPos

float px
float py
float pz
float pa

if ( whywalk_active == 0 )
    return
endif

set px to whywalk_x
set py to whywalk_y
set pz to whywalk_z
player->SetPos X px
player->SetPos Y py
player->SetPos Z pz

if ( PCGet3rdPerson == 1 )
    set pa to whywalk_angle     ; degrees
    player->SetAngle Z pa
endif

End dbs_ww_RiderPos
```

It must be a **global** script (a Start Script in the CS), and the five globals
`whywalk_active`, `whywalk_x`, `whywalk_y`, `whywalk_z`, `whywalk_angle` must
exist in the ESP as type **Float**.

---

## Rider placement

Two backends, selected by `TUNING.riderBackend`:

**`"mwscript"` (default)** — Lua writes the target into MWScript global
variables (`whywalk_x/y/z`, `whywalk_angle`, `whywalk_active`) and a compiled MWScript in an
accompanying ESP does the `SetPos`. This is the preferred path because a
per-frame Lua player-teleport loop is documented by Devilish Horse/Guar Riding
as triggering an engine bug involving nearby NPCs.

**`"teleport"`** — pure Lua, no ESP needed. Works, but inherits that bug.

If the MWScript bridge is unavailable, WhyWalk falls through to teleport rather
than leaving the rider behind — a missing ESP degrades to the working-but-buggier
path, not to nothing.

**Levitation** (`TUNING.useLevitation`) suppresses rider gravity so it stops
dragging you down between placements. It does **not** move anything; it removes
a force that fights the placement. Magnitude 1, the minimum (measured while
riding: 1). Recorded in the save and undone on load.

### Where the rider sits (2026-11-15)

- **Along the back:** when you mount, the back is sampled nose to tail with
  13 rendering rays (cast together, one frame) and the seat goes where it is
  high and level in the middle 60% of the body
  (`whywalk_shared.saddlePointFromSamples`). The old three rays at a fixed
  -10 put the rider wherever the origin was: a guar's haunches, a bear's rump.
- **Height:** the back there, plus the pose's seat lift (the clips put the
  pelvis 9 above the origin when straddling, 6 when sitting).
- **In motion:** one ray under the rider every 0.12 s while riding; the seat
  follows the back's AVERAGE height (about a second), eased, capped at 40.
  Chasing the bob frame by frame would lag it.
- **Stalls:** a small creature asked to walk that does not move has the rider
  in its way; the seat moves back 8 at a time, up to 32.
- **Size categories:** tiny < 45, small < 75, medium < 130, large < 250, huge,
  by that back height. Each has a seat height, forward offset and pose (horse
  straddle, guar straddle, sit) in "Size categories". Guar and horse riding
  mods' own creatures keep their own poses.
- **Fallbacks** when nothing is measured: `MEASURED_BACKS` (20 vanilla
  creatures, measured), the type profile, the compiled table, the box.

---

## Getting on and off

**Mounting is animated.** Look at a creature and press Activate. The player climbs onto it instead of appearing in the saddle.

**After the dismount the creature gets its AI back** (fixed 2026-11-24). The
mount script switches the creature's AI off for the ride and back on when told
to stop. It used to be removed in the same call that told it to stop, and an
event to a local script arrives a frame later, so the stop never arrived: every
creature ever ridden stood still for good afterwards (a wolf no longer fought,
a tamed creature no longer followed). The script is now removed a few frames
after the stop (`whywalk_global.detachMountScript`; `tools/test_mountlifecycle.lua`).

1. **Where the saddle is.** The player script casts three rendering rays (they hit the drawn, animated mesh, not the collision box) straight down at the saddle point and 20 units either side of it. It takes the middle of the three hits on the creature and sends that height in the mount request. Riders sit **on top of every creature, fliers included**: a netch's bell, not among its tentacles.
2. **Which clip.** The height of the saddle above the player's feet, as a fraction of the player's height (128), picks the clip. These are FLOW's bands, ending a little higher because a saddle is climbed onto rather than over.

   | rise | clip | duration |
   |---|---|---|
   | up to 0.58 | `wwvault1`, a hop (scrib, wolf, boar) | 0.5 s |
   | up to 1.10 | `wwmantle1`, a climb (guar, alit, mudcrab) | 0.6 s |
   | higher | `wwboostup`, a boost (kagouti, netch) | 0.9 s |

   A longer climb, or a start further than 120 units away, takes longer, up to 1.6 s.
3. **The motion.** The global script carries the player on the rider pin, along an arc from where they stood to the saddle. The arc rises first and moves across late, so the player goes up the flank and then over the back. A climb taller than one body eases in instead. The clip is scaled to last exactly as long as the arc.
4. **Riding.** When the arc ends, the riding pose starts and the mount takes the controls.

**Activate again** climbs off. The mount stops, `wwvault2` plays, and the player is carried down to the ground 115 units to the mount's right. That is the same spot an instant dismount uses. A mount that dies, or a ride that ends for any other reason, still puts you down at once.

**Which saddle wins** (`whywalk_shared.chooseSaddle`):
1. **The riding mod's own creature** (an exact id in `MOUNT_TYPE_BY_RECORD`): its PROFILE. Its saddle and its animations were authored together.
2. **The measured back.**
3. **When nothing was measured:**
   - PROFILE by name pattern. Netches skip their shared 200 and take their own per-creature height.
   - Then the compiled table. Fliers there now use 0.98 of the box top, not its bottom.
   - Then the bounding box, then the default.

**Boats.** A seated vessel stance sits down when you board and stands up when you leave. `rowing` uses the bench pair, `wwsitd2` / `wwsitu2`. `sit` and `passenger` use the chair pair, `wwsitd1` / `wwsitu1`. Standing stances (`stand`, `gondola`) have none. See `VESSEL_SEAT_TRANSITION`.

**The clips** are in `animations/<skeleton>/xmounting1.kf` (wwvault1/2, wwmantle1-3, wwboostup) and `xdbsWWsitT1.kf` (wwsitd1/2, wwsitu1/2). They are FLOW's and Take a Seat's clips, adapted and renamed `ww*` so they can be reused for anything similar.

**Blending:**
- `xmounting1.yaml` and `xdbsWWsitT1.yaml` cover the transitions *into* these clips.
- The ways *out*, into a riding or rowing pose, are in `xGuarDBSRide1.yaml`, `xHorseDBSRide2.yaml`, `xRowing1.yaml` and the kna copies.
- OpenMW applies a .kf's local rules only to transitions into that file's groups.
- These need "smooth animation transitions" turned on.

**Not covered:**
- There are no first-person copies. In first person the player still climbs, but without a clip.
- `wwrun1` has a `stop` key and no `start`, so it cannot play. It is not used.

**Take a Seat.** While Take a Seat (v0.44+) holds the player (`I.TakeASeat.isBusy()`: seated, lying, or still getting up):
- an Activate press is Take a Seat's, which stands you up, and WhyWalk does not also mount on it;
- a mount request from any other mod is refused with `WhyWalk_MountRefused { reason = 'seated' }` ("Get up first."), and boarding a boat with `WWBoats_Refused { reason = 'seated' }`.

The player script follows `TakeASeat_Seated` and `TakeASeat_StandComplete` and tells the global scripts (`WhyWalk_PlayerSeated`). It reports again after every load. Without Take a Seat nothing changes.

---

## Camera freedom

You can switch perspective freely while mounted.

This is worth calling out because the mod this is descended from pins you to
first person and re-asserts it on a timer. That trades a bug for a worse
restriction: you can no longer look at the animation you installed the mod for.

The bug being avoided is real — switching perspective rebuilds the player's
animation object and drops scripted animations with it. WhyWalk handles it with
`AnimRefresh`, a small service that notices the change and re-issues the pose
after the skeleton has settled.

**AnimRefresh is no longer bundled here.** `ridingAnim.lua` guards both its
`subscribe` and `unsubscribe` calls on `I.AnimRefresh` existing, so WhyWalk
loads and rides perfectly well without it — but with no copy installed by any
mod, *this refresh does not happen*, and switching perspective while mounted
drops the rider pose until the next state change. Any mod in the suite that
ships AnimRefresh restores it; nothing needs configuring.

Detection is event-first: a `TogglePOV` trigger handler catches deliberate
presses instantly, and a once-per-second poll in `onUpdate` backstops changes
you didn't ask for (vanity mode, preview hold, another mod's `setMode`). With no
subscribers it does one count check per frame, and WhyWalk unsubscribes when you
dismount.

---

## Configuration

Everything tunable lives in `scripts/WhyWalk/whywalk_shared.lua`.

Camera offsets are in the in-game settings menu (see
[Camera offset](#camera-offset)); everything else is edited in the file.

**`TUNING`** — fallback animation on/off, free ride on/off and range,
levitation on/off and spell ID, rider backend choice, MWScript global names,
dismount clearance, drift resync threshold.

**`PROFILE`** — per mount type: saddle offset (forward/right/up), turn rate,
flying flag. Top speed, walk/reverse multipliers and the jump arc used to live
here and are gone: the engine owns movement, so a creature's speed is its own
Speed stat and its jump is the engine's jump. Missing fields
fall back to a shared default, so a new mount only needs the numbers that differ.

**`RIDE_ANIM` / `FALLBACK_ANIM`** — the animation tables described above.

**`MOUNT_TYPE_BY_RECORD` / `MOUNT_TYPE_PATTERNS` / `BLACKLIST`** —
classification.

`DEBUG = false` at the top of each script turns on diagnostic logging.

---

## File layout

```
01 Mounts/
  WhyWalk_Mounts.omwscripts
  scripts/WhyWalk/
    whywalk_shared.lua              data + pure helpers    (context: none)
    whywalk_global.lua              orchestration          (context: global)
    whywalk_player.lua              input, targeting       (context: player)
    whywalk_mount.lua               mount controls         (context: local)
    creatures.lua                   the creature table     (context: none)
00 Core/   (required)
  WhyWalk.omwscripts, WhyWalk.esp
  scripts/WhyWalk/
    whywalk_pin.lua                 the rider pin          (context: global)
    whywalk_anim.lua                animation tables       (context: none)
    ridingAnim.lua                  rider animation        (context: player)
    renderers/textSet.lua           settings widget        (context: menu)
  scripts/SharedRay/SharedRay_v2.lua  shared camera-ray service (bundled)
```

`whywalk_shared.lua` takes Core's animation tables (`whywalk_anim.lua`) and
adds the mount-only data on top.

`whywalk_shared.lua` has no `openmw.*` requires at all, so global, player and
any future script can all require it.

SharedRay is **bundled, not a dependency**. It version-guards itself, so if
another mod in the suite ships a newer copy, only that one runs. Ship it; don't
worry about duplication. AnimRefresh used to be bundled the same way and no
longer ships here — see the note above for what is lost without it.

`renderers/textSet.lua` is vendored from Bor's Drop-in Utils, which is a
collection of files to copy rather than a mod to depend on. It registers under
a WhyWalk-scoped key rather than upstream's, because a renderer has no
interface to version-guard with the way AnimRefresh does; its header explains
the reasoning.

---

## Compatibility

**Do not run WhyWalk alongside another riding mod for the same mounts.** It is a
complete engine and will fight anything else trying to place the same rider.
That includes Devilish Horse/Guar Riding, Sturdy Steed, and
AnimatedCreatureRiding (which is the animation layer alone — see its README;
WhyWalk already contains an equivalent).

Compatible by design with anything using SharedRay, since that is a shared
service rather than a fork.

**Parkourwind FLOW** is stood down for the ride through `I.Flow.yield`. A rider
is never grounded, and without the yield FLOW read the ride as a jump: the mount's
jump, on the same Jump key, grabbed a ledge off the saddle, and a mount leaping
off a cliff played FLOW's Skydive on the rider and landed it as a knockdown.
The yield comes before the control lock is taken and the resume after it is
released, because the movement override is one flag shared by every mod.
`tools/test_riderflow.lua` checks the order. Without FLOW installed nothing
changes.

**Lua Beast Tamer**: tamed creatures can be ridden with Free ride off, and
optionally only they (*Tamed creatures*, above). Tamer's key handler
(`onInputAction` in `tamer_player.lua`) needs one check, first thing, to skip
the presses WhyWalk takes:

    if I.WhyWalk and I.WhyWalk.claimsInput then
        local ray = I.SharedRay and I.SharedRay.get()
        if I.WhyWalk.claimsInput(id, ray and ray.hitObject) then return end
    end

**Animated Levitation 1.0** publishes a switch for mods that hold a Levitate
for their own reasons (`I.AnimatedLevitation.deactivate` / `activate`).
WhyWalk uses it: off for the ride, on again after, so the rider is not posed
as flying and a real Levitate on foot still animates. Animated Levitation
0.2 has no switch: it poses the rider's arms (it can read the hooks below).
**Flight Animated** only flies above magnitude 2, and the rider's Levitate is
1 (the WhyWalk Levitate rule), so it never reacts to a ride.

### For other mods: the hooks

Ask WhyWalk instead of being patched. `I.WhyWalk` (player, **v3**):

| | |
|---|---|
| `isMounted()` | riding now |
| `getMount()`, `isMount(obj)` | the creature being ridden |
| `getPhase()` | `'none'`, `'mounting'` (asked, not yet on), `'mounted'`, `'dismounting'` |
| `getLevitation()` | the Levitate magnitude WhyWalk holds on the rider (0 or 1): subtract it before treating the player as levitating |
| `claimsInput(action, obj)` | is a press of `action` now WhyWalk's? `action` is an `input.ACTION` value or its name. Riding or getting on/off: Activate, Run, Sneak and Jump. On foot: Activate only with the mount chord held at a creature WhyWalk would ride. Synchronous, so handler order does not matter. |
| `claimsActivate(obj)` | v1, the Activate case of the above |
| `isTamed(obj)` | via Lua Beast Tamer |
| `getRideInfo(obj)` | v3: `{ rideable, reason, category, mountType, tamed, ridden, hint }`; `reason` when not: `not_creature`, `blacklisted`, `not_a_mount`, `not_tamed`, `size_off`; `hint` is the line for a tooltip |

Events to the player's scripts: **`WhyWalk_Thrown`** `{ mount, attacker,
impact, downed, bearing }` when thrown, and **`WhyWalk_ThrowRoll`** `{ chance,
roll, parts }` on every roll. WhyWalk listens for
**`BestFriendsForever_followerDown`** (global).

The same state, pushed: **`WhyWalk_RiderState`** is sent to the player's
scripts and to global scripts on every change of phase, with `{ phase,
mounted, mount, levitation, player }`. A levitation, idle or climbing mod
switches its effect off on `mounted` and back on at `none`.

The mount records from the Boar, Nix, Strident and Sky Render riding ESPs are
recognised, so those creatures work as WhyWalk mounts if their ESPs are loaded.

---

## Known limitations

- **The mount's jump does nothing (OpenMW 0.52).** The mount script sets
  `controls.jump` and leaves the arc to the engine, but the engine gives
  creatures no jump: `MWWorld::Class::getJump` returns 0 and only `Npc`
  overrides it (`apps/openmw/mwclass/npc.cpp`), and `CharacterController`
  zeroes the vertical push when that height is 0. Measured on a real `guar`
  and `guar_feral` ridden on flat ground: the Jump key and a direct
  `WhyWalk_Control {jump}` both raised the mount 0 units. A working jump needs
  a scripted arc again.

- **Animation groups outside horse and guar are placeholders.** The mod will
  run, but unresourced mounts fall back to the generic set, which is also a
  placeholder name.
- **The MWScript bridge needs an ESP** that doesn't ship here. Without it the
  mod silently uses the teleport backend.
- **AI suppression on the mount is unverified in game.** The port assumes
  `self:enableAI(false)` disables only the AI decision layer, leaving the
  character controller free to act on scripted `controls`. If a mount refuses
  to move, set `TUNING.suppressMountAI = false` -- steering will work and the
  creature's AI will fight it, which identifies the cause immediately.
- **Saddle height for unknown creatures is derived, not measured.** The
  bounding-box fallback reads only yaw-invariant parts of the box, and its one
  tuned constant was fitted to the guar. It prints the number it derived; put
  that in `PROFILE` to stop guessing.
- **No camera-follow steering.** Steering is A/D only; the mount does not turn
  to follow where you look in first person. Sturdy Steed does this, and notes it
  needs angular hysteresis (engage ~6 degrees, release ~1.5) or the engine
  blends turn animations into the gait and the walk degrades into a shuffle.
- **Single turn rate per mount.** Real turning radius grows with speed; this
  does not model that yet.
- **No passenger support.** One rider per mount.
- **No NPC riders.**
- **Free ride does not survive a save/load**, by design — there is no backend to
  restore the pin from.
- **Untested in-game.** Every script has been parse-checked with the real Lua
  5.4 parser and validated against the Cod3x API stubs for context legality and
  member existence, and the data tables have unit tests. That is not the same as
  having been ridden.

---

## Silt striders

`SILTSTRIDER_NOTES.md` is a **catalogue, not an implementation**. No script is
registered for striders, so the path costs nothing.

It used to be `whywalk_siltstrider.lua` -- a file that was 99% block comment
around an empty `return {}`, loaded by nothing. Same content, no longer
pretending to be code.

It records measured mount data (slot positions, offsets, sounds, node names),
sway constants, route network comparisons across two source mods, and an
assessment of which techniques transfer.

The conclusion recorded there: a silt strider is a **vehicle, not a mount** —
guide NPC, multiple passenger slots, fixed route, no player steering. Forcing it
into the single-saddle `PROFILE` model would distort both. When it ships it
wants a separate vehicle mode sharing WhyWalk's session, pin and animation
layers.

---

## Credits and sources

- **Devilish Horse Riding / Guar Riding** — the architectural baseline. Its
  `ridingAnim.lua` was already event-driven and is the direct ancestor of this
  mod's animation controller. Its config documents the engine bug that motivates
  the MWScript rider backend.
- **Sturdy Steed — Simple Horse Riding** — the finding that the mount's gait
  must be left to the engine's character controller, and that a pinned rider
  counts as airborne (so the falling animation interrupts the rider pose).
- **Rideable Silt Striders** (bensmodz) — `core.land.getHeightAt` for ground
  without raycasts, the MWScript-globals rider bridge, runtime record creation.
- **Immersive Travel** (rfuzzo) — measured silt strider dimensions, the
  `MountData` schema, sway constants, and route data.
- **Sun's Dusk** — the performance philosophy throughout, and the
  perspective-change refresh technique in `p_backpacks.lua` that `AnimRefresh`
  is built on.
- **SharedRay** — the shared camera-ray service.
- **Cod3x** — LuaLS annotation stubs used to validate every API call and script
  context in this mod.
