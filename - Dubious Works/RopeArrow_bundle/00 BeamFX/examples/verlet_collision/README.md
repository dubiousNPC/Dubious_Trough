# Verlet collision smoke-test fixture

This is an optional visual-only development fixture for BeamFX `0.1.0-alpha.15`
and OpenMW `0.51.0`. Its collision contract remains the module 1.2 behavior
introduced in alpha.10. It is not part of normal BeamFX startup. Enable
`examples/verlet_collision/verlet_collision.omwscripts` after
`beamfx.omwscripts` to draw one 16-segment rope whose 15 unpinned particles
sweep against static physical geometry.

The existing [`examples/verlet_tether`](../verlet_tether) fixture remains the
collision-free A/B baseline.

## Ownership and limits

- The PLAYER script owns the Verlet chain and calls `openmw.nearby.castRay`.
- The collision mask is `World + Door + HeightMap`, built with `util.bitOr`.
  Actor collision is deliberately excluded because OpenMW 0.51 cannot combine
  a nonzero sphere radius with `ignore`, and the rope begins near its source
  player.
- The solver uses one collision pass, `collisionResponse = "slide"`, and
  `maxCollisionTestsPerStep = 15` so every eligible particle gets one callback
  opportunity on every consumed fixed step. It uses 20 local link-constraint
  iterations; these do not perform world queries.
- A verified particle hit retains one normalized contact plane for two fixed
  steps. That plane is reapplied after every link-constraint iteration, which
  prevents constraints from immediately pulling the point back through the
  same surface without adding `castRay` calls.
- Before a solver update that will consume at least one fixed step, the PLAYER
  adapter uses a separate one-query budget to sphere-cast from the near anchor
  to its fixture-owned desired forward anchor. The first static obstruction
  limits that desired pin target without changing generic solver pin semantics.
  Two-sided anchor and particle hit normals are oriented back toward their
  respective cast origins.
- A safety reset first performs that anchor query, then reconstructs all rope
  particles directly on the sphere-swept chord. It deliberately does not seed
  the solver's downward slack sag, which can begin inside rising terrain or
  clutter even when the anchor chord is clear. The configured rest length is
  preserved and settles outward over later collision-tested steps.
- If the collision-limited endpoint itself moves more than 128 units between
  consumed updates, PLAYER performs the same safe reconstruction immediately
  and advances the solver generation without sending an inactive event. This
  prevents one discontinuous wall hit from stretching the final link before
  the new endpoint state is published.
- The PLAYER sends only a versioned 17-point sample or fixed inactive command.
  The GLOBAL adapter independently validates the current player, exact schema,
  generation, sequence, space, point envelope, event rate, and freshness.
- The GLOBAL adapter owns the producer ID, beam ID, appearance, lifecycle,
  authoritative space, and persistent one-second lease.
- This fixture is visual only. It performs no damage, targeting, attachment,
  object movement, gameplay collision, or saved-state decisions.

Pinned endpoints remain deliberately excluded from generic solver collision.
The fixture now collision-limits only its synthetic desired forward anchor.
This is a first-hit sweep plus a short-lived local plane, not a general overlap
or penetration query: it may still fail when a query is skipped or when a point
somehow starts inside geometry without either a verified chord or recent plane.
Only one plane is retained per particle, and particle-only sweeps do not
prevent thin geometry from passing between rope links. The fixture does not
implement wrapping, self-collision, moving-surface attachment, or two-way
forces.

## Preliminary live result

The first load after adding the contact cache exposed a separate fixture bug:
the old downward initialization curve placed several particles below terrain
and a crate before useful sweeps could occur. After switching every rebuild to
the sphere-swept straight chord, orienting particle normals toward the sweep
origin, and increasing local constraint iterations to 20, a 2026-08-24 OpenMW
run stayed outside most tested objects and terrain. The result was reported as
a huge improvement over the immediate-clipping load.

Treat this as qualitative validation, not completion of the smoke matrix. A
same-lifecycle PLAYER/GLOBAL/renderer status capture is still required to prove
that cached projections were exercised, confirm the query budget remained
healthy, and measure current envelope/reset counts. Classify any remaining
clipping before changing the solver:

- a straight link crossing geometry while both particles remain outside is a
  link-collision coverage gap;
- a particle or kink entering geometry is a missed sweep, expired/lost contact,
  or one-plane limitation;
- contact failing only on particular crates or objects may be a collision-mask
  or category issue;
- instability at sharp corners is expected evidence for the one-plane-per-point
  limitation.

## Forward-anchor evidence and limiter

The 2026-08-21 Balmora wall reproduction captured an excessive correction on
particle 16 against static `ex_hlaalu_b_13`. Relative to the reported wall
plane, the particle's previous sphere center was `+1.849843` units on the
valid side, its predicted center was `-125.152781` units beyond the wall, and
the desired pinned endpoint was `-166.332013` units beyond it. The proposed
particle correction returned to `+1.850004`. The forward endpoint was also
visibly clipped through the wall. This isolates the collision-ineligible pin
as the cause of that reproduced final-link failure.

The PLAYER adapter therefore performs at most one additional anchor query per
outer update, and only when that update will consume simulation time. A normal
one-step update is bounded by 15 particle queries plus one anchor query; a
multi-step hitch is bounded by `substeps * 15 + 1`. Anchor-query counters are
separate from particle `worldQueries`; `totalWorldQueries` is their saturated
sum. Relevant status fields are:

```text
anchorCollisionTestBudget, anchorWorldQueries, anchorRawHits,
anchorAcceptedHits, anchorQueryExceptions, anchorInvalidResults,
anchorSuspiciousCorrections, anchorCollisionResets, anchorLimitedUpdates,
anchorSafeRebuilds, anchorDiscontinuityRebuilds, anchorNormalFlips,
particleNormalFlips, constraintIterations,
anchorLastStepDistance, anchorMaxStepDistance, maxLimitedAnchorStep,
anchorLastCorrectionDistance, anchorMaxCorrectionDistance,
forwardAnchorLimited, totalWorldQueries,
collisionContactCacheSteps, cachedCollisionProjections,
totalCachedCollisionProjections, maxCachedCollisionProjection,
activeCollisionContacts
```

A first limiter repeat substantially reduced visible clipping, but walking
forward still produced `140` suspicious particle corrections and `98` collision
resets. The new rejected records had moved inward to particles 14 and 15 against
static `ex_hlaalu_b_26`. That pattern exposed a reset loop: reconstruction still
seeded the rope toward the raw endpoint through the wall before applying the
limited pin. Collision-safe reconstruction and cast-origin normal orientation
now address that loop; another clean reload/run is required to measure it.

The next run exposed two independent continuity problems. When the player came
within roughly 300 units of the wall, GLOBAL rejected the collision-shortened
endpoint because the old envelope still required a 300-unit endpoint span. The
run recorded `1277` `outOfEnvelopeEvents`, exactly matching the difference
between received and accepted samples; the last accepted sample then expired
and the rope disappeared. Collision-limited samples may now have any endpoint
span, while the fixed point count, start-anchor distance, maximum endpoint span,
per-link length, total path length, and player-distance bounds remain enforced.

The same run's eight rejected particle records were ordinary long sweeps against
containers, buildings, rocks, and steps. Their proposed correction distances
closely matched their sweep distances, so the fixed 128-unit cutoff was
rejecting valid contacts. Particle corrections are now bounded by
`sweepDistance + collisionRadius + collisionSkin`, with an independent
1024-unit absolute ceiling for malformed distant results.

## Verified `hitPos` policy

OpenMW 0.51 documents `hitPos` only as the collision position; it does not say
whether a sphere cast returns the sphere center at impact or a surface point.
Paired point and radius-`1.5` casts were captured in an Ald'ruhn interior on
2026-08-19. Both casts hit the same object. The floor sample had
`normalDelta = 0.000021036`, and a second sloped-static sample had
`normalDelta = -0.000007385`, where `normalDelta` is the separation between
the two reported positions along the sphere hit normal. Both are effectively
zero, proving that OpenMW 0.51 reports the sphere's surface contact rather than
its center.

The fixture therefore sets `HIT_POSITION_ADDS_RADIUS = true` and corrects to
`hitPos + hitNormal * (1.5 + 0.35)`. The `1.5` is the sphere radius and `0.35`
is a small skin. It prints the first eight accepted contacts with:

```text
from, to, hitPos, hit normal, corrected point, radius, skin, radiusOffset,
hitObject
```

It separately prints the first eight corrections rejected by the sweep-relative
and absolute safety bounds. Each rejected-contact record contains:

```text
particle, previous, predicted, hitPos, normal, proposedCorrected,
correctionDistance, sweepDistance, maximumCorrectionDistance,
desiredForwardAnchor, limitedForwardAnchor, hitObject
```

When the same update also has an accepted anchor hit, a paired
`BeamFX Verlet collision rejected anchor` record adds the anchor `hitPos`,
origin-oriented normal, correction distance, and hit-object label. This makes
the limited pin and rejected particle correction directly comparable.

GLOBAL also breaks `outOfEnvelopeEvents` down into:

```text
outOfEnvelopeStartAnchorEvents, outOfEnvelopeEndpointSpanEvents,
outOfEnvelopePlayerDistanceEvents, outOfEnvelopeLinkLengthEvents,
outOfEnvelopePathLengthEvents, outOfEnvelopeUnknownEvents
```

These counters identify a remaining validation bound without weakening it based
on guesswork; their sum equals `outOfEnvelopeEvents`.

The first per-bound capture attributed all `346` remaining rejections to
`outOfEnvelopeLinkLengthEvents`. The normal rest link is only about 42 units.
PLAYER was changed to publish `chain:samplePoints(1)`, so all 17 points came from
the same completed fixed-step state, but a repeat still produced `261` link
rejections. The mixed-time publication hypothesis is therefore disproved.

The next coordinate capture identified the initiating discontinuity rather
than a general constraint-ordering failure. Six consecutive final-link probes
showed point 16 staying near `(-22931, -16206, 621)` while the limited endpoint
jumped through positions 414-630 units away. Two later failures had propagated
inward to link 12 at about 296-298 units. PLAYER now detects a change greater
than 128 units in the collision-limited endpoint and reconstructs the complete
chain coherently on the new sphere-swept chord during that same update. The new
generation is published without an inactive event. The 256-unit GLOBAL link
bound remains unchanged.

GLOBAL now additionally exposes the first/interior/last-link distribution,
last rejected link index and length, maximum rejected link length, and eight
bounded coordinate probes. Filter the log for
`BeamFX Verlet envelope rejected link`.

For the discontinuity repair, PLAYER exposes
`anchorDiscontinuityRebuilds`, `anchorLastStepDistance`,
`anchorMaxStepDistance`, and `maxLimitedAnchorStep`. A rebuild may also increase
`anchorSafeRebuilds` when the new endpoint is collision-limited.

The hit-object value is converted immediately to a control-character-free,
160-byte label. No live object reference is retained. PLAYER status exposes
`rejectedProbeSamples` and `rejectedProbeLimit`; the log prefix is
`BeamFX Verlet collision rejected probe`.

The floor evidence fixed the radius policy. A clean Balmora vertical-wall
sample on 2026-08-20 completed geometric corroboration with
`normal = (-0.9999993, 0.0011071, -0.0005078)` and
`normalDelta = -0.000067403`; both casts hit the same object. The earlier
mostly upward-facing attempt (`normal.z = 0.973`) remains useful sloped-static
evidence but was not counted as the wall case. The floor and wall results both
resolve the OpenMW 0.51 policy as a surface contact. Do not infer any further
behavior from newer OpenMW documentation.

The first live rope run recorded bounded sphere contact against static
`in_ar_shellbottom_01`. It also reproduced forward pinned-end clipping,
particle/link clipping, and repeated excessive-correction resets. These are
measurement inputs for endpoint projection or bounded link-collision work,
not evidence that the verified radius offset should be removed.

Also verify in game which collision categories are returned for terrain,
doors, statics, and representative crates. The initial mask intentionally does
not assume that every crate-like object belongs to `World`.

## Smoke matrix

Test floor settling, wall sliding, corners, terrain, stairs, doors, fast player
motion, jumping, pause/unpause, a long hitch, teleport, interior/exterior
transition, inactive/active state, save/load, `reloadlua`, and a BeamFX provider
reset. A stopped event stream should remove after the 0.5-second sample TTL or
the one-second lease.

Two diagnostic interfaces are available while the fixture is enabled:

```text
# Normal OpenMW console
luap
view(require('openmw.interfaces').BeamFXVerletCollisionPlayer.status())
view(require('openmw.interfaces').BeamFXRenderer.status())
exit()

# Normal OpenMW console again
luag
view(require('openmw.interfaces').BeamFXVerletCollisionGlobal.status())
exit()
```

`luap`, `luag`, and `reloadlua` are normal-console commands. They are parsed as
Lua code and will not work while the prompt says `Lua[Player]` or `Lua[Global]`;
use `exit()` first.

Record PLAYER callback/query/hit counts, GLOBAL event/publication counts, and
`I.BeamFXRenderer.status()` together. In particular, confirm no ray burst while
paused, no fixed step exceeds 15 callbacks, a multi-step update stays below
`substeps * 15` particle callbacks plus one anchor query, the limiter reduces
forward-end clipping and safety resets, and renderer upload health remains
true. Capture all three status tables without `reloadlua` between them so their
provider epochs describe one lifecycle snapshot.

Disable this fixture for normal play.
