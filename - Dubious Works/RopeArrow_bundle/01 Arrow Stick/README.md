# Arrow Stick (OpenMW)

Makes arrows stick into terrain and objects. NOT actors.

Fixed version of [ArrowStick](https://gitlab.com/daisyhasacat/modathon2024/-/tree/main/ArrowStick?ref_type=heads) by DaisyHasACat.

## Compatibility

Works with any arrows, bolts, and thrown weapons.

Has an [Impact Effects](https://www.nexusmods.com/morrowind/mods/55508) integration.

Soft incompatibility with [Improved Thrown Weapon Projectiles](https://www.nexusmods.com/morrowind/mods/44763) - some thrown weapons might stick backwards.

## Integration API in this vendored build

This BeamFX repository copy adds an `ArrowStickAnchorProvider_v1` registration
interface in GLOBAL and PLAYER contexts for specialized ammunition such as the
Rope Arrow. Only registered records enter the strict static/terrain anchor
path; ordinary arrows, bolts, and thrown weapons retain the original firing,
chance, material, event, and despawn behavior. The modification is recorded in
the changelog and documented in the BeamFX repository's Rope Arrow docs.

An opt-in PLAYER-only render-impact prototype is available per registered
record. It selects the first eligible visual/physical surface and keeps the
actor veto; defaults and ordinary shots retain their existing behavior. See
[controls, limits and pending runtime checks](../Rope%20Arrow/docs/RENDER_IMPACT_PROTOTYPE.md).

## Credits

**DaisyHasACat** - Original author, created the bulk of the project  
**Sosnoviy Bor** - Bug fixes, new features
**Oreman** - Chinese translation
