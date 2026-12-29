# WhyWalk Core

The shared base of the WhyWalk suite for OpenMW 0.52. Core rides nothing and
sails nothing by itself. It provides the services the modules share:

| service | file | used by |
|---|---|---|
| the **WhyWalk - Core** settings page (the camera offset), and the settings renderers the modules' blacklists use | `ridingAnim.lua`, `renderers/` | every module |
| the **rider pin** (`I.WhyWalkRiderPin`): places a carried player each frame, through `WhyWalk.esp`'s MWScript when it is loaded, otherwise by teleport | `whywalk_pin.lua` | Mounts (the saddle), Caravans (the howdah), Shipping and Fleet (the decks) |
| the **pose server**: rider, pilot, passenger and helm poses on the player | `ridingAnim.lua` | all of them |
| **animation tables** (pure) | `whywalk_anim.lua` | Mounts, Boats |
| **hull physics** (pure): Boats' rowing model, and Stormrider's sailing model (sails, rudder, speed, the polar curve, angle off the wind, points of sail) | `hull/hull_physics.lua` | Boats, Fleet |
| **deck carrying** (pure): who is standing on a moving hull, carrying them with it, hauling a swimmer back | `hull/hull_deck.lua` | Shipping, Fleet |

## Load order

```
00 Core          required, first
01 Mounts        ride creatures
02 Boats         row the boats lying around Vvardenfell
03 Caravans      ride the silt striders' routes
04 Shipping      sail the shipmasters' routes as a passenger
05 Fleet         own ships and sail them yourself
```

Every module needs Core; none needs another. Load the modules after Core, in
this order (Fleet's activation handlers must run before Boats', so Boats never
takes the helm of a Fleet longboat, and the Activation interface calls the
most recently registered handler first).

`WhyWalk.esp` is Core's: it holds the MWScript half of the rider pin. Without
it everything still works, but a carried player is moved by a Lua teleport,
which lands a frame late, so walking a deck under way (Shipping, Fleet) is not
offered.

## The 2026-11-24 split

Until 2026-11-24, "WhyWalk" was creature riding plus these services in one
folder. Riding is now the `01 Mounts` module (its README is
`01 Mounts/MOUNTS_README.md`), and the modules were renumbered:

| before | now |
|---|---|
| `00 Core` (riding + services) | `00 Core` (services) and `01 Mounts` (riding) |
| `01 Boats` | `02 Boats` |
| `02 Caravans` | `03 Caravans` |
| `03 Shipping` | `04 Shipping` |
| (none) | `05 Fleet` |

Settings keep their storage keys, so nothing has to be set again. Boats'
`boats_physics.lua` became Core's `hull/hull_physics.lua` (API unchanged, plus
the sailing section); Shipping's `shipping_deck.lua` became
`hull/hull_deck.lua`.

## Checks

From this folder: `sh tools/check_all.sh` (static checks, `test_resolveanim`,
`test_ridinganim`, `test_hull`).
