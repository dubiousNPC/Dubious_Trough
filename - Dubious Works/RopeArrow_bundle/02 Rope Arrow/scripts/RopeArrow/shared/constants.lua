---@omw-context none

-- Consumer-owned declaration of the registration contract exported by Arrow Stick.
---@class openmw.interfaces
---@field ArrowStickAnchorProvider_v1? RopeArrow.AnchorRegistry

---@class RopeArrow.AnchorRegistry
---@field registerProjectile fun(policy: table): table|nil, string|nil
---Added by Arrow Stick's PLAYER script in the build shipped with Rope Arrow.
---@field setRenderImpactPrototype? fun(recordId: string, enabled: boolean): boolean

local anchorProvider = require("scripts.ArrowStick.anchorProvider")

local constants = {
    MILESTONE = 4,
    CONTRACT_VERSION = 1,
    SETTINGS_SCHEMA_VERSION = 1,
    -- 2 (step 10): the rope length GLOBAL accepted the anchor with.
    DESCRIPTOR_SCHEMA_VERSION = 2,
    SAMPLE_SCHEMA_VERSION = 1,
    CORRECTION_SCHEMA_VERSION = 1,
    -- 2 (step 4): mount results carry the climb limits GLOBAL accepted the grab
    -- with. 3 (step 7): the limits add mantleRopeGap. 4 (reach setting
    -- proposal, 2026-10-08): the limits add mantleReach. Progress results
    -- share the version and keep their keys.
    MOUNT_RESULT_SCHEMA_VERSION = 4,
    MOVEMENT_REJECTION_SCHEMA_VERSION = 1,
    -- GLOBAL's save data (step 10, persistence design 5.2).
    GLOBAL_SAVE_SCHEMA_VERSION = 1,
    -- PLAYER's save data: 6 (step 10) adds the attachment and ownedSlowFall.
    PLAYER_SAVE_SCHEMA_VERSION = 6,
    REATTACH_SCHEMA_VERSION = 1,

    ROPE_ARROW_RECORD_ID = "ropearrow_arrow_01",

    GLOBAL_INTERFACE = "RopeArrowGlobal_v1",
    PLAYER_INTERFACE = "RopeArrowPlayer_v1",

    ANCHOR_EVENT = anchorProvider.ANCHOR_EVENT,
    DESCRIPTOR_EVENT = "RopeArrow_AnchorDescriptor_v1",
    SAMPLE_EVENT = "RopeArrow_RopeSample_v1",
    CORRECTION_EVENT = "RopeArrow_PlayerCorrection_v1",
    MOUNT_RESULT_EVENT = "RopeArrow_MountResult_v1",
    CLIMB_PROGRESS_EVENT = "RopeArrow_ClimbProgress_v1",
    CLIMB_PROGRESS_RESULT_EVENT = "RopeArrow_ClimbProgressResult_v1",
    MOVEMENT_REJECTED_EVENT = "RopeArrow_MovementRejected_v1",
    -- GLOBAL to PLAYER: the rope's arrow was activated with arrowActivation
    -- "ask", and OpenMW's pick-up is held. PLAYER to GLOBAL: pick it up.
    ARROW_CHOICE_EVENT = "RopeArrow_ArrowChoice_v1",
    ARROW_PICK_UP_EVENT = "RopeArrow_ArrowPickUp_v1",
    -- PLAYER to GLOBAL after a load: re-attach at this pose (design 8.4).
    REATTACH_EVENT = "RopeArrow_Reattach_v1",
    -- Step 7 (mantle design section 6): PLAYER's mantle requests, and GLOBAL's
    -- answer to a start or a cancel. A finish or an abort is answered with the
    -- mount result.
    MANTLE_EVENT = "RopeArrow_Mantle_v1",
    MANTLE_RESULT_EVENT = "RopeArrow_MantleResult_v1",
    -- Design 6.6, the anchor contract: another mod (Hookshot's dart) asks for
    -- a rope at a point it has planted; one rope arrow from the player's
    -- inventory is placed there as the anchor, exactly as a shot would.
    LEAVE_ROPE_EVENT = "RopeArrow_LeaveRope_v1",
    LEAVE_ROPE_RESULT_EVENT = "RopeArrow_LeaveRopeResult_v1",
    MANTLE_SCHEMA_VERSION = 1,
    MANTLE_RESULT_SCHEMA_VERSION = 1,
    -- F15 (#28, PROPOSAL R2.7, R3.4, R3.7): PLAYER to GLOBAL, a rope sleeps,
    -- with its wake box, or that sleep ended; GLOBAL to PLAYER, an object
    -- entered or was used in the box. Each carries the sleep's identity.
    SLEEP_EVENT = "RopeArrow_RopeSleep_v1",
    SLEEP_CANCEL_EVENT = "RopeArrow_RopeSleepCancel_v1",
    WAKE_EVENT = "RopeArrow_RopeWake_v1",
    SLEEP_SCHEMA_VERSION = 1,
    -- The wake box is the sleeping rope's bounds padded by its clearance and
    -- this margin: a provisional early warning, not a guaranteed distance.
    SLEEP_WAKE_MARGIN = 16,

    MIN_LINK_COUNT = 12,
    MAX_LINK_COUNT = 32,
    MIN_ACTIVE_LINK_COUNT = 2,
    MIN_POINT_COUNT = 3,
    MAX_POINT_COUNT = 33,
    MAX_ACTIVE_ROPES = 2,
    MAX_DEPLOYED_ROPES = 32,
    MIN_ROPE_LENGTH = 256,
    MAX_ROPE_LENGTH = 2048,
    MAX_LINK_LENGTH = 192,
    MAX_SAMPLE_PATH_LENGTH = 2304,
    MAX_POINT_ANCHOR_DISTANCE = 2304,
    MAX_SAMPLE_ANCHOR_ERROR = 16,
    SAMPLE_TTL = 0.5,
    SAMPLE_LEASE_SECONDS = 1,
    MAX_SAMPLE_EVENT_RATE = 45,
    SAMPLE_EVENT_BURST = 4,
    MAX_CORRECTION_DISTANCE = 256,
    CORRECTION_TTL = 0.25,
    MOUNT_PENDING_TIMEOUT = 0.75,
    MOUNT_TELEPORT_GRACE = 0.75,
    MOUNT_PLACEMENT_TOLERANCE = 0.5,
    MOUNT_QUERY_BUDGET = 4096,
    MOUNT_CHEST_HEIGHT = 96,
    MOUNT_BODY_OFFSET = 24,
    MAX_BODY_OFFSET = 192,
    BODY_LIFT_START_OFFSET = 96,
    BODY_LIFT_PER_OFFSET = 1.25,
    BODY_OFFSET_STEP = 12,
    -- W14 (tracker B20; the clearance-widths proposal, R6.3 and R7): after the
    -- planner's or the grab's first certified radius in steps of 12, the radius
    -- this much nearer the rope, checked on a cast that answers at most this
    -- many queries, with the collision shape only.
    MOVE_RADIUS_HALF_STEP = 6,
    MOVE_HALF_STEP_QUERY_BUDGET = 384,
    BODY_OFFSET_SPEED = 36,
    -- Teleport only a checked radial leg; split at the lift corner (96).
    BODY_OFFSET_TELEPORT_MAX_STEP = 96,
    BODY_OFFSET_TELEPORT_CONFIRM_DISTANCE = 0.5,
    BODY_OFFSET_AUTHORITY_TOLERANCE = 2,
    BODY_OFFSET_CHECK_INTERVAL = 0.15,
    -- After a plan that changed nothing (no adjustment, not blocked), the next
    -- comes this much later while the climb goes on (2026-12-16: a moving
    -- plan is ~180 queries; engine collision and the descent's own per-frame
    -- corridor keep guarding in between).
    BODY_OFFSET_CHECK_INTERVAL_SETTLED = 0.3,
    BODY_OFFSET_REACHED_TOLERANCE = 0.5,
    BODY_CLEARANCE_HALF_WIDTH = 48,
    BODY_CLEARANCE_HEIGHT = 160,
    BODY_CLEARANCE_HORIZONTAL_SCALE = 0.5,
    BODY_CLEARANCE_SKIN = 2,
    BODY_CLEARANCE_RETRACT_DELAY = 0.8,
    BODY_CLEARANCE_RETRACT_MARGIN = 6,
    BODY_CLEARANCE_STALL_TIME = 0.6,
    BODY_CLEARANCE_RETRY_DELAY = 0.6,
    -- The placement check on every teleport (tracker B20; the clearance-widths
    -- proposal, R2.2): thin rays on lines at most this far apart across the
    -- move, from the body inset by this much, at most this many per check
    -- (past it the answer is unknown).
    PLACEMENT_RAY_SPACING = 8,
    PLACEMENT_INSET = 0.5,
    PLACEMENT_QUERY_BUDGET = 1024,
    -- Native traversal holds this close to the farthest arclength GLOBAL
    -- currently accepts, instead of outrunning it.
    CLIMB_AUTHORITY_MARGIN = 2,
    -- The fly-speed formula is an estimate; a live trace climbed well above it.
    -- Observed travel per command corrects it. Samples outside the range are
    -- partly blocked frames or teleports and say nothing about free speed. The
    -- rate settles within a few frames even at 10-15 FPS.
    CLIMB_SPEED_SCALE_RATE = 0.5,
    CLIMB_SPEED_SAMPLE_MINIMUM = 0.5,
    CLIMB_SPEED_SAMPLE_MAXIMUM = 3,
    CLIMB_SPEED_SAMPLE_DEADBAND = 0.05,
    CLIMB_SPEED_SAMPLE_FRAME_VARIATION = 0.2,
    -- B26 (#47): each reading of the engine's speed is at most its ratio to
    -- the estimate; the second highest of the last this many, each within
    -- this span (seconds) of the one before, is the measurement.
    CLIMB_SPEED_READINGS = 4,
    CLIMB_SPEED_READING_SPAN = 0.25,
    -- A rejoin corrects sideways drift. While climbing input is held it may not
    -- move the actor back along the rope by more than this while GLOBAL's reach
    -- can still catch up; the controller holds instead.
    CLIMB_REJOIN_ALONG_TOLERANCE = 2,
    MOUNT_LOS_TOLERANCE = 8,
    MOUNT_TARGET_TOLERANCE = 0.5,
    MOUNT_GEOMETRY_TOLERANCE = 1,
    MOUNT_PLAYER_LATENCY_TOLERANCE = 16,
    MOUNT_CONFIRM_DISTANCE = 8,
    CLIMB_INPUT_DEADZONE = 0.05,
    CLIMB_MAX_FRAME_DT = 0.1,
    CLIMB_SMOOTH_WINDOW = 24,
    CLIMB_TANGENT_SPAN = 16,
    CLIMB_CORRECTION_INTERVAL = 0.25,
    CLIMB_CORRECTION_THRESHOLD = 12,
    CLIMB_ENGINE_CONTROL_MAGNITUDE = 0.8,
    CLIMB_ENGINE_LOOKAHEAD = 24,
    CLIMB_ENGINE_PATH_TOLERANCE = 32,
    CLIMB_ENGINE_ALIGNMENT_TOLERANCE = 0.1,
    -- Within this sine of vertical, in the plane the actor pitches in, a route
    -- keeps its pitch side (look up or look down) instead of following the sign
    -- of its rope kinks. The side follows the rope's lean over
    -- CLIMB_VERTICAL_SPAN once that exceeds CLIMB_VERTICAL_SUSTAINED_LEAN, where
    -- link kinks have averaged out. Otherwise it changes only when the drift it
    -- cannot correct reaches CLIMB_VERTICAL_SIDE_ERROR, half the rejoin threshold.
    CLIMB_VERTICAL_LEAN = 0.25,
    CLIMB_VERTICAL_SPAN = 96,
    CLIMB_VERTICAL_SUSTAINED_LEAN = 0.04,
    CLIMB_VERTICAL_SIDE_ERROR = 6,
    -- OpenMW 0.51 reads actor yaw back from the rotated forward vector
    -- (Misc::toEulerAnglesXZ). Pitched straight up or down that vector has no
    -- horizontal part beyond float rounding, and the yaw read back is noise, up to
    -- 177 degrees wrong. Traversal pitch stops this far short of vertical, where
    -- the yaw reads back within 0.0001 radians; travel leans by the same amount.
    CLIMB_TRAVERSAL_PITCH_MARGIN = 0.002,
    CLIMB_ORBIT_CONTROL_MAGNITUDE = 0.6,
    -- B1 (#1): circling leans in by the radius error over this distance, so
    -- the tangent steps and the published position's lag cannot spiral out.
    -- Measured on the engine kernel: 26.1 at the widest at 60 fps async,
    -- 27.7 at 30, against 50 to 72 without.
    CLIMB_ORBIT_RADIUS_LOOKAHEAD = 12,
    CLIMB_ORBIT_PROGRESS_ANGLE = 0.05,
    CLIMB_ORBIT_MAX_ANGULAR_SPEED = 8,
    CLIMB_ORBIT_ANGLE_TOLERANCE = 0.2,
    CLIMB_PROGRESS_INTERVAL = 0.1,
    CLIMB_PROGRESS_TIMEOUT = 0.35,
    CLIMB_PROGRESS_POSITION_TOLERANCE = 16,
    CLIMB_MAX_ENGINE_FRAME_DT = 0.2,
    CLIMB_RECOVERY_SEARCH_RADIUS = 160,
    CLIMB_GRAVITY_SUPPRESSION_MAGNITUDE = 10,
    CLIMB_GRAVITY_RESTORE_RETRY_INTERVAL = 0.25,
    CLIMB_PENDING_TIMEOUT = 0.35,
    CLIMB_TARGET_TOLERANCE = 0.75,
    CLIMB_ARCLENGTH_TOLERANCE = 8,
    CLIMB_MAX_AUTHORITY_ELAPSED = 0.5,
    CLIMB_AUTHORITY_POSITION_TOLERANCE = 48,
    CLIMB_CAMERA_FOCUS_HEIGHT = 80,
    CLIMB_CAMERA_SMOOTH_RATE = 12,
    CLIMB_CAMERA_DEFAULT_DISTANCE = 144,
    CLIMB_CAMERA_MIN_DISTANCE = 64,
    CLIMB_CAMERA_MAX_DISTANCE = 320,
    CLIMB_CAMERA_MIN_PITCH = -0.65,
    CLIMB_CAMERA_MAX_PITCH = 1.2,
    CLIMB_CAMERA_MOUSE_SPEED = 0.003,
    CLIMB_CAMERA_CONTROLLER_SPEED = 2.5,
    CLIMB_CAMERA_ZOOM_STEP = 12,
    CLIMB_CAMERA_COLLISION_RADIUS = 8,
    CLIMB_CAMERA_COLLISION_SKIN = 4,
    CLIMB_CAMERA_MIN_COLLISION_DISTANCE = 8,
    CLIMB_CAMERA_COLLISION_RECOVERY_RATE = 6,
    CLIMB_CAMERA_RELEASE_TIMEOUT = 0.25,
    CLIMB_CAMERA_RELEASE_RETRY = 0.25,
    CLIMB_CAMERA_RELEASE_TOLERANCE = 0.001,
    TOP_DISMOUNT_TRIGGER_DISTANCE = 32,
    DESCENT_GROUND_PROBE_DISTANCE = 48,
    TOP_GROUND_PROBE_ABOVE = 48,
    TOP_GROUND_PROBE_BELOW = 128,
    TOP_GROUND_PROBE_RADIUS = 8,
    TOP_MIN_GROUND_NORMAL_Z = 0.5,
    -- Land above the floor so the conservative foot envelope clears it;
    -- native gravity settles the player after the mounted effect is removed.
    TOP_LANDING_SKIN = 32,
    -- On sloped ground the landing also rises by what the ground rises across
    -- the checked box's half-width (tracker B13), up to this much; GLOBAL's
    -- height bound allows it.
    TOP_LANDING_RISE_LIMIT = 72,
    TOP_LANDING_XY_TOLERANCE = 2,
    TOP_LANDING_MIN_Z_OFFSET = -128,
    TOP_LANDING_MAX_Z_OFFSET = 48,
    TOP_LANDING_DISTANCES = { 24, 56, 80 },
    -- Persistence design 10.2. OpenMW 0.51 keeps a 3x3 grid of 8192-unit
    -- exterior cells active and recentres it, in the same frame, once the
    -- player is more than 5120 from its centre on an axis. Every point within
    -- 7168 of the player on both horizontal axes is therefore in an active cell
    -- (components/misc/constants.hpp, mwworld/scene.cpp).
    ACTIVE_AREA_PLAYER_REACH = 7168,
    -- Spatial padding below that reach, not a travel allowance.
    ACTIVE_QUERY_RESERVE = 256,
    -- Every rope and controller collision query in an exterior keeps both
    -- endpoints, padded by its radius, within this of the player on each
    -- horizontal axis.
    ACTIVE_QUERY_EXTENT = 6912,
    -- An exterior rope is live (simulated, published, climbable) from the
    -- player within the enter radius of its knot on both horizontal axes, until
    -- either axis passes the exit radius. Policy, not engine data: a sample may
    -- reach MAX_POINT_ANCHOR_DISTANCE from the knot, leaving 768 below the
    -- player's reach. An interior is live as a whole.
    ACTIVE_ROPE_EXIT_RADIUS = 4096,
    ACTIVE_ROPE_ENTER_RADIUS = 3584,
    -- World::feetToGameUnits: OpenMW rounds 21.33 units per foot up, as
    -- Morrowind did; Telekinesis extends the activation reach by this much.
    TELEKINESIS_UNITS_PER_FOOT = 22,
    -- A held pick-up is offered only for a press this recent; GLOBAL answers
    -- in the next event batch.
    ARROW_PRESS_MAX_AGE = 0.5,
    -- B28's C: a rope whose rendering build meets only unknown answers is
    -- built with physics rays after this much eligible time (revision 3's R3.3).
    CONTACT_FALLBACK_WAIT = 2,
    -- Re-attachment after a load (persistence design 8, 9). The timeout counts
    -- only active, unpaused simulation time; retries do not restart it.
    REATTACH_TIMEOUT = 3,
    REATTACH_RETRY_INTERVAL = 0.1,
    GLOBAL_REATTACH_WINDOW = 10,
    REATTACH_ADMISSION_DISTANCE = 48,
    -- The drift down: a mod-owned SlowFall. Any SlowFall resets the fall height
    -- on every physics step (mtphysics.cpp land()), which is what makes it safe.
    SAFE_DESCENT_SLOW_FALL = 10,
    SAFE_DESCENT_GROUNDED_TIME = 0.25,
    -- The mantle (step 7; mantle design, sections 5 and 9). Starting values for
    -- testing, not owner decisions, except the rope-to-edge distance and the
    -- hand reach, which are the mantleRopeGap and mantleReach settings. Reach
    -- is measured from the fixed chest height until step 8; its default and
    -- range (owner, 2026-10-08).
    MANTLE_REACH = 96,
    MANTLE_REACH_MINIMUM = 64,
    MANTLE_REACH_MAXIMUM = 128,
    MANTLE_LOCAL_ROPE_ABOVE = 192,
    MANTLE_LOCAL_ROPE_BELOW = 32,
    MANTLE_ROPE_GAP_MINIMUM = 48,
    MANTLE_ROPE_GAP_MAXIMUM = 192,
    MANTLE_EDGE_MIN_HEIGHT = -32,
    -- The columns run from here to the reach rounded up to a whole step.
    MANTLE_COLUMN_FIRST = -64,
    MANTLE_COLUMN_STEP = 16,
    -- The scan starts above the highest reachable top (chest + reach) by one
    -- column step at the steepest eligible slope (16 * tan 70 = 44) plus 8
    -- (revision 5, G1).
    MANTLE_SCAN_ABOVE_REACH = 52,
    MANTLE_SCAN_BELOW_FEET = 32,
    MANTLE_SCAN_CONTINUATIONS = 2,
    -- cos 70: eligibility to be a top only; standing is the engine's 46.
    MANTLE_TOP_MIN_NORMAL_Z = 0.3420201433256687,
    MANTLE_SAME_SURFACE = 4,
    -- The mantle's tuning (the menu's "Climbing over ledges: tuning", PLAYER's
    -- search only; constants.defaultClearanceSettings). A walkable landing
    -- hit may sit this far above the edge's plane.
    MANTLE_LANDING_STEP = 16,
    MANTLE_MIN_EDGE_RISE = 16,
    MANTLE_MAX_REFINED_EDGES = 3,
    MANTLE_REFINEMENT_SAMPLES = 3,
    MANTLE_OFFER_DRIFT = 16,
    MANTLE_OFFER_AIM = math.rad(30),
    -- Automatic takes a ledge beside the rope (situation B) after the player
    -- has hung still facing it this long, with no message (simulation
    -- seconds; owner's decision, tracker B16 option 2, 2026-10-07).
    MANTLE_AUTOMATIC_WAIT = 1.0,
    MANTLE_BEND_ANGLE = math.rad(30),
    MANTLE_BEND_SPAN = 24,
    MANTLE_BEND_STEP = 8,
    MANTLE_BEND_MIN_HORIZONTAL = 0.2,
    MANTLE_WALL_NORMAL_Z = 0.7,
    MANTLE_MAX_OUTWARD = 64,
    MANTLE_CROSS_CLEARANCE = 24,
    -- A stand's crossing also clears the landing's rise across the checked
    -- half-width (a 46-degree roof: 25), up to this much (the menu's default;
    -- at most MANTLE_SLOPE_RISE_MAXIMUM).
    MANTLE_SLOPE_RISE_LIMIT = 32,
    MANTLE_SLOPE_RISE_MAXIMUM = 64,
    -- PLAYER refuses a stand crossing higher than this above the edge (the
    -- menu's default). GLOBAL allows any the menu can reach: 24 above the
    -- highest landing range plus the highest slope rise.
    MANTLE_CROSSING_LIMIT = 120,
    MANTLE_CROSSING_LIMIT_MAXIMUM = 24 + 128 + 64,
    MANTLE_PUSH_MARGIN = 8,
    -- A stand's landing past the body's reach and the arrival's tolerance
    -- (the owner's "Body's own size + 8", 2026-10-16).
    MANTLE_LANDING_MARGIN = 2,
    -- OpenMW's default actor pathfind half extents (settings-default.cfg),
    -- used when the actor's bounds cannot be read.
    MANTLE_DEFAULT_HALF_EXTENT_X = 29.28,
    MANTLE_DEFAULT_HALF_EXTENT_Y = 28.48,
    MANTLE_DEFAULT_HALF_EXTENT_Z = 66.5,
    -- The rise's headroom rays (tracker B17; the owner's choice 1): a grid at
    -- most this far apart over the body's outline, inset from its sides.
    MANTLE_HEADROOM_SPACING = 8,
    MANTLE_HEADROOM_INSET = 0.5,
    -- The headroom ring's room for the body's drift off the leg's line beyond
    -- the turned envelope (the owner's choice 2, revision 4).
    MANTLE_HEADROOM_MARGIN = 2,
    -- After a blocked rise, its edge is not offered again until the feet move
    -- this far from where the return left them (the owner's choice H2).
    MANTLE_BLOCKED_HOLD_DISTANCE = 8,
    -- A landing hit farther than this from the edge's height is not its
    -- top (the menu's default; at most MANTLE_LANDING_RANGE_MAXIMUM).
    MANTLE_LANDING_RANGE = 64,
    MANTLE_LANDING_RANGE_MAXIMUM = 128,
    MANTLE_LANDING_RADIUS = 8,
    MANTLE_SURFACE_PROBE_ABOVE = 192,
    MANTLE_FINISH_SPAN = 256,
    MANTLE_FINISH_STEP = 12,
    MANTLE_SLOPE_MAX_HEIGHT = 128,
    -- The crossing's horizontal travel may exceed the reach by a stand's push
    -- (49) plus 15.
    MANTLE_TRAVEL_BEYOND_REACH = 64,
    MANTLE_ARRIVAL_HORIZONTAL = 6,
    MANTLE_ARRIVAL_VERTICAL = 4,
    MANTLE_RISE_ARRIVAL = 2,
    MANTLE_MIN_PROGRESS = 2,
    MANTLE_PROGRESS_WINDOW = 0.5,
    MANTLE_LATERAL_ERROR = 24,
    MANTLE_SINK_DROP = 12,
    MANTLE_MIN_SPEED = 16,
    MANTLE_ROUTE_TOLERANCE = 1,
    MANTLE_COMPLETION_ABOVE = 8,
    MANTLE_COMPLETION_BELOW = 56,
    MANTLE_COMPLETION_DROP = 32,
    MANTLE_ABORT_RECOVERY = 12,
    MANTLE_TIME_FACTOR = 2,
    MANTLE_TIME_MARGIN = 1,
    MANTLE_EXPIRY_MARGIN = 1,
    -- F2 stage 2, the mantle's finish (PROPOSAL R7.1 to R10.4). OpenMW's
    -- default physics step (mDefaultPhysicsDt; OPENMW_PHYSICS_FPS changes it,
    -- outside these rules' assumptions), and the engine's cap on a wall frame
    -- before the time scale multiplies it (engine.cpp:1029-1035).
    PHYSICS_STEP = 1 / 60,
    ENGINE_FRAME_CAP = 0.2,
    -- The margin for the native speed in the travel estimate and its bound
    -- (R9.1).
    MANTLE_SPEED_MARGIN = 0.1,
    -- The settle (R9.2, R10.2): neutral frame time worth 1.1 steps, then two
    -- frames; readiness must come within 1.0 s of entering the stage.
    MANTLE_SETTLE_STEPS = 1.1,
    MANTLE_SETTLE_FRAMES = 2,
    MANTLE_SETTLE_LIMIT = 1,
    -- M2's plan (R7.1, R7.2): a hang of at most 1.0 s, only when the hang
    -- point is more than 16 above the rise's start; a boosted finish at most
    -- 400 u/s.
    MANTLE_MAX_HANG = 1,
    MANTLE_HANG_MIN_APPROACH = 16,
    MANTLE_MAX_FINISH_SPEED = 400,
    -- The budget's two branches (R10.1): M2's finish pays at least the
    -- mantle clip's 0.4 s, plus 2 s; a legacy plan pays its route at the
    -- planned speed, plus 2 s for the stop and the settle it shares with M2
    -- (O18's third option).
    MANTLE_CLIP_TIME = 0.4,
    MANTLE_FINISH_ALLOWANCE = 2,
    MANTLE_LEGACY_ALLOWANCE = 2,
    -- M2 (R6.1, R6.2, R6.3; O13, O19): the hang's time; the ledge hang's
    -- hands above the feet on the normal and the beast model (measured on the
    -- pinned files); how long past the mantle clip's planned end the release
    -- may wait for it.
    MANTLE_HANG_TIME = 0.4,
    MANTLE_HANG_HAND_HEIGHT = 118,
    MANTLE_HANG_HAND_HEIGHT_BEAST = 126,
    MANTLE_CLIP_WAIT_MARGIN = 0.5,
    -- R7.8: a boost needing more Levitate points than this is out of range
    -- (a sanity bound on the integer; 400 u/s at Speed 0, unencumbered, needs
    -- a total of 168).
    MANTLE_BOOST_MAXIMUM = 1000,
    -- O12: the finish speed, a menu setting from 150 to 400 u/s.
    MANTLE_FINISH_SPEED = 300,
    MANTLE_FINISH_SPEED_MINIMUM = 150,
    MANTLE_FINISH_SPEED_MAXIMUM = 400,
    MANTLE_REPLY_TIMEOUT = 0.35,
    MANTLE_REFUSAL_RADIUS = 32,
    MANTLE_REFUSAL_TIME = 1.2,
    -- The steep message waits this long for a top exit, rejoin or detour to
    -- move the player instead (decision 7); the top exit is tried in the same
    -- frame as the search, the planner every 0.15 s.
    MANTLE_STEEP_SETTLE = 0.3,
    -- The mantle trace keeps this many searches; a refusal of situation A is
    -- written to openmw.log again only when it changes, or after this long.
    MANTLE_TRACE_LENGTH = 32,
    MANTLE_LOG_REPEAT = 5,
    MANTLE_LOG_LINES = 8,
    MANTLE_SEARCH_INTERVAL = 0.15,
    MANTLE_QUERY_BUDGET = 2048,
    -- The narrow-ledge landing (tracker B18; proposal revision 4, section 5):
    -- a stand on a ledge narrower than the body, tried only after the whole
    -- search found no plan. The least contiguous support under the body
    -- (the menu's default, owner 2026-10-07).
    MANTLE_NARROW_MIN_FOOTING = 16,
    MANTLE_NARROW_MIN_FOOTING_MINIMUM = 4,
    MANTLE_NARROW_MIN_FOOTING_MAXIMUM = 56,
    -- GLOBAL lets a stand finish with the body's centre at most this far
    -- outside the edge (the per-shape proposal, G1): the largest default
    -- reach (40.85) less the default footing (16) is 24.85.
    MANTLE_NARROW_MAX_OUTSIDE = 25,
    -- Only on a nearly flat ledge: the edge's plane within about 10 degrees.
    MANTLE_NARROW_FLAT_NORMAL_Z = 0.985,
    -- The support scan: thin rays down every 2 along u (1, 3, 5 ... past the
    -- edge), each boundary bisected to 0.5; each ray from this far above the
    -- body's top over the crossing to this far below the edge's plane.
    MANTLE_NARROW_DEPTH_SPACING = 2,
    MANTLE_NARROW_DEPTH_PRECISION = 0.5,
    MANTLE_NARROW_PROBE_MARGIN = 8,
    MANTLE_NARROW_PROBE_BELOW = 64,
    -- The rear hint rays start this far past the edge, at these heights above
    -- its top.
    MANTLE_NARROW_REAR_START = 0.5,
    MANTLE_NARROW_REAR_HEIGHTS = { 8, 66, 125 },
    -- The crossing's volume check is trimmed this much at the back; the rear
    -- slab's thin rays cover the rest, this far apart along the edge and in
    -- height.
    MANTLE_NARROW_TRIM = 12,
    MANTLE_NARROW_SLAB_LATERAL_SPACING = 4,
    MANTLE_NARROW_SLAB_VERTICAL_SPACING = 8,
    -- Kept between a wall and the body's envelope with its skin.
    MANTLE_NARROW_WALL_MARGIN = 1,
    -- The edge's own line (edge-direction proposal revision 2, 4.1): measured
    -- at the body's half width either side, each boundary bisected until its
    -- bracket is this long, within the half width times tan of the nominal
    -- angle plus the margin (about 22 degrees admitted, not a gate). Measured
    -- again where the landing goes when that lies farther than this along
    -- the edge from the first measurement's middle.
    MANTLE_NARROW_EDGE_PRECISION = 0.25,
    MANTLE_NARROW_EDGE_ANGLE = math.rad(20),
    MANTLE_NARROW_EDGE_MARGIN = 2,
    MANTLE_NARROW_EDGE_REMEASURE = 2,
    MAX_FUTURE_SKEW = 0.1,
    MAX_SAFE_INTEGER = 9007199254740991,
    MAX_ABS_COORDINATE = 1000000000000,
    MAX_ROPE_ID_BYTES = 96,
}

assert(constants.ACTIVE_QUERY_EXTENT
    == constants.ACTIVE_AREA_PLAYER_REACH - constants.ACTIVE_QUERY_RESERVE)
assert(constants.ACTIVE_ROPE_ENTER_RADIUS < constants.ACTIVE_ROPE_EXIT_RADIUS
    and constants.ACTIVE_ROPE_EXIT_RADIUS + constants.MAX_POINT_ANCHOR_DISTANCE
        < constants.ACTIVE_QUERY_EXTENT)

-- Wider routes rise as well as moving out: a horizontal-only outset leaves
-- the feet below a diagonal hillside. Derived in shared geometry so GLOBAL
-- validates the same bounded route without a separately trusted lift field.
function constants.bodyLift(body_offset)
    return math.max(0, (body_offset or constants.MOUNT_BODY_OFFSET)
        - constants.BODY_LIFT_START_OFFSET) * constants.BODY_LIFT_PER_OFFSET
end

function constants.defaultSettings()
    return {
        schemaVersion = constants.SETTINGS_SCHEMA_VERSION,
        recordId = constants.ROPE_ARROW_RECORD_ID,
        ropeLength = 1200,
        linkCount = 32,
        activeRopeLimit = 2,
        deployedRopeLimit = 8,
        grabRadius = 96,
        climbSpeed = 160,
        descentSpeed = 200,
        -- Step 7: the menu's "Ledge distance from the rope" (owner, 2026-10-06).
        mantleRopeGap = 96,
        -- The menu's "Ledge reach" (owner, 2026-10-08).
        mantleReach = constants.MANTLE_REACH,
        sampleRate = 30,
        allowUnderwater = false,
        debug = false,
    }
end

-- PLAYER-only sizes from the menu, in game units: the obstacle checks and the
-- mantle's tuning. GLOBAL repeats no collision query and never reads them. The
-- obstacle-check defaults reproduce the checks as they were before the menu
-- existed.
function constants.defaultClearanceSettings()
    return {
        clearanceHeight = constants.BODY_CLEARANCE_HEIGHT,
        clearanceFootAllowance = 0,
        clearanceClimbWidth = constants.BODY_CLEARANCE_HALF_WIDTH * constants.BODY_CLEARANCE_HORIZONTAL_SCALE,
        clearanceMoveWidth = constants.BODY_CLEARANCE_HALF_WIDTH,
        -- B20 (W1): the move width from the collision shape; "fixed" uses
        -- clearanceMoveWidth, as before.
        clearanceMoveWidthMode = "collision_shape",
        clearanceRetractMargin = constants.BODY_CLEARANCE_RETRACT_MARGIN,
        clearanceLookahead = constants.CLIMB_ENGINE_LOOKAHEAD,
        clearanceMovePrecision = "coarse",
        clearanceBodyFloor = "collision_box",
        mantleLandingStep = constants.MANTLE_LANDING_STEP,
        mantleSlopeRise = constants.MANTLE_SLOPE_RISE_LIMIT,
        mantleLandingRange = constants.MANTLE_LANDING_RANGE,
        mantleCrossingLimit = constants.MANTLE_CROSSING_LIMIT,
        mantleMinFooting = constants.MANTLE_NARROW_MIN_FOOTING,
        -- F2 O12: M2's finish speed, PLAYER's alone (GLOBAL checks the
        -- plan's bounds).
        mantleFinishSpeed = constants.MANTLE_FINISH_SPEED,
    }
end

-- F17 (Rope Arrow #41; the F17 proposal's section 6, the owner's O3 and O4):
-- the rope's light from the menu, which GLOBAL publishes on every visual
-- segment. The two numbers are percentages that shape only the fixed light;
-- BeamFX takes them as fractions.
function constants.defaultAppearanceSettings()
    return {
        lighting = "scene",
        shadingStrength = 70,
        highlightWidth = 50,
    }
end

function constants.registrationPolicy()
    return {
        schemaVersion = anchorProvider.API_VERSION,
        consumerId = "ropearrow",
        recordId = constants.ROPE_ARROW_RECORD_ID,
        bypassStickChance = true,
        surfacePolicy = "static_terrain_only",
        despawnPolicy = "consumer_owned",
        eventName = constants.ANCHOR_EVENT,
    }
end

return constants
