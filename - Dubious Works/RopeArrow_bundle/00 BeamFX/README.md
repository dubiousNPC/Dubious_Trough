# BeamFX

BeamFX lets OpenMW Lua mods draw animated, depth-aware beams without each mod
shipping its own postprocessing shader or renderer.

A mod that asks BeamFX to draw something is called a **producer**. BeamFX
combines the beams from every producer into one shared compositor, keeps their
IDs and state separate, and divides limited render capacity fairly.

BeamFX is visual only. It does not perform collision, raycasting, damage,
target selection, spell cancellation, projectile cleanup, sounds, meshes, or
saved gameplay. If BeamFX is missing or temporarily unavailable, a well-made
producer should lose only its beam visuals.

> **Alpha status:** this is package `0.1.0-alpha.14`, public API `1.12`.
> BeamFX is free software licensed under GPL-3.0-or-later.

## Start here

### I am installing a mod that requires BeamFX

Follow [Install](#install), enable `beamfx.omwscripts`, and restart OpenMW.
The mod using BeamFX should handle everything else.

### I am adding BeamFX support to my mod

Start with [the friendly usage guide](docs/USAGE.md). It includes:

- a copy-paste quick-start example;
- a one-call `emit` helper and friendly appearance presets;
- connected-path generation with automatic pattern offsets;
- opt-in Verlet ropes, tethers, cables, and flexible paths;
- transient, continuous, persistent, and rolling-trail recipes;
- tapering, thin filaments, non-emissive lines, soft intersections, and fog;
- solid, traveling, pulsing, and dashed patterns;
- producer registration and provider-reset recovery;
- space changes, cleanup, errors, and troubleshooting.

Use [the API reference](docs/API.md) when you need every field, return value,
quota, and stable error code.

## Requirements

- OpenMW `0.51` or newer.
- Lua postprocessing enabled.
- BeamFX installed as its own OpenMW data root.

## Install

1. Extract BeamFX so `beamfx.omwscripts` is directly inside the selected
   `BeamFX` directory, not inside an extra nested folder.
2. Add that directory as a data root in `openmw.cfg`.
3. Add `content=beamfx.omwscripts` to `openmw.cfg`.
4. Enable postprocessing.
5. Restart OpenMW completely.

Recommended ordering:

```text
data=<BeamFX directory>
data=<mod that uses BeamFX>

content=beamfx.omwscripts
content=<consumer mod manifest>
```

This order is recommended for clarity, not a substitute for lazy API
acquisition. The BeamFX data root must remain available so the renderer can
load `shaders/beamfx_core_v10.omwfx`, `shaders/beamfx_electric_v10.omwfx` and
the core lane's image in `textures/beamfx/`.

In OpenMW `0.51`, enable postprocessing through
**Launcher → Settings → Visuals → Post Processing** or
**Options → Video → Post Processing** in game. The equivalent `settings.cfg`
entry is:

```ini
[Post Processing]
enabled = true
```

Do not add either BeamFX shader to the F2 postprocessing chain. BeamFX loads
and controls both resources dynamically.

Install only one copy of BeamFX. Compatible duplicates remain inert as a
safety measure, but duplicates are not a supported deployment model.

## What BeamFX provides

BeamFX exposes one public global-script interface:

```lua
local I = require("openmw.interfaces")
local BeamFX = I.BeamFX
```

The public API is available only to **global scripts**. Player, local, or
custom scripts should send a namespaced serializable event to their own global
adapter. That adapter checks current game state and calls BeamFX.

After registering a producer, a complete one-shot effect can be as small as:

```lua
local beamId, err, detail = producer:emit({
    cell = player.cell,
    from = startPos,
    to = endPos,
    preset = "frost",
    radius = 6,
    duration = 0.25,
})
```

`emit` converts the Cell to a space key immediately, creates a collision-safe
opaque ID, builds the segment or connected path, and supplies a transient
lifecycle and fade. Most one-shot effects do not need to retain `beamId`.

The [Verlet tether example](examples/verlet_tether) demonstrates registration,
provider and space changes, and republishing visuals with ordinary OpenMW Lua.

The two framework interfaces are:

```text
BeamFX          public global producer API
BeamFXRenderer  local player renderer diagnostics
```

Only BeamFX owns the shader and renderer. Producer mods submit neutral
geometry and appearance settings; they never receive shader handles or inject
GLSL.

Lua remains responsible for gameplay. For example, a lightning spell may ask
BeamFX to draw a jagged beam while the spell's own Lua performs the raycast,
chooses targets, and applies damage. The rendered shape is never a hitbox.

## Built-in visual styles

| Style | Good starting use |
|---|---|
| `smooth` | lasers, energy links, clean magic rays |
| `electric` | lightning, unstable energy, blaster effects |
| `plasma` | bright flowing energy and origin glows |
| `trail` | join-safe fading movement trails and rolling histories |
| `filament` | thin connected curves, tethers, lines, and threads |

Colors use RGB tables such as `{ 0.08, 0.45, 1.0 }`. The usage guide includes
safe starter values for radius, intensity, core size, and animation scale.

BeamFX also provides six curated appearance presets:

```text
frost  fire  lightning  laser  fishing_line  energy_blade
```

Presets configure the existing styles and fields; they are not new shader
types. Any preset value can be overridden. A single `color = { r, g, b }`
derives a matching core and base, while explicit `outerColor`, `coreColor`,
and `baseColor` still win.

`trail` and `filament` are steady rather than flickering. Their overlapping
segments use max composition, so connected round caps do not produce bright
dots at every joint. The other styles retain additive composition.

The canonical segment controls introduced in API 1.2 let each segment:

- taper independently at its start and end;
- keep a thin filament readable with an optional pixel-width floor;
- add a dark or non-emissive base beneath its glow;
- fade along its physical start and end;
- soften intersections with scene depth and respond to fog;
- display a solid, traveling, pulsing, or dashed longitudinal pattern;
- carry a repeating rope image on a solid opaque filament (`surface`, API
  1.11; mapped onto the rope's round surface since 1.12);
- be lit by a fixed round light or by OpenMW's ambient light plus the sun or
  moon (`shading`, API 1.12; point lights such as lamps and torches are not
  included).

Connected pattern segments can share one continuous pattern by assigning each
segment a cumulative `longitudinal.pathOffset`. Copy-paste examples are in
[the usage guide](docs/USAGE.md#6-common-recipes).

`producer:upsertPath(...)` computes those offsets automatically from
two or more points. `segmentDefaults` applies shared appearance once while
individual segments remain free to override it.

API 1.10 also provides an engine-independent position-Verlet chain at
`scripts.beamfx.shared.verlet`. It produces connected BeamFX segments for
visual ropes, tethers, cables, and flexible beam paths while the consumer keeps
ownership of anchors, forces, collision policy, persistence, and gameplay. Its
optional collision seam supports the original positional projection response
and an opt-in zero-restitution sliding response, with either an outer-update or
explicit per-fixed-step query budget.
It can also retain recent verified contact planes briefly and reapply them
between link iterations without increasing world-query cost.
An opt-in directed link-collision callback can test the spans between particles
and project one movable endpoint, closing the thin-obstacle gap without adding
world dependencies to the solver.
Per-link rest lengths can be read and atomically replaced, allowing a consumer
to model conserved material flow through its own guide or wrap topology without
giving the generic solver world-query or gameplay responsibilities.
See [Verlet chains](docs/VERLET.md).

Plasma particle travel is controlled by `plasmaFlowSpeed`. Its default is `90`
world units per simulation second; `0` freezes the flow and negative values
reverse it without changing the beam's geometry.

Set `plasmaNoise = true` on a plasma segment to replace the separated motes
with a dense, fine-grained flowing field over a faint outer-color carrier.
Bright grains blend toward `coreColor` throughout the volume instead of
forming a separate core-colored centerline. The default `false` preserves the
original sparse-particle appearance.
`styleScale` controls grain spacing, and `plasmaFlowSpeed` moves the field
along the beam. `upsertPath` keeps that field continuous through connected
segments automatically.

## Capacity and fairness

The compositor can display up to:

```text
64 segments
16 distinct appearance/feature profiles per shader lane
```

Accepted logical state is bounded separately and may exceed those physical
limits. When many producers compete for the 64 visible slots, BeamFX uses a
deterministic fair scheduler. At the maximum supported producer count, every
eligible producer has at least one segment selected within two frames.
Palette admission happens afterward; incompatible profiles can prevent a
selected producer from becoming visible indefinitely.

Electric segments use a separate renderer that is enabled only while an
electric segment is selected. Lua uploads conservative per-segment radii and
a camera-relative world AABB. The shader rebases these bounds to the render
eye, rejects rays outside them, and renders directly into the full-resolution
scene with depth-aware occlusion. Other styles remain full resolution, and the
logical state and fair 64-segment selection contract are unchanged.

## Missing-provider behavior

Producer mods should:

- check that `I.BeamFX` exists and `apiMajor == 1`;
- acquire a producer lazily and retry at a low, bounded rate;
- cache `providerEpoch()` with the returned producer handle;
- reacquire and reconstruct visuals after an epoch change,
  `stale_producer`, or `provider_reset`;
- rate-limit warnings;
- continue gameplay while visuals are unavailable.

`producer_id_in_use` means two live scripts are claiming the same producer ID.
Treat that as a real configuration or ownership error; never adopt another
script's producer.

## Troubleshooting

### No beams are visible

1. Confirm OpenMW is `0.51` or newer.
2. Confirm the BeamFX directory is an active data root.
3. Confirm `beamfx.omwscripts` is enabled.
4. Confirm postprocessing is enabled:

   ```ini
   [Post Processing]
   enabled = true
   ```

5. Check the OpenMW log for `Beam shader loaded`.
6. Check the producer's registration or validation error.
7. Confirm the producer supplied a current, valid `spaceKey`.

The step-by-step diagnosis section in
[USAGE.md](docs/USAGE.md#16-troubleshooting) covers these cases in more
detail.

### Duplicate provider or renderer warning

Remove duplicate BeamFX installations. Only the first compatible copy becomes
the active provider and renderer.

### A beam appears in the wrong place or disappears after travel

BeamFX v1 renders only in the beam's current space. The producer must
derive `spaceKey` in global context and, on a space transition, remove the old
beam generation and publish a new generation in the new space. Do not send a
raw Cell through an event.

### Postprocessing or the shader becomes unavailable

Valid broker mutations and producer ownership remain intact. The renderer
retries recoverable initialization with backoff and resynchronizes retained
visual state after recovery. Gameplay must remain independent.

## Version tracks

| Track | Version |
|---|---|
| Package | `0.1.0-alpha.14` |
| Public API | `1.12` |
| Private render protocol | `7` |
| Shader ABI | `10` |

These tracks change independently. A public API-major change is the signal for
producer compatibility; private protocol and shader-ABI details are owned by
BeamFX.

## Development

BeamFX keeps its own source, examples and tests. Consumer mods such as
Rope Arrow live in separate repositories. Run checks from this root using
[tests/README.md](tests/README.md); edit shaders through
[the source workflow](shaders/src/README.md). The
[documentation index](docs/README.md) distinguishes current guides from
historical evidence. Only the manifest, `scripts/beamfx/`, and the two
current ABI 10 shader files and `textures/beamfx/` are needed for this runtime
package.

## Documentation

- [Usage guide](docs/USAGE.md) — learn by building effects.
- [API reference](docs/API.md) — exact contracts and schemas.
- [Verlet chains](docs/VERLET.md) — animated visual ropes and tethers.
- [Verlet tether fixture](examples/verlet_tether) — opt-in in-game smoke test.
- [Verlet collision fixture](examples/verlet_collision) — opt-in PLAYER/GLOBAL
  static-world collision probe.
- [Changelog](CHANGELOG.md) — public package history.

## License

BeamFX is licensed under the [GNU General Public License](LICENSE), version 3
or (at your option) any later version (`GPL-3.0-or-later`).

Copyright (C) 2026 slowchu.
