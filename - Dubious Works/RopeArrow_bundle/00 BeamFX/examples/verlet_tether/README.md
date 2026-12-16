# Verlet tether smoke-test fixture

This is an optional visual fixture, not part of normal BeamFX startup. Enable
`examples/verlet_tether/verlet_tether.omwscripts` as an additional content file
to draw a 16-segment sagging tether in front of the first player.

The fixture exercises fixed stepping, pause, moving pins, interpolation,
teleport translation, API 1.9 retained-path point replacement,
space-generation recreation, and provider-session reconstruction. It owns no
gameplay or saved state and performs no collision.

Edit the `appearance` table in `global.lua` to smoke-test `filament`, `trail`,
`electric`, or `plasma` styles. Disable the fixture for normal play.
