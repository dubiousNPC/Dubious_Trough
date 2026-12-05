# Dubious Sit Down

**Sit or lie down anywhere with one hotkey.** It is the standalone version of the Devilish Sit Down patch: no
other mod is required.

## Install

1. Add the `Dubious Sit Down` folder as a data path.
2. Enable `Dubious Sit Down.omwscripts`.
3. Turn on **Options → Animations → "Use additional animation sources"**. OpenMW only loads the bundled
   clips with it on.
4. Bind the hotkey: **Options → Scripts → Dubious Sit Down**. No key is bound until you choose one.

**Replaces Devilish Sit Down.** Don't enable both: each would answer its own hotkey. It's safe with Take a
Seat; see below.

## Use

- **Hotkey:** your favourite pose. Press again to get up.
- **Alt + hotkey:** switches to the next pose and makes it the favourite.
- **Favourite pose:** a drop-down on the settings page, with 11 floor sits and 4 lies.
- **Getting up:** moving or jumping stands you up. Getting up from lying takes about 2 s, and you can walk
  once it ends.
- **Saves:** a save made while posed loads posed.

The player also stands up when:
- a weapon or spell is readied;
- a Bardcraft performance starts;
- Take a Seat seats you, if it is installed.

A hotkey press that also opens a menu does nothing. That covers another mod bound to the same key, such as
Bardcraft's B.

## Bundled animations

`animations/` holds the floor-sit, lie-down and transition clips that Take a Seat uses:
`xdbsRAsitting1`, `xdbsRAsit2T`, `xSleepT` and `xdbsWakeUp`. Together they cover all six skeletons: male,
female and beast, each in third and first person. The beast third-person set has no sit-down clip, so
beast characters sit straight into the pose.

**With Take a Seat installed:** the files have the same names and paths as Take a Seat's, so one simply
replaces the other in the game's files. Nothing is loaded twice.

## Credits and permissions

- **Script:** reworked from Devilish Sit Down (DetailDevilSitDown).
- **Drop-down renderer:** written in the style of Bor's Drop-in Utils. Drop-in Utils has no drop-down of its
  own.
- **Animation clips:** taken from Take a Seat, which redistributes them. Take a Seat's own code is AGPL-3.0.
  The clips are third-party work, and **their original authors' permissions should be confirmed and
  credited before a public release.** Take a Seat's files don't say where they came from.

## Fixes it carries over from the Devilish Sit Down patch

- **The stuck-lying bug:** poses are played with `animation.playBlended`, not `playQueued`. A queued pose was
  saved with the game, replayed on load and blocked movement, which is how players got stuck lying down.
- **Old saves:** a save left by the old Devilish Sit Down is cleaned on load.
