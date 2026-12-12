# Arrow Stick (OpenMW)

## Unreleased

- Registered shots log each step as "Arrow Stick:" lines in openmw.log: the
  release, the impact or why none qualified (with what each ray hit), and the
  placement or why it was refused (davurphy/rope-arrow#49). Ordinary arrows
  log nothing, and no behavior changes.
- A registered shot's placement request and its `ArrowStick_AnchorPlaced_v1`
  event carry `rayOrigin`, the point the impact rays started from (the
  camera). It is optional, so the schemas stay at 1. Rope Arrow uses it to
  check a new rope along the arrow's line (davurphy/rope-arrow#49).

- Added an off-by-default, per-record PLAYER render-impact prototype for
  registered arrows. Selected position/normal/object/distance stay coherent
  through delayed placement; objectless surfaces need a HeightMap witness.
  Actor rejection and schema-1 timer compatibility remain. The user confirmed
  the arrow-impact behavior works in OpenMW on 2026-09-26. Detailed foliage and
  native projectile continuation results have not been recorded.

- Added a versioned anchor-provider registration interface in both GLOBAL and
  PLAYER contexts.
- Registered ammunition uses isolated per-shot state, strict agreeing
  rendering/physical impacts, static-or-terrain filtering, reliable delayed
  placement, and the `ArrowStick_AnchorPlaced_v1` event.
- Registered records can bypass ordinary stick chance and Arrow Stick despawn
  ownership. Unregistered projectile behavior and `ArrowStick_ArrowPlaced`
  remain backward compatible.

## 1.6.2

- Fixed enchantment check
- Changed AOE enchantment check to any enchantment check
- Changed stick chance settings renderer

## 1.6.1

- Added Chinese translation by oreman

## 1.6

- Added Impact Effects SFX
  - Requires Impact Effects 1.08 or newer to work
  - Older versions of Impact Effects still work, but they don't make SFX
- Added arrow scatter setting
- Changed "ArrowStick_ArrowPlaced" event behavior and data

## 1.5

- Changed distance delay to affect not just impact effects, but arrow spawning too
- Added new event on successful arrow stick
- Renamed event for an attempt to place an arrow ("placeArrow" -> "ArrowStick_PlaceNewArrow")
- Removed some legacy code

## 1.4.2

- Fixed water detection for the second time

## 1.4.1

- Fixed arrows crashing the mod if not shot at water (uh oh)

## 1.4

- Moved Impact Effects Integration settings into their own settings group
- Added water splashes (Impact Effects integration)
- Added a non-sticking material list (Impact Effects integration)
- Added script removing to despawning arrows. It may or may not positively impact your performance
- Fixed random and AOE enchant cheks not working correctly

## 1.3

- Added vanilla parity settings
- Added option to enable sticking for projectiles with AOE enchantments
- Added option to enable underwater sticking

## 1.2.1

- Fixed mod breaking on initialization

## 1.2

- Added settings page
- Added chance for arrow not to stick
- Added option for arrows to despawn on being unloaded
- Added optional Impact Effects integration

## 1.1

- Arrows no longer spawn inside the player

## 1.0

Initial release
