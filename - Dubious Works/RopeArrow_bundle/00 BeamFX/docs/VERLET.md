# Verlet chains

BeamFX API 1.13 includes two pure Lua position-Verlet solvers for animated
ropes, cables, tethers, whips and flexible beam paths. Most consumers can
use the lightweight default solver (module 1.2.0).

```lua
local verlet = require("scripts.beamfx.shared.verlet")
```

Use the [advanced solver](#advanced-ropes) when the effect needs sliding
guides, adjustable link lengths or contacts between particles. It loads
only when requested. Either solver can drive a
[textured or lit filament](USAGE.md#textured-rope).

The consumer owns the solver, anchors, world queries, collision policy and
saved state. BeamFX renders the published visual. The examples assume a
registered global `producer` and a valid `spaceKey`.

## Construct and publish a tether

```lua
local chain, err = verlet.newChain({
    startPos = startPos,
    endPos = endPos,
    segmentCount = 12,
    slack = 1.08,
    fixedStep = 1 / 60,
    maxSubsteps = 4,
    constraintIterations = 6,
    acceleration = { x = 0, y = 0, z = -300 },
    drag = 1.5,
})
if chain == nil then
    return nil, err
end

assert(chain:pin(1, startPos))
assert(chain:pin(chain:pointCount(), endPos))

local segmentDefaults = {
    preset = "fishing_line",
    radius = 0.8,
}

local points = assert(chain:points())
assert(producer:upsertPath("visual_tether", {
    spaceKey = spaceKey,
    lifecycle = { mode = "persistent" },
    maxSegments = chain:segmentCount(),
    points = points,
    segmentDefaults = segmentDefaults,
}))
```

On later simulation updates, queue both anchor samples, advance the fixed-step
solver, and replace only the geometry:

```lua
assert(chain:setPinTarget(1, nextStartPos))
assert(chain:setPinTarget(chain:pointCount(), nextEndPos))

local result, stepErr = chain:update(dt)
if result == nil then
    -- Withhold the visual or rebuild from authoritative anchors.
    return nil, stepErr
end

local replacement = assert(chain:samplePoints(nil, {
    [1] = nextStartPos,
    [chain:pointCount()] = nextEndPos,
}))
assert(producer:replacePathPoints("visual_tether", replacement))
```

Use `replacePathPoints` for a chain whose point count stays fixed. It updates
endpoints and cumulative path offsets while
preserving segment seeds, appearance, lifecycle configuration, and animation
identity. A configured persistent-lease deadline is renewed. An automatically
derived travel-loop length follows the new total path length;
an explicitly authored loop length remains unchanged. The update is atomic and
rejects a different point count.

Use `chain:segments()` with `producer:replaceSegments()` when topology or
per-link appearance must change, or as a compatibility path for BeamFX before
API 1.9. The exporter supplies stable per-link seeds and cumulative path
offsets, but full replacement must revalidate and restamp every segment.

## Constructor

`verlet.newChain(spec)` accepts these fields and rejects unknown ones:

| Field | Meaning |
|---|---|
| `startPos`, `endPos` | Required finite plain `{ x, y, z }` endpoints. |
| `segmentCount` | Integer `1..256`; defaults to `12`. |
| `slack` | Finite value at least `1`; defaults to `1`. |
| `totalRestLength` | Positive explicit length no shorter than the endpoint span; mutually exclusive with `slack`. |
| `initialDirection` | Finite nonzero fallback direction. Required with coincident endpoints and an explicit length. |
| `fixedStep` | Fixed solver step; defaults to `1/60`. |
| `maxSubsteps` | Per-update catch-up cap; defaults to `4`. |
| `constraintIterations` | Alternating link sweeps per step; defaults to `6`. |
| `acceleration` | Uniform world units per simulation-second squared; defaults to zero. |
| `drag` | Nonnegative per-second decay rate; defaults to zero. |
| `initialVelocity` | Optional uniform initial velocity. |
| `initialVelocities` | Optional dense per-point velocities; mutually exclusive with `initialVelocity`. |

Slack initialization is deterministic and does not use random numbers.
Acceleration perpendicular to the endpoint chord selects the sag direction;
an initial direction or deterministic world axis is the fallback.

## Chain methods

All mutators return `true` or `nil, error`. Returned points, diagnostics, and
segments are defensive copies.

| Method | Contract |
|---|---|
| `pointCount()` | Returns the fixed particle count. |
| `segmentCount()` | Returns `pointCount() - 1`. |
| `pin(index, position)` | Pins and resets current, previous, render, and target state consistently. |
| `setPinTarget(index, position)` | Queues a kinematic target without immediately changing solved geometry. |
| `unpin(index, options)` | Unpins with zero velocity by default; `{ inheritVelocity = true }` inherits the last anchor velocity. |
| `setInverseMass(index, value)` | Sets the stored nonnegative unpinned inverse mass. Pin state is unchanged. |
| `addVelocity(index, delta)` | Adds a velocity delta through the previous-position buffer. It has no effect while pinned. |
| `update(dt, options)` | Advances complete fixed steps, caps catch-up, and retains only a fractional remainder. |
| `resetState(points, options)` | Requires the existing point count and preserves configured rest lengths. Accepts `velocity` or `velocities`. |
| `teleport(offset)` | Translates current, previous, render, and pin-target buffers exactly. |
| `points()` | Returns current solved points. |
| `samplePoints(alpha, pinOverrides)` | Interpolates the last two solved states; default alpha is the accumulator fraction. |
| `segments(defaults, options)` | Exports connected BeamFX segment specifications. |
| `diagnostics()` | Returns a bounded session snapshot. |

`dt == 0` does not integrate or consume pending pin motion. A finite hitch runs
at most `maxSubsteps`; remaining complete steps are discarded and accumulated
in `droppedTime`. A malformed `dt` or update option does not advance the
solver. If an internal step ever becomes non-finite, the update restores its
last finite checkpoint and returns `solver_failure`.

Stable module errors are `invalid_spec`, `invalid_options`, `invalid_dt`,
`invalid_state`, `not_pinned`, `reentrant_update`, and `solver_failure`.
Constructor and state-shape errors use `invalid_spec`; export-default errors use
`invalid_segment_defaults`.

`diagnostics()` includes the accumulator remainder, last substep count,
cumulative dropped time, current and maximum observed constraint error,
overstretch flag and span residual, and the latest stable error code. Collision
fields report last-update and cumulative tests, applied hits, missing or invalid
normals, budget-exhausted fixed steps, callback failures and exceptions,
malformed corrections, cached-plane projections, and bounded maximum
projection distances.

| Collision diagnostic | Meaning |
|---|---|
| `collisionTests`, `totalCollisionTests` | Callback attempts in the last update and session. |
| `collisionHits`, `totalCollisionHits` | Valid corrections applied during the last update and session. |
| `lastCallbackFailures`, `callbackFailures` | All callback exceptions or malformed results in the last update and session. |
| `lastCallbackExceptions`, `callbackExceptions` | Callback exceptions only. |
| `lastMalformedCorrections`, `malformedCorrections` | Invalid corrected points, contacts, normals, or previous-buffer results. |
| `contactsWithoutNormal`, `totalContactsWithoutNormal` | Slide corrections that used the project fallback because no normal was supplied. |
| `invalidCollisionNormals`, `totalInvalidCollisionNormals` | Explicit malformed, non-finite, or zero slide normals; project mode still accepts a finite zero normal as in 1.0. |
| `collisionBudgetExhaustedSteps`, `totalCollisionBudgetExhaustedSteps` | Fixed steps whose eligible configured work was cut off by the selected budget. |
| `lastMaxCollisionProjection`, `maxCollisionProjection` | Largest applied correction distance in the last update and session, bounded to the module coordinate limit. |
| `cachedCollisionProjections`, `totalCachedCollisionProjections` | Reprojections against cached contact planes in the last update and session. These are local math operations, not callback tests. |
| `lastMaxCachedCollisionProjection`, `maxCachedCollisionProjection` | Largest cached-plane correction in the last update and session. |
| `activeCollisionContacts` | Movable points currently retaining a short-lived verified plane. |

## Interpolation and frame-current anchors

`samplePoints()` introduces the usual one-fixed-step presentation delay for
interior points. Pinned points use the latest consumed anchor and do not lag.
A caller can override pinned points in one returned sample without mutating the
simulation:

```lua
local points = assert(chain:samplePoints(nil, {
    [1] = frameCurrentStart,
    [chain:pointCount()] = frameCurrentEnd,
}))
```

The same values can be passed through segment export:

```lua
local segments = assert(chain:segments(segmentDefaults, {
    interpolated = true,
    pinOverrides = pinOverrides,
}))
```

## Optional collision projection

This section describes the default solver. The advanced module also accepts
point projection and adds the [link contact options](#advanced-contacts) below.

Collision is injected and bounded. The solver has no dependency on
`openmw.nearby` or world objects:

```lua
local result = assert(chain:update(dt, {
    projectCollision = function(index, previousPosition, predictedPosition, radius)
        -- Return nil for no contact, or a finite corrected plain point.
        -- An optional second result may be { normal = finitePlainPoint }.
        return correctedPosition, contact
    end,
    collisionPasses = 1,
    maxCollisionTestsPerStep = 15,
    collisionRadius = 0.8,
    collisionResponse = "slide",
    collisionContactCacheSteps = 2,
}))
```

Callback inputs are copies. Exceptions and malformed returns skip that
correction and increment diagnostics. Mutators called reentrantly from the
callback return `reentrant_update`. Test selection advances round-robin when
the budget is smaller than the eligible point count.

`collisionResponse` accepts `"project"` and `"slide"`; omission means
`"project"`. Project mode is exactly the module 1.0 response: it translates
the previous-position buffer by the correction delta and ignores an otherwise
valid normal for motion response. Slide mode normalizes a supplied nonzero
normal, preserves tangential and separating displacement, and removes inward
normal displacement without bounce. In slide mode, an omitted normal falls
back to project response and increments `contactsWithoutNormal`; an explicitly
zero, malformed, or non-finite normal rejects that correction.

`collisionContactCacheSteps` is an opt-in integer from `0..8`; omission means
zero and preserves the 1.1 schedule exactly. A positive value requires a
collision callback, at least one collision pass, and a
`collisionResponse` of `"slide"`. Each accepted correction with a valid normal
stores one normalized plane for that particle. On later fixed steps, the solver
projects the point back into that plane's safe half-space after every
distance-link iteration,
then expires the plane after the configured number of steps unless a new hit
refreshes it. The projection uses the same zero-restitution slide update for
the previous-position buffer. Pins, inverse-mass changes, reset, unpin, and
teleport clear affected cached contacts.

Cached planes do not call `projectCollision`, so the world-query budget is
unchanged. They are deliberately limited to one plane per point and a short
lifetime: this is local contact stabilization, not a general overlap query,
arbitrary-mesh depenetration, corner manifold, or persistent rope wrapping.

`maxCollisionTests` retains its module 1.0 meaning: one callback-attempt budget
shared by the entire outer `update()`. `maxCollisionTestsPerStep` instead starts
a fresh budget for every consumed fixed step, so one update is bounded by
`substeps * maxCollisionTestsPerStep`. The options are mutually exclusive and
all collision passes in their scope share the selected budget. Supplying both
returns `nil, "invalid_options"` without advancing state. A lower budget gives
round-robin fairness but reduces temporal coverage: the next sweep still begins
at the immediately preceding fixed-step position, not the last collision-tested
position.

Each fixed step predicts positions, alternates the configured distance-link
sweeps, optionally reapplies recent verified contact planes after each link
iteration, then runs the requested bounded final collision passes. The final
collision pass can leave a small link residual, but the cache prevents the next
step's link iterations from immediately pulling the same point back through a
recently verified surface.

Solver state, contact planes, selection cursors, and constraint-sweep direction
roll back atomically after a `solver_failure`. Callback side effects cannot be
undone;
bounded diagnostic counts for callback work already attempted are retained so
the failed update remains observable.

An OpenMW `nearby.castRay` adapter is only limited sweep collision: without a
recent verified plane it cannot reliably recover a point that starts inside
geometry or solve rope wrapping. Keep it visual-only and measure ray cost
before enabling it on several chains.

See the [collision fixture](../examples/verlet_collision) for a sample
player-local adapter that publishes through a global script.

## Advanced ropes

The advanced module (1.11.0) accepts the same chain constructor and common
methods. It accounts for contact when satisfying distance constraints, which
can change both motion and collision counters. Keep the default solver for
ordinary effects. Check the capability before importing the new module if
your mod also supports older versions.

```lua
local api = require("openmw.interfaces").BeamFX
local caps = api and api.capabilities()
if not (caps and caps.features and caps.features.advancedVerletChains) then
    return
end
local advanced = require("scripts.beamfx.shared.verlet_advanced")
local rope = assert(advanced.newChain({
    startPos = { x = 0, y = 0, z = 0 },
    endPos = { x = 24, y = 0, z = 0 },
    segmentCount = 4,
    slack = 1.1,
}))
assert(rope:pin(1, { x = 0, y = 0, z = 0 }))
assert(rope:addGuide("loop", 2, { x = 9, y = 2, z = 1 }, {
    staticFriction = 0.25,
    dynamicFriction = 0.1,
}))
local points = rope:routedPoints()
assert(producer:upsertPath("guided", {
    spaceKey = spaceKey,
    points = points,
    lifecycle = { mode = "persistent" },
    preset = "fishing_line",
}))
```

On subsequent updates, use the routed positions to include the waypoint.

```lua
assert(rope:update(dt))
local points = rope:routedPoints()
assert(producer:replacePathPoints("guided", points))
```

A guide is a fixed waypoint through which the rope can slide. Its link
index can change as rope moves through it. Each guide adds a point to the
rendered path. In the example, four physical links produce five visible
segments. Use `upsertPath` again after adding or removing guides if the
point count changes. Keep the total at or below 256 segments per beam and
allow for the renderer's shared 128-segment selection limit. The normal
`points()`, `samplePoints()` and `segments()` methods omit guide waypoints.
Recreate guides after `resetState` or `teleport`.

### Advanced methods

| Method | Behavior |
|---|---|
| `addGuide(id, linkIndex, position, options)` | Attach a unique 1–96 byte string ID to a one-based link. Up to four guides, one per link. Optional `staticFriction` ranges from 0 to 2 and `dynamicFriction` from 0 to the static value. Both default to zero. |
| `removeGuide(id)` | Remove the guide or return `nil, "unknown_guide"`. |
| `guides()` | Return a copy of the current guide records, including their link indices. |
| `routedPoints()` | Return current positions with guide waypoints inserted, then a table marking endpoint and guide indices with `true`. |
| `restLengths()` | Return a copy of all link rest lengths. |
| `setRestLengths(lengths)` | Atomically replace the full dense list. Supply one finite length above `1e-12` per existing link, with total length at most `1e12`. |
| `velocities()` | Return each particle's implicit velocity in world units per second. |
| `contactPlanes()` | Return copies of the cached particle and link planes as `{ position, normal }` entries. |

Guide creation can also fail with `guide_limit`, `duplicate_guide` or
`occupied_link`. The module reports `activeRouteGuides`, `guideMigrations`,
`guideFrictionApplications` and `linkContactClamps` through
`rope:diagnostics()`.

### Advanced contacts

Choose one of the following link callbacks in the options for `update`.
Both receive copies of positions. Return `nil` for no hit. The consumer
supplies the actual collision queries.

- `projectLinkContact(linkIndex, a, b, radius, restLength)` returns a table
  with `point`, `normal` and `fraction`. The fraction is in `0..1` along
  the tested span from `a` to `b`. Supply a point on the permitted contact
  plane and a nonzero outward normal. Account for radius when locating the
  plane. The solver shares a correction between movable particles according
  to the hit location. On a guided link, the query cycles through the
  individual spans.
- `projectLinkCollision(linkIndex, particleIndex, a, b, radius, restLength)`
  returns the corrected position of the target particle at `b` and an
  optional contact table, as for `projectCollision`.

`maxLinkCollisionTestsPerStep` sets a separate budget of 0–4096 attempts
per fixed step. Supply it only with a link callback. It defaults to the
smaller of 16 and the number of links. Point checks still require
`projectCollision` and positive `collisionPasses`. A link-only setup can
omit both point options.

For cached contacts, use `collisionResponse = "slide"`, a nonzero
`collisionContactCacheSteps` of 1–8 and either active point passes or a link
callback with a positive budget. The advanced solver can retain up to two
planes per particle or link. Optional `collisionContactTangentialDampingRate`
and `collisionContactLinkDampingRate` range from 0 to 100 per second.
Both default to zero and require caching for a positive value. Inspect
`linkCollisionTests`, `linkCollisionHits`, `linkCollisionBudgetExhaustedSteps`
and `callbackFailures` in the result of `update`. Profile the real callbacks
and the number of active chains in your scene.

## Segment export rules

`segments()` copies supported BeamFX appearance defaults into every link,
connects adjacent points, and sets cumulative `longitudinal.pathOffset`.
Looping travel receives a common computed `loopLength` only when the caller did
not supply one. Segment duration is omitted unless it was deliberately present
in the defaults. Both solvers accept `surface` and `shading` in the export
defaults. BeamFX checks [material compatibility](API.md#rope-surface-and-lighting)
when the producer submits the segments.

Generated seeds depend only on the stable segment index and stay in `1..15`.
An explicit seed wins. With `originGlow = true`, omitted or zero seed becomes
zero and a conflicting nonzero seed is rejected. Changing point count or order
changes identity and should normally create a new beam generation.

## Lifecycle and recovery

- Reacquire a producer and republish current geometry after a BeamFX provider
  epoch change. A stale facade must not destroy the solver.
- Remove and recreate the beam generation when `spaceKey` changes. Normally
  rebuild the chain as well.
- Use `teleport` for a pure translation or `resetState`/a new chain for an
  anchor discontinuity. The module deliberately guesses no teleport threshold.
- Do not save the chain object. Visual-only consumers normally save only their
  authoritative effect configuration and reconstruct from current anchors.
- A persistent beam using `leaseSeconds` needs an independent `renew()`
  heartbeat if movement-thresholded publishing can remain idle past its lease.

The optional [Verlet tether fixture](../examples/verlet_tether) demonstrates
pause-safe updates, teleport translation, space recreation, interpolation, and
provider recovery in a global consumer. The separate opt-in
[Verlet collision fixture](../examples/verlet_collision) demonstrates a
PLAYER-owned static sphere-sweep adapter and validated GLOBAL publication
bridge. A paired OpenMW 0.51 floor probe verified that sphere-cast `hitPos` is
the surface contact, and a clean Balmora vertical-wall probe independently
corroborated it. The fixture therefore adds radius plus skin; the remaining
lifecycle matrix and post-anchor-limiter reset/clipping measurements are still
pending. The limiter belongs only to the fixture's synthetic desired forward
anchor and does not change this module's exact pin semantics.
