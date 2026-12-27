# OSSC 7.2: Oblivion-Style Spell Casting with channelling

OSSC 5's quick-stance casting combined with Devilish Elemental Spells' sustained casting.

Each spell gets a one-handed Oblivion-style cast gesture, there is a Quick Cast hotkey, and NPCs use both. Destruction spells, and some spells cast on other people, can also be **held as a channel**: a beam stays on the target (Devilish Elemental Spells 3's shaders for fire, frost and shock; BeamFX for the rest), and the spell lands once per tick until you let go. All casting goes through the engine.

## What it does
- **Quick Cast hotkey** (default G; you can rebind it in Options → Scripts → OSSC 7).
  - Press it while holding a weapon or with nothing out. Magic is readied, your selected spell is cast, and your previous stance comes back afterwards.
  - Press it again during a cast to queue a second cast.
- **One-handed gesture.**
  - An OSSC gesture plays over every ordinary cast. It is chosen by school and range, and timed so its release lands on the engine's release.
  - This covers the hotkey, the normal R-and-click cast, and NPC casts.
- **Channelling** applies to spells whose first effect is Touch or Target and that are one of these kinds:

  | kind | spells | beam |
  |---|---|---|
  | fire | fire damage | DES 3 volumetric flame stream; targets keep burning for a moment |
  | frost | frost damage | DES 3 ice wind mist |
  | shock | shock damage | DES 3 chord-built lightning, with a charge between the hands during the wind-up |
  | poison | poison damage | green plasma |
  | destruction | any other Destruction effect (damage, drain, weakness, disintegrate) | violet plasma |
  | absorb | Mysticism absorb effects | violet, flowing back to you |
  | restore | Restoration restore, fortify, cure and resist effects cast on others | gold |

  - **How you control it:** hold Quick Cast, or hold Use in spell stance. A tap gives one tick; holding keeps the channel going up to the maximum duration. Releasing ends it with a release pose.
  - **Cost and success:** the first tick is the engine's own cast cost. Each later tick costs the spell's cost again. Success is rolled once at the start, and the skill is credited like a normal cast.
  - **Hitting the target:** each tick reaches the target through the engine (`I.SpellCasting.inflict`). Area spells apply their area effects quietly on each tick, through the engine's own area filtering and `ApplyMagicEffects`, and play one explosion when the channel ends. Resist, reflect and `addApplyMagicEffectsHandler` hooks all see an ordinary spell hit.
  - **Hands:** a one-handed pose draws one beam, from the raised hand; the two-handed ice lance wind-up and lightning hold draw from both hands.
  - **Animations:**
    - Wind-up: the OSSC charge, or the Devilish ice lance for frost. It is timed to end on the first tick.
    - Hold pose: the Devilish lightning channel for shock, or the OSSC ray for the other kinds.
    - All of them play upper-body only, in first and third person, on male, female and beast skeletons.
- **NPCs** channel hostile kinds at their combat target for a few ticks, on timers; actors have no per-frame handler. Restoration on others is still cast the vanilla way by NPCs. Storm atronachs and other creature casters channel too.
- **Quick keys** (optional): a quick key that selects a spell casts it immediately.
- **Grimoire:** while a grimoire is held in the left hand (Eternal Grimoire's `eternal_grimoire`, or any item another mod adds with `I.OSSC.addTome(recordId)`):
  - the left arm holds it open (xTome `egidle1`) in every stance;
  - every cast uses the one-handed xTome `eqcastr` gesture on the right arm;
  - channels wind up and hold with the right arm only, and the beam comes from the right hand.

  The pose can be turned off under the player options. Eternal Grimoire keeps the book visible in spell stance, where the engine hides a carried light.

## Settings (rendered with DropinUtils)
- **Player:** binding, options (gestures, quick keys, grimoire pose), stance speed.
- **Casting:** gesture numbers (cast speed, snap volume, NPC stance speed), NPC gesture.
- **Channelling:**
  - who channels (player, NPCs, touch spells);
  - which kinds channel (a kind that is switched off casts normally, with the gesture);
  - timing (wind-up, tick interval, maximum duration, NPC ticks, beam scale);
  - presentation (sounds, animations, shader visuals, light shaders). With shader visuals off, fire, frost and shock use BeamFX beams. Light shaders use the cheaper fire and ice wind variants.

## Requirements
- OpenMW 0.52 (tested on RC1 and RC4).
- `[Game] use additional animation sources = true`.
- **BeamFX**, loaded before this mod.
- `[Post Processing] enabled = true`, for both BeamFX and the shader visuals.

## Not included yet
- **"Weapon stays drawn" casting (OSSC 6 prototype):** kept as a possible future mode. This build uses the quick stance.
- xTome's `egidle2` (its loop keys are reversed in the file) and `eqcastl` (no stop key) are not used.

## Credits and licences
- OSSC (AGPL-3.0, see LICENSE).
- Channelling design, the ice lance and lightning animations, and the sounds: Devilish Elemental Spells by DetailDevil.
- Beams: BeamFX by slowchu (GPL-3.0-or-later), a separate dependency.
- Fire, frost and shock visuals: the post-processing shaders (`shaders/ossc7_*.omwfx`) and lightning chord data (`scripts/ossc7/fx/chords.lua`) are from Devilish Elemental Spells 3.7.1 by DetailDevil, used unmodified apart from file names. DES 3 ships without a stated licence; permission from DetailDevil is needed before this build is published.
- Settings renderers and settings cache: **Bor's Drop-in Utils** by Sosnoviy Bor. They are shipped unmodified under `scripts/DropinUtils/` with their own licence (`scripts/DropinUtils/LICENSE.md`: non-commercial, credit required).
