# Changelog

## 7.2: DES 3 shader visuals, beam fixes
**Added**
- Fire, frost and shock channels are drawn with Devilish Elemental Spells 3.7.1's post-processing shaders:
  - fire: volumetric flame stream, and the target keeps burning for a few seconds;
  - frost: ice wind mist;
  - shock: chord-built lightning, with a charge between the hands during the wind-up.
- One start and one stop event per channel; positions are worked out in each player's script, with no per-frame events and no actor scripts.
- Presentation options: shader visuals (on), light shaders (off).
- Interface: `I.OSSC.fxStatus()`.

**Fixed**
- One-handed poses drew two beams. They now draw one, from the raised hand (the right hand with a grimoire). Only the ice lance wind-up and the lightning hold are two-handed.
- Area channels whited out the screen: `explodeSpell` spawned the full area effect on every tick. Ticks now apply area effects quietly, with one explosion when the channel ends.
- Beam looks retuned: thinner lightning, tapered plasma for fire, poison and destruction, dashed frost and absorb, pulsing restore.

**Cost** (RC4, Seyda Neen): idle 11 µs/frame; channelling 140 µs/frame of Lua (DES 3.7.1: about 1.1 ms). The GPU cost of the shaders was not measured; the test machine has no GPU.

## 7.1: grimoire
- **Grimoire held in the left hand** (Eternal Grimoire's by default; others via `I.OSSC.addTome`):
  - book pose `egidle1` on the left arm;
  - one-handed `eqcastr` gesture;
  - right-arm-only channel poses;
  - one-handed beams;
  - a short charge arc from the right hand.
- The engine cancels a Lua-played pose whenever it restarts an idle, and when the view switches between first and third person. The pose is re-played the next frame.
- New interface calls: `addTome(recordId)`, `isHoldingTome()`.
- New option: grimoire pose (on by default).
- xTome's `egidle2` has reversed loop keys and `eqcastr`'s mirror `eqcastl` has no stop key; neither is used.

## 7.0: OSSC 5 + Devilish Elemental Spells channelling
OSSC 5's quick-stance casting and DES 2.0's sustained casting, merged into one mod.

**Added**
- Channelling for Touch and Target spells of these kinds: fire, frost, shock, poison, other Destruction, Mysticism absorb, and Restoration on others.
  - Hold Quick Cast or Use to keep a channel going; a tap gives one tick.
  - Every tick goes through the engine (`inflict`, plus `explodeSpell` for area spells).
- Animations:
  - Wind-up: OSSC `qccharge`, or the DES ice lance for frost.
  - Hold: the DES lightning channel for shock, or OSSC `qcray` for the rest, ending on its release pose.
  - Conjuration self-casts now use `qcconj`.
- Beams for each kind through BeamFX: poison, destruction, absorb and restore are new looks.
- NPC channelling of hostile kinds at the combat target, on timers.
- DropinUtils settings rendering: `multiCheckbox_V1` and `multiInput_V1` tables, plus `settingsCache` for reading settings without lookups.

**Fixed while testing**
- Settings tables read back from storage are read-only userdata, not Lua tables.
  - Before the fix, a "kind" turned off in the menu still channelled.
  - The gesture and quick-key options had the same issue.
- Beam updates skip any frame where a bounding box gives an unusable position.

**Not yet included**
- Weapon-drawn casting (OSSC 6 prototype): kept as a future mode.

**Size:** 5 Lua files, about 1,320 lines. No pcalls.

## 5.0: lean rebuild
Rewritten from OSSC 4.4 down to three core features: the one-handed gesture, the hotkey cast, and NPC casting. The engine now does the casting.
