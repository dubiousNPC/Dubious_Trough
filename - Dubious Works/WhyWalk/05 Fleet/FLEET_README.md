# WhyWalk Fleet (phases 1-2, stations)

Own ships and sail them yourself: Stormrider Expanded's sailing, on WhyWalk's
machinery, with no plugin. A WhyWalk module: it needs `00 Core`, and loads
after `02 Boats` and `04 Shipping` when those are installed.

This is phases 1 and 2 of the plan in
`WHYWALK_SHIPPING_AND_STORMRIDER_PATH_2026-11-24.md`: the mechanics, and the
wind. Damage and the wreck, fixtures, crew work, cargo, navigation and a
plugin come in later phases.

## Playing

**Buying.** Sneak + Activate any shipmaster (class Shipmaster) for the harbour
instead of their dialogue. It lists the ships for sale, at Stormrider's prices
less its Mercantile discount, and the ships you own. Buy one and she is moored
in the nearest water deep enough for her, lying along the shore with room to
sail out, and her crew sits down at their stations.

**Your fleet.** Own as many as you like; one sails at a time. The harbour menu
repairs them (a tenth of the price for a full repair) and buys them back
(half the price, less for a damaged hull).

**Getting aboard.** On foot: step aboard from a quay or a jetty, or climb
out of the water (FLOW's mantle reaches the Longboat and, just, the Small
Ship). Phase 1's boarding teleport and the long-range Activate are gone, and
so is the 2026-11-26 gangplank (removed 2026-11-27; a save that has one takes
it away on load). Deck heights above the water: Longboat ~55, Small Ship
~130, Redguard ~155, Dunmer Ship ~160, Bosmer ~190.

**Working her: the stations (2026-11-26; mast 2026-11-27).** You work a ship from where you
stand aboard, not from hotkeys. Activate the hull (anywhere you look at her)
and what it does depends on the station you are standing at:

| station | what you do | what happens |
|---|---|---|
| **anchor** | Activate | weigh anchor: she gets under way, the sailing loop starts |
| | Activate again | drop anchor: she brakes, and once at rest the loop stops |
| **mast** | Activate | take the halyard: you are locked there, facing the mast |
| | hold [Move Forward] | haul the sail up |
| | hold [Move Backward] | let it down |
| | Activate (anywhere you look) | let go: the canvas stays as set |
| **tiller** | Activate | take the tiller: you are locked there, facing the bow |
| | [Move Left] / [Move Right] | rudder to port / starboard |
| | [Move Backward] | with the sails furled and no way on, back her (sweeps) |
| | Activate (anywhere you look) | leave the tiller: the rudder centres and she holds her course |
| anywhere else | Activate | nothing (a hint says where the anchor is) |
| **anywhere aboard** | **Sneak + Activate** | weigh or drop the anchor; at the tiller or the mast you stay at your station (2026-12-03) |

- **Sneak + Activate is the anchor from anywhere** (2026-12-03): on her hull
  anywhere aboard, or with the Activate key while locked at the tiller or the
  mast. The helmsman can weigh and drop without leaving the tiller.
- **No jitter at the stations** (2026-12-03): a hand at a station is carried
  with the hull from where they stand, as a deck walker is, instead of being
  set on the station's stand point every frame (the pin and physics fought
  over a few units, and at the Longboat's tiller over 35: the whole ship
  seemed to shake). The stand points of the Longboat's, Bosmer Ship's,
  Redguard Ship's and Dunmer Ship's tillers and the Redguard Ship's mast were
  moved to where a body rests, measured in the engine.
- **The anchor is the switch.** At anchor nothing runs per frame: the hull
  and crew are plain objects. The mast works at anchor too, so you can
  set canvas first and then weigh. The canvas does nothing until the anchor
  is up.
- **The mast and the tiller work alike.** Activate locks you at the station
  (movement is overridden), its keys work it, and Activate lets you go. Under
  way Core's rider pin holds you at the station as she moves; the pose is
  Core's vessel layer ('stand'), and FLOW is yielded. One player works one
  station at a time.
- **The mast.** Hauling plays FLOW's hand-over-hand rope clips (`pwropeup` /
  `pwropedwn`) on the upper body, when the skeleton has them. Sails move at
  `5 + 10 x skill + 15 x crew share` % a second. (On 2026-11-26 the mast used
  [Ready Weapon] / [Ready Magic] while standing there; replaced so the mast
  matches the tiller.)
- **The anchor fixture.** Where a hull has one (the Dunmer Ship's bitts, the
  Small Ship's bow post, the Redguard Ship's foredeck), the anchor is worked
  there. The Longboat and the Bosmer Ship have none: there it is worked from
  anywhere aboard (except the tiller and the mast).
- **Without `WhyWalk.esp`** (Core's pin bridge) nobody can walk a deck under
  way. Then weighing anchor puts you at the tiller (if you are not at the
  mast already), you cannot leave your station until she is anchored and at
  rest, and at the tiller [Move Forward] / [Move Backward] work the sail too.
- Take a Seat and Back to Work: Fleet does not haul or take a station while
  either has you at one of its stations.

**Station cards.** Standing at a station shows a card naming it and what its
keys do, drawn by **SharedTooltip** (Ownly's, optional) as an item card with
custom lines, or as a plain box without it.

**Settings** (Options > Scripts > WhyWalk - Fleet):

| setting | default | |
|---|---|---|
| Station cards | on | show the card at a station |
| Hint messages | on | taking a station, anchor up/down, hauled aboard; refusals, sales and damage always show |
| Anchor from anywhere | off | Activate anywhere aboard (but the tiller and the mast) works the anchor, on every ship |
| Sailing HUD, and HUD: ship and mode / sails, rudder and speed / wind / hull and crew | on | the HUD, and each of its lines; with every line off it is hidden (these replace "Compact sailing HUD": a save with it on gets wind and hull off) |
| Shipmasters with no harbour | empty | the blacklist: NPC record IDs where Sneak + Activate is an ordinary conversation |

The HUD under way shows sails, rudder, speed, the wind, hull points and crew.
Off the tiller under way you can walk her deck (this needs `WhyWalk.esp`, as
Shipping's deck walking does).

**Damage.** Strike a rock, a dock or the shore, or run into water shallower
than she draws, and she takes Stormrider's damage (her speed) and bounces off.
A damaged hull is slower (its speed limit falls with its hull points). In
phase 1 a hull never goes below a tenth of its durability.

## The ships

The five recommended hulls are Stormrider's own: its ships are these meshes
under new names, so its numbers come with them.

| ship | mesh | price | crew | limit | base | wind bonus | turn | accel / decel | best / closest point |
|---|---|---|---|---|---|---|---|---|---|
| Longboat | `x/ex_longboat.nif` (vanilla) | 5000 | 1 | 8 | 3 | 2 | 2 | 1.0 / 0.75 | 160 / 40 |
| Dunmer Small Ship | `ex_de_ship_small.nif` (TD) | 10000 | 2 | 8 | 2 | 2 | 2.5 | 0.8 / 0.4 | 110 / 30 |
| Bosmer Ship | `va_ex_ship_01.nif` (TD/OAAB) | 15000 | 5 | 10 | 2 | 3 | 2 | 0.7 / 0.35 | 160 / 45 |
| Redguard Ship | `ex_rga_ship_01.nif` (TD) | 20000 | 4 | 6 | 1 | 2 | 1.5 | 0.5 / 0.25 | 120 / 30 |
| Dunmer Ship | `x/ex_de_ship.nif` (vanilla) | 30000 | 8 | 12 | 3 | 3 | 3 | 0.8 / 0.4 | 150 / 45 |

Orientation (fixed 2026-11-26): the Bosmer Ship's bow is the wide end with the
figurehead (mesh +X; her fin at -X is the rudder). The Redguard Ship's bow
is mesh -Y, the long raked stem; her stern is the high square poop deck over
the cabin (corrected 2026-12-11: from 2026-11-26 she sailed stern first with
her helm at the bow).

Measured stations (mesh frame, checked in the engine for floor, headroom and
reach to the fixture):

| ship | mast | tiller | anchor |
|---|---|---|---|
| Longboat | amidships | rudder head, aft | anywhere |
| Dunmer Small Ship | foremast | inside the stern cabin, at the tiller bar | the bow post |
| Bosmer Ship | the mast | aft, behind the centre-line post over the fin | anywhere |
| Redguard Ship | the mast | the poop deck, at the stern rail | the foredeck, at the stem |
| Dunmer Ship | the mainmast | the poop deck between the oar handles | the bitts at the bow |

Meshes are found by file name in the load order (any record using them, then
the data files), so a hull whose mesh is not installed is not for sale. The
longboat and the Dunmer ship are always there.

Stormrider's units: speed in "speedf", ×72 = units per second. Top speed is
`base + wind × wind bonus × skill`, capped by `limit × hull fraction`; the sails
set the share of it you get. Turning is `turn × speed × rudder` degrees per
second (at least 3 once under way): no ship turns at rest. Sails go up at
`5 + 10 × skill + 15 × crew share` % a second, the rudder at `5 + 25 × skill`.
Skill is Mercantile / 100, as in Stormrider by default.

## The wind (phase 2)

Stormrider's `SC_WindAngleScript`:

- **Direction.** Each time the weather changes, the wind picks a new direction
  to swing toward; once a game hour it swings by a random 0-30 degrees (the
  short way round; Stormrider's own sometimes goes the long way).
- **Speed.** Read once a game hour. Where the cell has a region, it is the
  weather's own wind (MWScript's `GetWindSpeed`: about 1 in clear weather,
  2 in rain, 4 in a thunderstorm, 6-7 in an ash or blight storm). In open sea
  with no region, 1 + a random 0-4.
- **Point of sail.** The angle between the bow and the wind sets a speed
  multiplier by Stormrider's polar curve, from each hull's best and closest
  points of sail. It scales the wind's share of the top speed and all of the
  speed limit (`MaxSpeed = Base + Wind x Bonus x Skill x Mult`,
  `Limit = Limit x Hull x Mult`, as in `KS_SR_Ship_Script`).
- **In irons.** Pointing closer than the closest point, the limit falls to the
  floor (0.5) and she loses way twice as fast.

For the Dunmer Ship in a wind of 4 at Mercantile 50, full sail settles at:
running 8.2, beam reach 7.2, close hauled (50 degrees) 6.0, in irons 0.5.
In clear weather the wind is light, and sailing is slower than phase 1's
fixed wind of 3.

The HUD's wind line names where the wind comes from against the bow
(starboard bow, port quarter, dead astern ...), its speed, the angle off and
the point of sail with its multiplier. The harbour menu says which way the
wind is blowing. The ship heels to leeward with the wind abeam and canvas set.

`I.WhyWalkFleet` (version 2) added `getWind()` and `setWind(from, speed,
frozen)`; frozen holds the wind until it is set again without it.

### The wind in the sky (2026-12-27, OpenMW 0.52)

OpenMW 0.52's weather records carry a storm direction: every weather's
clouds drift along it, a storm's particles blow along it, and an actor facing
into it in a storm staggers. Fleet now draws its wind there:

- **Fleet draws the sky** (setting **Wind direction: Fleet**, the default).
  Once a second outdoors, Fleet writes its wind into the current and next
  weather's storm direction, only when it has changed. The clouds blow from
  where the HUD says, and so does a blizzard's snow.
- **Ash storm and blight: Fleet takes the sky's wind.** OpenMW's own
  `omw/weather.lua` points these away from Red Mountain on every frame, so
  Fleet sails by that wind and never writes those two.
- **Another mod turning the sky** (Dynamic Storm Winds, for one): when a
  record no longer holds what Fleet wrote, Fleet logs it once, stops writing,
  and sails by the sky's direction for the rest of the session. Changing the
  setting makes it look again.
- **Wind direction: the sky** makes Fleet sail by the sky's direction always.
  The records Fleet changed go back to what they were, where they still hold
  Fleet's value. In vanilla every weather blows from the south.
- The speed is still the weather's (`getCurrentWindSpeed`).
- Fleet saves what it wrote and what was there before. After a load it keeps
  only the entries the records still hold, so a load is never taken for
  another mod.

`I.WhyWalkFleet` version 5: `getWind()` adds `drawnBy`, which is `'fleet'`, or
why Fleet is taking the sky's wind: `'setting'`, `'other mod'` or
`'red mountain'`.

## The crew (tier 0)

Each ship carries Stormrider's crew number of deckhands: clones of plain
vanilla commoners (their clothes and faces), named "Deckhand", seated at fixed
stations on deck. They sit with the first sitting group their skeleton has:
Take a Seat's floor sit `rasit6`, an animation pack's `vasittingfloor`, or
Core's `wwsitd2` held at its end. They have no AI packages, so they stay at
their stations, and they ride with the ship. The crew's share of the hands
the hull wants speeds the sails. A repair at the harbour signs on hands for
any empty stations.

## Followers

Followers come aboard with you on foot. When you weigh anchor, actors
within 3000 units that are following or escorting you are counted aboard:
under way they sit at guest stations
(then any spare crew stations); when the voyage ends they stand and follow you
again. Only a local script can read an actor's AI, so Fleet asks each nearby
actor with a small script (`fleet_aboard.lua`), and takes it off again from
anyone who is not a follower.

## Saving

A save under way loads with the ship at anchor, level, where she was, and
her canvas as it was; nobody is at a station. The fleet, the hulls' records and the crew records are
in the save.

## Files

```
WhyWalk_Fleet.omwscripts
scripts/WhyWalk/Fleet/
  fleet_hulls.lua    the hulls: Stormrider's stats, measured stations,
                     zones                                        (pure)
  fleet_logic.lua    the session, zones, damage, bumper,
                     mooring search                               (pure)
  fleet_wind.lua     the wind: direction, speed, names           (pure)
  fleet_global.lua   the fleet, the harbour, the sailing loop     (global)
  fleet_player.lua   stations, cards, settings, HUD, menu, rays   (player)
  fleet_aboard.lua   crew, followers, the follower probe          (custom: actors)
l10n/WhyWalkFleet/en.yaml
tools/test_fleet.lua, tools/check_all.sh
```

Interface: `I.WhyWalkFleet` (global, version 4): `isFleetHull(object)`,
`isSailing()`, `isAtTiller(player)`, `getStation(player)` ('tiller', 'mast'
or nil), `setAnchor(player, object, down)`,
`getWind()`, `setWind(from, speed, frozen)`.

## Known limitations (phase 1)

- No wreck: hull points stop at 10% (phase 3).
- The crew does not work the ship visibly; they sit (tier 0).
- Resting or waiting at sea passes the time but does not move the ship.
- The float (how deep each hull sits) and the stations were measured in the
  engine with collision rays; the Tamriel Data hulls were checked without
  their textures, so the waterline on those three may want a few units.
- The harbour menu is plain `openmw.ui`: click a row, or press its number.
- Without FLOW, the bigger ships can only be boarded from a quay or jetty at
  deck height: nothing yet puts a way aboard over the side.
- At the tiller the pose is Core's standing vessel pose: no hand on the bar
  yet (a Back to Work `fleet_tiller` job is the natural next step).
- The station cards name the actions ([Move Forward] ...), not the keys bound
  to them.
- The HUD names the wind's bearing in words; there is no drawn arrow.
- Stormrider's luffing "flag" sound near the closest point is not played (no
  such sound in the base game).
