# BeamFX

BeamFX lets OpenMW Lua mods draw animated, depth-aware beams without each mod
shipping its own postprocessing shader or renderer.

A mod that asks BeamFX to draw something is called a **producer**. BeamFX
combines the beams from every producer into one shared compositor, keeps their
IDs and state separate, and divides limited render capacity fairly.

BeamFX handles visuals. The mod requesting a beam handles world queries,
damage, targeting, sounds and saved gameplay. If BeamFX is missing or
temporarily unavailable, a well-made producer should lose only its beam visuals.

> **Alpha.15** ships as `0.1.0-alpha.15` with public API `1.13`.
> BeamFX is free software licensed under GPL-3.0-or-later.

## What's new in Alpha.15

- Draw [textured, lit ropes](docs/USAGE.md#textured-rope) with continuous
  fiber patterns and smoother joints between compatible opaque filaments.
- Route a rope through a [sliding guide](docs/VERLET.md#advanced-ropes), adjust
  link lengths or check for contact between particles. Existing mods keep the
  same lightweight solver until they opt in.
- Moving paths keep the 128-segment tiled renderer, incremental uploads and
  batched geometry updates. All styles still share one full-resolution
  composition pass.

Upgrading from Alpha.12 or Alpha.13? Select the new BeamFX directory in place
of the old one and disable any separate Advanced Ropes preview. This package
contains the complete mod. Keep one `beamfx.omwscripts` entry enabled.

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
load `shaders/beamfx_tiled_v11.omwfx`. Keep the included
`textures/beamfx/rope_fiber.dds` with the mod for textured ropes.
The v6 core and electric resources provide an automatic 64-segment fallback
if the tiled shader cannot load.

In OpenMW `0.51`, enable postprocessing through
**Launcher → Settings → Visuals → Post Processing** or
**Options → Video → Post Processing** in game. The equivalent `settings.cfg`
entry is:

```ini
[Post Processing]
enabled = true
```

Do not add any BeamFX shader to the F2 postprocessing chain. BeamFX loads and
controls the ABI 11 tiled resource and both ABI 6 fallback resources
dynamically.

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

The [tether example](examples/verlet_tether) shows how to register lazily,
handle provider resets, republish points and remove the beam.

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
- display a solid, traveling, pulsing, or dashed longitudinal pattern.

Connected pattern segments can share one continuous pattern by assigning each
segment a cumulative `longitudinal.pathOffset`. Copy-paste examples are in
[the usage guide](docs/USAGE.md#6-common-recipes).

`producer:upsertPath(...)` computes those offsets automatically from
two or more points. `segmentDefaults` applies shared appearance once while
individual segments remain free to override it.

The [rope material](docs/API.md#rope-surface-and-lighting) applies to a
solid, opaque, constant-radius filament with zero emission and no endpoint
fades. Texture and lighting work independently. Lighting can follow the
scene's ambient light and sun or moon, or use a fixed round highlight.

BeamFX provides an engine-independent position-Verlet chain at
`scripts.beamfx.shared.verlet`. It produces connected BeamFX segments for
visual ropes, tethers, cables, and flexible beam paths while the consumer keeps
ownership of anchors, forces, collision policy, persistence, and gameplay. Its
optional collision seam supports the original positional projection response
and an opt-in zero-restitution sliding response, with either an outer-update or
explicit per-fixed-step query budget.
It can also retain recent verified contact planes briefly and reapply them
between link iterations without increasing world-query cost.
Path-authored beams can use `producer:replacePathPoints(...)` to publish a
fixed-topology chain without restamping its appearance or animation identity.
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
128 segments (two 64-record pages)
up to 32 appearance/feature profiles (16 per page)
```

Accepted logical state is bounded separately and may exceed those physical
limits. When many producers compete for the 128 visible slots, BeamFX uses a
deterministic fair scheduler. The tiled backend can give every one of the 128
supported producers a first selection opportunity in one frame. A segment can
still fail closed afterward if more than 32 mutually incompatible feature
classes cannot fit the two page-local palettes.

The tiled renderer stages two independent 64-record pages, builds a compact
16-by-16-pixel tile mask, and evaluates only the records whose complete visual
envelopes can reach each tile. Conservative CPU bounds include electric
displacement and fail open around the near plane, so an arc is not dropped just
because both endpoints are offscreen. All styles still compose once at full
resolution with the existing depth-aware behavior.

The ABI 11 tiled renderer skips unchanged data and groups records into
16-segment chunks. If the rope image is missing or invalid, the renderer can
still draw the underlying filament and its lighting. If the tiled shader
fails to load, BeamFX falls back to the ABI 6 core and electric pair. That
backend handles 64 visible segments and draws ordinary untextured, unlit
filaments without the new joint treatment.

A moving beam only needs fresh data for the chunks it changes. This reduces
uniform-array uploads on stock OpenMW 0.51. See
[OpenMW issue 9339](https://gitlab.com/OpenMW/openmw/-/work_items/9339)
for the engine-side cost.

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
| Package | `0.1.0-alpha.15` |
| Public API | `1.13` |
| Private render protocol | `8` |
| Shader ABI | `11` |

These tracks change independently. A public API-major change is the signal for
producer compatibility; private protocol and shader-ABI details are owned by
BeamFX.

## Documentation

- [Usage guide](docs/USAGE.md) — learn by building effects.
- [API reference](docs/API.md) — exact contracts and schemas.
- [Verlet chains](docs/VERLET.md) — animated visual ropes and tethers.
- [Test guide](tests/README.md) — run the standalone Lua checks.
- [Verlet tether fixture](examples/verlet_tether) — opt-in in-game smoke test.
- [Verlet collision fixture](examples/verlet_collision) — opt-in PLAYER/GLOBAL
  static-world collision probe.
- [Changelog](CHANGELOG.md) — public package history.

## Credits and license

Alpha.15 adapts rope physics, filament rendering, the rope texture and
selected BeamFX maintenance and recovery changes from
`BeamFX_alpha.14_contact-path_2026-12-11.zip`. The advanced solver includes
the three contact-path optimizations supplied with that archive.

BeamFX is licensed under the [GNU General Public License](LICENSE), version 3
or (at your option) any later version (`GPL-3.0-or-later`).

Copyright (C) 2026 slowchu.
