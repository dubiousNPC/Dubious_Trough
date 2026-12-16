# Changelog

## 0.1.0-alpha.15 — 15 December 2026

Alpha.15 combines the 128-segment renderer and update optimizations from
Alpha.13 with selected additions from the separate Alpha.14 contact-path
archive. Players upgrading from Alpha.12 get both sets of changes in one
installation.

### For players

- Compatible opaque filament segments share edge coverage at joints, reducing
  visible seams where a rope bends.
- Mods can show a repeating fiber texture and light a round rope with ambient
  and directional scene light. Older effects keep their authored appearance
  settings.
- Keep the included `textures/beamfx/rope_fiber.dds`. The automatic 64-segment
  fallback still draws plain filaments when the tiled shader cannot load.

### For mod authors

- API `1.13` adds [surface and shading fields](docs/API.md#rope-surface-and-lighting).
  Use `replacePathPoints` to keep the material while moving a path.
- The default Verlet module stays at `1.2.0`. The separate
  [advanced module](docs/VERLET.md#advanced-ropes) adds sliding guides, mutable
  link lengths, link contacts, two-plane support, contact damping and
  diagnostics. The three contact-path optimizations apply to that module.
- Existing API 1.9 path updates, batched geometry and incremental append
  packets remain supported. The private render protocol advances to `8`
  and the tiled shader ABI to `11`.
- The broker caches beam order and producer keys, skips rebuilding segment
  lists when nothing expires and avoids copying snapshots no viewer needs.
  Failed provider resets can be retried, and an internal producer failure
  invalidates suspect handles before recovery.

### Verification

[Standalone tests](tests/README.md) cover the default and advanced solvers,
broker caching and expiry, material validation and transport, reset recovery
and renderer uploads. An isolated OpenMW 0.51.0 test exercised both solvers,
a 128-link moving rope, mixed effects and the missing-asset fallbacks.
The measurements below belong to their original builds.

## 0.1.0-alpha.13 - upload, culling, and moving-path performance

Public API `1.9` is unchanged; consumer mods need no changes. Shader ABI
advances to `8` (`beamfx_tiled_v8.omwfx`) and the private render protocol to
`6`. Figures below were measured in OpenMW 0.51.0 at 2560x1440 with 4x MSAA.

### Renderer uploads

- Stock OpenMW 0.51 copies every uniform-array upload into its shader settings
  document, which costs roughly ten microseconds per vec4 on the main thread
  and leaks the replaced values
  ([OpenMW issue 9339](https://gitlab.com/OpenMW/openmw/-/work_items/9339)).
  Alpha.12 re-sent twelve full arrays every frame, so any visible beam cost
  about 5 ms per frame regardless of how many segments were live.
- Uniform arrays are now uploaded only when their contents change. Records are
  staged in eight 16-record chunks, each record keeps its slot while it stays
  selected, and palette entries keep theirs, so adding or removing one beam
  re-sends one chunk instead of every later record.
- Positions are uploaded relative to a slowly moving world anchor and the
  shader adds the engine's own eye position. A beam that is not moving now
  needs no uploads at all while the camera moves.
- Main-thread Lua per frame: one beam 5.3 ms to 0.16 ms; a static 32-link rope
  5.2 ms to 0.35 ms; 60 static beams 5.7 ms to 0.5 ms. A rope whose points
  change every frame still re-sends the two chunks it occupies (about 1.1 ms on
  stock 0.51, and close to free on an engine with the fix).
- The ABI 6 core/electric pair is now a load-failure fallback only. It also
  skips unchanged arrays, but still uploads camera-relative positions.
- The tiled technique stays enabled for four seconds after the last beam with
  both page counts at zero, so repeated short casts no longer rebuild the
  post-processing chain each time.
- Added the `uploadedArrays` renderer diagnostic. `backendReason` is now
  `primary`, `capacity`, or `tiled_unavailable`.

### Shader culling

- Each record's screen footprint is computed in the staging pass from the
  engine's real view and projection matrices instead of being uploaded as a
  bounding box. Projection-offset and one-frame camera-lag uncertainty no
  longer apply to it.
- The footprint is a tapered band around the projected centre line, wide where
  the beam is near the camera and narrow where it is far, rather than the
  line's bounding box. The fixed 2.5 percent screen margin is replaced by the
  18 pixels the width floor and antialiasing actually need.
- The compositor rejects a pixel on its ray distance to the record's envelope
  before the remaining fetch and field decoding.
- GPU time for 60 beams fanning out from the player: about 9.2 ms to 5.1 ms
  under identical conditions; mixed styles 14 ms to 9.8 ms. Sixty very thick
  beams filling the view are unchanged (about 17 ms), because every pixel
  really is covered by most of them.
- Output was compared against alpha.12 screenshot by screenshot with
  simulation time frozen: deterministic scenes are pixel-identical.

### Moving paths

- `replacePathPoints` now reaches the renderer as a compact position-only
  packet (a flat list of point coordinates and path offsets) whenever the
  viewer already holds the beam's current appearance; any other viewer, and
  any appearance change, still gets a full snapshot. The renderer keeps its
  retained segments and their cached palette data.
- All position-only updates for a viewer in one global update leave as a
  single batched event; large sets are split to stay inside the packet-value
  budget. A stale update inside a batch is skipped without affecting the rest.
- Worker-thread Lua for a 32-link rope moved every frame: about 1.0 ms to
  0.32 ms. Sixty separate beams moved every frame: about 3.2 ms to 1.4 ms, of
  which roughly 0.45 ms is the sixty `replacePathPoints` calls themselves.

### Growing beams

- `appendSegments` now reaches the renderer as an append packet that carries
  only the segments added since the revision the viewer already holds, plus
  the serial of the oldest segment the beam still keeps. The renderer leaves
  its existing segments in place, drops the evicted ones by serial, and adds
  the new ones. Several appends to one beam between two updates merge into
  one packet. A viewer that does not hold the base revision, and any other
  kind of change in the same update, still gets a full snapshot; a packet that
  does not match what the renderer holds triggers a resynchronization.
- Every exported segment now carries a `serial` that is stable for its life in
  the beam. The renderer keys shader slots on it, so segments expiring or
  being evicted ahead of a segment no longer shift that segment to another
  slot and force its data to be re-sent.
- Measured in a real load order with WandForge casting (OpenMW 0.51.0, 90 fps
  cap), worker-thread Lua per frame: Glowing Lance trails (about 115 live
  segments) 7.1 ms to 3.4 ms; an eight-spell volley four times a second
  18 ms to 8.8 ms; Concentrated Light 1.5 ms to 0.9 ms. The same scenes cost
  1.6 ms, 3.7 ms and 0.6 ms with BeamFX not loaded. Single casts photographed
  at fixed delays match alpha.12.

### Fixes

- `replacePathPoints` no longer rejects every update to a non-looping
  `travel` path: `normalizeLongitudinal` now accepts its own normalized output.
- `emit` and `upsertPath` accept `longitudinal = false` as solid, matching the
  canonical schema.
- An operation-level `fadeDuration` is clamped to each segment's own duration
  rather than to the operation `duration`.

### Tests

- The deterministic suite grows to 61 tests, covering the three fixes, the
  geometry and append packet round trips through the broker, viewer
  synchronizer and player reducer, batching and batch splitting, eviction by
  serial, the full-snapshot and resynchronization fallbacks, and the ABI 8
  shader contract.

`beamfx_tiled_v7.omwfx` is no longer loaded and can be deleted.

## 0.1.0-alpha.12 - tiled capacity and retained path geometry

`0.1.0-alpha.11` remains the separately preserved, unreleased experimental
fork build. The stock-OpenMW release line advances from alpha.10 to alpha.12.

### For mod authors

- Advanced the public API to `1.9` and added
  `producer:replacePathPoints(localBeamId, points, options?)` for beams created
  through `upsertPath`.
- Fixed-topology point replacement preserves appearance, seeds, internal
  serials, segment timing, beam generation, lifecycle configuration, and
  `animationStartedAt`. It renews a configured persistent-lease deadline,
  leaves transient expiry unchanged, recomputes cumulative path offsets, and
  only updates a loop length that was originally derived automatically.
- Existing documented `upsert`, `upsertPath`, `replaceSegments`, and append
  workflows remain compatible. Case-insensitive `Travel` path authoring now
  receives the same automatic loop handling as lowercase `travel`. Private
  render protocol `5` and producer packet shapes are unchanged; consumer mods
  do not need rewrites.

### Renderer capacity and performance

- Advanced the Shader ABI to `7` with `beamfx_tiled_v7.omwfx`: two independent
  64-record staging banks feed one 128-record compositor.
- Preserved the exact 24-bit metadata layout and its 4-bit page-local palette
  index. Each page owns 16 profiles, allowing up to 32 across the two pages.
- Added a persistent `128x4 RGBA32F` data target and a compact 16-by-16-pixel
  tile mask. The full-resolution compositor fetches only records referenced by
  the current tile and composes additive, join-safe, and base material results
  globally across both pages.
- Added conservative viewport rejection for complete visual envelopes. Bounds
  include procedural electric displacement, plasma support, filament pixel
  floors, and antialias guards; shifted, unreadable, and near-plane projections
  fail open.
- Restored the electric renderer's inverse-projection view ray and linear-depth
  conversion in the unified compositor for reverse-Z and oblique-ray safety.
- Added a coverage-aware startup choice: dense sets of at most 64 records may
  stay on the cheaper ABI 6 renderer, while localized sets and selections above
  64 use ABI 7. Once ABI 7 takes over it remains active until the set is empty.
- Retained `beamfx_core_v6.omwfx` and `beamfx_electric_v6.omwfx` as an automatic
  compile/activation fallback. Shader failures remain visual-only.
- Replaced repeated segment-expiry removal with stable linear compaction and
  added palette-aware page distribution with compatible backfill.

### Verlet integration, diagnostics, and testing

- The pure-Lua Verlet solver itself still consumes no fragment uniforms. Every
  published link remains one ordinary visual record, so a 16-link rope uses 16
  of the active backend's 64 or 128 slots.
- Kept Verlet module `1.2.0` and its collision semantics unchanged. The new path
  method removes avoidable retained-state restamping without broadening the
  solver's collision model.
- Added backend reason, page counts, viewport culls, palette backfills,
  conservative coverage, tile-reference, and fullscreen-bound diagnostics.
- Expanded the deterministic Lua 5.1 suite to 50 tests, including 128-slot
  fairness, both palette banks, displaced offscreen electric bounds, linear
  expiry, backend cost selection, shader resource invariants, path identity,
  case-insensitive automatic loops, long-path clamping, and atomic rejection.
- Changed Lua files pass Cod3x/OpenMW LuaLS with zero diagnostics. Static shader
  review verifies uniform budgets and read/write separation; a final live
  OpenMW 0.51 compile and visual/performance smoke test is still required.
- Removed comments from the outer OMWFX declaration language after the first
  live alpha.12 run showed that OpenMW 0.51 correctly rejects GLSL `//`
  comments outside fragment blocks. The regression suite now checks this
  parser boundary before deployment.

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.12` |
| Public API | `1.9` |
| Private render protocol | `5` |
| Shader ABI | `7` |
| Verlet module | `1.2.0` |

## 0.1.0-alpha.10 - bounded Verlet contact stabilization

### For mod authors

- Advanced the public API to `1.8` and the standalone Verlet module to
  `1.2.0`.
- Added opt-in `collisionContactCacheSteps = 0..8` for slide contacts. One
  normalized plane per movable point is retained for the configured number of
  fixed steps and reapplied after every link-constraint iteration.
- Cached projections use the existing zero-restitution slide response and do
  not call the collision callback, so collision-test and OpenMW world-query
  budgets are unchanged.
- The collision fixture enables a two-step cache while retaining its one pass
  and 15 particle tests per fixed step.
- The fixture now seeds every build on its already sphere-swept straight chord
  instead of a downward slack curve that could begin inside rising terrain or
  clutter. Its longer rest length settles during subsequent tested steps.
- Particle normals, like anchor normals, are oriented toward the cast origin
  so two-sided triangle winding cannot select the wrong safe half-space.
- Increased the fixture from 6 to 20 local constraint iterations so contact
  corrections propagate across the 16-link chain without additional casts.

### Safety, diagnostics, and testing

- Cached contacts expire by simulation step and are cleared by reset,
  teleport, pin/unpin, and inverse-mass changes. They are included in solver
  rollback checkpoints.
- Added last-update, cumulative, maximum-distance, and active-contact
  diagnostics for cached projections.
- Added deterministic coverage for constraint re-entry, cache expiry, strict
  option validation, and unchanged collision callback counts.
- A preliminary 2026-08-24 OpenMW repeat after the safe-chord, normal-orientation,
  constraint-iteration, and contact-cache changes stayed outside most tested
  objects and terrain, a large improvement over the immediate-clipping load.
  The full lifecycle matrix and same-lifecycle diagnostic capture remain
  pending.
- Documented that this is short-lived local plane stabilization, not a general
  overlap/depenetration query, multi-plane manifold, link collision, or rope
  wrapping.

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.10` |
| Public API | `1.8` |
| Private render protocol | `5` |
| Shader ABI | `6` |

## 0.1.0-alpha.9 - bounded Verlet contact response

### For mod authors

- Advanced the public API to `1.7` and the standalone Verlet module to
  `1.1.0`.
- Added opt-in `collisionResponse = "slide"` contact handling. It normalizes
  a valid surface normal, preserves tangential and separating motion, removes
  inward normal motion, and introduces no restitution.
- Added `maxCollisionTestsPerStep` for a fresh budget on every consumed fixed
  step. The original `maxCollisionTests` remains an outer-`update()` budget;
  the two options are mutually exclusive.
- Preserved the complete module 1.0 default projection response for callers
  that omit `collisionResponse` or select `"project"` explicitly.
- Added an optional visual-only PLAYER/GLOBAL collision fixture. It sphere
  sweeps one 16-segment rope against `World + Door + HeightMap`, publishes only
  validated point samples through a fixed GLOBAL adapter, and includes a
  bounded OpenMW 0.51 `hitPos` probe. Paired live point/sphere casts on an
  interior floor and a clean vertical wall verified that `hitPos` is the
  surface contact, so the fixture adds its `1.5` radius plus `0.35` skin along
  the normalized hit normal.

### Diagnostics and testing

- Added bounded last-update and cumulative diagnostics for applied collision
  hits, missing and invalid normals, callback exceptions, malformed
  corrections, budget-exhausted fixed steps, and maximum projection distance.
- Failed solver updates continue to restore particle state and scheduling
  cursors while retaining bounded diagnostics for callback work already
  attempted.
- Expanded the 30-test deterministic Lua 5.1 suite to cover sliding response,
  projection compatibility, both budget scopes, full 15-particle MVP
  coverage, reduced temporal coverage, inactive particles, rollback, exact
  event validation, point-to-segment conversion, mocked world queries,
  provider recovery, coalescing, rate limiting, pause, TTL, and lease policy.
- Kept private render protocol `5` and Shader ABI `6` unchanged.

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.9` |
| Public API | `1.7` |
| Private render protocol | `5` |
| Shader ABI | `6` |

## 0.1.0-alpha.8 - visual Verlet chains

### For mod authors

- Added the opt-in engine-independent
  `scripts.beamfx.shared.verlet` module for bounded visual ropes, tethers,
  cables, whips, and flexible BeamFX paths.
- Added fixed-step position Verlet, deterministic slack initialization, pinned
  targets, inverse-mass link constraints, velocity deltas, reset/teleport
  operations, interpolated samples, injected bounded collision projection, and
  defensive diagnostics.
- Added connected segment export with cumulative longitudinal offsets, shared
  automatic loop lengths, stable explicit seeds, and BeamFX appearance-default
  copying.
- Added an optional collision-free in-game tether fixture and complete module
  documentation. The public API advances to `1.6` and advertises module version
  `1.0.0` through capabilities.

### Framework behavior

- Made explicit `producer:remove()` immediately remove a finishing generation,
  matching the documented terminal-control contract.
- Corrected `renderedSegments` to count only geometry successfully uploaded by
  healthy shader lanes. `culledByCapacity` now remains scheduler-specific and
  the renderer reports palette exclusions separately as `culledByPalette`.
- Added deterministic Lua 5.1 solver, exporter, fake-producer, and broker
  regression tests using OpenMW 0.51's shipped Lua runtime.
- Kept private render protocol `5` and Shader ABI `6` unchanged.

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.8` |
| Public API | `1.6` |
| Private render protocol | `5` |
| Shader ABI | `6` |

## 0.1.0-alpha.7 - bounded electric rendering

### For mod authors

- Kept the public API and private render protocol unchanged.
- Preserved the shared deterministic 64-segment scheduler and all logical
  producer state.

### Renderer

- Split `electric` segments into an independently enabled, direct
  full-resolution shader lane so ordinary BeamFX styles retain their existing
  path and Electric work runs only while selected arcs exist.
- Added conservative CPU-projected bounds for every selected electric segment
  plus one union bound for immediate empty-screen rejection.
- Reduced renderer-side Lua work by reusing projected endpoints and scalar
  buffers, calculating viewport priority only above visual capacity, packing
  complete bounds into one shader value, and skipping unused plasma state.
- Corrected view-ray depth reconstruction for reverse-Z and oblique camera
  rays so electric occlusion remains stable against terrain, objects, and sky.
- Advanced the Shader ABI to `6` with `beamfx_core_v6.omwfx` and
  `beamfx_electric_v6.omwfx`.

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.7` |
| Public API | `1.5` |
| Private render protocol | `5` |
| Shader ABI | `6` |

## 0.1.0-alpha.6 — optional dense plasma

### For mod authors

- Added the plasma-only `plasmaNoise` boolean. The default `false` preserves
  the existing separated particle motes; `true` switches the segment to a
  dense, flowing granular field.
- Dense plasma reuses the segment's colors, radius, opacity, intensity,
  `styleScale`, and `plasmaFlowSpeed`. Smaller style scales create more tightly
  spaced grains, with an effective spacing floor of `6`.
- The dense treatment uses rounded, jittered grains over a dim outer-color
  carrier, avoiding oversized bright plates and empty black gaps. Bright
  grains blend toward `coreColor` across the volume rather than forming a
  narrow neon spine. Connected paths use cumulative distance so the pattern
  does not restart at every bend.
- Added the toggle to the interactive gallery, generated Lua recipes,
  capability discovery, and the copyable consumer adapter.

### Framework behavior

- Advanced the public API to `1.5`, private render protocol to `5`, and Shader
  ABI to `5`.
- Added one compact per-segment dense-mode/path-distance upload. It does not
  consume an appearance palette or reduce the 64-segment and 16-palette
  limits.
- Dense mode uses a fixed procedural three-dimensional noise field instead of
  increasing the number of analytic particle-sphere candidates.

### Version tracks

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.6` |
| Public API | `1.5` |
| Private render protocol | `5` |
| Shader ABI | `5` |

## 0.1.0-alpha.5 — controllable plasma flow

### For mod authors

- Added per-segment `plasmaFlowSpeed` for the `plasma` style. It defaults to
  `90` world units per simulation second, accepts `-1000..1000`, uses `0` to
  freeze the particle flow, and uses negative values to reverse it.
- Added plasma flow speed to the interactive visual gallery and its generated
  concise and expanded Lua recipes.
- The capabilities snapshot now advertises the field's style, default, and
  range through `plasmaFlowSpeed` and `features.segmentPlasmaFlowSpeed`.

### Framework behavior

- Advanced the public API to `1.4`, private render protocol to `4`, and Shader
  ABI to `4`.
- Added one compact per-segment flow-speed upload. It does not consume an
  appearance palette or reduce the 64-segment and 16-palette limits.
- Existing plasma effects retain their original speed through the default
  value of `90`.

### Version tracks

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.5` |
| Public API | `1.4` |
| Private render protocol | `4` |
| Shader ABI | `4` |

## 0.1.0-alpha.4 — friendly authoring API

### For mod authors

- Added public API `1.3` without changing private protocol `3` or Shader ABI
  `3`.
- Added `producer:emit(spec)` for one-shot effects. It accepts `cell` or
  `spaceKey`, `from`/`to` or a `points` path, generates an opaque
  collision-safe beam ID, and supplies a `0.25`-second transient lifecycle
  with a `0.10`-second fade by default.
- Added `producer:upsertPath(localBeamId, spec)` for persistent or explicitly
  timed connected paths. It builds each segment and computes cumulative
  longitudinal `pathOffset` values automatically.
- Added the `frost`, `fire`, `lightning`, `laser`, `fishing_line`, and
  `energy_blade` appearance presets. Presets expand to existing segment
  controls and may be overridden field by field; they do not add shader
  styles.
- Added a convenient `color = { r, g, b }` input that derives matching outer,
  core, and base colors. Explicit `outerColor`, `coreColor`, and `baseColor`
  retain final precedence.
- Added beam-level `segmentDefaults` for full `upsert` calls. Individual
  segment values override the shared defaults.
- Added an optional third error return containing `path`, stable `reason`, and
  a readable `message`. Existing consumers that read only `result, err`
  remain compatible.
- Added a copyable ordinary-Lua consumer adapter with lazy registration,
  epoch recovery, bounded retries, rate-limited warnings, reconstruction,
  cleanup, and an API 1.2 fallback for one-shot emission.
- Added an optional interactive visual gallery that previews styles, presets,
  radius, intensity, fades, taper, longitudinal modes, and filament pixel
  width while showing or printing the corresponding Lua values.
- The visual gallery now claims interactive UI focus without pausing its
  preview, supports a draggable on-screen-clamped header, adapts to resolution
  and GUI-scale changes, and keeps wrapped recipe output inside a bounded
  read-only field. F7 repositions the preview even while the panel is hidden.
  F8, Escape, and Hide release the panel and cursor without clearing or
  resetting the world preview; a separate Clear/Preview control owns that
  lifecycle.

### Framework behavior

- All friendly authoring inputs expand at the producer-facade boundary.
  Broker storage, private packets, the renderer, and the shader continue to
  receive only the same canonical API 1.2 segment representation.
- A raw Cell accepted by a convenience call is converted immediately and is
  never retained in broker state or sent through the render protocol.
- The producer facade now exposes eleven bound methods: the original nine plus
  `emit` and `upsertPath`.

### Licensing

- Corrected the BeamFX license declaration from MIT to GPL-3.0-or-later to
  match OpenMW's licensing requirements.

### Version tracks

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.4` |
| Public API | `1.3` |
| Private render protocol | `3` |
| Shader ABI | `3` |

## 0.1.0-alpha.3 — expressive segment controls

### For mod authors

- Added public API `1.2`.
- Added independent `startRadius` and `endRadius` taper while retaining
  `radius` as a backward-compatible fallback; exact zero is available for a
  pointed endpoint.
- Lowered the `filament` world-radius minimum to `0.10` and added an optional
  filament-only `minPixelWidth` screen-space readability floor.
- Added `baseColor` and `baseOpacity` for dark or non-emissive visual lines
  beneath the existing glow.
- Added world-unit `startFadeLength` and `endFadeLength`, soft opaque-depth
  intersection through `depthSoftness`, and adjustable scene fog response
  through `fogInfluence`.
- Added `solid`, `travel`, `pulse`, and `dash` longitudinal modes, including
  cumulative `pathOffset` support for continuous patterns across connected
  segments.
- Defined animation-anchor behavior: `upsert` restarts longitudinal animation;
  `replaceSegments`, `appendSegments`, `renew`, and `finish` preserve its phase.
- Expanded the usage guide with copy-paste recipes for taper, fine filaments,
  dark fishing line or wire, endpoint fades, soft depth, fog, and connected
  patterns.
- Reaffirmed that every feature is visual only. Producer Lua remains
  responsible for raycasts, hit tests, targeting, and damage.

### Framework behavior

- Advanced the private render protocol and event namespace to version `3`.
- Added broker-stamped `animationStartedAt` to canonical full snapshots.
- Advanced the shader ABI to `3` and versioned its resource as
  `beamfx_core_v3`.
- Added the ABI 3 feature-state, base/shape, and longitudinal uniform arrays
  while retaining the 64-segment and 16-profile physical limits.
- Expanded the 16 profiles from appearance-only palettes to combined
  appearance/feature profiles. Compatible overflow remains deterministic;
  approximation never changes a discrete longitudinal mode or opt-in feature
  class.
- Kept ribbons, swept surfaces, and motion-history geometry outside the BeamFX
  segment compositor. They remain candidates for a separate future renderer.

### Version tracks

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.3` |
| Public API | `1.2` |
| Private render protocol | `3` |
| Shader ABI | `3` |

## 0.1.0-alpha.2 — join-safe connected lines

### For mod authors

- Added public API `1.1` and the built-in `filament` style for thin connected
  curves, tethers, lines, and threads.
- Made `filament` and `trail` steady rather than independently flickering.
- Made overlapping `filament` and `trail` segments use max composition,
  preventing additive bright dots at connected round-cap joints.
- Added derivative-aware outer coverage and a radius-aware core AA floor for
  thin filament lines.
- Documented controlled curves as connected straight segments and disclosed
  the shared non-additive crossing behavior.

### Framework behavior

- Advanced the private render protocol and event namespace to version `2`.
- Advanced the shader ABI to `2` and versioned its resource as
  `beamfx_core_v2`.
- Preserved every positive Shader ABI 1 packed metadata value and full
  eight-bit opacity precision by encoding extended style IDs in the negative
  exact-integer range.
- Kept `smooth`, `electric`, and `plasma` composition additive.

### Version tracks

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.2` |
| Public API | `1.1` |
| Private render protocol | `2` |
| Shader ABI | `2` |

## 0.1.0-alpha.1 — initial alpha release

This version was prepared and locally verified as the initial alpha release.

### For mod authors

- Added the public global-script interface `I.BeamFX`, API `1.0`.
- Added producer registration through a bound nine-method facade:
  `upsert`, `replaceSegments`, `appendSegments`, `renew`, `finish`, `remove`,
  `clear`, `release`, and `stats`.
- Added transient and truly persistent visual lifecycles.
- Added optional visual-only leases and bounded rolling geometry.
- Added the built-in `smooth`, `electric`, `plasma`, and `trail` styles.
- Added atomic schema validation with stable error codes.
- Added canonical space keys and same-space viewer routing.
- Added provider epochs, producer and beam generations, revisions, stale
  facade rejection, and explicit reconstruction after reset.
- Added public capability and diagnostic snapshots.
- Added a task-oriented usage guide and a complete API reference.

### Framework behavior

- Added one shared global broker, one player renderer, and one depth-aware
  postprocessing compositor.
- Added deterministic producer-fair scheduling for the 64 physical segment
  slots.
- Added deterministic nearest-appearance approximation when more than
  16 palettes compete.
- Added same-frame mutation coalescing and latest-revision delivery.
- Added targeted viewer synchronization and bounded renderer tombstones.
- Added duplicate-provider and duplicate-renderer singleton protection using
  `onInterfaceOverride`; compatible duplicates remain inert.
- Added bounded quotas for producer IDs, registrations, beams, retained
  geometry, packet history, and renderer state.
- Added fail-open visual behavior: a missing provider or renderer does not
  own or interrupt producer gameplay.

### Version tracks

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.1` |
| Public API | `1.0` |
| Private render protocol | `1` |
| Shader ABI | `1` |

### Known alpha limitations

- Only the `same_space` audience mode is public in API 1.
- Physical output is limited to 64 segments and 16 palettes per frame.
- BeamFX state is intentionally ephemeral; producer mods must reconstruct
  authoritative persistent visuals after load, new game, or provider reset.
- Postprocessing availability is controlled by the local OpenMW
  installation and configuration.
