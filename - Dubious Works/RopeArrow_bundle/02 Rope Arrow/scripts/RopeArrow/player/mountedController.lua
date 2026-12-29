---@omw-context player

local Controller = {}
-- Pure shared module, required at file scope: Controller.new is at Lua's
-- 200-locals limit.
local climbCore = require("scripts.RopeArrow.shared.climb_core")
local ViewSplit = require("scripts.RopeArrow.shared.view_split")

-- First-person free look (2026-12-28): while mounted in first person the climb
-- owns the body's pitch and yaw and the view stays where the player looks
-- (view_split: the mouse read back from the controls before the climb writes
-- them, the view shown through the camera's extras after). Third person keeps
-- the orbit camera (Static: the split stands aside). On letting go the body
-- turns to the look, so the view does not jump. At file scope, the modules
-- passed in: Controller.new is at Lua's 200-local limit.
local FirstPersonView = {}
function FirstPersonView.before(phase, camera, self)
    if phase == "mounted" and camera.getMode() == camera.MODE.FirstPerson then
        if not ViewSplit.active() then ViewSplit.begin(camera.getPitch(), 0) end
        ViewSplit.read()
    elseif ViewSplit.active() then
        local look, yawOff = ViewSplit.finish()
        if look ~= nil then
            self.controls.yawChange = yawOff
            self.controls.pitchChange = look - self.rotation:getPitch()
        end
    end
end
function FirstPersonView.after(self)
    if ViewSplit.active() then
        ViewSplit.show(self.rotation:getPitch() + (self.controls.pitchChange or 0))
    end
end

-- Rope accessors return borrowed read-only values. Consume them synchronously;
-- retain only controller-owned attachment/authority data, never the rope state.
-- Construct per PLAYER script so all native APIs and cleanup ownership are local.
function Controller.new(dependencies)
    local async = require("openmw.async")
    local camera = require("openmw.camera")
    local core = require("openmw.core")
    local I = require("openmw.interfaces")
    local input = require("openmw.input")
    local nearby = require("openmw.nearby")
    local self = require("openmw.self")
    local types = require("openmw.types")
    local climbing = require("scripts.RopeArrow.shared.climbing")
    local ClimbClearance = require("scripts.RopeArrow.shared.climbClearance")
    local MantleSearch = require("scripts.RopeArrow.shared.mantleSearch")
    local deployment = require("scripts.RopeArrow.shared.ropeDeployment")
    local Mantle = require("scripts.RopeArrow.shared.mantle")
    local MantleFinish = require("scripts.RopeArrow.shared.mantleFinish")
    local constants = require("scripts.RopeArrow.shared.constants")
    local contracts = require("scripts.RopeArrow.shared.contracts")
    local discovery = require("scripts.RopeArrow.shared.discovery")
    local CameraRelease = require("scripts.RopeArrow.shared.cameraRelease")
    local anchorProvider = require("scripts.ArrowStick.anchorProvider")
    local Performance = require("scripts.RopeArrow.shared.performance")
    local MotionTrace = require("scripts.RopeArrow.shared.motionTrace")
    -- Cod3x's MODE field currently names the otherwise-empty ModeValues class.
    ---@class openmw.camera.ModeValues: openmw.camera.MODE
    local cameraModes = camera.MODE
    local observe = dependencies.observe
    local errors, settings = dependencies.errors, dependencies.settings
    -- PLAYER-only menu choices; climbRaceWeight is read at each grab.
    local choices = dependencies.choices
    -- Menu obstacle-check sizes; read into each attachment's clearance profile.
    local clearanceSettings = dependencies.clearanceSettings
    local bump, metric = dependencies.bump, dependencies.metric
    local finiteNumber, simulationTime = dependencies.finiteNumber, dependencies.now
    local worldPaused = dependencies.paused
    -- The combat-reaction observation (reactionObservation.lua), shared with
    -- the animation presenter (climbAnimation.lua), which this feeds and
    -- releases.
    local reactions = dependencies.reactions
    local presentation = dependencies.presentation
    local vector3, plainRay = dependencies.vector, dependencies.plainRay
    -- Whether a ray's padded endpoints stay in the active area (design 10.2, U2).
    local queryInside = dependencies.queryInside
    local STATIC_COLLISION_MASK = dependencies.collisionMask
    local CAMERA_CONTROL_TAG = "RopeArrowClimb"
    local framePerformance = Performance.new(core.getRealTime, "frame")
    local clearanceTrace = { enabled=false, entries={} }
    local motionTrace = MotionTrace.new()
    ---@type openmw.animation|nil
    local animationApi

    local mountState = {
        phase = "idle",
        climbGeneration = 1,
        sequence = 0,
        attachment = nil,
        movementOverrideOwned = false,
        gravitySuppressionOwned = false,
        -- The Levitate this script added and still owns; saved as a number.
        gravitySuppressionAmount = 0,
        -- The protective SlowFall this script added and still owns; saved as a
        -- number (persistence design 8.1, 9).
        slowFallOwned = false,
        slowFallAmount = 0,
        -- While set, a safe descent, or its cleanup, is still owed (advanceDrift).
        drift = nil,
        -- Phase "reattach_pending": the saved attachment being restored after a
        -- load, and its progress (design 8). lastReattach summarizes the last one.
        reattach = nil,
        lastReattach = nil,
        -- Step 5: the shared combat override, owned from the grab to the
        -- release; the stance held at the grab ("Weapon" or "Spell"); the
        -- restoreStance choice at that grab; a stance to ready once the view
        -- has settled, after a release or a load.
        combatOverrideOwned = false,
        stanceToRestore = nil,
        restoreStanceOption = nil,
        pendingStanceRestore = nil,
        pendingStanceSettled = false,
        lastGravityRestoreAttemptAt = -math.huge,
        lastControlAcquireError = nil,
        -- Retained only to restore saves made by the pre-override M3 build.
        capturedControls = nil,
        initialCameraMode = nil,
        expectedTeleport = false,
        expectedTeleportUntil = -math.huge,
        desiredArclength = nil,
        confirmedArclength = nil,
        confirmedOutward = nil,
        lastCorrectionAt = -math.huge,
        pendingCorrection = nil,
        lastProgressAt = -math.huge,
        pendingProgress = nil,
        -- The last GLOBAL rejection that matched a pending request; diagnostic.
        lastRejection = nil,
        -- The check that refused a grab on arrival (tracker B24), for the
        -- detach line; diagnostic.
        mountArrivalRefusal = nil,
        topDismountLatched = false,
        animationState = "idle",
        lastForwardInput = 0,
        lastBackwardInput = 0,
        lastLeftInput = 0,
        lastRightInput = 0,
        lastPositionError = nil,
        -- Measured native speed relative to the speed estimate, per direction.
        -- An engine property, not attachment state: it survives detaching. It
        -- is a ratio to an estimate that includes raceWeight, so a grab with a
        -- different race weight resets it.
        nativeSpeedScale = { climb = 1, slide = 1 },
        speedReadings = { direction = nil, at = -math.huge, count = 0, next = 1 },
        -- The race weight in the speed estimate since the last grab: 1 unless
        -- the climbRaceWeight choice was "on" (raceWeightOption) at that grab.
        raceWeight = 1,
        raceWeightOption = nil,
        -- The limits GLOBAL accepted this attachment with, from the mount result.
        limits = nil,
        -- Step 7 (mantle design): phase "mantling" runs mantle; a standing
        -- offer, edges refused recently, the steep message's state, and the
        -- last search's diagnostics.
        mantle = nil,
        mantleOffer = nil,
        mantleRefusals = {},
        -- Edges held after a blocked rise, each with the feet where the return
        -- left them (the rise headroom proposal, R5.2).
        mantleHolds = {},
        mantleSteep = nil,
        mantleSteepShownAt = nil,
        -- Why the top exit found no landing, logged once per position (feet
        -- and the reason kinds already printed there).
        topExitLog = nil,
        nextMantleSearchAt = nil,
        mantleStatus = {},
        -- The last searches and why each refused (mantleTraceText); the last
        -- refusal written to openmw.log; the climb's recent travel with Up
        -- held, for a climb the engine stops while the check passes.
        mantleTrace = {},
        mantleLogged = nil,
        climbWindow = nil,
        climbStalled = false,
        lastNativeTravel = nil,
        cameraProxy = {
            active = false,
            initialMode = nil,
            focus = nil,
            ---@type {x:number, y:number, z:number}|nil
            focusOffset = nil,
            orbitYaw = 0,
            orbitPitch = 0,
            distance = constants.CLIMB_CAMERA_DEFAULT_DISTANCE,
            collisionDistance = constants.CLIMB_CAMERA_DEFAULT_DISTANCE,
            viewYaw = 0,
            viewPitch = 0,
            modeControlDisabled = false,
            zoomDisabled = false,
        },
    }

    -- F2 stage 2's pieces of the controller share one table: this function
    -- is at Lua's limit of 200 local variables.
    local stage2 = {}
    -- F2 R9.1, R10.4: what each frame commanded, and the bound on the time
    -- the engine's physics carries, from this script's start. A load creates
    -- the script again, so a new history; a teleport clears its records.
    stage2.history = MantleFinish.newHistory(core.getSimulationTimeScale())

    local CONTROL_SWITCH_NAMES = {
        "Controls",
        "Fighting",
        "Jumping",
        "Magic",
        "ViewMode",
        "VanityMode",
    }

    local function playerPosition()
        local value = anchorProvider.plainVector(self.position)
        if value == nil and self.object ~= nil then
            value = anchorProvider.plainVector(self.object.position)
        end
        return value
    end

    local function actorDead()
        return types.Actor.isDead(self)
    end

    -- For the motion recorder: the hold that stopped this frame's movement, and
    -- the first body check that failed this frame. Both are reset each frame
    -- and change nothing the controller does.
    local function noteHold(name)
        mountState.frameHold = name
    end

    local function noteObstruction(source, blocker, from, to)
        if not motionTrace.enabled or mountState.frameObstruction ~= nil then return end
        local obstruction = MotionTrace.obstruction(blocker, from, to, mountState.clearanceProfile)
        if obstruction == nil then return end
        obstruction.source = source
        mountState.frameObstruction = obstruction
    end

    local function advanceClimbGeneration()
        if mountState.climbGeneration >= anchorProvider.MAX_SAFE_INTEGER then
            return false
        end
        mountState.climbGeneration = mountState.climbGeneration + 1
        mountState.sequence = 0
        return true
    end

    local function nextMountSequence()
        if mountState.sequence >= anchorProvider.MAX_SAFE_INTEGER then
            return nil
        end
        mountState.sequence = mountState.sequence + 1
        return mountState.sequence
    end

    local function restoreControls(captured)
        if captured == nil then
            return true
        end
        local player_api = types.Player
        if player_api == nil
            or type(player_api.setControlSwitch) ~= "function"
            or type(player_api.CONTROL_SWITCH) ~= "table"
        then
            bump("controlRestoreFailures")
            return false
        end
        local restored = true
        for _, name in ipairs(CONTROL_SWITCH_NAMES) do
            local key = player_api.CONTROL_SWITCH[name]
            local value = captured[name]
            if key ~= nil and type(value) == "boolean" then
                local ok = errors:attempt("player.restoreControls",
                    player_api.setControlSwitch,
                    self,
                    key,
                    value
                )
                if not ok then
                    restored = false
                end
            end
        end
        if not restored then
            bump("controlRestoreFailures")
        end
        return restored
    end

    local function neutralizeMovement()
        local ok = errors:attempt("player.neutralizeMovement", function()
            self.controls.movement = 0
            self.controls.sideMovement = 0
            self.controls.yawChange = 0
            self.controls.pitchChange = 0
            self.controls.jump = false
        end)
        return ok
    end

    local function shortestAngle(value)
        while value > math.pi do value = value - 2 * math.pi end
        while value < -math.pi do value = value + 2 * math.pi end
        return value
    end

    local function actorAngles()
        local rotation = self.rotation
        if rotation == nil and self.object ~= nil then
            rotation = self.object.rotation
        end
        if rotation == nil
            or type(rotation.getYaw) ~= "function"
            or type(rotation.getPitch) ~= "function"
        then
            return nil
        end
        local yaw, pitch = rotation:getYaw(), rotation:getPitch()
        if not finiteNumber(yaw) or not finiteNumber(pitch)
        then
            return nil
        end
        return yaw, pitch
    end

    local function nativeMovementMagnitude(value, speed_limit, maximum_input)
        if value == 0 then
            return 0
        end
        local ok, speed = errors:attempt("player.nativeMovementMagnitude", function()
            local actor = types.Actor
            local levitate = actor.activeEffects(self):getEffect(
                core.magic.EFFECT_TYPE.Levitate
            ).magnitude
            local result = climbing.levitationSpeed(
                actor.stats.attributes.speed(self).modified,
                levitate,
                actor.getEncumbrance(self),
                actor.getCapacity(self),
                core.getGMST("fMinFlySpeed"),
                core.getGMST("fMaxFlySpeed"),
                core.getGMST("fEncumberedMoveEffect")
            )
            if result == nil then
                return nil
            end
            -- The werewolf running multiplier is conditional on engine stance;
            -- conservatively include it whenever transformed, even when walking.
            if types.NPC and types.NPC.isWerewolf(self) then
                local multiplier = core.getGMST("fWereWolfRunMult")
                if not finiteNumber(multiplier) then return nil end
                result = result * math.max(1, multiplier)
            end
            -- OpenMW 0.51 multiplies the movement it queues by the object's
            -- scale, and by race weight unless "normalise race speed" is set
            -- (character.cpp:1981-1988, 2503-2504).
            local scale = self.scale
            if not finiteNumber(scale) or scale < 0 then return nil end
            return result * scale * mountState.raceWeight
        end)
        -- This frame's native speed, from which every control is computed:
        -- the command history turns the written controls into a speed.
        if ok and speed ~= nil then mountState.frameNativeSpeed = speed end
        local magnitude = ok and climbing.nativeControlMagnitude(
            value, speed, speed_limit, maximum_input
        ) or nil
        if magnitude == nil then
            bump("nativeSpeedReadFailures")
            -- Hold the mounted player instead of guessing a potentially unsafe
            -- speed or dropping them because a transient stat read failed.
            return 0
        end
        return magnitude, speed
    end

    -- Every mounted speed limit comes from the mount result (step 4), which
    -- arrives before the mounted phase begins.
    local function climbLimits()
        return assert(mountState.limits, "climb limits come from the mount result")
    end

    -- The race weight OpenMW applies to movement as the climbRaceWeight choice
    -- states it, 1 when "off". Race records are content data: read per grab.
    local function grabRaceWeight()
        if choices.climbRaceWeight ~= "on" then return 1 end
        local record = types.NPC.record(self)
        if record == nil then return nil end
        local race = types.NPC.races.record(record.race)
        if race == nil then return nil end
        local weight
        if record.isMale then weight = race.weight.male else weight = race.weight.female end
        if not finiteNumber(weight) or weight <= 0 then return nil end
        return weight
    end

    local function driveNativeTraversal(direction, magnitude, facing_direction, travel_sign, correction, route)
        -- Full body's root motion travels only forward (climb_core): face up
        -- to climb, down to descend.
        local steering = { pitchSide = mountState.traversalPitchSide or 1,
            correction = correction, route = route,
            forwardOnly = presentation.rootMotion ~= nil and presentation.rootMotion() or nil }
        local facing = discovery.copyPoint(facing_direction)
        local facing_length = facing and math.sqrt(facing.x * facing.x + facing.y * facing.y)
        if facing == nil or not finiteNumber(facing_length) or facing_length <= 1e-6 then
            return false
        end
        local yaw, pitch = actorAngles()
        if yaw == nil then
            return false
        end
        -- The frame itself is the suite's climbing core (climb_core.lua,
        -- design 6.4): the facing clamp, the pitched controls and the hold
        -- while a large pitch change settles. The writes and counters stay here.
        local frame = climbCore.traversalFrame(yaw, pitch, direction, facing, magnitude,
            travel_sign, steering, constants.CLIMB_ENGINE_ALIGNMENT_TOLERANCE)
        if frame == nil then return false end
        if frame.pitchSide ~= steering.pitchSide then
            bump("traversalPitchSideChanges")
        end
        mountState.traversalPitchSide = frame.pitchSide
        local aligned, inverted = frame.aligned, frame.inverted
        local yaw_change, pitch_change = frame.yawChange, frame.pitchChange
        if not aligned then
            bump(inverted and "traversalInversionHolds" or "traversalAlignmentHolds")
            noteHold(inverted and "facing_inverted" or "turning")
        elseif yaw_change ~= 0 then
            bump("traversalMovingTurns")
        end
        if motionTrace.enabled then
            mountState.frameFacing = { preTurnError = frame.facingError, turn = yaw_change,
                residual = shortestAngle(frame.facingError - yaw_change), moving = aligned }
        end
        local controls = { movement = frame.movement, sideMovement = frame.sideMovement }
        ViewSplit.yawFollow(yaw_change)
        return errors:attempt("player.driveNativeTraversal", function()
            self.controls.yawChange = yaw_change
            self.controls.pitchChange = pitch_change
            self.controls.sideMovement = aligned and controls.sideMovement or 0
            self.controls.movement = aligned and controls.movement or 0
            self.controls.jump = false
        end)
    end

    local function driveNativeOrbit(rope_position, current_position, side_input, radius)
        if rope_position == nil or current_position == nil
            or not finiteNumber(side_input) or not finiteNumber(radius)
        then
            return false
        end
        local inward_x = rope_position.x - current_position.x
        local inward_y = rope_position.y - current_position.y
        local inward_length = math.sqrt(
            inward_x * inward_x + inward_y * inward_y
        )
        if not finiteNumber(inward_length) or inward_length <= 1e-6 then
            return false
        end
        local yaw, pitch = actorAngles()
        if yaw == nil then
            return false
        end
        local target_yaw = math.atan2(
            inward_x / inward_length,
            inward_y / inward_length
        )
        local magnitude = nativeMovementMagnitude(
            side_input,
            constants.CLIMB_ORBIT_MAX_ANGULAR_SPEED * constants.MOUNT_BODY_OFFSET,
            constants.CLIMB_ORBIT_CONTROL_MAGNITUDE
        )
        local yaw_change = shortestAngle(target_yaw - yaw)
        -- OpenMW 0.51 plays a turning animation for any yaw change while the
        -- actor is not moving (character.cpp, effectiveRotation). Holding still,
        -- correct the facing only beyond the traversal alignment tolerance, which
        -- traversal also keeps; rounding-sized corrections otherwise kept the
        -- turning animation playing the whole time the player hung still.
        if magnitude == 0 and math.abs(yaw_change) <= constants.CLIMB_ENGINE_ALIGNMENT_TOLERANCE then
            yaw_change = 0
        end
        -- B1 (#1): a sidestep facing the rope follows the tangent, so each one
        -- ends farther out, and the facing comes from the position the engine
        -- published a frame or two ago (async physics), which turns it farther
        -- out still. Circling spiralled out from 24 to 50-72 in two to four
        -- seconds, until the rejoin on letting go of the key was refused. While
        -- the side key moves the body, the step leans in (forward, toward the
        -- rope it faces) by the radius error over CLIMB_ORBIT_RADIUS_LOOKAHEAD,
        -- within the same speed.
        local movement, side = 0, magnitude
        if magnitude ~= 0 then
            local lean = math.max(-1, math.min(1, (inward_length - radius) / constants.CLIMB_ORBIT_RADIUS_LOOKAHEAD))
            movement = math.abs(magnitude) * lean
            local total = math.sqrt(movement * movement + side * side)
            if total > math.abs(magnitude) then
                movement, side = movement * math.abs(magnitude) / total, side * math.abs(magnitude) / total
            end
        end
        ViewSplit.yawFollow(yaw_change)
        return errors:attempt("player.driveNativeOrbit", function()
            self.controls.yawChange = yaw_change
            self.controls.pitchChange = -pitch
            self.controls.movement = movement
            self.controls.sideMovement = side
            self.controls.jump = false
        end)
    end

    local function restoreTraversalPitch()
        local _, pitch = actorAngles()
        return errors:attempt("player.restoreTraversalPitch", function()
            self.controls.movement = 0
            self.controls.sideMovement = 0
            self.controls.yawChange = 0
            self.controls.pitchChange = pitch and -pitch or 0
            self.controls.jump = false
        end)
    end

    local function releaseMovementOverride()
        if not mountState.movementOverrideOwned then
            return true
        end
        mountState.lastMovementRestoreAttemptAt = simulationTime()
        local controls = I.Controls
        local released = controls ~= nil
            and type(controls.overrideMovementControls) == "function"
            and errors:attempt("player.releaseMovementOverride", controls.overrideMovementControls, false)
        if not released then
            bump("controlRestoreFailures")
            return false
        end
        mountState.movementOverrideOwned = false
        neutralizeMovement()
        return true
    end

    -- The mod's additive effect amounts. A Lua modify changes the effect's
    -- saved base, so a load restores them (design E13).
    local function modifyEffect(delta, effect_name, operation)
        local magic = core.magic
        local effect_type = magic and magic.EFFECT_TYPE
        local effect = effect_type and effect_type[effect_name]
        if effect == nil
            or types.Actor == nil
            or type(types.Actor.activeEffects) ~= "function"
        then
            return false
        end
        local ok, effects = errors:attempt(operation, types.Actor.activeEffects, self)
        if not ok or effects == nil then
            return false
        end
        return errors:attempt(operation, function()
            effects:modify(delta, effect)
        end)
    end

    local function modifyGravitySuppression(delta)
        return modifyEffect(delta, "Levitate", "player.modifyGravitySuppression")
    end

    -- Any SlowFall zeroes the fall height on every physics step, and while
    -- flying it changes nothing (design E14, E15).
    local function acquireSlowFall()
        if mountState.slowFallOwned then
            return true
        end
        if not modifyEffect(constants.SAFE_DESCENT_SLOW_FALL, "SlowFall", "player.acquireSlowFall") then
            bump("slowFallAcquireFailures")
            return false
        end
        mountState.slowFallOwned = true
        mountState.slowFallAmount = constants.SAFE_DESCENT_SLOW_FALL
        bump("slowFallsApplied")
        return true
    end

    local function releaseSlowFall()
        if not mountState.slowFallOwned then
            return true
        end
        if not modifyEffect(-mountState.slowFallAmount, "SlowFall", "player.releaseSlowFall") then
            bump("slowFallReleaseFailures")
            return false
        end
        mountState.slowFallOwned = false
        mountState.slowFallAmount = 0
        bump("slowFallsReleased")
        return true
    end

    local function acquireGravitySuppression()
        if mountState.gravitySuppressionOwned then
            return true
        end
        if not modifyGravitySuppression(
            constants.CLIMB_GRAVITY_SUPPRESSION_MAGNITUDE
        ) then
            bump("gravitySuppressionAcquireFailures")
            return false
        end
        mountState.gravitySuppressionOwned = true
        mountState.gravitySuppressionAmount = constants.CLIMB_GRAVITY_SUPPRESSION_MAGNITUDE
        mountState.lastGravityRestoreAttemptAt = -math.huge
        bump("gravitySuppressionsApplied")
        return true
    end

    local function releaseGravitySuppression()
        if not mountState.gravitySuppressionOwned then
            return true
        end
        mountState.lastGravityRestoreAttemptAt = simulationTime()
        if not modifyGravitySuppression(-mountState.gravitySuppressionAmount) then
            bump("gravitySuppressionReleaseFailures")
            return false
        end
        mountState.gravitySuppressionOwned = false
        mountState.gravitySuppressionAmount = 0
        mountState.lastGravityRestoreAttemptAt = -math.huge
        -- A mantle boost still owed went with the whole total (F2 R7.8).
        stage2.boostOwed = nil
        bump("gravitySuppressionsReleased")
        return true
    end

    -- Step 5 (item 7). OpenMW's setStance is synchronous, and ignored while an
    -- attack is past its preparation (mwlua/types/actor.cpp:213-253). The stance
    -- must be lowered no later than the frame that first owns the attack
    -- command: a stance change cancels a drawn bow's wind-up (character.cpp:
    -- 1381-1384 runs before the release at 1724-1728), whereas releasing the
    -- command with the bow still readied fires it (actors.cpp:386).
    -- Returns false, changing nothing, during a committed attack or cast.
    local function blockCombat()
        local actor = types.Actor
        local stance = actor.getStance(self)
        if stance ~= actor.STANCE.Nothing then
            actor.setStance(self, actor.STANCE.Nothing)
            if actor.getStance(self) ~= actor.STANCE.Nothing then return false end
        end
        mountState.stanceToRestore = stance == actor.STANCE.Weapon and "Weapon"
            or stance == actor.STANCE.Spell and "Spell" or mountState.pendingStanceRestore
        mountState.pendingStanceRestore = nil
        mountState.restoreStanceOption = choices.restoreStance
        -- With the override on, the built-in controls script stops writing
        -- controls.use, so a held attack would stay Any (playercontrols.lua
        -- onFrame); this script writes "no attack" itself while it owns it.
        I.Controls.overrideCombatControls(true)
        mountState.combatOverrideOwned = true
        self.controls.use = self.ATTACK_TYPE.NoAttack
        return true
    end

    -- Each frame of a grab or climb. Quick keys ready a weapon or spell in C++,
    -- past the override (actionmanager.cpp:237-250); put it away again.
    local function holdCombatBlock()
        local actor = types.Actor
        if actor.getStance(self) ~= actor.STANCE.Nothing then
            actor.setStance(self, actor.STANCE.Nothing)
            bump("stanceRepairs")
        end
        self.controls.use = self.ATTACK_TYPE.NoAttack
    end

    -- The stance a release would ready again: always after a grab that has not
    -- completed, per the choice once attached, never after death.
    local function stanceForRelease(failed_mount)
        local stance = mountState.stanceToRestore
        if stance == nil or actorDead() then return nil end
        if not failed_mount and mountState.restoreStanceOption ~= "on" then return nil end
        return stance
    end

    -- The attack command stays "no attack": restoring a captured Any would
    -- attack at once. The stance itself is readied later (readyPendingStance).
    local function releaseCombatBlock(failed_mount)
        local stance = stanceForRelease(failed_mount)
        if mountState.combatOverrideOwned then
            I.Controls.overrideCombatControls(false)
            mountState.combatOverrideOwned = false
            self.controls.use = self.ATTACK_TYPE.NoAttack
        end
        mountState.stanceToRestore = nil
        mountState.restoreStanceOption = nil
        mountState.pendingStanceRestore = stance
        mountState.pendingStanceSettled = false
    end

    -- FLOW stands down while this script holds the player (player/flowYield.lua).
    local flowHold = require("scripts.RopeArrow.player.flowYield")(mountState, errors)

    local function acquireControls()
        local mode_ok, mode = errors:attempt("player.acquireControls", camera.getMode)
        if not mode_ok
            or cameraModes == nil
            or (mode ~= cameraModes.FirstPerson
                and mode ~= cameraModes.ThirdPerson)
        then
            return nil, "unsafe_camera_mode"
        end
        local controls = I.Controls
        if controls == nil
            or type(controls.overrideMovementControls) ~= "function"
        then
            return nil, "controls_interface_unavailable"
        end
        flowHold.take()
        local acquired = errors:attempt("player.acquireControls", controls.overrideMovementControls, true)
        if not acquired then
            return nil, "movement_override_failed"
        end
        mountState.movementOverrideOwned = true
        if not neutralizeMovement() then
            releaseMovementOverride()
            return nil, "actor_controls_unavailable"
        end
        return true, mode
    end

    local function cameraPoint(callback)
        if type(callback) ~= "function" then
            return nil
        end
        local ok, value = errors:attempt("player.cameraPoint", callback)
        if not ok or value == nil
            or not finiteNumber(value.x)
            or not finiteNumber(value.y)
            or not finiteNumber(value.z)
        then
            return nil
        end
        return { x = value.x, y = value.y, z = value.z }
    end

    local function cameraNumber(callback)
        if type(callback) ~= "function" then
            return nil
        end
        local ok, value = errors:attempt("player.cameraNumber", callback)
        return ok and finiteNumber(value) and value or nil
    end

    local function setCameraInterfaceControl(name, enabled)
        local api = I.Camera
        local callback = api and api[name]
        if type(callback) ~= "function" then
            return false
        end
        return errors:attempt("player.setCameraInterfaceControl", callback, CAMERA_CONTROL_TAG)
    end

    local function clearCameraProxyState()
        local proxy = mountState.cameraProxy
        proxy.active = false
        proxy.initialMode = nil
        proxy.focus = nil
        proxy.focusOffset = nil
        proxy.orbitYaw = 0
        proxy.orbitPitch = 0
        proxy.distance = constants.CLIMB_CAMERA_DEFAULT_DISTANCE
        proxy.collisionDistance = constants.CLIMB_CAMERA_DEFAULT_DISTANCE
        proxy.viewYaw = 0
        proxy.viewPitch = 0
        proxy.modeControlDisabled = false
        proxy.zoomDisabled = false
    end

    local arrowActivation = require("scripts.RopeArrow.player.arrowActivation").new({
        bump = bump, now = simulationTime,
    })

    local cameraRelease = CameraRelease.new(camera, self.controls, {
        angles = actorAngles, position = playerPosition, vector = vector3, bump = bump,
        enable = function(name) return setCameraInterfaceControl(name, true) end,
        space = function() return anchorProvider.spaceKeyForCell(self.cell) end,
        valid = function() return observe.active() and not actorDead() end,
        cameraPosition = function(from, target)
            -- The captured camera offset is not bounded; out of the area is unknown.
            if not queryInside(from, target, constants.CLIMB_CAMERA_COLLISION_RADIUS) then return nil end
            local started = framePerformance:start()
            local ok, ray = errors:attempt("player.cameraReleaseQuery", nearby.castRay, vector3(from), vector3(target), {
                collisionType = STATIC_COLLISION_MASK,
                radius = constants.CLIMB_CAMERA_COLLISION_RADIUS,
            })
            framePerformance:finish("cameraQueries", started)
            if not ok or ray == nil then return nil end
            if ray.hit == false then return target end
            local hit = ray.hit and anchorProvider.plainVector(ray.hitPos)
            local distance = hit and discovery.distance(from, hit)
            local length = discovery.distance(from, target)
            if not distance or not length or length <= 1e-6 then return nil end
            local ratio = math.max(0, math.min(1,
                (distance - constants.CLIMB_CAMERA_COLLISION_SKIN) / length))
            return { x = from.x + (target.x-from.x)*ratio,
                y = from.y + (target.y-from.y)*ratio, z = from.z + (target.z-from.z)*ratio }
        end,
    })

    local function endClimbCamera(preserveView, reason)
        local handled = cameraRelease:begin(mountState.cameraProxy, preserveView, reason)
        if handled then clearCameraProxyState() end
        return handled
    end

    local function beginClimbCamera(initial_mode)
        local proxy = mountState.cameraProxy
        if proxy.active then
            return true
        end
        local mode = cameraModes
        -- First person keeps its own view (2026-12-17): the climbing clips have
        -- first-person versions, so no switch to the orbit camera. Only a
        -- third-person climb uses it. The actual mode decides: a load arrives
        -- in third person whatever mode it saved.
        if mode ~= nil and camera.getMode() == mode.FirstPerson then
            bump("cameraFirstPersonKept")
            return true
        end
        local current_position = playerPosition()
        local camera_position = cameraPoint(camera.getPosition)
        local tracked_position = cameraPoint(camera.getTrackedPosition)
        if tracked_position == nil and current_position ~= nil then
            tracked_position = {
                x = current_position.x,
                y = current_position.y,
                z = current_position.z + constants.CLIMB_CAMERA_FOCUS_HEIGHT,
            }
        end
        local camera_yaw = cameraNumber(camera.getYaw)
        local camera_pitch = cameraNumber(camera.getPitch)
        if mode == nil or mode.Static == nil
            or type(camera.getMode) ~= "function"
            or type(camera.setMode) ~= "function"
            or type(camera.setStaticPosition) ~= "function"
            or type(camera.setYaw) ~= "function"
            or type(camera.setPitch) ~= "function"
            or current_position == nil
            or camera_position == nil
            or tracked_position == nil
            or camera_yaw == nil
            or camera_pitch == nil
        then
            bump("cameraProxyAcquireFailures")
            return false
        end

        proxy.initialMode = initial_mode
        proxy.focus = tracked_position
        proxy.focusOffset = {
            x = tracked_position.x - current_position.x,
            y = tracked_position.y - current_position.y,
            z = tracked_position.z - current_position.z,
        }
        local dx = camera_position.x - tracked_position.x
        local dy = camera_position.y - tracked_position.y
        local dz = camera_position.z - tracked_position.z
        local horizontal = math.sqrt(dx * dx + dy * dy)
        local distance = math.sqrt(horizontal * horizontal + dz * dz)
        if initial_mode == mode.ThirdPerson
            and distance >= constants.CLIMB_CAMERA_MIN_DISTANCE
        then
            proxy.orbitYaw = math.atan2(dx, dy)
            proxy.orbitPitch = math.atan2(dz, horizontal)
            proxy.distance = math.max(
                constants.CLIMB_CAMERA_MIN_DISTANCE,
                math.min(constants.CLIMB_CAMERA_MAX_DISTANCE, distance)
            )
        else
            proxy.orbitYaw = camera_yaw + math.pi
            proxy.orbitPitch = math.max(
                constants.CLIMB_CAMERA_MIN_PITCH,
                math.min(constants.CLIMB_CAMERA_MAX_PITCH, camera_pitch)
            )
            proxy.distance = constants.CLIMB_CAMERA_DEFAULT_DISTANCE
        end
        proxy.collisionDistance = proxy.distance
        proxy.viewYaw = camera_yaw
        proxy.viewPitch = camera_pitch
        proxy.modeControlDisabled = setCameraInterfaceControl(
            "disableModeControl",
            false
        )
        proxy.zoomDisabled = setCameraInterfaceControl("disableZoom", false)
        -- F2 (PROPOSAL R5.4): only a switch out of first person rebuilds the
        -- model (setViewMode returns at once for the same view mode), and the
        -- presenter's local notice records just that. A load arrives in third
        -- person whatever mode it saved, so the actual mode decides.
        local leaving_first_person = camera.getMode() == mode.FirstPerson
        local switched = errors:attempt("player.beginClimbCamera", camera.setMode, mode.Static, true)
        proxy.active = switched
        if switched and leaving_first_person then presentation.noteLocalSwitch() end
        local positioned = switched
            and errors:attempt("player.beginClimbCamera", camera.setStaticPosition, vector3(camera_position))
        if not positioned then
            endClimbCamera()
            bump("cameraProxyAcquireFailures")
            return false
        end
        bump("cameraProxyStarts")
        return true
    end

    local function cameraAxis(axis_name)
        local axes = input.CONTROLLER_AXIS
        if axes == nil or axes[axis_name] == nil
            or type(input.getAxisValue) ~= "function"
        then
            return 0
        end
        local value = input.getAxisValue(axes[axis_name])
        return finiteNumber(value) and value or 0
    end

    local function cameraMouse(callback)
        if type(callback) ~= "function" then
            return 0
        end
        local value = callback()
        return finiteNumber(value) and value or 0
    end

    local function cameraTargetPosition()
        local proxy = mountState.cameraProxy
        if mountState.phase == "mantling" then
            local position = playerPosition()
            if position == nil or proxy.focusOffset == nil then return nil end
            return { x = position.x + proxy.focusOffset.x, y = position.y + proxy.focusOffset.y,
                z = position.z + proxy.focusOffset.z }
        end
        local pending = mountState.pendingCorrection
        -- A delayed clearance action must not pull the camera away before the
        -- player actually moves. Confirmation updates the normal focus target.
        local body_target = pending and pending.reason ~= "clearance" and pending.targetPosition or nil
        local attachment = mountState.attachment
        local sample = observe.sample()
        local desired_s = mountState.desiredArclength
            or mountState.confirmedArclength
        if body_target == nil and attachment ~= nil and sample ~= nil
            and desired_s ~= nil
        then
            -- Follow the current clearance route, including its derived lift.
            -- The default radius would leave the focus beside/below the player.
            local target = climbing.orbitTargetAt(
                sample.points,
                desired_s,
                attachment.preferredOutward,
                { bodyOffset = mountState.bodyOffset }
            )
            body_target = target and target.targetPosition or nil
        end
        if body_target == nil and attachment ~= nil then
            body_target = attachment.targetPosition
        end
        if body_target == nil or proxy.focusOffset == nil then
            return nil
        end
        return {
            x = body_target.x + proxy.focusOffset.x,
            y = body_target.y + proxy.focusOffset.y,
            z = body_target.z + proxy.focusOffset.z,
        }
    end

    local function updateClimbCamera(dt)
        local proxy = mountState.cameraProxy
        if not proxy.active then
            return true
        end
        if not finiteNumber(dt) or dt <= 0 then
            return true
        end
        local mode_ok, mode = errors:attempt("player.updateClimbCamera", camera.getMode)
        local desired_focus = cameraTargetPosition()
        if not mode_ok or mode ~= cameraModes.Static
            or desired_focus == nil or proxy.focus == nil
        then
            bump("cameraProxyUpdateFailures")
            return false
        end
        dt = math.min(dt, constants.CLIMB_MAX_FRAME_DT)
        local alpha = 1 - math.exp(-constants.CLIMB_CAMERA_SMOOTH_RATE * dt)
        proxy.focus = {
            x = proxy.focus.x + (desired_focus.x - proxy.focus.x) * alpha,
            y = proxy.focus.y + (desired_focus.y - proxy.focus.y) * alpha,
            z = proxy.focus.z + (desired_focus.z - proxy.focus.z) * alpha,
        }

        local mouse_x = cameraMouse(input.getMouseMoveX)
        local mouse_y = cameraMouse(input.getMouseMoveY)
        local controller_x = cameraAxis("LookLeftRight")
        local controller_y = cameraAxis("LookUpDown")
        proxy.orbitYaw = proxy.orbitYaw
            + mouse_x * constants.CLIMB_CAMERA_MOUSE_SPEED
            + controller_x * constants.CLIMB_CAMERA_CONTROLLER_SPEED * dt
        proxy.orbitPitch = proxy.orbitPitch
            + mouse_y * constants.CLIMB_CAMERA_MOUSE_SPEED
            + controller_y * constants.CLIMB_CAMERA_CONTROLLER_SPEED * dt
        proxy.orbitPitch = math.max(
            constants.CLIMB_CAMERA_MIN_PITCH,
            math.min(constants.CLIMB_CAMERA_MAX_PITCH, proxy.orbitPitch)
        )

        local cp = math.cos(proxy.orbitPitch)
        local sp = math.sin(proxy.orbitPitch)
        local cy = math.cos(proxy.orbitYaw)
        local sy = math.sin(proxy.orbitYaw)
        local direction = {
            x = cp * sy,
            y = cp * cy,
            z = sp,
        }
        local probe_position = {
            x = proxy.focus.x + direction.x * proxy.distance,
            y = proxy.focus.y + direction.y * proxy.distance,
            z = proxy.focus.z + direction.z * proxy.distance,
        }
        -- Unknown clearance releases the camera, as below.
        if not queryInside(proxy.focus, probe_position, constants.CLIMB_CAMERA_COLLISION_RADIUS) then
            bump("cameraProxyUpdateFailures")
            return false
        end
        local query_started = framePerformance:start()
        local ray_ok, ray = errors:attempt("player.updateClimbCamera",
            nearby.castRay,
            vector3(proxy.focus),
            vector3(probe_position),
            {
                collisionType = STATIC_COLLISION_MASK,
                radius = constants.CLIMB_CAMERA_COLLISION_RADIUS,
            }
        )
        framePerformance:finish("cameraQueries", query_started)
        local normalized = ray_ok and plainRay(ray) or nil
        if normalized == nil then
            bump("cameraProxyUpdateFailures")
            return false
        end
        local desired_collision_distance = proxy.distance
        if normalized.hit then
            local hit_distance = discovery.distance(
                proxy.focus,
                normalized.hitPos
            )
            if hit_distance == nil then
                bump("cameraProxyUpdateFailures")
                return false
            end
            desired_collision_distance = math.max(
                constants.CLIMB_CAMERA_MIN_COLLISION_DISTANCE,
                math.min(
                    proxy.distance,
                    hit_distance - constants.CLIMB_CAMERA_COLLISION_SKIN
                )
            )
            bump("cameraCollisionHits")
        end
        local collision_distance = proxy.collisionDistance or proxy.distance
        if desired_collision_distance <= collision_distance then
            -- Retract immediately to a measured obstruction. Unknown clearance
            -- exits above so the caller releases the camera and movement controls.
            collision_distance = desired_collision_distance
        else
            -- Clear space can flicker between adjacent geometry probes. Recovering
            -- outward gradually prevents those transitions from snapping the view.
            local recovery_alpha = 1 - math.exp(
                -constants.CLIMB_CAMERA_COLLISION_RECOVERY_RATE * dt
            )
            collision_distance = collision_distance
                + (desired_collision_distance - collision_distance) * recovery_alpha
        end
        collision_distance = math.max(
            constants.CLIMB_CAMERA_MIN_COLLISION_DISTANCE,
            math.min(proxy.distance, collision_distance)
        )
        proxy.collisionDistance = collision_distance
        local camera_position = {
            x = proxy.focus.x + direction.x * collision_distance,
            y = proxy.focus.y + direction.y * collision_distance,
            z = proxy.focus.z + direction.z * collision_distance,
        }

        local look_x = proxy.focus.x - camera_position.x
        local look_y = proxy.focus.y - camera_position.y
        local look_z = proxy.focus.z - camera_position.z
        local look_horizontal = math.sqrt(look_x * look_x + look_y * look_y)
        proxy.viewYaw = math.atan2(look_x, look_y)
        proxy.viewPitch = -math.atan2(look_z, look_horizontal)
        local updated = errors:attempt("player.updateClimbCamera", camera.setStaticPosition, vector3(camera_position))
            and errors:attempt("player.updateClimbCamera", camera.setYaw, proxy.viewYaw)
            and errors:attempt("player.updateClimbCamera", camera.setPitch, proxy.viewPitch)
        if not updated then
            bump("cameraProxyUpdateFailures")
            return false
        end
        bump("cameraProxyFrames")
        return true
    end

    local function adjustClimbCameraZoom(delta)
        local proxy = mountState.cameraProxy
        if not proxy.active or not finiteNumber(delta) then
            return
        end
        proxy.distance = math.max(
            constants.CLIMB_CAMERA_MIN_DISTANCE,
            math.min(constants.CLIMB_CAMERA_MAX_DISTANCE, proxy.distance + delta)
        )
    end

    -- Owner decision D6 (2026-10-03).
    local RESTORE_FAILED_MESSAGE = "The rope could not be restored. You drift down safely."
    local HOLD_LOST_MESSAGE = "The rope can no longer hold you. You drift down safely."
    -- Mantle decisions 6 and 7 (owner, 2026-10-06).
    local MANTLE_PROMPT_OVER = "Press Up to climb over the ledge."
    local MANTLE_PROMPT_ONTO = "Press Up to climb onto the ledge."
    local MANTLE_FAILED_MESSAGE = "You could not climb over the ledge. You drift down safely."
    local MANTLE_STEEP_MESSAGE = "It's too steep to climb."

    -- Persistence design 8.1 (S1) and 9. The SlowFall is removed only after the
    -- owned Levitate was removed, and, for a drift down (settle), after a fresh
    -- SAFE_DESCENT_GROUNDED_TIME on the ground or swimming; leaving support
    -- restarts it. Until the SlowFall is secured, the Levitate stays. The
    -- obligation outlives the attachment and survives saves as the two owned
    -- amounts. Death removes the SlowFall without a settle.
    local function advanceDrift(now)
        local drift = mountState.drift
        if drift == nil then
            return
        end
        if drift.pendingAdd then
            if now - drift.lastAddAttemptAt < constants.CLIMB_GRAVITY_RESTORE_RETRY_INTERVAL then
                return
            end
            drift.lastAddAttemptAt = now
            if not acquireSlowFall() then
                return
            end
            drift.pendingAdd = false
        end
        if drift.message ~= nil then
            require("openmw.ui").showMessage(drift.message)
            drift.message = nil
        end
        if not drift.levitateRemoved then
            if mountState.gravitySuppressionOwned then
                if now - mountState.lastGravityRestoreAttemptAt
                    < constants.CLIMB_GRAVITY_RESTORE_RETRY_INTERVAL
                then
                    return
                end
                if not releaseGravitySuppression() then
                    return
                end
            end
            drift.levitateRemoved = true
            drift.groundedSince = nil
        end
        if drift.settle and not actorDead() then
            local actor = types.Actor
            if not actor.isOnGround(self) and not actor.isSwimming(self) then
                drift.groundedSince = nil
                return
            end
            drift.groundedSince = drift.groundedSince or now
            if now - drift.groundedSince < constants.SAFE_DESCENT_GROUNDED_TIME then
                return
            end
        end
        if now - drift.lastRemoveAttemptAt < constants.CLIMB_GRAVITY_RESTORE_RETRY_INTERVAL then
            return
        end
        drift.lastRemoveAttemptAt = now
        if releaseSlowFall() then
            mountState.drift = nil
            bump(drift.settle and "driftsCompleted" or "protectionsRemoved")
        end
    end

    -- settle: a drift down waits for a settled landing. Without it, as after
    -- letting go of a protected climb on purpose, both effects go at once and
    -- ordinary gameplay applies (D5).
    local function startDrift(settle, message)
        mountState.drift = { settle = settle, message = message, pendingAdd = false,
            levitateRemoved = false, groundedSince = nil,
            lastAddAttemptAt = -math.huge, lastRemoveAttemptAt = -math.huge }
        bump(settle and "driftsStarted" or "protectionReleases")
    end

    -- The protected release's effects (design 8.1): secure the SlowFall, and
    -- only then may the owned Levitate go. A failed add keeps the Levitate and
    -- retries; the message waits until the SlowFall is secured.
    local function beginDriftDown(message)
        startDrift(true, message)
        if not acquireSlowFall() then
            mountState.drift.pendingAdd = true
            mountState.drift.lastAddAttemptAt = simulationTime()
        end
        advanceDrift(simulationTime())
    end

    -- A new grab waits for the cleanup (design 8.1): it would otherwise adopt a
    -- leftover protected Levitate.
    local function protectionCleanupOpen()
        return mountState.drift ~= nil or mountState.slowFallOwned
    end

    -- RopeArrow_Mantle_v1 (mantle design section 6). Builds the request and
    -- its pending record (kind, sequence, request time), or nil when none can
    -- be built. A start, a finish and an abort need a fresh sample; a cancel
    -- and a release only give authority back. The caller records the pending
    -- request before sending it, as every other request is: a reply may be
    -- handled before the send returns.
    local function buildMantleRequest(kind, fields)
        local attachment = mountState.attachment
        local sample = observe.sample()
        local now = simulationTime()
        local space_key = anchorProvider.spaceKeyForCell(self.cell)
        local fresh = kind == "cancel" or kind == "released"
            or (sample ~= nil and now - sample.sampledAt <= constants.SAMPLE_TTL)
        if attachment == nil or sample == nil or space_key == nil or not fresh
            or sample.ropeId ~= attachment.ropeId or sample.proposedSpaceKey ~= space_key
        then
            return nil
        end
        local sequence = nextMountSequence()
        if sequence == nil then
            return nil
        end
        local request = {
            schemaVersion = constants.MANTLE_SCHEMA_VERSION,
            source = self.object,
            ropeId = attachment.ropeId,
            climbGeneration = attachment.climbGeneration,
            sequence = sequence,
            sampleGeneration = sample.solverGeneration,
            sampleSequence = sample.sequence,
            proposedSpaceKey = space_key,
            requestedAt = now,
            kind = kind,
        }
        for key, value in pairs(fields) do
            request[key] = value
        end
        if contracts.validateMantleRequest(request, { expectedSource = self.object }) == nil then
            bump("mantleRequestFailures")
            return nil
        end
        return request, { kind = kind, sequence = sequence, requestedAt = now }
    end

    local function sendMantleRequest(request)
        if not errors:attempt("player.sendMantleRequest", core.sendGlobalEvent, constants.MANTLE_EVENT, request) then
            bump("mantleRequestFailures")
            return false
        end
        bump("mantleRequestsSent")
        return true
    end

    -- The distance from position to a leg's line (5.11).
    local function legLateralError(leg, position)
        local dx, dy, dz = leg.target.x - leg.from.x, leg.target.y - leg.from.y, leg.target.z - leg.from.z
        local px, py, pz = position.x - leg.from.x, position.y - leg.from.y, position.z - leg.from.z
        local length = dx * dx + dy * dy + dz * dz
        if length <= 1e-9 then return math.sqrt(px * px + py * py + pz * pz) end
        local t = (px * dx + py * dy + pz * dz) / length
        local cx, cy, cz = px - dx * t, py - dy * t, pz - dz * t
        return math.sqrt(cx * cx + cy * cy + cz * cz)
    end

    local function pointText(value)
        return value and string.format("(%.1f, %.1f, %.1f)", value.x, value.y, value.z) or "-"
    end

    -- What the move rules (5.11) saw when a mantle stops or fails, for
    -- openmw.log: the leg, the body against its target, the progress window,
    -- the highest point and the drop below it, the distance off the leg's
    -- line, and the time against the limit. Diagnostics only.
    local function mantleMoveDetail(mantle, position, now)
        local plan = mantle.plan
        local timing = string.format("%.2f s of %.2f s", now - mantle.startRequestedAt, plan.playerLimit)
        local drop = position and mantle.highest - position.z
        local height = string.format("highest %.1f, %s below it (sinking at %.1f)", mantle.highest,
            drop and string.format("%.1f", drop) or "-", constants.MANTLE_SINK_DROP)
        local pending = mantle.pending
        local waiting = pending and string.format("waiting %.2f s for GLOBAL's reply to the %s (limit %.2f s)",
            now - pending.requestedAt, pending.kind, constants.MANTLE_REPLY_TIMEOUT)
        local leg = mantle.leg and mantle.legs[mantle.leg]
        if leg == nil then
            return string.format("Rope Arrow:   before moving, %s: body at %s; %s; %s.", waiting or "not moving",
                pointText(position), height, timing)
        end
        local where = string.format("Rope Arrow:   %s (leg %d of %d): ", leg.name, mantle.leg, #mantle.legs)
        if position == nil then
            return where .. string.format("body position unknown, target %s; %s; %s%s.", pointText(leg.target),
                height, timing, waiting and "; " .. waiting or "")
        end
        local remaining = discovery.distance(position, leg.target)
        return where .. string.format("body at %s, target %s, %.1f to go; %.1f closer in the last %.2f s"
            .. " (at least %.1f per %.2f s); %s; %.1f off the leg's line (limit %.1f); %s%s.",
            pointText(position), pointText(leg.target), remaining, mantle.windowRemaining - remaining,
            now - mantle.windowAt, constants.MANTLE_MIN_PROGRESS, constants.MANTLE_PROGRESS_WINDOW, height,
            legLateralError(leg, position), constants.MANTLE_LATERAL_ERROR, timing,
            waiting and "; " .. waiting or "")
    end

    -- The planned route, printed after the start line (5.9).
    local function mantleRouteLine(plan)
        local stops = { "feet " .. pointText(plan.feetPosition) }
        if plan.outwardPosition then stops[#stops + 1] = "outward end " .. pointText(plan.outwardPosition) end
        stops[#stops + 1] = "rise top " .. pointText(plan.risePosition)
        local finish = "finish " .. pointText(plan.finishPosition)
        if plan.finish ~= "stand" and plan.pose then
            finish = finish .. string.format(" on the rope at arclength %.1f, radius %.1f", plan.pose.arclength,
                plan.pose.bodyOffset)
        end
        stops[#stops + 1] = finish
        return string.format("Rope Arrow:   route: %s; crossing height %.1f, planned speed %.1f, limit %.1f s.",
            table.concat(stops, " -> "), plan.risePosition.z, plan.plannedSpeed, plan.playerLimit)
    end

    -- A check's refusal as text, a grab's (tracker B24) or a planned move's
    -- (B20's live check 2a): the check, then what it hit or that it could
    -- not decide.
    local CHECK_NAMES = { reach = "too far for GLOBAL's correction", volume = "the body's volume",
        continuation = "the climb from there", placement = "the placement check", sample = "no rope sample",
        leg = "the move there", wide_continuation = "the body climbing on from there",
        narrow_continuation = "the climbing column from there", landing = "the top exit's landing",
        geometry = "no rope geometry there", recently_refused = "refused moments ago" }
    local function refusalText(stage, hit)
        local text = CHECK_NAMES[stage] or tostring(stage)
        if hit == nil then return text end
        if hit.status == "unknown" then return text .. ": undecided (" .. tostring(hit.probe) .. ")" end
        local where = hit.hitPosition
        return string.format("%s: %s%s", text, tostring(hit.probe),
            where and string.format(" hit at (%.1f, %.1f, %.1f)", where.x, where.y, where.z) or "")
    end

    -- findMount's report as openmw.log lines (tracker B24), under a first line.
    local function printGrabReport(first, report)
        print(first)
        for _, refusal in ipairs(report and report.nearest or {}) do
            print(string.format("Rope Arrow:   radius %.0f at rope z %.0f: %s", refusal.radius, refusal.ropeZ,
                refusalText(refusal.stage, refusal.hit)))
        end
        local half = report and report.halfStep
        if half then
            print(string.format("Rope Arrow:   radius %.0f (the half step) at rope z %.0f: %s", half.radius, half.ropeZ,
                refusalText(half.stage, half.hit)))
        end
        for _, hidden in ipairs(report and report.hidden or {}) do
            local where = hidden.hitPosition
            print(string.format("Rope Arrow:   rope z %.0f out of sight%s", hidden.ropeZ,
                where and string.format(": hit at (%.1f, %.1f, %.1f)", where.x, where.y, where.z) or ""))
        end
    end

    -- A move out that skips nearer radii, and why each was refused, as
    -- openmw.log lines (B20's live check 2a).
    local function printMoveReport(reason, from, to, position, plan)
        print(string.format("Rope Arrow: moving out on %s from radius %.0f to %.0f (%s; feet at %.0f, %.0f, %.0f);"
            .. " nearer refused:", tostring(observe.descriptor().ropeId), from, to, tostring(reason), position.x,
            position.y, position.z))
        for _, refusal in ipairs(plan.refusals or {}) do
            print(string.format("Rope Arrow:   radius %.0f%s: %s", refusal.radius,
                refusal.kind == "rejoin" and " (the rejoin)" or refusal.kind == "half_step" and " (the half step)" or "",
                refusalText(refusal.stage, refusal.hit)))
        end
    end

    -- The detach snapshot as one openmw.log line (tracker B22): the reason is
    -- otherwise kept in memory only, and lost at the next start.
    local function detachLine(snapshot)
        local function number(value) return type(value) == "number" and string.format("%.1f", value) or "-" end
        local parts = { "phase " .. tostring(snapshot.phase) }
        local position = snapshot.position
        if position then
            parts[#parts + 1] = string.format("feet at %.0f, %.0f, %.0f", position.x, position.y, position.z)
        end
        parts[#parts + 1] = "radius " .. number(snapshot.bodyOffset) .. ", confirmed "
            .. number(snapshot.confirmedBodyOffset)
        if snapshot.positionError then parts[#parts + 1] = "position error " .. number(snapshot.positionError) end
        if snapshot.pendingKind then
            local waiting = string.format("waiting for %s (%s) #%s for %s s", snapshot.pendingKind,
                tostring(snapshot.pendingReason), tostring(snapshot.pendingSequence),
                type(snapshot.pendingAge) == "number" and string.format("%.2f", snapshot.pendingAge) or "-")
            if snapshot.pendingBodyOffset then waiting = waiting .. ", to radius " .. number(snapshot.pendingBodyOffset) end
            if snapshot.progressRejections and snapshot.progressRejections > 0 then
                waiting = waiting .. string.format(", refused %d times", snapshot.progressRejections)
            end
            parts[#parts + 1] = waiting
        end
        local arrival = snapshot.arrivalRefusal
        if arrival then
            parts[#parts + 1] = "the arrival check refused: " .. refusalText(arrival.stage, arrival.hit)
        end
        if snapshot.rejectionReason then
            parts[#parts + 1] = string.format("GLOBAL refused the %s: %s (%s%s)", tostring(snapshot.rejectionRequest),
                tostring(snapshot.rejectionReason), tostring(snapshot.rejectionClass),
                snapshot.rejectionDetail and ", " .. tostring(snapshot.rejectionDetail) or "")
        end
        return string.format("Rope Arrow: detached from %s: %s (%s).", tostring(snapshot.ropeId), snapshot.reason,
            table.concat(parts, "; "))
    end

    local function detach(reason)
        -- F2 (revision 1, section 8): the presenter releases its clip on every
        -- detach path, before this guard and before the camera returns.
        presentation.release()
        if mountState.phase == "idle"
            and not mountState.movementOverrideOwned
            and not mountState.gravitySuppressionOwned
            and not mountState.combatOverrideOwned
            and mountState.stanceToRestore == nil
            and mountState.capturedControls == nil
            and not mountState.cameraProxy.active
            and not mountState.cameraProxy.modeControlDisabled
            and not mountState.cameraProxy.zoomDisabled
        then
            return false
        end
        local pending = mountState.pendingCorrection or mountState.pendingProgress
        local rejection = mountState.lastRejection
        if rejection and (mountState.attachment == nil
            or rejection.climbGeneration ~= mountState.attachment.climbGeneration) then
            rejection = nil
        end
        mountState.lastDetachSnapshot = {
            reason=reason or "unspecified", at=simulationTime(), phase=mountState.phase,
            ropeId=mountState.attachment and mountState.attachment.ropeId,
            climbGeneration=mountState.attachment and mountState.attachment.climbGeneration,
            position=playerPosition(), desiredArclength=mountState.desiredArclength,
            confirmedArclength=mountState.confirmedArclength, bodyOffset=mountState.bodyOffset,
            confirmedBodyOffset=mountState.confirmedBodyOffset,
            positionError=mountState.lastPositionError, lastAuthorityAt=mountState.lastAuthorityAt,
            pendingKind=mountState.pendingCorrection and "correction"
                or mountState.pendingProgress and "progress" or nil,
            pendingSequence=pending and pending.sequence,
            pendingReason=pending and (pending.reason or "climb"),
            pendingAge=pending and simulationTime()-pending.requestedAt,
            pendingTarget=pending and discovery.copyPoint(pending.targetPosition),
            pendingBodyOffset=pending and pending.bodyOffset,
            pendingFirstAge=mountState.pendingProgress
                and simulationTime()-mountState.pendingProgress.firstRequestedAt,
            progressRejections=mountState.pendingProgress and mountState.pendingProgress.rejections,
            rejectionRequest=rejection and rejection.request,
            rejectionReason=rejection and rejection.reason,
            rejectionDetail=rejection and rejection.detail,
            rejectionClass=rejection and rejection.class,
            arrivalRefusal=mountState.mountArrivalRefusal,
        }
        mountState.mountArrivalRefusal = nil
        -- Persistence design 8.1: every end of a protected attachment (being
        -- re-attached after a load, or re-attached) other than letting go on
        -- purpose drifts down. A completed top exit counts as letting go.
        -- Mantle design 5.13: every mantle phase is protected too, for ordinary
        -- and restored climbs alike; a completed stand mantle ("mantle") counts
        -- as letting go (decision 9).
        local reattaching = mountState.phase == "reattach_pending"
        local mantling = mountState.phase == "mantling"
        local restored = reattaching
            or (mountState.attachment ~= nil and mountState.attachment.restored == true)
        local protected = restored or mantling
        local voluntary = reason == "activate" or reason == "jump" or reason == "top_dismount"
            or reason == "mantle" or reason == "flow_mantle"
        mountState.lastDetachSnapshot.protected = protected
        mountState.lastDetachSnapshot.mantleState = mantling and mountState.mantle and mountState.mantle.state or nil
        print(detachLine(mountState.lastDetachSnapshot))
        -- GLOBAL learns that the player let go (tracker B10), before the
        -- generation advances. Without a usable sample it is not told, and
        -- its mantle mode expires instead.
        if mantling and mountState.mantle ~= nil then
            local released = buildMantleRequest("released", { reason = reason == "mantle" and "stood"
                or (reason == "activate" or reason == "jump") and reason or "failed" })
            if released ~= nil then sendMantleRequest(released) end
        end
        if protected and not voluntary then
            if mantling then
                bump("mantleDrifts")
                mountState.mantleStatus.lastFailure = mountState.mantleStatus.lastFailure or reason
            end
            beginDriftDown(mantling and MANTLE_FAILED_MESSAGE
                or reattaching and RESTORE_FAILED_MESSAGE or HOLD_LOST_MESSAGE)
        elseif protected then
            startDrift(false, nil)
            advanceDrift(simulationTime())
        elseif mountState.drift == nil then
            -- An open drift owns the Levitate's removal.
            releaseGravitySuppression()
        end
        releaseMovementOverride()
        releaseCombatBlock(mountState.phase == "mount_pending")
        local preserveView = reason ~= "inactive" and reason ~= "teleported"
            and reason ~= "invalid_mount_context" and reason ~= "camera_proxy_failed"
        if not endClimbCamera(preserveView, reason) and mountState.phase ~= "mount_pending" then
            restoreTraversalPitch()
        end
        if restoreControls(mountState.capturedControls) then mountState.capturedControls = nil end
        if reattaching then
            -- The climbing camera never started; put back the mode saved with
            -- the attachment (a Static camera loads in third person, E16).
            local reattach = assert(mountState.reattach)
            cameraRelease:restore(reattach.cameraMode, false)
            mountState.lastReattach = { state = "failed", ropeId = reattach.record.ropeId,
                attempts = reattach.attempts, reason = reason, lastFailure = reattach.lastFailure }
            -- One line in openmw.log per failed restoration, for live diagnosis.
            print(string.format("Rope Arrow: re-attaching to %s failed: %s (GLOBAL's last refusal: %s %s;"
                .. " %d requests in %.2f s; descriptor %s, rope rebuilt %s, route sent %s, rope live %s).",
                reattach.record.ropeId, tostring(reason), tostring(reattach.lastFailure),
                tostring(reattach.lastFailureDetail), reattach.attempts, reattach.elapsed,
                tostring(observe.descriptor() ~= nil), tostring(observe.restoredRope() ~= nil),
                tostring(observe.sample() ~= nil), tostring(observe.ropeLive())))
        elseif mantling and not voluntary then
            print(string.format("Rope Arrow: the mantle failed (%s, %s); drifting down.", tostring(reason),
                tostring(mountState.mantle and mountState.mantle.state)))
            local mantle = mountState.mantle
            if mantle ~= nil then
                local now = simulationTime()
                -- failMantle already printed what it saw in this frame.
                if mantle.detailLoggedAt ~= now then print(mantleMoveDetail(mantle, playerPosition(), now)) end
                for _, line in ipairs(mantle.failureLines or {}) do print("Rope Arrow:   " .. line) end
            end
        elseif protected and not voluntary then
            print(string.format("Rope Arrow: the restored climb ended (%s); drifting down.", tostring(reason)))
        end
        mountState.reattach = nil
        mountState.mantle = nil
        local offer = mountState.mantleOffer
        if offer ~= nil then
            print(string.format("Rope Arrow: mantle offer withdrawn (situation %s, reason detached: %s, after %.1f s).",
                offer.situation, tostring(reason), simulationTime() - offer.madeTime))
        end
        mountState.mantleOffer = nil
        mountState.mantleRefusals = {}
        mountState.mantleHolds = {}
        mountState.mantleSteep = nil
        mountState.mantleSteepShownAt = nil
        mountState.topExitLog = nil
        mountState.nextMantleSearchAt = nil
        mountState.mantleProtectionOwed = nil
        mountState.climbWindow = nil
        mountState.climbStalled = false
        mountState.phase = "idle"
        mountState.attachment = nil
        mountState.limits = nil
        mountState.initialCameraMode = nil
        mountState.expectedTeleport = false
        mountState.expectedTeleportUntil = -math.huge
        mountState.desiredArclength = nil
        mountState.confirmedArclength = nil
        mountState.confirmedOutward = nil
        mountState.bodyOffset = nil
        mountState.clearanceProfile = nil
        mountState.confirmedBodyOffset = nil
        mountState.lastAuthorityAt = nil
        mountState.clearanceAdjustment = nil
        mountState.nextClearanceCheckAt = nil
        mountState.clearanceBlocked = nil
        mountState.clearance = nil
        mountState.lastCorrectionAt = -math.huge
        mountState.pendingCorrection = nil
        mountState.lastProgressAt = -math.huge
        mountState.pendingProgress = nil
        mountState.topDismountLatched = false
        mountState.animationState = "idle"
        mountState.lastForwardInput = 0
        mountState.lastBackwardInput = 0
        mountState.lastLeftInput = 0
        mountState.lastRightInput = 0
        mountState.lastPositionError = nil
        mountState.lastNativeTravel = nil
        mountState.traversalPitchSide = nil
        advanceClimbGeneration()
        bump("detaches")
        mountState.lastDetachReason = reason or "unspecified"
        return true
    end

    -- Grab, body clearance and top-exit queries. Actor bounds are not bounded,
    -- so a ray out of the active area is an unknown result for its caller.
    local function castMountRay(start_position, end_position, radius)
        if not queryInside(start_position, end_position, radius or 0) then
            return nil
        end
        local started = framePerformance:start()
        bump("mountWorldQueries")
        local ok, result = errors:attempt("player.castMountRay",
            nearby.castRay,
            vector3(start_position),
            vector3(end_position),
            {
                collisionType = STATIC_COLLISION_MASK,
                radius = radius,
            }
        )
        framePerformance:finish("worldQueries", started)
        if not ok then
            bump("mountQueryExceptions")
            return nil
        end
        local normalized = plainRay(result)
        if not normalized or (normalized.hit and not normalized.hitPos) then
            bump("mountQueryExceptions")
            return nil
        end
        return normalized
    end

    local function pointAtHeight(position, height)
        return {
            x = position.x,
            y = position.y,
            z = position.z + height,
        }
    end

    -- nearby.COLLISION_SHAPE_TYPE's name for an agent bounds' shapeType; nil
    -- for any other value.
    local function collisionShapeName(shape_type)
        local shapes = nearby.COLLISION_SHAPE_TYPE
        if shape_type == shapes.RotatingBox then return "RotatingBox" end
        if shape_type == shapes.Aabb then return "Aabb" end
        if shape_type == shapes.Cylinder then return "Cylinder" end
        return nil
    end

    -- The body's facing for the placement check (tracker B20), read at each
    -- check: the player's yaw as (sin yaw, cos yaw), mantleSearch's
    -- convention. nil when the rotation cannot be read, which leaves a
    -- rotating box's check unknown.
    local function bodyFacing()
        local yaw = actorAngles()
        if yaw == nil then return nil end
        return { x = math.sin(yaw), y = math.cos(yaw) }
    end

    -- Every actual teleport: the volume check, then the placement check from
    -- the body where it stands (B20), in the pose's frame (W11): the facing
    -- read now, and outward, the radial direction the pose was laid out with.
    -- cast defaults to castMountRay; a planner's half step passes its budgeted
    -- one to the landing checks (R7).
    local function hasMountClearance(current_position, target_position, outward, cast)
        return ClimbClearance.teleportClear(cast or castMountRay,current_position,target_position,
            mountState.clearanceProfile,nil,true,{facing=bodyFacing(),outward=outward})
    end

    -- The per-grab state: the race weight in the speed estimate, and the
    -- clearance profile. False when the race weight cannot be read.
    local function prepareGrab()
        local race_weight = grabRaceWeight()
        if race_weight == nil then
            return false
        end
        if race_weight ~= mountState.raceWeight then
            mountState.nativeSpeedScale.climb, mountState.nativeSpeedScale.slide = 1, 1
            mountState.speedReadings.direction = nil
            mountState.raceWeight = race_weight
        end
        mountState.raceWeightOption = choices.climbRaceWeight
        local bounds,shape
        if types.Actor and type(types.Actor.getPathfindingAgentBounds)=="function" then
            local ok,value=errors:attempt("player.attemptMount", types.Actor.getPathfindingAgentBounds,self)
            if ok and value then
                bounds=anchorProvider.plainVector(value.halfExtents)
                shape=collisionShapeName(value.shapeType)
            end
        end
        -- The shape and scale go with the profile: the narrow-ledge landing,
        -- the rise's headroom and the moves' widths and placement checks size
        -- the body from them (trackers B17 to B20). getPathfindingAgentBounds
        -- gives the physics actor's half extents, already scaled, in an
        -- interior; outdoors the settings' defaults, unscaled (OpenMW 0.51.0
        -- World::getPathfindingAgentBounds). Its interior fallback (no physics
        -- actor) cannot occur while this script runs (the rise headroom
        -- proposal, 4.2).
        mountState.clearanceProfile=ClimbClearance.profile(bounds,nil,clearanceSettings,{shapeType=shape,
            actorScale=self.scale,boundsScaled=bounds~=nil and self.cell~=nil and not self.cell.isExterior})
        return true
    end

    local function attemptMount()
        bump("mountAttempts")
        mountState.lastMountFailure = nil
        if protectionCleanupOpen() then
            bump("failedMountStateChecks")
            mountState.lastMountFailure = "protection_cleanup"
            return false
        end
        if mountState.phase ~= "idle"
            or cameraRelease.pending ~= nil
            or not observe.active()
            or observe.descriptor() == nil
            or not observe.ropeLive()
            or not observe.chainReady()
            or observe.sample() == nil
            or worldPaused()
            or actorDead()
            or not observe.anchorPresent()
        then
            bump("failedMountStateChecks")
            mountState.lastMountFailure = "rope_not_ready"
            return false
        end
        local now = simulationTime()
        local current_position = playerPosition()
        local space_key = anchorProvider.spaceKeyForCell(self.cell)
        local sample = assert(observe.sample()) -- readiness check above owns this snapshot.
        if current_position == nil
            or space_key == nil
            or space_key ~= observe.descriptor().spaceKey
            or sample.ropeId ~= observe.descriptor().ropeId
            or sample.proposedSpaceKey ~= space_key
            or now - sample.sampledAt > constants.SAMPLE_TTL
        then
            bump("failedMountStateChecks")
            mountState.lastMountFailure = "sample_not_ready"
            return false
        end
        if not prepareGrab() then
            bump("failedMountStateChecks")
            mountState.lastMountFailure = "race_weight_unreadable"
            return false
        end
        local candidate, candidate_err, report = ClimbClearance.findMount(
            sample.points,
            current_position,
            {
                grabRadius = settings.grabRadius,
                anchorNormal = observe.descriptor().anchorNormal,
                facing = bodyFacing(),
            },
            castMountRay,
            mountState.clearanceProfile
        )
        if candidate == nil then
            mountState.lastMountFailure = candidate_err
            if candidate_err == "too_far" then
                bump("failedDistanceChecks")
            elseif candidate_err == "line_of_sight" then
                bump("failedLineOfSightChecks")
            elseif candidate_err == "clearance_blocked" then
                bump("failedClearanceChecks")
            else
                bump("failedMountStateChecks")
            end
            -- Activate also opens doors and containers. A distant rope must not
            -- produce a message on every ordinary world interaction.
            if candidate_err == "line_of_sight" or candidate_err == "clearance_blocked"
                or candidate_err == "query_unknown" then
                require("openmw.ui").showMessage("No clear place to grab the rope. Try another side or a higher section.")
                printGrabReport(string.format("Rope Arrow: no grab on %s: %s (feet at %.0f, %.0f, %.0f; %d heights,"
                    .. " %d in sight; radii %s to %s tried).", tostring(observe.descriptor().ropeId), candidate_err,
                    current_position.x, current_position.y, current_position.z, report and report.heights or 0,
                    report and report.visible or 0, tostring(constants.MOUNT_BODY_OFFSET),
                    tostring(report and report.widest or "-")), report)
            end
            return false
        end
        if candidate.bodyOffset > constants.MOUNT_BODY_OFFSET then
            printGrabReport(string.format("Rope Arrow: grab on %s at radius %.0f, rope z %.0f; nearer refused:",
                tostring(observe.descriptor().ropeId), candidate.bodyOffset, candidate.position.z), report)
        end
        bump("mountCandidates")
        local sequence = nextMountSequence()
        if sequence == nil then
            bump("failedMountStateChecks")
            return false
        end
        local correction = contracts.validateCorrection({
            schemaVersion = constants.CORRECTION_SCHEMA_VERSION,
            source = self.object,
            ropeId = observe.descriptor().ropeId,
            climbGeneration = mountState.climbGeneration,
            sequence = sequence,
            sampleGeneration = sample.solverGeneration,
            sampleSequence = sample.sequence,
            proposedSpaceKey = space_key,
            requestedAt = now,
            targetPosition = candidate.targetPosition,
            bodyOffset = candidate.bodyOffset,
            reason = "mount",
        }, {
            expectedSource = self.object,
            expectedRopeId = observe.descriptor().ropeId,
            currentSpaceKey = space_key,
            playerPosition = current_position,
            sampleGeneration = sample.solverGeneration,
            sampleSequence = sample.sequence,
            now = now,
        })
        if correction == nil then
            bump("failedMountStateChecks")
            return false
        end
        -- From here a failure is a failed grab, which detach answers in full.
        if not blockCombat() then
            mountState.lastMountFailure = "attack_in_progress"
            bump("attackRefusals")
            require("openmw.ui").showMessage("Finish your attack before grabbing the rope.")
            return false
        end
        mountState.phase = "mount_pending"
        mountState.attachment = {
            ropeId = correction.ropeId,
            climbGeneration = correction.climbGeneration,
            sequence = correction.sequence,
            requestedAt = correction.requestedAt,
            targetPosition = discovery.copyPoint(correction.targetPosition),
            ropePosition = discovery.copyPoint(candidate.position),
            tangent = discovery.copyPoint(candidate.tangent),
            preferredOutward = discovery.copyPoint(candidate.outward),
            bodyOffset = candidate.bodyOffset,
            arclength = candidate.arclength,
            totalLength = candidate.totalLength,
            segmentIndex = candidate.segmentIndex,
            segmentT = candidate.segmentT,
            teleportObserved = false,
            acknowledged = false,
        }
        -- Own only movement and our additive support during the initial handoff.
        -- Held input or gravity must not undo the snap before its result arrives.
        local acquired, camera_mode_or_error = acquireControls()
        if acquired == nil then
            mountState.lastControlAcquireError = camera_mode_or_error
            mountState.lastMountFailure = "control_acquire_failed"
            bump("controlAcquireFailures")
            detach("control_acquire_failed")
            return false
        end
        mountState.movementOverrideOwned = true
        mountState.lastControlAcquireError = nil
        mountState.initialCameraMode = camera_mode_or_error
        if not acquireGravitySuppression() then
            mountState.lastMountFailure = "native_traversal_unavailable"
            detach("native_traversal_unavailable")
            return false
        end
        local sent = errors:attempt("player.attemptMount",
            core.sendGlobalEvent,
            constants.CORRECTION_EVENT,
            correction
        )
        if not sent then
            mountState.lastMountFailure = "mount_request_failed"
            detach("mount_request_failed")
            bump("mountRequestFailures")
            return false
        end
        bump("mountRequestsSent")
        return true
    end

    local function completeMount()
        local attachment = mountState.attachment
        if mountState.phase ~= "mount_pending" or attachment == nil then return end
        if simulationTime()-attachment.requestedAt>constants.MOUNT_PENDING_TIMEOUT then
            mountState.lastMountFailure = "mount_timeout"
            detach("mount_timeout")
            return
        end
        if not observe.active() or observe.descriptor() == nil
            or observe.descriptor().ropeId ~= attachment.ropeId
            or not observe.ropeLive()
            or not observe.anchorPresent()
            or actorDead()
            or anchorProvider.spaceKeyForCell(self.cell)
                ~= observe.descriptor().spaceKey
        then
            detach("invalid_mount_context")
            return
        end
        if not attachment.acknowledged or not attachment.teleportObserved then return end
        local current_position=playerPosition()
        local distance=discovery.distance(current_position,attachment.targetPosition)
        mountState.lastPositionError=distance
        local reason,refusal
        if not distance or distance>constants.MOUNT_PLACEMENT_TOLERANCE then
            reason="mount_position_unconfirmed"
        else
            -- The same checks, in the same order, keeping which one refused
            -- for the detach line (tracker B24).
            local clear,hit=hasMountClearance(current_position,attachment.targetPosition,attachment.preferredOutward)
            if not clear then
                refusal={stage=hit and hit.check=="placement" and "placement" or "volume",hit=hit}
            elseif not observe.sample() then
                refusal={stage="sample"}
            else
                clear,hit=ClimbClearance.mountContinuationClear(observe.sample().points,{
                    arclength=attachment.arclength,totalLength=attachment.totalLength,
                    outward=attachment.preferredOutward,bodyOffset=attachment.bodyOffset,
                    targetPosition=attachment.targetPosition,
                },castMountRay,mountState.clearanceProfile)
                if not clear then refusal={stage="continuation",hit=hit} end
            end
            if refusal then reason="mount_clearance_changed" end
        end
        if reason then
            mountState.lastMountFailure=reason
            mountState.mountArrivalRefusal=refusal
            bump("mountPlacementFailures")
            detach(reason)
            return
        end
        mountState.phase = "mounted"
        mountState.bodyOffset = attachment.bodyOffset or constants.MOUNT_BODY_OFFSET
        mountState.confirmedBodyOffset = mountState.bodyOffset
        mountState.lastAuthorityAt = attachment.requestedAt
        mountState.clearanceAdjustment = nil
        mountState.nextClearanceCheckAt = nil
        mountState.clearanceBlocked = nil
        mountState.clearance = nil
        mountState.desiredArclength = attachment.arclength
        mountState.confirmedArclength = attachment.arclength
        mountState.confirmedOutward = discovery.copyPoint(
            attachment.preferredOutward
        )
        mountState.lastCorrectionAt = simulationTime()
        mountState.pendingCorrection = nil
        mountState.lastProgressAt = simulationTime()
        mountState.pendingProgress = nil
        mountState.topDismountLatched = false
        mountState.animationState = "idle"
        mountState.lastForwardInput = 0
        mountState.lastBackwardInput = 0
        mountState.lastLeftInput = 0
        mountState.lastRightInput = 0
        mountState.expectedTeleport = false
        mountState.expectedTeleportUntil = -math.huge
        if not beginClimbCamera(mountState.initialCameraMode) then
            detach("camera_proxy_failed")
            bump("mountResultsRejected")
            return
        end
        bump("mountsCompleted")
    end

    -- The re-attachment's completion transaction (design 8.4). GLOBAL accepted
    -- the pose without a teleport; this re-checks what may have changed since
    -- the request, then commits the pose as a restored attachment, which keeps
    -- its protection for the whole climb (D5). Admission is not proof of
    -- placement: a residual is resolved by the ordinary checked rejoin.
    local function completeReattach(payload)
        local reattach = assert(mountState.reattach)
        local request = assert(reattach.request)
        local record = reattach.record
        local result = contracts.validateMountResult(payload, {
            expectedRopeId = record.ropeId, climbGeneration = mountState.climbGeneration,
            sequence = request.sequence, targetPosition = request.targetPosition,
        })
        if result == nil then
            bump("mountResultsRejected")
            detach("reattach_refused")
            return
        end
        bump("mountResultsAccepted")
        local position = playerPosition()
        local distance = position and discovery.distance(position, request.targetPosition)
        local descriptor = observe.descriptor()
        local restored = observe.restoredRope()
        -- The frozen route the request used must still be the current one: the
        -- same descriptor and solver generation (a reset advances it).
        if distance == nil or distance > constants.REATTACH_ADMISSION_DISTANCE
            or descriptor == nil or descriptor.ropeId ~= record.ropeId
            or descriptor.generation ~= record.generation
            or restored == nil or restored.solverGeneration ~= request.solverGeneration
            or not observe.anchorPresent()
        then
            detach("reattach_unconfirmed")
            return
        end
        if not prepareGrab() then
            detach("reattach_unconfirmed")
            return
        end
        mountState.attachment = {
            ropeId = record.ropeId,
            climbGeneration = mountState.climbGeneration,
            sequence = request.sequence,
            requestedAt = request.requestedAt,
            targetPosition = discovery.copyPoint(request.targetPosition),
            preferredOutward = discovery.copyPoint(request.outward),
            bodyOffset = request.bodyOffset,
            arclength = request.arclength,
            totalLength = request.totalLength,
            segmentIndex = request.segmentIndex,
            segmentT = request.segmentT,
            teleportObserved = true,
            acknowledged = true,
            restored = true,
            -- T1: a restored attachment keeps the class it was loaded with.
            resume = record.resume,
        }
        mountState.limits = result.limits
        mountState.bodyOffset = request.bodyOffset
        mountState.confirmedBodyOffset = request.bodyOffset
        mountState.lastAuthorityAt = request.requestedAt
        mountState.clearanceAdjustment = nil
        mountState.nextClearanceCheckAt = nil
        mountState.clearanceBlocked = nil
        mountState.clearance = nil
        mountState.desiredArclength = request.arclength
        mountState.confirmedArclength = request.arclength
        mountState.confirmedOutward = discovery.copyPoint(request.outward)
        mountState.lastCorrectionAt = simulationTime()
        mountState.pendingCorrection = nil
        mountState.lastProgressAt = simulationTime()
        mountState.pendingProgress = nil
        mountState.topDismountLatched = false
        mountState.animationState = "idle"
        mountState.expectedTeleport = false
        mountState.expectedTeleportUntil = -math.huge
        local mode = reattach.cameraMode
        if mode == nil then
            local mode_ok, current = errors:attempt("player.completeReattach", camera.getMode)
            mode = mode_ok and (current == cameraModes.FirstPerson or current == cameraModes.ThirdPerson)
                and current or cameraModes.ThirdPerson
        end
        mountState.initialCameraMode = mode
        -- Still reattach_pending: a camera failure is a failed restoration.
        if not beginClimbCamera(mode) then
            detach("camera_proxy_failed")
            return
        end
        mountState.phase = "mounted"
        mountState.lastReattach = { state = "completed", ropeId = record.ropeId,
            attempts = reattach.attempts, lastFailure = reattach.lastFailure }
        print(string.format("Rope Arrow: re-attached to %s after %d requests.", record.ropeId, reattach.attempts))
        mountState.reattach = nil
        bump("reattachesCompleted")
    end

    -- An edge refused by a plan, a press's re-check or GLOBAL is not searched
    -- again for MANTLE_REFUSAL_TIME within MANTLE_REFUSAL_RADIUS (5.4).
    local function rememberMantleRefusal(edge, now)
        if edge == nil then return end
        local refusals = mountState.mantleRefusals
        refusals[#refusals + 1] = { edge = discovery.copyPoint(edge), untilTime = now + constants.MANTLE_REFUSAL_TIME }
        bump("mantleRefusals")
    end

    -- Every mounted frame releases the holds whose anchor the feet are
    -- MANTLE_BLOCKED_HOLD_DISTANCE or more from (R5.2); an unreadable position
    -- keeps them all. A released hold never comes back.
    local function pruneMantleHolds()
        local holds = mountState.mantleHolds
        if #holds == 0 then return end
        local position = playerPosition()
        local kept = {}
        for _, hold in ipairs(holds) do
            if not MantleSearch.holdReleased(hold.anchor, position) then kept[#kept + 1] = hold end
        end
        mountState.mantleHolds = kept
    end

    -- Back to ordinary climbing after a cancelled or refused start: the player
    -- has not moved, and GLOBAL's ordinary authority is the one it had.
    -- An ordinary climb back on the rope is ordinary again: the mantle's
    -- SlowFall goes, the climb's Levitate stays. A restored climb keeps its
    -- protection. A failed release is retried by the next mounted frame.
    local function endMantleProtection()
        local attachment = mountState.attachment
        if attachment ~= nil and attachment.restored == true then return end
        if not releaseSlowFall() then mountState.mantleProtectionOwed = true end
    end

    local function returnFromMantle(now)
        stage2.removeBoost(mountState.mantle and mountState.mantle.m2)
        endMantleProtection()
        mountState.phase = "mounted"
        mountState.mantle = nil
        mountState.clearanceAdjustment = nil
        mountState.clearanceBlocked = nil
        mountState.nextClearanceCheckAt = now + constants.BODY_CLEARANCE_RETRY_DELAY
        mountState.animationState = "idle"
        mountState.traversalPitchSide = nil
    end

    -- Commits a pose GLOBAL accepted after a mantle (a slope finish or a
    -- return to the rope), as the re-attachment's completion does: the climb
    -- goes on from it with the same limits, combat block and camera. A
    -- restored attachment keeps its protection.
    local function commitMantlePose(pose, request_time, limits, now)
        local attachment = assert(mountState.attachment)
        attachment.arclength = pose.arclength
        attachment.preferredOutward = discovery.copyPoint(pose.outward)
        attachment.targetPosition = discovery.copyPoint(pose.targetPosition)
        attachment.bodyOffset = pose.bodyOffset
        mountState.limits = limits
        mountState.bodyOffset = pose.bodyOffset
        mountState.confirmedBodyOffset = pose.bodyOffset
        mountState.lastAuthorityAt = request_time
        mountState.desiredArclength = pose.arclength
        mountState.confirmedArclength = pose.arclength
        mountState.confirmedOutward = discovery.copyPoint(pose.outward)
        mountState.clearanceAdjustment = nil
        mountState.nextClearanceCheckAt = nil
        mountState.clearanceBlocked = nil
        mountState.clearance = nil
        mountState.lastCorrectionAt = now
        mountState.pendingCorrection = nil
        mountState.lastProgressAt = now
        mountState.pendingProgress = nil
        mountState.animationState = "idle"
        mountState.traversalPitchSide = nil
        -- F2 R7.8: a blocked rise's return keeps the climb's own Levitate and
        -- takes off only the boost.
        stage2.removeBoost(mountState.mantle and mountState.mantle.m2)
        mountState.mantle = nil
        mountState.phase = "mounted"
        endMantleProtection()
    end

    -- The pending request a GLOBAL reply answers, by identity alone. A reply to
    -- an older request matches nothing and is ignored, so it cannot disturb newer
    -- work (Cod3x generation counters). A matching reply is then validated in
    -- full, and an invalid one is a failure, not a stale reply.
    local function pendingRequestFor(identity)
        local attachment = mountState.attachment
        if identity == nil or attachment == nil
            or identity.ropeId ~= attachment.ropeId
            or identity.climbGeneration ~= attachment.climbGeneration
        then
            return nil
        end
        if mountState.phase == "mount_pending" then
            return identity.sequence == attachment.sequence and "mount" or nil
        end
        if mountState.phase == "reattach_pending" then
            local request = mountState.reattach and mountState.reattach.request
            return request ~= nil and identity.sequence == request.sequence and "reattach" or nil
        end
        if mountState.phase == "mantling" then
            local pending = mountState.mantle and mountState.mantle.pending
            return pending ~= nil and identity.sequence == pending.sequence and "mantle" or nil
        end
        local correction = mountState.pendingCorrection
        if correction ~= nil and identity.sequence == correction.sequence then
            return correction.reason
        end
        -- A rejected report already has its answer; only its retry is awaited.
        local progress = mountState.pendingProgress
        if mountState.phase == "mounted" and progress ~= nil and not progress.rejected
            and identity.sequence == progress.sequence
        then
            return "progress"
        end
        return nil
    end

    -- A slope finish or a return to the rope (5.12, 5.13). The reply is the
    -- mount result, echoing the pose's target. The finish is admitted within
    -- the re-attachment's distance; a return only within the 12 it was
    -- recovered in, and never when the body has dropped meanwhile (F3).
    local function completeMantlePose(payload)
        local mantle = assert(mountState.mantle)
        local pending = assert(mantle.pending)
        local attachment = assert(mountState.attachment)
        if pending.kind ~= "finish" and pending.kind ~= "abort" then
            bump("mountResultsRejected")
            mantle.failureLines = { string.format("a mount result answered the mantle's %s", pending.kind) }
            detach("mantle_result_rejected")
            return
        end
        local pose = pending.pose
        local result, invalid = contracts.validateMountResult(payload, {
            expectedRopeId = attachment.ropeId, climbGeneration = attachment.climbGeneration,
            sequence = pending.sequence, targetPosition = pose.targetPosition,
        })
        if result == nil then
            bump("mountResultsRejected")
            mantle.failureLines = { string.format("GLOBAL's reply to the %s did not validate: %s", pending.kind,
                tostring(invalid)) }
            detach("mantle_result_rejected")
            return
        end
        bump("mountResultsAccepted")
        local now = simulationTime()
        local position = playerPosition()
        local distance = position and discovery.distance(position, pose.targetPosition)
        local admission = pending.kind == "abort" and constants.MANTLE_ABORT_RECOVERY
            or constants.REATTACH_ADMISSION_DISTANCE
        if position == nil or distance == nil or distance > admission
            or position.z <= mantle.highest - constants.MANTLE_SINK_DROP
        then
            mountState.mantleStatus.lastFailure = "sinking"
            mantle.failureLines = { string.format("GLOBAL accepted the %s, but the body is %s from the pose's"
                .. " target %s (admitted within %.1f) and %s below the highest point (sinking at %.1f)",
                pending.kind, distance and string.format("%.1f", distance) or "-", pointText(pose.targetPosition),
                admission, position and string.format("%.1f", mantle.highest - position.z) or "-",
                constants.MANTLE_SINK_DROP) }
            detach("mantle_" .. pending.kind .. "_unconfirmed")
            return
        end
        commitMantlePose(pose, pending.requestedAt, result.limits, now)
        if pending.kind == "finish" then
            bump("mantlesOnRope")
            mountState.mantleStatus.lastOutcome = "rope"
            print(string.format("Rope Arrow: climbed over the ledge and holds the rope at arclength %.1f.",
                pose.arclength))
        else
            bump("mantleReturns")
            mountState.mantleStatus.lastOutcome = "returned"
            -- Hold this edge (R5.2), anchored at the feet the reply was
            -- validated against, not the plan's start: the rise may have
            -- climbed well past it before it was blocked.
            if mantle.plan and mantle.plan.edgePosition and position then
                mountState.mantleHolds[#mountState.mantleHolds + 1] = {
                    edge = discovery.copyPoint(mantle.plan.edgePosition), anchor = discovery.copyPoint(position) }
            end
            print(string.format("Rope Arrow: the mantle was blocked; back on the rope at arclength %.1f;"
                .. " not offered again until you move %d units away.", pose.arclength,
                constants.MANTLE_BLOCKED_HOLD_DISTANCE))
        end
    end

    local function beginMantleLegs(now)
        local mantle = assert(mountState.mantle)
        local position = assert(playerPosition())
        mantle.leg = 1
        mantle.state = mantle.legs[1].name
        mantle.highest = position.z
        mantle.windowAt = now
        mantle.windowRemaining = discovery.distance(position, mantle.legs[1].target)
        mantle.movingSince = now
        -- M2's finish starts with its first fast leg; the clip's time counts
        -- from there (R9.5). A hang where the body is comes first, with its
        -- clock and settle as at every entry to a hang (R7.4).
        if mantle.legs[1].fast then mantle.finishAt = now end
        if mantle.legs[1].name == "hanging" then mantle.hangAt, mantle.settle = now, MantleFinish.newSettle() end
    end

    -- RopeArrow_MantleResult_v1: the answer to a start or a cancel (section 6).
    -- PLAYER never moves before "accepted"; an "accepted" that arrives after
    -- the cancel was sent matches nothing and is ignored.
    local function acceptMantleResult(payload)
        if pendingRequestFor(contracts.movementReplyIdentity(payload)) ~= "mantle" then
            bump("mantleResultsIgnored")
            return
        end
        local mantle = assert(mountState.mantle)
        local pending = assert(mantle.pending)
        local attachment = assert(mountState.attachment)
        local expected = pending.kind == "start" and "accepted" or pending.kind == "cancel" and "cancelled" or nil
        local result, invalid
        if expected then
            result, invalid = contracts.validateMantleResult(payload, {
                expectedRopeId = attachment.ropeId, climbGeneration = attachment.climbGeneration,
                sequence = pending.sequence, outcome = expected,
            })
        end
        if result == nil then
            bump("mantleResultsRejected")
            mantle.failureLines = { string.format("GLOBAL's mantle result for the %s did not validate: %s",
                pending.kind, expected and tostring(invalid) or "no result answers this request") }
            detach("mantle_result_rejected")
            return
        end
        local now = simulationTime()
        mantle.pending = nil
        if pending.kind == "start" then
            beginMantleLegs(now)
            bump("mantlesStarted")
            local plan = mantle.plan
            local feet = plan.feetPosition
            print(string.format("Rope Arrow: mantle started (situation %s, mode %s, %s, feet at %.0f, %.0f, %.0f,"
                .. " direction %s, %s finish, reach %.1f, rope distance %.1f, outward %.1f).", plan.situation,
                tostring(mantle.mode),
                mantle.takenAfterWait and "taken after the wait" or mantle.offerTaken and "offer taken" or "at once",
                feet.x, feet.y, feet.z,
                plan.source, plan.finish, plan.reach, plan.gap or -1,
                plan.outwardPosition and discovery.distance(plan.feetPosition, plan.outwardPosition) or 0))
            print(mantleRouteLine(plan))
            local m2 = mantle.m2
            if m2 ~= nil then
                print(string.format("Rope Arrow:   M2: %s, the fast finish from z %.1f: %.1f units at %.1f u/s%s,"
                    .. " the mantle clip at rate %.2f (hands %.1f above the feet).",
                    m2.hang and string.format("a %.2f s hang at z %.1f%s", plan.hangTime, m2.splitPoint.z,
                        m2.approach and "" or " where the body is") or "no hang",
                    m2.splitPoint.z, plan.finishDistance, plan.finishSpeed,
                    m2.boost > 0 and string.format(" (a boost of %d Levitate points)", m2.boost) or "",
                    m2.clipRate, m2.handHeight))
            end
            if mountState.clearanceProfile then
                print("Rope Arrow:   body: " .. MantleSearch.describeBody(mountState.clearanceProfile) .. ".")
            end
            if plan.narrow then print("Rope Arrow:   " .. MantleSearch.describeNarrowPlan(plan)) end
            return
        end
        bump("mantleCancels")
        mountState.mantleStatus.lastFailure = "cancelled"
        rememberMantleRefusal(mantle.plan.edgePosition, now)
        print("Rope Arrow: the mantle start went unanswered and was cancelled.")
        returnFromMantle(now)
    end

    local function acceptMountResult(payload)
        local request = pendingRequestFor(contracts.movementReplyIdentity(payload))
        if request == "reattach" then
            completeReattach(payload)
            return
        end
        if request == "mantle" then
            completeMantlePose(payload)
            return
        end
        if request ~= "mount" then
            bump("mountResultsIgnored")
            return
        end
        local attachment = assert(mountState.attachment)
        local result=contracts.validateMountResult(payload,{
            expectedRopeId=attachment.ropeId,climbGeneration=attachment.climbGeneration,
            sequence=attachment.sequence,targetPosition=attachment.targetPosition,
        })
        if result==nil then
            bump("mountResultsRejected")
            detach("mount_result_rejected")
            return
        end
        attachment.acknowledged=true
        mountState.limits=result.limits
        bump("mountResultsAccepted")
        completeMount()
    end

    local function confirmPendingCorrection(pending)
        if pending == nil or mountState.pendingCorrection ~= pending then
            return false
        end
        mountState.pendingCorrection = nil
        mountState.expectedTeleport = false
        if pending.reason == "climb" or pending.reason == "clearance" then
            mountState.bodyOffset = pending.bodyOffset
            mountState.confirmedBodyOffset = pending.bodyOffset
            mountState.lastAuthorityAt = pending.requestedAt
            mountState.confirmedArclength = pending.arclength
            mountState.desiredArclength = pending.arclength
            mountState.confirmedOutward = discovery.copyPoint(pending.outward)
            if mountState.attachment ~= nil then
                mountState.attachment.arclength = pending.arclength
                mountState.attachment.preferredOutward = discovery.copyPoint(
                    pending.outward
                )
                mountState.attachment.targetPosition = discovery.copyPoint(
                    pending.targetPosition
                )
            end
            bump("climbCorrectionsConfirmed")
            bump("expectedClimbTeleports")
            if pending.reason == "clearance" then bump("clearanceTeleportsConfirmed") end
            if mountState.clearance then mountState.clearance.rejectedForDisagreement = nil end
            return true
        end
        if pending.reason == "dismount" then
            bump("topDismountsCompleted")
            local target, landing = pending.targetPosition, pending.landing or {}
            local normal_z = landing.groundNormalZ
            print(string.format("Rope Arrow: left the rope at its top (landing at %.1f, %.1f, %.1f; ground slope %s"
                .. " degrees, normal z %s; landing raised %s for the slope).", target.x, target.y, target.z,
                normal_z and string.format("%.1f", math.deg(math.acos(math.max(-1, math.min(1, normal_z))))) or "-",
                normal_z and string.format("%.2f", normal_z) or "-",
                landing.rise and string.format("%.1f", landing.rise) or "-"))
            detach("top_dismount")
            return true
        end
        return false
    end

    local function expirePendingCorrection(now)
        local pending = mountState.pendingCorrection
        if pending == nil
            or now - pending.requestedAt
                <= constants.CLIMB_PENDING_TIMEOUT
        then
            return false
        end
        local position = playerPosition()
        local distance = discovery.distance(position, pending.targetPosition)
        if pending.reason ~= "clearance" and distance ~= nil and distance <= constants.MOUNT_CONFIRM_DISTANCE then
            return confirmPendingCorrection(pending)
        end
        if pending.reason == "clearance" then
            -- A near target is not proof that a deferred teleport ran. Never retry
            -- an unconfirmed action while GLOBAL may already own its destination.
            bump("climbCorrectionFailures")
            detach("clearance_teleport_timeout")
            return false
        end
        mountState.pendingCorrection = nil
        mountState.expectedTeleport = false
        mountState.phase = "mounted"
        mountState.desiredArclength = mountState.confirmedArclength
        mountState.animationState = "idle"
        if pending.reason == "climb" then
            bump("climbCorrectionFailures")
        else
            bump("topDismountFailures")
        end
        return false
    end

    -- landing (a top exit only): the ground under the target, kept for the
    -- log line when the exit completes.
    local function sendMountedCorrection(reason, target_position, arclength,
                                         outward, body_offset, landing)
        local attachment = mountState.attachment
        local sample = observe.sample()
        local now = simulationTime()
        local current_position = playerPosition()
        local space_key = anchorProvider.spaceKeyForCell(self.cell)
        if mountState.phase ~= "mounted"
            or mountState.pendingCorrection ~= nil
            or mountState.pendingProgress ~= nil
            or attachment == nil
            or sample == nil
            or current_position == nil
            or space_key == nil
            or observe.descriptor() == nil
            or sample.ropeId ~= attachment.ropeId
            or sample.proposedSpaceKey ~= space_key
            or now - sample.sampledAt > constants.SAMPLE_TTL
        then
            return false, mountState.phase ~= "mounted" and "the phase is " .. tostring(mountState.phase)
                or mountState.pendingCorrection ~= nil and "a correction is pending"
                or mountState.pendingProgress ~= nil and "a progress report is pending"
                or (attachment == nil or current_position == nil) and "no attachment or position"
                or sample == nil and "no rope sample"
                or space_key == nil and "no cell key"
                or observe.descriptor() == nil and "no rope descriptor"
                or "the rope sample is stale or from another rope or cell"
        end
        if reason == "clearance" then
            local elapsed = now - (mountState.lastAuthorityAt or now)
            if not climbing.arclengthAllowed(mountState.confirmedArclength, arclength, elapsed,
                climbLimits())
                or not climbing.orbitAllowed(mountState.confirmedOutward, outward, elapsed)
                or not climbing.clearanceBodyOffsetAllowed(mountState.confirmedBodyOffset,
                    body_offset or mountState.bodyOffset)
            then return false, "outside the climb's authority" end
        end
        local sequence = nextMountSequence()
        if sequence == nil then
            return false, "no request sequence"
        end
        local correction = contracts.validateCorrection({
            schemaVersion = constants.CORRECTION_SCHEMA_VERSION,
            source = self.object,
            ropeId = attachment.ropeId,
            climbGeneration = attachment.climbGeneration,
            sequence = sequence,
            sampleGeneration = sample.solverGeneration,
            sampleSequence = sample.sequence,
            proposedSpaceKey = space_key,
            requestedAt = now,
            targetPosition = target_position,
            reason = reason,
            bodyOffset = body_offset or mountState.bodyOffset,
        }, {
            expectedSource = self.object,
            expectedRopeId = attachment.ropeId,
            currentSpaceKey = space_key,
            playerPosition = current_position,
            sampleGeneration = sample.solverGeneration,
            sampleSequence = sample.sequence,
            now = now,
        })
        if correction == nil then
            return false, "the correction did not validate"
        end
        local pending = {
            reason = reason,
            bodyOffset = correction.bodyOffset,
            targetPosition = discovery.copyPoint(correction.targetPosition),
            arclength = arclength,
            outward = discovery.copyPoint(
                outward or attachment.preferredOutward
            ),
            requestedAt = correction.requestedAt,
            sequence = correction.sequence,
            landing = landing,
        }
        mountState.pendingCorrection = pending
        mountState.lastCorrectionAt = now
        mountState.expectedTeleport = true
        mountState.expectedTeleportUntil = now
            + constants.CLIMB_PENDING_TIMEOUT
        if reason == "dismount" then
            mountState.phase = "dismount_pending"
        end
        local sent = errors:attempt("player.sendMountedCorrection",
            core.sendGlobalEvent,
            constants.CORRECTION_EVENT,
            correction
        )
        if not sent then
            mountState.pendingCorrection = nil
            mountState.expectedTeleport = false
            mountState.phase = "mounted"
            if reason == "climb" or reason == "clearance" then
                bump("climbCorrectionFailures")
            else
                bump("topDismountFailures")
            end
            return false
        end
        if reason == "climb" or reason == "clearance" then
            bump("climbCorrectionsSent")
            if reason == "clearance" then bump("clearanceTeleportsSent") end
        else
            bump("topDismountRequestsSent")
        end
        return true
    end

    local function sendClimbProgress(target_position, arclength, outward)
        local attachment = mountState.attachment
        local sample = observe.sample()
        local now = simulationTime()
        local current_position = playerPosition()
        local space_key = anchorProvider.spaceKeyForCell(self.cell)
        -- A rejected report is retried as a new request, with a fresh sample and
        -- sequence and the current pose, under the original request's deadline.
        local previous = mountState.pendingProgress
        if mountState.phase ~= "mounted"
            or mountState.pendingCorrection ~= nil
            or (previous ~= nil and not previous.rejected)
            or now - mountState.lastProgressAt
                < constants.CLIMB_PROGRESS_INTERVAL
            or attachment == nil
            or sample == nil
            or current_position == nil
            or space_key == nil
            or observe.descriptor() == nil
            or sample.ropeId ~= attachment.ropeId
            or sample.proposedSpaceKey ~= space_key
            or now - sample.sampledAt > constants.SAMPLE_TTL
        then
            return false
        end
        -- A sharp bend can amplify a small collision displacement into a larger
        -- inverse arclength change. Hold briefly for the existing authority budget
        -- instead of sending a known-invalid report and timing out the attachment.
        local elapsed = now - (mountState.lastAuthorityAt or now)
        if not climbing.arclengthAllowed(mountState.confirmedArclength,arclength,elapsed,
                climbLimits())
            or not climbing.orbitAllowed(mountState.confirmedOutward,outward,elapsed)
            or not climbing.bodyOffsetAllowed(mountState.confirmedBodyOffset,mountState.bodyOffset,elapsed) then
            bump("climbProgressLimitHolds")
            return false
        end
        local sequence = nextMountSequence()
        if sequence == nil then
            return false
        end
        local progress = contracts.validateCorrection({
            schemaVersion = constants.CORRECTION_SCHEMA_VERSION,
            source = self.object,
            ropeId = attachment.ropeId,
            climbGeneration = attachment.climbGeneration,
            sequence = sequence,
            sampleGeneration = sample.solverGeneration,
            sampleSequence = sample.sequence,
            proposedSpaceKey = space_key,
            requestedAt = now,
            targetPosition = target_position,
            reason = "climb",
            bodyOffset = mountState.bodyOffset,
        }, {
            expectedSource = self.object,
            expectedRopeId = attachment.ropeId,
            currentSpaceKey = space_key,
            playerPosition = current_position,
            sampleGeneration = sample.solverGeneration,
            sampleSequence = sample.sequence,
            now = now,
        })
        if progress == nil then
            bump("climbProgressSendFailures")
            return false
        end
        mountState.pendingProgress = {
            bodyOffset = mountState.bodyOffset,
            targetPosition = discovery.copyPoint(progress.targetPosition),
            arclength = arclength,
            outward = discovery.copyPoint(
                outward or attachment.preferredOutward
            ),
            requestedAt = progress.requestedAt,
            sequence = progress.sequence,
            -- Retries never extend the deadline; it counts from the first request.
            firstRequestedAt = previous and previous.firstRequestedAt or progress.requestedAt,
            rejections = previous and previous.rejections or 0,
            lastRejectionReason = previous and previous.lastRejectionReason,
        }
        mountState.lastProgressAt = now
        local sent = errors:attempt("player.sendClimbProgress",
            core.sendGlobalEvent,
            constants.CLIMB_PROGRESS_EVENT,
            progress
        )
        if not sent then
            mountState.pendingProgress = previous
            bump("climbProgressSendFailures")
            return false
        end
        if previous ~= nil then bump("climbProgressRetriesSent") end
        bump("climbProgressSent")
        return true
    end

    local function acceptClimbProgressResult(payload)
        if pendingRequestFor(contracts.movementReplyIdentity(payload)) ~= "progress" then
            bump("climbProgressResultsIgnored")
            return
        end
        local attachment = assert(mountState.attachment)
        local pending = assert(mountState.pendingProgress)
        local result = contracts.validateClimbProgressResult(payload, {
            expectedRopeId = attachment.ropeId,
            climbGeneration = attachment.climbGeneration,
            sequence = pending.sequence,
            targetPosition = pending.targetPosition,
        })
        if result == nil then
            bump("climbProgressRejected")
            detach("climb_progress_rejected")
            return
        end
        mountState.pendingProgress = nil
        if pending.rejections > 0 then bump("climbProgressRetriesAccepted") end
        mountState.confirmedArclength = pending.arclength
        mountState.confirmedBodyOffset = pending.bodyOffset
        mountState.lastAuthorityAt = pending.requestedAt
        local previous_outward = mountState.confirmedOutward
        mountState.confirmedOutward = discovery.copyPoint(pending.outward)
        attachment.arclength = pending.arclength
        attachment.targetPosition = discovery.copyPoint(pending.targetPosition)
        local orbit_angle = climbing.outwardAngle(
            previous_outward,
            pending.outward
        )
        if orbit_angle ~= nil
            and orbit_angle >= constants.CLIMB_ORBIT_PROGRESS_ANGLE
        then
            bump("orbitProgressConfirmed")
        end
        bump("climbProgressConfirmed")
    end

    local function expireClimbProgress(now)
        local pending = mountState.pendingProgress
        if pending == nil
            or now - pending.firstRequestedAt <= constants.CLIMB_PROGRESS_TIMEOUT
        then
            return false
        end
        if pending.rejected then
            -- GLOBAL answered, and no retry was accepted in time.
            bump("climbProgressRetriesExpired")
            detach("global_rejection")
        else
            bump("climbProgressTimeouts")
            detach("climb_progress_timeout")
        end
        return true
    end

    -- Logs why the top exit found no landing: each kind of reason once per
    -- position, again after the feet move more than MANTLE_REFUSAL_RADIUS or
    -- the player lets go. Diagnostics only.
    local function logTopExit(kind, lines, position)
        local memory = mountState.topExitLog
        local moved = memory ~= nil and position ~= nil and memory.position ~= nil
            and discovery.distance(memory.position, position) > constants.MANTLE_REFUSAL_RADIUS
        if memory == nil or moved then
            memory = { position = position and discovery.copyPoint(position), kinds = {} }
            mountState.topExitLog = memory
        end
        if memory.kinds[kind] then return end
        memory.kinds[kind] = true
        for _, line in ipairs(lines) do print(line) end
    end

    local TOP_COLUMN_SIDES = { "ahead", "left", "right" }
    local function slopeDegrees(normal)
        return math.deg(math.acos(math.max(-1, math.min(1, normal.z))))
    end

    local function rejectionDetach(record)
        record.action = "detached"
        detach("global_rejection")
    end

    local function acceptMovementRejection(payload)
        bump("movementRejectionsReceived")
        local identity = contracts.movementReplyIdentity(payload)
        if identity == nil then
            bump("movementRejectionsUnidentified")
            return
        end
        local request = pendingRequestFor(identity)
        if request == nil then
            bump("movementRejectionsIgnored")
            return
        end
        local attachment = assert(mountState.attachment)
        local now = simulationTime()
        local rejection = contracts.validateMovementRejection(payload, {
            expectedRopeId = attachment.ropeId,
            climbGeneration = attachment.climbGeneration,
            sequence = identity.sequence,
            request = request,
        })
        local record = { request = request, sequence = identity.sequence,
            climbGeneration = identity.climbGeneration, at = now }
        mountState.lastRejection = record
        if rejection == nil then
            record.action = "detached"
            bump("movementRejectionReplyFailures")
            detach("rejection_reply_invalid")
            return
        end
        local class = assert(contracts.rejectionClass(request, rejection.reason))
        record.reason, record.detail, record.class = rejection.reason, rejection.detail, class
        bump("movementRejectionsHandled")
        if request == "reattach" then
            -- Transient refusals retry under the original deadline (design 8.2).
            local reattach = assert(mountState.reattach)
            reattach.request = nil
            reattach.lastFailure = rejection.reason
            reattach.lastFailureDetail = rejection.detail
            if class == "transient" then
                reattach.nextRequestAt = now + constants.REATTACH_RETRY_INTERVAL
                record.action = "retrying"
                return
            end
            record.action = "detached"
            detach("reattach_refused")
            return
        end
        if request == "mount" then
            -- Nothing is held yet: no wait for the 0.75 s timeout.
            mountState.lastMountFailure = "global_rejection"
            rejectionDetach(record)
            return
        end
        if request == "mantle" then
            local mantle = assert(mountState.mantle)
            local pending = assert(mantle.pending)
            mantle.pending = nil
            mountState.mantleStatus.lastFailure = "global_rejection"
            mountState.mantleStatus.lastGlobalRefusal = rejection.reason
            print(string.format("Rope Arrow: GLOBAL refused the mantle's %s: %s.", pending.kind, rejection.reason))
            if rejection.detail ~= nil then
                mantle.failureLines = { "GLOBAL's detail: " .. tostring(rejection.detail) }
            end
            -- A refused start leaves GLOBAL's authority unchanged and the
            -- player where they were (section 6); a broken one detaches.
            if pending.kind == "start" and class ~= "broken" then
                rememberMantleRefusal(mantle.plan.edgePosition, now)
                record.action = "returned"
                returnFromMantle(now)
                return
            end
            rejectionDetach(record)
            return
        end
        if request == "progress" then
            local pending = assert(mountState.pendingProgress)
            -- A repeated `future` is a clock disagreement; retrying cannot fix it.
            if class == "broken"
                or (rejection.reason == "future" and pending.lastRejectionReason == "future")
            then
                rejectionDetach(record)
                return
            end
            -- The confirmed pose is unchanged. The report stays pending, so rejoins,
            -- clearance legs and top exits keep waiting until a retry is accepted.
            pending.rejected = true
            pending.rejections = pending.rejections + 1
            pending.lastRejectionReason = rejection.reason
            record.action = "retrying"
            return
        end
        local pending = assert(mountState.pendingCorrection)
        mountState.pendingCorrection = nil
        mountState.expectedTeleport = false
        if class == "broken" then
            rejectionDetach(record)
            return
        end
        if request == "dismount" then
            -- As an unconfirmed top exit: the next 0.25 s attempt retries.
            logTopExit("refused", { string.format("Rope Arrow: no top exit: GLOBAL refused the dismount: %s (%s);"
                .. " the next attempt retries.", tostring(rejection.reason), tostring(rejection.detail)) },
                playerPosition())
            mountState.phase = "mounted"
            mountState.desiredArclength = mountState.confirmedArclength
            mountState.animationState = "idle"
            bump("topDismountFailures")
            record.action = "returned"
            return
        end
        local clearance = mountState.clearance or {}
        mountState.clearance = clearance
        if class == "disagreement" and clearance.rejectedForDisagreement then
            rejectionDetach(record)
            return
        end
        -- As an invalidated plan: cancel it, skip its radius for 1.2 s, and hold.
        local adjustment = mountState.clearanceAdjustment
        clearance.rejectRadius = adjustment and adjustment.finalGoal or pending.bodyOffset
        clearance.rejectUntil = now + 2 * constants.BODY_CLEARANCE_RETRY_DELAY
        clearance.stableSince = nil
        -- Only a confirmed clearance correction clears this; a transient
        -- rejection leaves the next plan to decide.
        if class == "disagreement" then clearance.rejectedForDisagreement = true end
        mountState.clearanceAdjustment = nil
        mountState.nextClearanceCheckAt = now + constants.BODY_CLEARANCE_RETRY_DELAY
        mountState.clearanceBlocked = true
        bump("clearanceRejectionHolds")
        record.action = "held"
    end

    -- The top exit (5.6 of the mantle design keeps it as the fallback). A
    -- landing needs ground you can stand on (the engine's 46 degrees, as for
    -- the mantle's stand finish; owner, after live test R7, tracker B7): on
    -- steeper ground there is no top exit, and the climb holds at the rope's
    -- end until the player lets go. Each failure says why in openmw.log.
    local function attemptTopDismount()
        bump("topDismountAttempts")
        local attachment = mountState.attachment
        local current_position = playerPosition()
        if attachment == nil or current_position == nil
            or observe.descriptor() == nil
            or mountState.confirmedArclength == nil
            or mountState.confirmedArclength
                > constants.TOP_DISMOUNT_TRIGGER_DISTANCE
        then
            bump("topDismountFailures")
            local why = (attachment == nil or current_position == nil) and "no attachment or position"
                or observe.descriptor() == nil and "no rope descriptor"
                or mountState.confirmedArclength == nil and "no confirmed grip"
                or string.format("not near the knot (the confirmed grip %.1f from it, within %.1f needed)",
                    mountState.confirmedArclength, constants.TOP_DISMOUNT_TRIGGER_DISTANCE)
            logTopExit("guard", { "Rope Arrow: no top exit: " .. why .. "." }, current_position)
            return false
        end
        local anchor = observe.descriptor().anchorPosition
        local columns = climbing.topLandingColumns(
            anchor,
            observe.descriptor().anchorNormal,
            attachment.preferredOutward
        )
        if columns == nil then
            bump("topDismountFailures")
            logTopExit("columns", { "Rope Arrow: no top exit: no landing columns (the arrow's position is"
                .. " malformed)." }, current_position)
            return false
        end
        local reasons, first_steep, walkable_seen = {}, nil, false
        local function columnLine(index, column, text)
            reasons[#reasons + 1] = string.format("Rope Arrow:   column %d (%s, %.0f out) from %s down to z %.1f: %s",
                index, TOP_COLUMN_SIDES[math.floor((index - 1) / #constants.TOP_LANDING_DISTANCES) + 1] or "-",
                column.distance, pointText({ x = column.x, y = column.y, z = column.topZ }), column.bottomZ, text)
        end
        for index, column in ipairs(columns) do
            local ground = castMountRay(
                { x = column.x, y = column.y, z = column.topZ },
                { x = column.x, y = column.y, z = column.bottomZ },
                constants.TOP_GROUND_PROBE_RADIUS
            )
            if ground == nil then
                columnLine(index, column, "no answer (outside the active area, or the query failed)")
            elseif not ground.hit then
                columnLine(index, column, "no ground")
            elseif ground.hitPos == nil or ground.hitNormal == nil then
                columnLine(index, column, "a hit without its position or normal")
            elseif ground.hitNormal.z < constants.TOP_MIN_GROUND_NORMAL_Z then
                first_steep = first_steep or ground
                columnLine(index, column, string.format("ground at z %.1f too steep (slope %.1f degrees, normal z"
                    .. " %.2f, under %.2f)", ground.hitPos.z, slopeDegrees(ground.hitNormal), ground.hitNormal.z,
                    constants.TOP_MIN_GROUND_NORMAL_Z))
            elseif not deployment.isWalkable(ground.hitNormal) then
                first_steep = first_steep or ground
                columnLine(index, column, string.format("ground at z %.1f too steep to stand on (slope %.1f degrees,"
                    .. " normal z %.2f)", ground.hitPos.z, slopeDegrees(ground.hitNormal), ground.hitNormal.z))
            else
                walkable_seen = true
                local target = {
                    x = column.x,
                    y = column.y,
                    z = climbing.topLandingHeight(ground.hitPos, ground.hitNormal,
                        mountState.clearanceProfile.teleportHalfWidth),
                }
                if not climbing.matchesTopLanding(
                    anchor,
                    observe.descriptor().anchorNormal,
                    attachment.preferredOutward,
                    target
                ) then
                    columnLine(index, column, string.format("the landing at z %.1f is %.1f from the arrow's height,"
                        .. " outside GLOBAL's bound %.1f to %.1f", target.z, target.z - anchor.z,
                        constants.TOP_LANDING_MIN_Z_OFFSET,
                        constants.TOP_LANDING_MAX_Z_OFFSET + constants.TOP_LANDING_RISE_LIMIT))
                else
                    local clear, hit = hasMountClearance(current_position, target, attachment.preferredOutward)
                    if not clear then
                        columnLine(index, column, string.format("no body clearance to the landing %s: %s by %s at %s",
                            pointText(target), tostring(hit and hit.status), tostring(hit and hit.probe),
                            pointText(hit and hit.hitPosition)))
                    else
                        local landing = { groundNormalZ = ground.hitNormal.z,
                            rise = target.z - ground.hitPos.z - constants.TOP_LANDING_SKIN }
                        local sent, why = sendMountedCorrection("dismount", target, 0, nil, nil, landing)
                        if sent then
                            return true
                        end
                        bump("topDismountFailures")
                        columnLine(index, column, "clear, but the dismount could not be sent: " .. tostring(why))
                        local lines = { string.format("Rope Arrow: no top exit (feet at %.0f, %.0f, %.0f): the"
                            .. " landing %s is clear, but the dismount could not be sent: %s.", current_position.x,
                            current_position.y, current_position.z, pointText(target), tostring(why)) }
                        for _, line in ipairs(reasons) do lines[#lines + 1] = line end
                        logTopExit("send", lines, current_position)
                        return false
                    end
                end
            end
        end
        bump("topClearanceFailures")
        local lines
        if first_steep ~= nil and not walkable_seen then
            lines = { string.format("Rope Arrow: no top exit: the ground at the top is too steep to stand on (slope"
                .. " %.1f degrees, normal z %.2f; you can stand on under %.0f degrees); holding at the rope's end.",
                slopeDegrees(first_steep.hitNormal), first_steep.hitNormal.z,
                math.deg(math.acos(deployment.MIN_WALKABLE_NORMAL_Z))) }
        else
            lines = { string.format("Rope Arrow: no top exit (feet at %.0f, %.0f, %.0f): none of the %d landing"
                .. " columns passed; holding at the rope's end.", current_position.x, current_position.y,
                current_position.z, #columns) }
        end
        for _, line in ipairs(reasons) do lines[#lines + 1] = line end
        logTopExit(first_steep ~= nil and not walkable_seen and "steep" or "none", lines, current_position)
        return false
    end

    local function rangeAction(key)
        if type(input.getRangeActionValue) ~= "function" then
            bump("inputReadFailures")
            return 0
        end
        local value = input.getRangeActionValue(key)
        if not finiteNumber(value) then
            bump("inputReadFailures")
            return 0
        end
        return math.max(0, math.min(1, value))
    end

    local function copyClearanceValue(value)
        if type(value)~="table" then return value end
        local result={}
        for key,item in pairs(value) do result[key]=copyClearanceValue(item) end
        return result
    end

    local function clearanceClock()
        if not clearanceTrace.enabled or type(core.getRealTime)~="function" then return nil end
        local ok,value=errors:attempt("player.clearanceClock", core.getRealTime)
        return ok and finiteNumber(value) and value or nil
    end

    local function recordClearanceDecision(reason,plan,target,position,movement,queries,started)
        local closest=discovery.closestPoint(observe.sample().points,
            pointAtHeight(position,constants.MOUNT_CHEST_HEIGHT))
        local decision={at=simulationTime(),ropeId=observe.descriptor().ropeId,
            climbGeneration=mountState.climbGeneration,reason=reason,status=plan.status,
            position=discovery.copyPoint(position),arclength=target.arclength,
            bodyOffset=mountState.bodyOffset,bodyLift=constants.bodyLift(mountState.bodyOffset),
            actualRadius=math.sqrt((position.x-target.position.x)^2+(position.y-target.position.y)^2),
            chestToRopeDistance=closest and closest.distance,
            goal=plan.goal,waypoints=copyClearanceValue(plan.waypoints),
            outward=discovery.copyPoint(target.outward),aheadArclength=plan.aheadArclength,
            input=movement,blocker=copyClearanceValue(plan.blocker),
            retractionBlocker=copyClearanceValue(plan.retractionBlocker),
            routeStage=plan.routeFailure and plan.routeFailure.stage,
            routeBlocker=copyClearanceValue(plan.routeFailure and plan.routeFailure.blocker),
            placementStage=plan.placementFailure and plan.placementFailure.stage,
            placementRadius=plan.placementFailure and plan.placementFailure.radius,
            placementBlocker=copyClearanceValue(plan.placementFailure and plan.placementFailure.blocker),
            queries=metric("mountWorldQueries")-queries}
        local finished=clearanceClock()
        if started and finished then decision.seconds=math.max(0,finished-started) end
        mountState.lastClearanceDecision=decision
        if clearanceTrace.enabled then
            local entries=clearanceTrace.entries
            if #entries==64 then table.remove(entries,1) end
            entries[#entries+1]=copyClearanceValue(decision)
        end
    end

    -- Read landing candidates once per plan. A missing floor cannot justify an
    -- automatic move to radius 192. Each candidate still needs a full body route.
    -- The check takes the route's cast (R7): a half step's budgeted one, or
    -- none for castMountRay.
    local function topExitLandingCheck(outward)
        local columns=climbing.topLandingColumns(observe.descriptor().anchorPosition,
            observe.descriptor().anchorNormal,outward) or {}
        local targets={}
        for _,column in ipairs(columns) do
            local ground=castMountRay({x=column.x,y=column.y,z=column.topZ},
                {x=column.x,y=column.y,z=column.bottomZ},constants.TOP_GROUND_PROBE_RADIUS)
            if not ground then
                local failure={status="unknown",probe="landing_ground"}
                return function() return false,failure end,failure
            end
            -- Only ground you can stand on (attemptTopDismount's rule).
            if ground.hit and ground.hitPos and ground.hitNormal
                and ground.hitNormal.z>=constants.TOP_MIN_GROUND_NORMAL_Z
                and deployment.isWalkable(ground.hitNormal) then
                local target={x=column.x,y=column.y,z=climbing.topLandingHeight(ground.hitPos,ground.hitNormal,
                    mountState.clearanceProfile.teleportHalfWidth)}
                if climbing.matchesTopLanding(observe.descriptor().anchorPosition,
                    observe.descriptor().anchorNormal,outward,target) then targets[#targets+1]=target end
            end
        end
        local failure=#targets==0 and {status="blocked",probe="no_landing"} or nil
        return function(position,cast)
            ---@type table|nil
            local blocker={status="blocked",probe="no_landing"}
            for _,target in ipairs(targets) do
                local clear,hit=hasMountClearance(position,target,outward,cast)
                if clear then return true end
                blocker=hit
                if hit and hit.status=="unknown" then return false,hit end
            end
            return false,blocker
        end,failure
    end

    -- Signed distance of position past target along the rope; positive is
    -- toward the tail (increasing arclength).
    local function alongRope(position, target)
        local tangent = target.tangent
        return (position.x - target.targetPosition.x) * tangent.x
            + (position.y - target.targetPosition.y) * tangent.y
            + (position.z - target.targetPosition.z) * tangent.z
    end

    local function teleportRealignment(position, target, points, movement)
        if mountState.pendingProgress then return false end
        -- A rejoin corrects sideways drift. Pulling the actor back along the rope
        -- against held climbing input was the reported straight-span jerk; a lag
        -- behind GLOBAL's reach is waited out instead, as that reach grows with
        -- time. Past either end of the rope, or beyond the farthest reach GLOBAL
        -- can grant, it can never follow, so the rejoin proceeds.
        local along = alongRope(position, target)
        local actor_s = target.arclength + along
        local backward = movement > 0 and -along or movement < 0 and along or 0
        local confirmed = mountState.confirmedArclength or target.arclength
        local reachable = movement > 0
            and actor_s >= confirmed - climbLimits().climbSpeed * constants.CLIMB_MAX_AUTHORITY_ELAPSED
                - constants.CLIMB_ARCLENGTH_TOLERANCE
            or movement < 0
            and actor_s <= confirmed + climbLimits().descentSpeed * constants.CLIMB_MAX_AUTHORITY_ELAPSED
                + constants.CLIMB_ARCLENGTH_TOLERANCE
        if backward > constants.CLIMB_REJOIN_ALONG_TOLERANCE and reachable
            and actor_s >= 0 and actor_s <= target.totalLength
        then
            bump("rejoinsDeferredAlongRope")
            return false
        end
        if climbing.crossesBodyLiftCorner(mountState.confirmedBodyOffset,target.bodyOffset) then
            if not ClimbClearance.route(points,target.arclength,target.arclength,target.outward,
                position,castMountRay,{bodyOffset=mountState.bodyOffset,
                    confirmedBodyOffset=mountState.confirmedBodyOffset,profile=mountState.clearanceProfile,
                    facing=bodyFacing()},
                target.bodyOffset) then return false end
            target=climbing.orbitTargetAt(points,target.arclength,target.outward,
                {bodyOffset=constants.BODY_LIFT_START_OFFSET})
            if not target then return false end
        end
        if not hasMountClearance(position,target.targetPosition,target.outward)
            or not ClimbClearance.corridorClear(castMountRay,position,target.targetPosition,mountState.clearanceProfile)
        then return false end
        if sendMountedCorrection("clearance",target.targetPosition,target.arclength,target.outward,target.bodyOffset) then
            bump("realignmentTeleportsSent")
            return true
        end
        return false
    end

    local function holdDescent(reason)
        local mount=mountState
        mount.clearance.descentStop=reason
        mount.clearance.stableSince=nil
        mount.clearanceAdjustment=nil
        mount.clearanceBlocked=false
        mount.animationState="idle"
    end

    -- The speed a mantle is planned at (5.11): the reachable fly speed under
    -- the 0.8 input cap, never above the attachment's climbing limit. 0 when
    -- the speed cannot be read; a plan under 16 is refused (too_slow).
    local function plannedMantleSpeed()
        local limit = climbLimits().climbSpeed
        local magnitude, formula = nativeMovementMagnitude(1, limit, constants.CLIMB_ENGINE_CONTROL_MAGNITUDE)
        if magnitude == 0 or formula == nil then return 0 end
        return math.min(limit, constants.CLIMB_ENGINE_CONTROL_MAGNITUDE * formula)
    end

    local function mantleRefusedRecently(edge)
        local now = simulationTime()
        local kept, refused = {}, false
        for _, entry in ipairs(mountState.mantleRefusals) do
            if now < entry.untilTime then
                kept[#kept + 1] = entry
                if discovery.distance(entry.edge, edge) <= constants.MANTLE_REFUSAL_RADIUS then refused = true end
            end
        end
        mountState.mantleRefusals = kept
        if refused then return true end
        -- The holds the mounted frames keep (R5.2).
        for _, hold in ipairs(mountState.mantleHolds) do
            if discovery.distance(hold.edge, edge) <= constants.MANTLE_REFUSAL_RADIUS then return "held" end
        end
        return false
    end

    -- 5.3: situation A tries the rope's bend, the arrow's wall, then the
    -- climbing camera; situation B the camera only.
    local function mantleDirections(situation, sample)
        local directions = {}
        local grip = mountState.confirmedArclength
        if situation == "A" then
            local bend = MantleSearch.bendDirection(sample.points, grip)
            if bend then directions[#directions + 1] = { source = "bend", direction = bend } end
            local descriptor = observe.descriptor()
            local wall = descriptor and MantleSearch.wallDirection(descriptor.anchorNormal, grip)
            if wall then directions[#directions + 1] = { source = "wall", direction = wall } end
        end
        local camera_direction = MantleSearch.cameraDirection(mountState.cameraProxy.viewYaw)
        if camera_direction then directions[#directions + 1] = { source = "camera", direction = camera_direction } end
        return directions
    end

    -- One search pass (5.2-5.10). GLOBAL checks a start against its authority
    -- arclength, which equals the confirmed one while no report is pending.
    local function searchMantle(situation, directions, position, now, trigger)
        local sample = observe.sample()
        if sample == nil or mountState.clearanceProfile == nil or mountState.confirmedArclength == nil then
            return nil, "no_sample"
        end
        bump("mantleSearches")
        local plan, refusal, diagnostics = MantleSearch.find({
            cast = castMountRay, situation = situation, directions = directions,
            feetPosition = position, profile = mountState.clearanceProfile, points = sample.points,
            gripArclength = mountState.confirmedArclength, ropeGap = climbLimits().mantleRopeGap,
            reach = climbLimits().mantleReach, climbSpeed = climbLimits().climbSpeed,
            plannedSpeed = plannedMantleSpeed(),
            skipEdge = mantleRefusedRecently,
            -- The menu's tuning; like the obstacle checks, it changes only
            -- while no rope is held.
            tuning = { landingStep = clearanceSettings.mantleLandingStep,
                slopeRise = clearanceSettings.mantleSlopeRise,
                landingRange = clearanceSettings.mantleLandingRange,
                crossingLimit = clearanceSettings.mantleCrossingLimit,
                minimumFooting = clearanceSettings.mantleMinFooting },
        })
        local status = mountState.mantleStatus
        status.situation = situation
        status.lastSearchAt = now
        status.lastRefusal = plan == nil and refusal or nil
        status.direction = plan and plan.source or diagnostics.directions[1]
        status.edges = { estimated = diagnostics.estimated, refined = diagnostics.refined }
        status.continuations = diagnostics.continuations
        status.unknownColumns = diagnostics.unknownColumns
        status.unknownSamples = #diagnostics.unknownSamples
        status.queries = diagnostics.queries
        status.trigger = trigger
        status.reasons = plan == nil and MantleSearch.describe(diagnostics) or {}
        for _, refused in ipairs(diagnostics.refusals) do rememberMantleRefusal(refused.edge, now) end
        local trace = mountState.mantleTrace
        if #trace >= constants.MANTLE_TRACE_LENGTH then table.remove(trace, 1) end
        trace[#trace + 1] = { at = now, situation = situation, trigger = trigger,
            position = discovery.copyPoint(position), refusal = plan == nil and refusal or nil,
            finish = plan and plan.finish, direction = status.direction, reasons = status.reasons }
        -- A held climb's refusal goes to openmw.log, once per change: live
        -- reports then say why no mantle was offered. A search that only
        -- skipped remembered edges adds nothing.
        if plan == nil and situation == "A" and refusal ~= "refused_recently" then
            local key = tostring(refusal) .. "|" .. tostring(status.reasons[1])
            local logged = mountState.mantleLogged
            if logged == nil or logged.key ~= key or now - logged.at >= constants.MANTLE_LOG_REPEAT then
                mountState.mantleLogged = { key = key, at = now }
                print(string.format("Rope Arrow: no mantle here (%s, feet at %.0f, %.0f, %.0f): %s.",
                    tostring(trigger), position.x, position.y, position.z, tostring(refusal)))
                for index = 1, math.min(constants.MANTLE_LOG_LINES, #status.reasons) do
                    print("Rope Arrow:   " .. status.reasons[index])
                end
            end
        end
        return plan, refusal, diagnostics
    end

    local function mantleLegs(plan)
        local legs = {}
        local from = plan.feetPosition
        if plan.outwardPosition then
            legs[#legs + 1] = { name = "outward", from = from, target = plan.outwardPosition }
            from = plan.outwardPosition
        end
        legs[#legs + 1] = { name = "rising", from = from, target = plan.risePosition }
        legs[#legs + 1] = { name = "crossing", from = plan.risePosition, target = plan.finishPosition }
        return legs
    end

    -- The hang point's hand height (R6.2, R7.8): the ledge hang's hands above
    -- the feet, on the normal or the beast model, times the race's height for
    -- the actor's sex (it scales rendering only, npc.cpp:1139-1140, 1163)
    -- and the reference's scale (objectbindings.cpp:317-318). nil when a
    -- record or a value cannot be read.
    function stage2.handHeight()
        local record = types.NPC.record(self)
        if record == nil then return nil end
        local race = types.NPC.races.record(record.race)
        if race == nil or race.height == nil then return nil end
        local height = record.isMale and race.height.male or race.height.female
        local scale = self.scale
        if not finiteNumber(height) or height <= 0 or not finiteNumber(scale) or scale <= 0 then return nil end
        local hands = race.isBeast and constants.MANTLE_HANG_HAND_HEIGHT_BEAST or constants.MANTLE_HANG_HAND_HEIGHT
        return hands * height * scale
    end

    -- M2 or today's mantle, decided once, at the start (R6.7, R7.1, R7.8; O11,
    -- O12, O13). The gate asks the presenter whether this attachment can
    -- present M2 now, for a stand only. M2's plan is then finalized before
    -- the start is sent: its legs and fast start, the finish speed (the
    -- higher of the menu's and the planned speed), the three fields, the
    -- plan check again, and the durations both sides use. Otherwise the
    -- builder's legacy tuple goes as it is. Returns the plan to send, and
    -- M2's state or nil.
    function stage2.finalize(plan)
        if plan.finish ~= "stand" then return plan, nil end
        local function today(reason, ...)
            print(string.format("Rope Arrow: mantle as today (M4): " .. reason .. ".", ...))
            return plan, nil
        end
        local ready, refusal = presentation.mantleReady()
        if not ready then
            if refusal == "profile" then return plan, nil end
            return today("the presentation is not ready for M2 (%s)", refusal)
        end
        local hands = stage2.handHeight()
        if hands == nil then return today("the hang's hand height cannot be read") end
        local shape = MantleFinish.shape(plan, hands)
        if shape == nil then return today("no travel left for a fast finish") end
        local finish_speed = math.max(clearanceSettings.mantleFinishSpeed, plan.plannedSpeed)
        local boost = 0
        if finish_speed > plan.plannedSpeed then
            local points, infeasible = stage2.boostPoints(finish_speed)
            if points == nil then
                return today("no boost reaches a finish at %.0f u/s (%s)", finish_speed, infeasible)
            end
            boost = points
        end
        local finalized = {}
        for key, value in pairs(plan) do finalized[key] = value end
        finalized.hangTime = shape.hang and constants.MANTLE_HANG_TIME or 0
        finalized.finishSpeed = finish_speed
        finalized.finishDistance = shape.finishDistance
        local sample = observe.sample()
        if sample == nil then return today("no rope sample to check M2's plan against") end
        local ok, reason = Mantle.checkPlan(finalized, { points = sample.points,
            gripArclength = mountState.confirmedArclength, ropeGap = climbLimits().mantleRopeGap,
            reach = climbLimits().mantleReach, climbSpeed = climbLimits().climbSpeed,
            crossingLimit = clearanceSettings.mantleCrossingLimit })
        if not ok then return today("M2's plan failed its check (%s)", tostring(reason)) end
        finalized.routeLength = Mantle.routeLength(finalized)
        finalized.plannedDuration, finalized.playerLimit, finalized.globalExpiry =
            Mantle.durations(finalized.routeLength, finalized)
        -- The boost goes on before the start is sent: a fast budget is never
        -- sent with a slower delivery (R7.1).
        if boost > 0 and not stage2.addBoost(boost) then
            return today("the boost of %d Levitate points could not be applied", boost)
        end
        return finalized, { legs = shape.legs, hang = shape.hang, approach = shape.approach, handHeight = hands,
            splitPoint = shape.splitPoint,
            clipRate = MantleFinish.clipRate(shape.finishDistance, finish_speed),
            clipLength = math.max(shape.finishDistance / finish_speed, constants.MANTLE_CLIP_TIME), boost = boost }
    end

    -- The boost's inputs (R7.8), read as nativeMovementMagnitude reads them
    -- and behind the same boundary: a read that fails makes the boost
    -- infeasible, so the mantle is today's.
    function stage2.boostPoints(finish_speed)
        local ok, inputs = errors:attempt("player.mantleBoostInputs", function()
            local actor = types.Actor
            local werewolf = 1
            if types.NPC and types.NPC.isWerewolf(self) then
                werewolf = math.max(1, core.getGMST("fWereWolfRunMult"))
            end
            return { finishSpeed = finish_speed, speed = actor.stats.attributes.speed(self).modified,
                levitate = actor.activeEffects(self):getEffect(core.magic.EFFECT_TYPE.Levitate).magnitude,
                encumbrance = actor.getEncumbrance(self), capacity = actor.getCapacity(self),
                minimum = core.getGMST("fMinFlySpeed"), maximum = core.getGMST("fMaxFlySpeed"),
                encumberedEffect = core.getGMST("fEncumberedMoveEffect"),
                scale = self.scale * mountState.raceWeight * werewolf,
                correction = mountState.nativeSpeedScale.climb, controlCap = constants.CLIMB_ENGINE_CONTROL_MAGNITUDE }
        end)
        if not ok then return nil, "unreadable" end
        return MantleFinish.boostPoints(inputs)
    end

    -- The boost is part of the owned Levitate (R6.4, R7.8): applied as a
    -- delta, never by setting or removing the whole effect, and added to the
    -- total a save keeps and every release removes. M2's own record of it
    -- (mantle.m2.boost) is what a return to the rope takes off again.
    function stage2.addBoost(points)
        assert(mountState.gravitySuppressionOwned, "a climb owns its Levitate before a mantle boosts it")
        if not modifyGravitySuppression(points) then
            bump("mantleBoostFailures")
            return false
        end
        mountState.gravitySuppressionAmount = mountState.gravitySuppressionAmount + points
        bump("mantleBoosts")
        return true
    end

    -- Back on the rope (a refused or cancelled start, a blocked rise's
    -- return): only the boost goes, and the climb keeps its own Levitate. A
    -- failed removal stays owed, retried while mounted, and goes with the
    -- whole total at the next release.
    function stage2.removeBoost(m2)
        local points = m2 and m2.boost or 0
        if points <= 0 then return end
        m2.boost = 0
        if modifyGravitySuppression(-points) then
            mountState.gravitySuppressionAmount = mountState.gravitySuppressionAmount - points
            return
        end
        bump("mantleBoostFailures")
        stage2.boostOwed = points
        print(string.format("Rope Arrow: the mantle's boost of %d Levitate points could not be removed yet; it is"
            .. " retried.", points))
    end

    -- Sends the start (section 6) and enters phase "mantling": the player
    -- hovers with neutral controls until GLOBAL answers, and never moves first.
    -- FLOW's Mantle (I.Flow v6) takes the climb off the rope when FLOW is
    -- installed (owner, 2026-12-16: FLOW's is smoother and more dependable).
    -- FLOW finds the lip itself, along the view (its hang's lip probe, then
    -- its ground sensor), and checks the climb with its own destination test;
    -- Rope Arrow only lets go and asks. Without FLOW v6, Rope Arrow's own
    -- mantle below runs as before. Situations, offers and modes stay Rope
    -- Arrow's: A (Up held into a blocked climb or the rope's top), B (hanging
    -- still, facing a ledge), Prompt or Automatic.
    local flowMantle = { note = nil }   -- one local: this function is at Lua's 200-local limit
    function flowMantle.ready()
        local flow = I.Flow
        return flow ~= nil and (tonumber(flow.version) or 0) >= 6
            and type(flow.findMantle) == "function" and type(flow.mantle) == "function"
    end

    function flowMantle.find(yaw)
        local ok, plan, why = errors:attempt("player.flowFindMantle", I.Flow.findMantle, { yaw = yaw })
        if not ok then return nil, "error" end
        if plan == nil and why ~= flowMantle.note then
            flowMantle.note = why
            print("Rope Arrow: no FLOW mantle here: " .. tostring(why) .. ".")
        end
        return plan, why
    end

    function flowMantle.hand(plan, situation, trigger)
        flowMantle.note = nil
        local lip = plan.ledge
        print(string.format("Rope Arrow: FLOW's mantle takes the climb (situation %s, trigger %s), lip at %.0f, %.0f, %.0f.",
            situation, tostring(trigger), lip.x, lip.y, lip.z))
        mountState.mantleOffer = nil
        mountState.mantleStatus.offer = nil
        bump("flowMantles")
        detach("flow_mantle")
        flowHold.resumeNow()
        local ok, took, why = errors:attempt("player.flowMantle", I.Flow.mantle, { ledge = lip })
        if not (ok and took) then
            bump("flowMantleRefusals")
            print("Rope Arrow: FLOW refused the mantle after the release: " .. tostring(why) .. ".")
        end
        return true
    end

    function flowMantle.offer(plan, situation, position, now, up_held, trigger)
        local mode = choices.mantleMode
        local silent = situation == "B" and mode == "automatic"
        mountState.mantleOffer = { situation = situation, plan = plan, flow = true,
            madeAt = discovery.copyPoint(position), madeTime = now, yaw = mountState.cameraProxy.viewYaw,
            latchArmed = not up_held, nextCheckAt = now + constants.MANTLE_SEARCH_INTERVAL, mode = mode,
            takeAt = silent and now + constants.MANTLE_AUTOMATIC_WAIT or nil }
        mountState.mantleStatus.offer = situation
        bump("mantleOffers")
        print(string.format("Rope Arrow: FLOW mantle offered (situation %s, mode %s, trigger %s).",
            situation, tostring(mode), tostring(trigger)))
        if not silent then
            require("openmw.ui").showMessage(situation == "A" and MANTLE_PROMPT_OVER or MANTLE_PROMPT_ONTO)
        end
    end

    local function startMantle(plan, now)
        if mountState.phase ~= "mounted" or mountState.pendingProgress ~= nil
            or mountState.pendingCorrection ~= nil
        then
            return false
        end
        local m2
        plan, m2 = stage2.finalize(plan)
        local fields = {
            feetPosition = discovery.copyPoint(plan.feetPosition),
            direction = discovery.copyPoint(plan.direction),
            edgePosition = discovery.copyPoint(plan.edgePosition),
            outwardPosition = plan.outwardPosition and discovery.copyPoint(plan.outwardPosition) or nil,
            risePosition = discovery.copyPoint(plan.risePosition),
            plannedSpeed = plan.plannedSpeed,
            finish = plan.finish,
            hangTime = plan.hangTime,
            finishSpeed = plan.finishSpeed,
            finishDistance = plan.finishDistance,
        }
        if plan.finish == "stand" then
            fields.crossPosition = discovery.copyPoint(plan.finishPosition)
        else
            fields.arclength = plan.pose.arclength
            fields.outward = discovery.copyPoint(plan.pose.outward)
            fields.bodyOffset = plan.pose.bodyOffset
        end
        local request, pending = buildMantleRequest("start", fields)
        if request == nil or pending == nil then
            stage2.removeBoost(m2)
            bump("mantleStartFailures")
            return false
        end
        local position = playerPosition()
        local offer = mountState.mantleOffer
        local offer_taken = offer ~= nil
        local taken_after_wait = offer ~= nil and offer.takenAfterWait == true
        local status = mountState.mantleStatus
        status.offer, status.lastFailure, status.lastOutcome, status.lastGlobalRefusal = nil, nil, nil, nil
        status.situation, status.direction, status.finish = plan.situation, plan.source, plan.finish
        status.reach, status.gap = plan.reach, plan.gap
        status.outward = plan.outwardPosition and discovery.distance(plan.feetPosition, plan.outwardPosition) or 0
        mountState.mantleOffer = nil
        mountState.mantleSteep = nil
        mountState.clearanceAdjustment = nil
        mountState.clearanceBlocked = nil
        mountState.animationState = "idle"
        mountState.phase = "mantling"
        mountState.lastProtectionAttemptAt = simulationTime()
        acquireSlowFall()
        mountState.mantle = { state = "pending", plan = plan, pending = pending, sequence = pending.sequence,
            mode = choices.mantleMode, offerTaken = offer_taken, takenAfterWait = taken_after_wait,
            startRequestedAt = pending.requestedAt, legs = m2 and m2.legs or mantleLegs(plan), m2 = m2,
            highest = position and position.z or plan.feetPosition.z }
        if not sendMantleRequest(request) then
            mountState.phase = "mounted"
            mountState.mantle = nil
            stage2.removeBoost(m2)
            endMantleProtection()
            bump("mantleStartFailures")
            return false
        end
        return true
    end

    -- In Automatic a ledge beside the rope (B) is offered with no message and
    -- taken after MANTLE_AUTOMATIC_WAIT unless a lapse rule withdraws it first
    -- (owner, tracker B16 option 2). The wait is keyed on the mode the offer
    -- was made in.
    local function makeMantleOffer(plan, situation, position, now, up_held, trigger)
        local mode = choices.mantleMode
        local silent = situation == "B" and mode == "automatic"
        local message = situation == "A" and MANTLE_PROMPT_OVER or MANTLE_PROMPT_ONTO
        mountState.mantleOffer = { situation = situation, plan = plan, madeAt = discovery.copyPoint(position),
            madeTime = now, yaw = mountState.cameraProxy.viewYaw, latchArmed = not up_held,
            nextCheckAt = now + constants.MANTLE_SEARCH_INTERVAL, mode = mode,
            takeAt = silent and now + constants.MANTLE_AUTOMATIC_WAIT or nil }
        mountState.mantleStatus.offer = situation
        bump("mantleOffers")
        local feet = plan.feetPosition
        local offered = string.format("Rope Arrow: mantle offered (situation %s, mode %s, feet at %.0f, %.0f, %.0f,"
            .. " direction %s, %s finish, reach %.1f, rope distance %.1f, trigger %s): ", situation, tostring(mode),
            feet.x, feet.y, feet.z, plan.source, plan.finish, plan.reach, plan.gap or -1, tostring(trigger))
        if silent then
            print(offered .. string.format("no message; taken after %.1f s unless withdrawn.",
                constants.MANTLE_AUTOMATIC_WAIT))
            return
        end
        print(offered .. "\"" .. message .. "\"")
        require("openmw.ui").showMessage(message)
    end

    -- offer: the offer being withdrawn; a start that failed after taking it
    -- has already cleared mountState.mantleOffer.
    local function lapseMantleOffer(reason, offer)
        mountState.mantleOffer = nil
        mountState.mantleStatus.offer = nil
        mountState.mantleStatus.lastLapse = reason
        bump("mantleOfferLapses")
        print(string.format("Rope Arrow: mantle offer withdrawn (situation %s, reason %s, after %.1f s).",
            offer.situation, reason, simulationTime() - offer.madeTime))
    end

    -- A standing offer is kept by searching again along its own direction for
    -- the same edge, whatever Up is doing (5.1, G2).
    local function recheckMantleOffer(offer, position, now)
        local plan = searchMantle(offer.situation,
            { { source = offer.plan.source, direction = offer.plan.direction } }, position, now, "offer")
        if plan ~= nil and MantleSearch.sameEdge(plan, offer.plan) then return plan end
        return nil
    end

    -- Situation A (5.2): with Up held, a climb that is blocked, unknown ahead,
    -- stopped by the engine, or at the rope's top (trigger names which). It
    -- runs before the rejoin, outset and top-exit searches; with no plan the
    -- pass goes on as before. Returns true when the mantle took the frame.
    local function considerMantleA(now, position, trigger)
        if choices.mantleMode == "off" or mountState.mantleOffer ~= nil
            or mountState.pendingProgress ~= nil or mountState.pendingCorrection ~= nil
            or now < (mountState.nextMantleSearchAt or -math.huge)
        then
            return false
        end
        mountState.nextMantleSearchAt = now + constants.MANTLE_SEARCH_INTERVAL
        if flowMantle.ready() then
            local flowPlan = flowMantle.find(mountState.cameraProxy.viewYaw)
            if flowPlan == nil then return false end
            if choices.mantleMode == "automatic" then return flowMantle.hand(flowPlan, "A", trigger) end
            flowMantle.offer(flowPlan, "A", position, now, true, trigger)
            return true
        end
        local sample = observe.sample()
        if sample == nil then return false end
        local plan, refusal, diagnostics = searchMantle("A", mantleDirections("A", sample), position, now, trigger)
        if plan == nil then
            if refusal == "too_steep" and diagnostics and diagnostics.allTooSteep then
                mountState.mantleSteep = { position = discovery.copyPoint(position), at = now }
            end
            return false
        end
        if choices.mantleMode == "automatic" then
            return startMantle(plan, now)
        end
        makeMantleOffer(plan, "A", position, now, true, trigger)
        return true
    end

    -- Situation B (5.2): hanging still with the climb clear, a ledge the
    -- camera faces. Always an offer, in Prompt and Automatic alike.
    local function considerMantleB(now, position)
        if choices.mantleMode == "off" or mountState.mantleOffer ~= nil or mountState.clearanceBlocked
            or mountState.pendingProgress ~= nil or mountState.pendingCorrection ~= nil
            or now < (mountState.nextMantleSearchAt or -math.huge)
        then
            return
        end
        mountState.nextMantleSearchAt = now + constants.MANTLE_SEARCH_INTERVAL
        if flowMantle.ready() then
            local flowPlan = flowMantle.find(mountState.cameraProxy.viewYaw)
            if flowPlan ~= nil then flowMantle.offer(flowPlan, "B", position, now, false, "still") end
            return
        end
        local direction = MantleSearch.cameraDirection(mountState.cameraProxy.viewYaw)
        if direction == nil then return end
        local plan = searchMantle("B", { { source = "camera", direction = direction } }, position, now, "still")
        if plan ~= nil then makeMantleOffer(plan, "B", position, now, false, "still") end
    end

    -- Decision 7: "It's too steep to climb." once, when situation A's only
    -- refusal was a steep top with no rope beyond its edge, and the climb
    -- stayed held there: no top exit, rejoin or detour moved the player within
    -- MANTLE_STEEP_SETTLE. Not again within 32 of where it showed until the
    -- player lets go. Runs on every mounted frame.
    local function settleSteepMessage(now, position)
        local steep = mountState.mantleSteep
        if steep == nil then return end
        if mountState.pendingCorrection ~= nil or mountState.clearanceAdjustment ~= nil
            or discovery.distance(steep.position, position) > constants.MANTLE_OFFER_DRIFT
        then
            mountState.mantleSteep = nil
            return
        end
        if now - steep.at < constants.MANTLE_STEEP_SETTLE then return end
        mountState.mantleSteep = nil
        local shown = mountState.mantleSteepShownAt
        if shown ~= nil and discovery.distance(shown, position) <= constants.MANTLE_REFUSAL_RADIUS then return end
        mountState.mantleSteepShownAt = discovery.copyPoint(position)
        bump("mantleSteepMessages")
        print(string.format("Rope Arrow: showed \"%s\" (feet at %.0f, %.0f, %.0f).", MANTLE_STEEP_MESSAGE,
            position.x, position.y, position.z))
        require("openmw.ui").showMessage(MANTLE_STEEP_MESSAGE)
    end

    -- A standing offer (5.1). Down, Left or Right, 16 of movement, or for B
    -- turning the camera 30 degrees away, lapses it. Releasing Up arms the
    -- latch; a fresh press takes the offer before this frame's climbing input
    -- and before any search, after checking the whole plan again. Returns true
    -- when the frame is spent: an A offer holds the climb.
    local function updateMantleOffer(now, position, forward, backward, left, right)
        local offer = assert(mountState.mantleOffer, "a standing offer")
        local deadzone = constants.CLIMB_INPUT_DEADZONE
        if backward > deadzone or left > deadzone or right > deadzone then
            lapseMantleOffer("input", offer)
            return false
        end
        if discovery.distance(position, offer.madeAt) > constants.MANTLE_OFFER_DRIFT then
            lapseMantleOffer("moved", offer)
            return false
        end
        if offer.situation == "B"
            and math.abs(shortestAngle(mountState.cameraProxy.viewYaw - offer.yaw)) > constants.MANTLE_OFFER_AIM
        then
            lapseMantleOffer("aim", offer)
            return false
        end
        noteHold("mantle_offered")
        local pressed = forward > deadzone and offer.latchArmed
        if forward <= deadzone then offer.latchArmed = true end
        if mountState.pendingProgress ~= nil or mountState.pendingCorrection ~= nil then
            return offer.situation == "A" or pressed
        end
        -- A fresh press, or Automatic's wait for a ledge beside the rope run
        -- out: the whole plan is checked again before anything moves.
        local waited = not pressed and offer.takeAt ~= nil and now >= offer.takeAt
        if (pressed or waited) and offer.flow then
            local flowPlan = flowMantle.ready() and flowMantle.find(offer.yaw) or nil
            if flowPlan ~= nil then return flowMantle.hand(flowPlan, offer.situation, waited and "wait" or "press") end
            lapseMantleOffer("refused", offer)
            return true
        end
        if pressed or waited then
            offer.latchArmed = false
            offer.takenAfterWait = waited
            local plan = recheckMantleOffer(offer, position, now)
            if plan ~= nil and startMantle(plan, now) then return true end
            rememberMantleRefusal(offer.plan.edgePosition, now)
            lapseMantleOffer("refused", offer)
            return true
        end
        if now >= offer.nextCheckAt then
            offer.nextCheckAt = now + constants.MANTLE_SEARCH_INTERVAL
            local plan
            if offer.flow then
                plan = flowMantle.ready() and flowMantle.find(offer.yaw) or nil
            else
                plan = recheckMantleOffer(offer, position, now)
            end
            if plan == nil then
                lapseMantleOffer("geometry", offer)
                return false
            end
            offer.plan = plan
        end
        return offer.situation == "A"
    end

    local function processClimbClearance(dt, target, aheadArclength, movement, orbit_movement, points)
        local mount = mountState
        local now, position = simulationTime(), assert(playerPosition())
        local clearanceState = mount.clearance or {}
        mount.clearance = clearanceState
        if orbit_movement ~= 0 and mount.clearanceAdjustment == nil then
            -- Native collision resolves orbiting. Never let a stale ascent hold
            -- consume the user's attempt to move around an obstruction.
            mount.clearanceBlocked = false
            return false
        end
        local ahead=climbing.orbitTargetAt(points,aheadArclength,target.outward,{bodyOffset=mount.bodyOffset})
        local endpoint=ahead and (movement<0
            and discovery.distance(position,target.targetPosition)>=constants.CLIMB_CORRECTION_THRESHOLD
            and ahead.targetPosition or {x=position.x+ahead.position.x-target.position.x,
                y=position.y+ahead.position.y-target.position.y,z=position.z+ahead.position.z-target.position.z})
        local descent_clear,descent_hit
        -- Only this invocation may reuse the actual movement corridor. Radial legs,
        -- landings and pre-teleport guards always make their own fresh checks.
        local actualCorridor = {}
        if movement<0 and endpoint then
            descent_clear,descent_hit=ClimbClearance.actualCorridor(castMountRay,position,endpoint,mount.clearanceProfile,actualCorridor)
            if not descent_clear then
                noteObstruction("descent",descent_hit,position,endpoint)
                -- A floor ends descent. Do not turn it into a request to move
                -- outward and gain lift in order to keep following rope below it.
                local ground=descent_hit and descent_hit.hitNormal
                    and descent_hit.hitNormal.z>=constants.TOP_MIN_GROUND_NORMAL_Z
                if not ground then
                    -- Refinement can exhaust its budget over a broad floor and
                    -- lose the hit normal. A short foot ray identifies support;
                    -- it only authorizes stopping, never an unchecked movement.
                    local support=castMountRay(pointAtHeight(position,constants.BODY_CLEARANCE_SKIN),
                        pointAtHeight(position,-constants.DESCENT_GROUND_PROBE_DISTANCE),0)
                    ground=support and support.hit and support.hitNormal
                        and support.hitNormal.z>=constants.TOP_MIN_GROUND_NORMAL_Z
                end
                if ground then
                    holdDescent("ground")
                    noteHold("descent_stopped")
                    return true
                end
                if descent_hit and descent_hit.status=="unknown" then
                    mount.clearanceBlocked=true
                    noteHold("clearance_unknown")
                    return true
                end
            end
        end
        if mount.clearanceAdjustment == nil
            and now >= (mount.nextClearanceCheckAt or -math.huge) then
            mount.nextClearanceCheckAt = now + constants.BODY_OFFSET_CHECK_INTERVAL
            -- Mantle situation A (5.2): Up held, and the climb cannot go on: the
            -- actual corridor ahead failed, its check had no answer (the planner
            -- then holds too), the engine stopped the body while the check
            -- passed (the real body is wider than the checked column), or the
            -- grip is within 32 of the knot. Before the rejoin, outset and
            -- top-exit searches; the planner below reuses this corridor's
            -- evidence. The mantle's own checks keep unknown never clear.
            if movement > 0 and endpoint and choices.mantleMode ~= "off" then
                local clear, hit = ClimbClearance.actualCorridor(castMountRay, position, endpoint,
                    mount.clearanceProfile, actualCorridor)
                local trigger = target.arclength <= constants.TOP_DISMOUNT_TRIGGER_DISTANCE and "top"
                    or not clear and (hit and hit.status == "unknown" and "unknown" or "blocked")
                    or mount.climbStalled and "stalled" or nil
                if trigger ~= nil and considerMantleA(now, position, trigger) then
                    noteHold(mount.phase == "mantling" and "mantling" or "mantle_offered")
                    return true
                end
            end
            -- Hanging still, nothing moved since a plan that settled (its
            -- retract check ran and changed nothing, no adjustment, not
            -- blocked): the planner would cast the same rays and give the same
            -- answer every 0.15 s. Reuse it until the player, the grip on the
            -- rope, the offset or the facing changes (2026-12-16: the climb's
            -- detection was a considerable cost on slower machines).
            local still = clearanceState.stillPlan
            local still_target = target.targetPosition or target.position
            local yaw_now = actorAngles()
            local reuse = still ~= nil and movement == 0 and orbit_movement == 0
                and not clearanceState.topExit and not mount.clearanceBlocked
                and still.offset == mount.bodyOffset
                and math.abs(still.arclength - target.arclength) <= 0.5
                and discovery.distance(still.position, position) <= 0.5
                and still_target ~= nil and discovery.distance(still.target, still_target) <= 0.5
                and yaw_now ~= nil and math.abs(shortestAngle(yaw_now - still.yaw)) <= math.rad(2)
            if not reuse then clearanceState.stillPlan = nil end
            if reuse then
                bump("climbClearancePlansReused")
            else
            bump("climbClearancePlans")
            local queries,started=metric("mountWorldQueries"),clearanceClock()
            local policy={bodyOffset=mount.bodyOffset,confirmedBodyOffset=mount.confirmedBodyOffset,
                profile=mount.clearanceProfile,facing=bodyFacing(),
                actualEndpoint=endpoint,actualCorridor=actualCorridor,holdOffset=movement==0,
                rejectRadius=clearanceState.rejectUntil and now<clearanceState.rejectUntil and clearanceState.rejectRadius or nil}
            -- Approach the tip normally. Only plan extra exit clearance once there,
            -- and only if the new route can actually reach a checked landing.
            if clearanceState.topExit and target.arclength<=constants.CLIMB_TARGET_TOLERANCE then
                policy.landing,policy.landingFailure=topExitLandingCheck(target.outward)
            end
            local radius,reason,plan=ClimbClearance.chooseOffset(points,target.arclength,aheadArclength,
                target.outward,position,castMountRay,policy)
            if plan.currentBlocker then noteObstruction("planner",plan.currentBlocker,position,plan.currentEndpoint) end
            mount.clearanceBlocked=radius==nil
            if radius==nil then
                clearanceState.stableSince=nil
                bump("climbClearanceFailures")
            else
                if math.abs(radius-mount.bodyOffset)<=constants.BODY_OFFSET_REACHED_TOLERANCE then
                    clearanceState.stableSince=clearanceState.stableSince or now
                    if not clearanceState.topExit and now-clearanceState.stableSince>=constants.BODY_CLEARANCE_RETRACT_DELAY then
                        policy.retract=true
                        local inward,inward_reason,inward_plan=ClimbClearance.chooseOffset(points,target.arclength,aheadArclength,
                            target.outward,position,castMountRay,policy)
                        if inward or inward_reason=="query_unknown" then
                            radius,reason,plan=inward,inward_reason,inward_plan
                            mount.clearanceBlocked=radius==nil
                            if not radius then clearanceState.stableSince=nil end
                        else plan.retractionBlocker=inward_plan.blocker end
                        clearanceState.retractChecked=true
                    end
                else clearanceState.stableSince=nil end
                if radius and math.abs(radius-mount.bodyOffset)>constants.BODY_OFFSET_REACHED_TOLERANCE then
                    if radius>mount.bodyOffset+constants.BODY_OFFSET_STEP+constants.BODY_OFFSET_REACHED_TOLERANCE then
                        printMoveReport(reason,mount.bodyOffset,radius,position,plan)
                    end
                    mount.clearanceAdjustment={arclength=target.arclength,
                        outward=discovery.copyPoint(target.outward),goal=plan.waypoints[1],
                        finalGoal=radius,waypoints=plan.waypoints,waypoint=1,
                        aheadArclength=aheadArclength,landing=policy.landing,
                        intent=movement}
                    clearanceState.stableSince=nil
                    bump("climbClearanceAdjustments")
                end
            end
            recordClearanceDecision(reason,plan,target,position,movement,queries,started)
            if radius ~= nil and mount.clearanceAdjustment == nil then
                mount.nextClearanceCheckAt = now + constants.BODY_OFFSET_CHECK_INTERVAL_SETTLED
            end
            if movement == 0 and orbit_movement == 0 and radius ~= nil and mount.clearanceAdjustment == nil
                and clearanceState.retractChecked and not clearanceState.topExit and still_target ~= nil
                and yaw_now ~= nil
            then
                clearanceState.stillPlan = { offset = mount.bodyOffset, arclength = target.arclength,
                    position = discovery.copyPoint(position), target = discovery.copyPoint(still_target), yaw = yaw_now }
            end
            clearanceState.retractChecked = nil
            end
        end
        local adjustment=mount.clearanceAdjustment
        if adjustment then
            local adjustment_queries,adjustment_started=metric("mountWorldQueries"),clearanceClock()
            -- Let the native progress acknowledgement finish before changing
            -- GLOBAL's position authority. Teleports are deferred engine actions.
            noteHold("clearance_adjusting")
            if mount.pendingProgress then return true end
            local goal=climbing.orbitTargetAt(points,adjustment.arclength,adjustment.outward,
                {bodyOffset=adjustment.goal})
            if not goal then return true end
            if mount.confirmedBodyOffset==goal.bodyOffset
                and discovery.distance(position,goal.targetPosition)<=constants.BODY_OFFSET_REACHED_TOLERANCE then
                adjustment.waypoint=adjustment.waypoint+1
                if adjustment.waypoints[adjustment.waypoint] then
                    adjustment.goal=adjustment.waypoints[adjustment.waypoint]
                    goal=climbing.orbitTargetAt(points,adjustment.arclength,adjustment.outward,
                        {bodyOffset=adjustment.goal})
                else
                    mount.clearanceAdjustment=nil
                    mount.clearanceBlocked=false
                    mount.nextClearanceCheckAt=now+constants.BODY_OFFSET_CHECK_INTERVAL
                    clearanceState.stableSince=now
                    return true
                end
            end
            -- A native-progress acknowledgement may have changed authority since
            -- planning. Stage its exact corner even when the actor is already near
            -- it; skipping a nearby waypoint does not update GLOBAL's radius.
            assert(goal)
            if climbing.crossesBodyLiftCorner(mount.confirmedBodyOffset,goal.bodyOffset) then
                table.insert(adjustment.waypoints,adjustment.waypoint,constants.BODY_LIFT_START_OFFSET)
                adjustment.goal=constants.BODY_LIFT_START_OFFSET
                goal=climbing.orbitTargetAt(points,adjustment.arclength,adjustment.outward,
                    {bodyOffset=adjustment.goal})
            end
            assert(goal) -- Remaining waypoints belong to this validated adjustment.
            -- Recheck the complete remaining route immediately before EVERY jump,
            -- including the continuation beyond the lift corner and its landing.
            if adjustment.landing then adjustment.landing=topExitLandingCheck(adjustment.outward) end
            local continuation,blocked,blocked_stage=ClimbClearance.route(points,adjustment.arclength,adjustment.aheadArclength,
                adjustment.outward,position,castMountRay,
                {bodyOffset=mount.bodyOffset,confirmedBodyOffset=mount.confirmedBodyOffset,
                    profile=mount.clearanceProfile,landing=adjustment.landing,facing=bodyFacing()},
                adjustment.finalGoal)
            local corridor,hit=hasMountClearance(position,goal.targetPosition,adjustment.outward)
            if corridor then
                corridor,hit=ClimbClearance.corridorClear(castMountRay,position,goal.targetPosition,mount.clearanceProfile)
            end
            if not continuation or not corridor then
                local refusal=blocked or hit
                local stage=continuation and "leg" or blocked_stage
                clearanceState.rejectRadius=adjustment.finalGoal
                clearanceState.rejectUntil=now+2*constants.BODY_CLEARANCE_RETRY_DELAY
                clearanceState.stableSince=nil
                mount.clearanceAdjustment=nil
                mount.nextClearanceCheckAt=now+constants.BODY_CLEARANCE_RETRY_DELAY
                mount.clearanceBlocked=true
                bump("climbClearanceFailures")
                recordClearanceDecision("plan_invalidated",
                    {status=(refusal or {}).status or "blocked",blocker=refusal,
                        goal=adjustment.finalGoal,routeFailure={blocker=refusal,stage=stage},
                        placementFailure=refusal and refusal.check=="placement"
                            and {blocker=refusal,stage=stage,radius=adjustment.finalGoal} or nil},
                    target,position,movement,adjustment_queries,adjustment_started)
                noteHold("plan_invalidated")
                return true
            end
            mount.clearanceBlocked=false
            if sendMountedCorrection("clearance",goal.targetPosition,adjustment.arclength,
                adjustment.outward,goal.bodyOffset) then
                bump("climbClearanceFrames")
            end
            return true
        end
        if mount.clearanceBlocked then
            noteHold("clearance_blocked")
            return true
        end
        if movement~=0 then
            local corridor,step_hit=descent_clear,descent_hit
            if corridor==nil and endpoint then
                corridor,step_hit=ClimbClearance.actualCorridor(castMountRay,position,endpoint,mount.clearanceProfile,actualCorridor)
            end
            if not corridor then
                noteObstruction("step",step_hit,position,endpoint)
                noteHold("step_blocked")
                mount.clearanceBlocked=true
                clearanceState.stableSince=nil
                mount.nextClearanceCheckAt=now
                bump("climbClearanceFailures")
                -- Check the actual centerline-parallel command, not just the ideal
                -- body route. A small native displacement may need a checked rejoin.
                local gap=discovery.distance(position,target.targetPosition)
                if gap>constants.BODY_OFFSET_REACHED_TOLERANCE then teleportRealignment(position,target,points,movement) end
                return true
            end
        end
        return false
    end

    local function processMountedMovement(dt)
        if mountState.phase ~= "mounted"
            and mountState.phase ~= "dismount_pending"
        then
            return
        end
        local now = simulationTime()
        -- F2 (PROPOSAL R4.4; the owner's O3, "Stall path only"): a hit or a
        -- shield block holds the climb for about a second, which must not
        -- count as a stalled climb. One reaction observation starts each
        -- mounted frame. A reaction, or no animation object, clears the stall
        -- window and its flag before any early return or reader, and keeps
        -- the window closed for this frame; the first clean frame starts a
        -- fresh one. The top, blocked and unknown mantle triggers and an
        -- existing offer are unchanged.
        local observation_started = framePerformance:start()
        local reacting = reactions.observe(now) ~= "clear"
        framePerformance:finish("reactions", observation_started)
        if reacting then
            bump("climbReactionFrames")
            if mountState.climbStalled then bump("climbStallsClearedByReaction") end
            mountState.climbWindow, mountState.climbStalled = nil, false
        end
        -- The previous frame's command, if any. A frame that returns before
        -- measuring it discards the sample.
        local travel = mountState.lastNativeTravel
        mountState.lastNativeTravel = nil
        expirePendingCorrection(now)
        if expireClimbProgress(now) then
            return
        end
        if mountState.phase ~= "mounted"
            or mountState.pendingCorrection ~= nil
        then
            noteHold("teleport_pending")
            return
        end
        if not finiteNumber(dt) or dt <= 0 or worldPaused() then
            return
        end
        local engine_dt = dt
        dt = math.min(dt, constants.CLIMB_MAX_FRAME_DT)
        -- Do not let an unacknowledged report accumulate unlimited native travel.
        -- Also hold commands on time-scaled frames beyond the receiver's bounded
        -- frame allowance. Normal acknowledgement latency does not pause climbing.
        local attachment = mountState.attachment
        local sample = observe.sample()
        if attachment == nil or sample == nil then
            detach("missing_climb_sample")
            return
        end
        local current_position = playerPosition()
        if current_position == nil then
            detach("invalid_climb_position")
            return
        end
        -- One snapshot for this movement decision and its clearance planning.
        -- Camera updates and later frames prepare their own current geometry.
        local geometry = climbing.preparePath(sample.points)
        if geometry == nil then
            detach("invalid_climb_path")
            return
        end
        local forward = rangeAction("MoveForward")
        local backward = rangeAction("MoveBackward")
        local left = rangeAction("MoveLeft")
        local right = rangeAction("MoveRight")
        mountState.lastForwardInput = forward
        mountState.lastBackwardInput = backward
        mountState.lastLeftInput = left
        mountState.lastRightInput = right
        if forward <= constants.CLIMB_INPUT_DEADZONE then
            mountState.topDismountLatched = false
        end
        local intent=forward-backward
        local orbit_intent=right-left
        local c=mountState.clearance or {}
        mountState.clearance=c
        if c.lastIntent and (intent*c.lastIntent<0
            or math.abs(orbit_intent)>constants.CLIMB_INPUT_DEADZONE
            or (intent==0 and c.lastIntent~=0)) then
            if mountState.clearanceAdjustment then
                local observed=ClimbClearance.observe(geometry,mountState.clearanceAdjustment,current_position)
                if observed then mountState.bodyOffset=observed.bodyOffset end
                bump("climbClearanceCancellations")
            end
            mountState.clearanceAdjustment=nil
            mountState.clearanceBlocked=false
            mountState.nextClearanceCheckAt=now
            c.stableSince=now
            c.rejectRadius=nil
            c.rejectUntil=nil
        end
        c.lastIntent=intent
        if intent <= constants.CLIMB_INPUT_DEADZONE then
            mountState.climbWindow, mountState.climbStalled = nil, false
        end
        local current_s = mountState.desiredArclength
            or mountState.confirmedArclength
            or attachment.arclength
        local path = climbing.orbitTargetAt(
            geometry,
            current_s,
            attachment.preferredOutward,
            { bodyOffset = mountState.bodyOffset }
        )
        if path == nil then
            detach("invalid_climb_path")
            return
        end
        local target = mountState.clearanceAdjustment and ClimbClearance.observe(
            geometry,mountState.clearanceAdjustment,current_position)
        target = target or climbing.findOrbitTargetArclength(
            geometry,
            current_position,
            attachment.preferredOutward,
            climbing.recoveryPolicy(mountState.confirmedArclength or current_s,
                mountState.confirmedOutward or attachment.preferredOutward,
                math.max(0,now-(mountState.lastAuthorityAt or now)),mountState.bodyOffset,
                settings,constants.CLIMB_ENGINE_PATH_TOLERANCE)
        )
        if target == nil then
            target = climbing.orbitTargetAt(
                geometry,
                mountState.confirmedArclength or current_s,
                mountState.confirmedOutward or attachment.preferredOutward,
                { bodyOffset = mountState.confirmedBodyOffset }
            )
            bump("nativeTraversalAlignmentFailures")
        end
        if target == nil then
            detach("invalid_climb_target")
            return
        end
        -- Recovery prefers an authority-admissible candidate, so an actor just past
        -- GLOBAL's reach can observe as the last confirmed position far behind it:
        -- a rejoin would pull it back, and the camera would follow. Observe the
        -- actor's own arclength instead. The clamp below limits that to the reach,
        -- leaving a small lag that the traversal hold waits out.
        local held=intent>constants.CLIMB_INPUT_DEADZONE and 1
            or intent< -constants.CLIMB_INPUT_DEADZONE and -1 or 0
        if held~=0 and mountState.clearanceAdjustment==nil then
            local along=alongRope(current_position,target)
            if -held*along>constants.CLIMB_REJOIN_ALONG_TOLERANCE then
                local actual=climbing.orbitTargetAt(geometry,
                    math.max(0,math.min(path.totalLength,target.arclength+along)),
                    target.outward,{bodyOffset=target.bodyOffset})
                if actual then
                    target=actual
                    bump("climbObservationsFollowedActor")
                end
            end
        end
        -- A collision pop can exceed the maximum acknowledgement interval. Bound
        -- the observed route to the existing authority allowance; otherwise a
        -- too-large observation can fail the same preflight forever. The remaining
        -- difference remains physical rejoining error; it needs its own sweep.
        local elapsed=math.max(0,math.min(now-(mountState.lastAuthorityAt or now),constants.CLIMB_MAX_AUTHORITY_ELAPSED))
        local confirmed_s=mountState.confirmedArclength or target.arclength
        local radius=mountState.confirmedBodyOffset or target.bodyOffset
        local observed_s=math.max(0,math.min(path.totalLength,
            math.max(confirmed_s-climbLimits().climbSpeed*elapsed-constants.CLIMB_ARCLENGTH_TOLERANCE+0.001,
            math.min(confirmed_s+climbLimits().descentSpeed*elapsed+constants.CLIMB_ARCLENGTH_TOLERANCE-0.001,target.arclength))))
        local radial_allowance=constants.BODY_OFFSET_SPEED*elapsed+constants.BODY_OFFSET_AUTHORITY_TOLERANCE-0.001
        local observed_radius=math.max(constants.MOUNT_BODY_OFFSET,math.min(constants.MAX_BODY_OFFSET,
            math.max(radius-radial_allowance,math.min(radius+radial_allowance,target.bodyOffset))))
        local observed_outward=target.outward
        if not climbing.orbitAllowed(mountState.confirmedOutward,observed_outward,elapsed) then
            observed_outward=mountState.confirmedOutward
        end
        if observed_s~=target.arclength or observed_radius~=target.bodyOffset or observed_outward~=target.outward then
            target=climbing.orbitTargetAt(geometry,observed_s,observed_outward,{bodyOffset=observed_radius})
            bump("climbObservationClamps")
        end
        assert(target) -- Authority clamping preserves the validated path, outward and radius.
        attachment.preferredOutward = discovery.copyPoint(target.outward)
        mountState.bodyOffset = target.bodyOffset
        local position_error = discovery.distance(
            current_position,
            target.targetPosition
        )
        mountState.lastPositionError = position_error
        if position_error == nil then
            detach("invalid_climb_position")
            return
        end
        -- Only clearance-checked repositioning below may request a teleport.

        mountState.desiredArclength = target.arclength
        local movement = forward - backward
        local orbit_movement = right - left
        local direction = "idle"
        if movement > constants.CLIMB_INPUT_DEADZONE then
            direction = "climb"
        elseif movement < -constants.CLIMB_INPUT_DEADZONE then
            direction = "slide"
        else
            movement = 0
        end
        if direction == "idle"
            and math.abs(orbit_movement) > constants.CLIMB_INPUT_DEADZONE
        then
            mountState.animationState = orbit_movement > 0
                and "orbit_right" or "orbit_left"
        else
            mountState.animationState = direction
            orbit_movement = 0
        end
        if c.descentStop and (direction=="climb" or math.abs(orbit_movement)>constants.CLIMB_INPUT_DEADZONE) then
            c.descentStop=nil
            mountState.nextClearanceCheckAt=now
        end
        settleSteepMessage(now, current_position)
        if mountState.mantleOffer ~= nil
            and updateMantleOffer(now, current_position, forward, backward, left, right)
        then
            mountState.animationState = "idle"
            return
        end
        -- The actor's own arclength; target can lag it by up to GLOBAL's reach.
        local player_s=target.arclength+alongRope(current_position,target)
        -- Correct the fly-speed estimate from the distance the previous command
        -- moved the actor. Progress along the rope is not used: its projection
        -- jumps at bends.
        -- Only across two similar frames: whether the engine applied the command
        -- over the frame it was issued in or the next, both then last as long.
        -- The travel read since the last frame is the last command over its own
        -- frame with synchronous physics, but the command before it with async
        -- physics, OpenMW's default (mtphysics.cpp 527-535). Lua cannot tell
        -- which, so a reading takes the larger: a faster engine shows in both,
        -- an uneven frame or a changed command in one (B26, #47). A reading is
        -- then at most the engine's ratio, so the measurement is a high one of
        -- the recent readings: the second highest, which one stray push cannot
        -- raise. Without the command before, there is no reading.
        if travel and travel.direction==direction and travel.previousExpected~=nil and now>travel.at
            and math.abs(engine_dt-travel.dt)<=constants.CLIMB_SPEED_SAMPLE_FRAME_VARIATION*travel.dt
        then
            local commanded=math.max(travel.expected*(now-travel.at),travel.expected*travel.dt,
                travel.previousExpected*travel.previousDt)
            local ratio=discovery.distance(current_position,travel.position)/commanded
            if ratio>=constants.CLIMB_SPEED_SAMPLE_MINIMUM and ratio<=constants.CLIMB_SPEED_SAMPLE_MAXIMUM then
                -- A load can set the simulation clock back.
                local readings=mountState.speedReadings
                local age=now-readings.at
                if readings.direction~=direction or age<0 or age>constants.CLIMB_SPEED_READING_SPAN then
                    readings.direction,readings.count,readings.next=direction,0,1
                end
                readings[readings.next],readings.at=ratio,now
                readings.next=readings.next%constants.CLIMB_SPEED_READINGS+1
                readings.count=math.min(readings.count+1,constants.CLIMB_SPEED_READINGS)
                if readings.count>1 then
                    local highest,second=-math.huge,-math.huge
                    for index=1,readings.count do
                        local value=readings[index]
                        if value>highest then highest,second=value,highest
                        elseif value>second then second=value end
                    end
                    ratio=second
                end
                -- Only ever slow commands down; slower travel also comes from
                -- turning. Readings near the estimate leave the command unchanged.
                local sample=ratio>1+constants.CLIMB_SPEED_SAMPLE_DEADBAND and ratio or 1
                local scales=mountState.nativeSpeedScale
                scales[direction]=math.max(1,scales[direction]+(sample-scales[direction])*constants.CLIMB_SPEED_SCALE_RATE)
            end
        end

        local confirmed_s = mountState.confirmedArclength or target.arclength
        local orbit_angle = climbing.outwardAngle(
            mountState.confirmedOutward or target.outward,
            target.outward
        )
        if orbit_angle == nil then
            detach("invalid_climb_outward")
            return
        end
        local progress_needed = math.abs(target.arclength - confirmed_s)
                >= constants.CLIMB_TARGET_TOLERANCE
            or orbit_angle >= constants.CLIMB_ORBIT_PROGRESS_ANGLE
            or math.abs(mountState.bodyOffset - (mountState.confirmedBodyOffset
                or constants.MOUNT_BODY_OFFSET)) >= constants.BODY_OFFSET_REACHED_TOLERANCE
        -- A rejected report awaits a retry even when the pose has not changed:
        -- its acceptance is what ends the rejection.
        local awaiting_retry = mountState.pendingProgress ~= nil and mountState.pendingProgress.rejected
        local report_open = mountState.pendingProgress == nil or awaiting_retry
        local report_needed = progress_needed or awaiting_retry

        if direction == "climb"
            and target.arclength <= constants.TOP_DISMOUNT_TRIGGER_DISTANCE
        then
            c.topExit=true
            if report_open
                and position_error < constants.CLIMB_CORRECTION_THRESHOLD
                and ((mountState.confirmedArclength or math.huge)
                        > constants.TOP_DISMOUNT_TRIGGER_DISTANCE
                    or report_needed)
            then
                if now-mountState.lastProgressAt>=constants.CLIMB_PROGRESS_INTERVAL
                    and not sendClimbProgress(target.targetPosition,target.arclength,target.outward) then
                    noteHold("progress_limit")
                    return
                end
            elseif mountState.pendingProgress == nil
                and position_error < constants.CLIMB_CORRECTION_THRESHOLD
                and now >= (c.nextTopAttemptAt or -math.huge)
            then
                c.nextTopAttemptAt=now+constants.CLIMB_CORRECTION_INTERVAL
                if mountState.pendingCorrection == nil and considerMantleA(now, current_position, "top") then
                    noteHold(mountState.phase == "mantling" and "mantling" or "mantle_offered")
                    mountState.animationState = "idle"
                    return
                end
                if attemptTopDismount() then
                    mountState.mantleSteep = nil
                    noteHold("top_exit")
                    return
                end
            end
            -- A blocked landing needs room above the crest. Continue the checked
            -- outset/lift and approach the rope tip, then retry from the new pose.
        else
            c.topExit=nil
            c.nextTopAttemptAt=nil
        end
        if report_open
            and now - mountState.lastProgressAt
                >= constants.CLIMB_PROGRESS_INTERVAL
            and report_needed
            and position_error < constants.CLIMB_CORRECTION_THRESHOLD
        then
            if not sendClimbProgress(
                target.targetPosition,
                target.arclength,
                target.outward
            ) then
                noteHold("progress_limit")
                return
            end
        end

        local remaining=math.max(0,path.totalLength-target.arclength)
        if direction=="slide" and remaining<=constants.CLIMB_TARGET_TOLERANCE then
            holdDescent("rope_end")
        end
        if c.descentStop then
            mountState.animationState="idle"
            noteHold("descent_stopped")
            return
        end

        -- Arclength decreases toward the anchor, so climbing looks back along it.
        local arclength_direction = direction == "climb" and -1 or direction == "slide" and 1 or 0
        local lookahead_s = target.arclength + arclength_direction * constants.CLIMB_ENGINE_LOOKAHEAD
        lookahead_s = math.max(0, math.min(path.totalLength, lookahead_s))
        -- The clearance check's own look-ahead (menu); steering keeps the engine's.
        local clearance_ahead_s = math.max(0, math.min(path.totalLength, target.arclength
            + arclength_direction * (mountState.clearanceProfile and mountState.clearanceProfile.lookahead
                or constants.CLIMB_ENGINE_LOOKAHEAD)))
        if processClimbClearance(dt,target,clearance_ahead_s,movement,orbit_movement,geometry) then
            mountState.animationState = "idle"
            return
        end
        if position_error >= constants.CLIMB_CORRECTION_THRESHOLD and orbit_movement==0 then
            -- A native steering lookahead is not permission to jump that entire
            -- distance immediately after a progress acknowledgement.
            local rejoin_s=math.min(lookahead_s,(mountState.confirmedArclength or target.arclength)
                +climbLimits().descentSpeed*elapsed+constants.CLIMB_ARCLENGTH_TOLERANCE-0.001)
            local rejoin=direction=="slide" and climbing.orbitTargetAt(geometry,rejoin_s,
                target.outward,{bodyOffset=mountState.bodyOffset}) or target
            if rejoin then teleportRealignment(current_position,rejoin,geometry,movement) end
            noteHold("rejoin_gate")
            return
        end
        local pending_progress = mountState.pendingProgress
        if engine_dt > constants.CLIMB_MAX_ENGINE_FRAME_DT + 1e-6
            or (pending_progress and now-pending_progress.firstRequestedAt+engine_dt
                > constants.CLIMB_PROGRESS_TIMEOUT) then
            bump("climbProgressLimitHolds")
            noteHold(engine_dt > constants.CLIMB_MAX_ENGINE_FRAME_DT + 1e-6 and "long_frame" or "waiting_for_progress")
            return
        end
        if direction == "idle" then
            if math.abs(orbit_movement) <= constants.CLIMB_INPUT_DEADZONE then
                considerMantleB(now, current_position)
            end
            if not driveNativeOrbit(
                target.position,
                current_position,
                orbit_movement,
                target.bodyOffset
            ) then
                mountState.animationState = "idle"
                bump("nativeOrbitFacingFailures")
                noteHold("orbit_facing")
                return
            end
            if math.abs(orbit_movement) > constants.CLIMB_INPUT_DEADZONE then
                bump("nativeOrbitFrames")
            end
            return
        end
        bump("climbInputFrames")
        local lookahead = climbing.orbitTargetAt(
            geometry,
            lookahead_s,
            attachment.preferredOutward,
            { bodyOffset = mountState.bodyOffset }
        )
        local route=climbing.orbitTargetAt(geometry,math.max(0,math.min(path.totalLength,target.arclength
            +(direction=="climb" and -1 or 1)*constants.CLIMB_VERTICAL_SPAN)),
            attachment.preferredOutward,{bodyOffset=mountState.bodyOffset})
        local speed_limit=direction=="climb" and climbLimits().climbSpeed or climbLimits().descentSpeed
        -- Never step past the farthest arclength GLOBAL currently accepts. That
        -- reach advances with time, so a brief hold replaces a backward rejoin.
        local reach=direction=="climb"
            and player_s-(confirmed_s-climbLimits().climbSpeed*elapsed-constants.CLIMB_ARCLENGTH_TOLERANCE)
            or confirmed_s+climbLimits().descentSpeed*elapsed+constants.CLIMB_ARCLENGTH_TOLERANCE-player_s
        if reach<=constants.CLIMB_AUTHORITY_MARGIN then
            bump("climbAuthorityHolds")
            mountState.animationState="idle"
            noteHold("waiting_for_authority")
            return
        end
        if direction=="slide" then
            -- onFrame commands run for the actual engine frame, including hitches.
            -- Limit the last step so a fast actor cannot travel beyond the rope.
            local step_remaining=remaining
            if lookahead and lookahead_s==path.totalLength then
                -- A bent tail's remaining arclength exceeds the straight native
                -- command to its endpoint. Cap that shorter distance as well.
                step_remaining=math.min(step_remaining,discovery.distance(target.position,lookahead.position))
            end
            speed_limit=math.min(speed_limit,step_remaining/engine_dt)
        end
        -- Command the speed limit as the engine has actually delivered it.
        local magnitude, formula_speed = nativeMovementMagnitude(
            math.abs(movement),
            speed_limit / mountState.nativeSpeedScale[direction],
            constants.CLIMB_ENGINE_CONTROL_MAGNITUDE
        )
        if magnitude == 0 then
            mountState.animationState = "idle"
            noteHold("speed_unreadable")
            return
        end
        if lookahead == nil or not driveNativeTraversal({
            -- Orient from one point on the rope centerline to another, rather than
            -- from the actor's collision-displaced position. The latter can cross
            -- a vertical rope's centerline every frame and flip yaw.
            x = lookahead.position.x - target.position.x,
            y = lookahead.position.y - target.position.y,
            z = lookahead.position.z - target.position.z,
        }, magnitude, {
            x = target.position.x - current_position.x,
            y = target.position.y - current_position.y,
            z = 0,
        }, direction == "climb" and 1 or -1, {
            x = target.targetPosition.x - current_position.x,
            y = target.targetPosition.y - current_position.y,
            z = 0,
        }, route and {
            x = route.position.x - target.position.x,
            y = route.position.y - target.position.y,
            z = route.position.z - target.position.z,
        }) then
            mountState.animationState = "idle"
            bump("nativeTraversalAlignmentFailures")
            noteHold("alignment_failure")
            return
        end
        -- heading: the commanded travel's world direction along the rope, from
        -- which the animation presenter measures progress (F2; revision 1,
        -- section 4: the steering direction, not recovered arclength).
        local heading_x = lookahead.position.x - target.position.x
        local heading_y = lookahead.position.y - target.position.y
        local heading_z = lookahead.position.z - target.position.z
        local heading_length = math.sqrt(heading_x * heading_x + heading_y * heading_y + heading_z * heading_z)
        local previous = travel ~= nil and travel.direction == direction and travel or nil
        mountState.lastNativeTravel = { direction = direction,
            position = discovery.copyPoint(current_position),
            at = now, dt = engine_dt, expected = magnitude * formula_speed,
            previousExpected = previous and previous.expected, previousDt = previous and previous.dt,
            heading = heading_length > 1e-6 and { x = heading_x / heading_length, y = heading_y / heading_length,
                z = heading_z / heading_length } or nil }
        bump("nativeTraversalFrames")
        -- A climb the engine stops while every check passes: under
        -- MANTLE_MIN_PROGRESS of travel over MANTLE_PROGRESS_WINDOW of driven
        -- climbing. It ends as soon as the body has moved that far again. A
        -- gap of half a window without a driven climb frame (a hold, other
        -- input) starts the window again. A reaction frame keeps it closed.
        if direction == "climb" and not reacting then
            local window = mountState.climbWindow
            local moved = window and discovery.distance(window.position, current_position)
            if window == nil or now - window.last > constants.MANTLE_PROGRESS_WINDOW / 2
                or (mountState.climbStalled and moved >= constants.MANTLE_MIN_PROGRESS)
            then
                mountState.climbWindow = { at = now, last = now, position = discovery.copyPoint(current_position) }
                mountState.climbStalled = false
            elseif now - window.at >= constants.MANTLE_PROGRESS_WINDOW then
                local stalled = moved < constants.MANTLE_MIN_PROGRESS
                if stalled and not mountState.climbStalled then bump("climbStalls") end
                mountState.climbStalled = stalled
                mountState.climbWindow = { at = now, last = now, position = discovery.copyPoint(current_position) }
            else
                window.last = now
            end
        else
            mountState.climbWindow, mountState.climbStalled = nil, false
        end
    end

    -- The return to the rope after a blocked rise (5.13, A1): a pose recovered
    -- within MANTLE_ABORT_RECOVERY of the actual position, in the start's local
    -- rope interval.
    local function recoverMantlePose(position)
        local sample = observe.sample()
        local geometry = sample and climbing.preparePath(sample.points)
        local total = sample and Mantle.ropeLength(sample.points)
        if geometry == nil or total == nil or mountState.confirmedArclength == nil then return nil end
        local low, high = Mantle.localInterval(total, mountState.confirmedArclength)
        local best, best_error
        local function consider(s)
            local center = climbing.sample(geometry, s)
            if center == nil then return end
            local dx, dy = position.x - center.position.x, position.y - center.position.y
            local radius = math.sqrt(dx * dx + dy * dy)
            if radius < constants.MOUNT_BODY_OFFSET or radius > constants.MAX_BODY_OFFSET then return end
            local pose = climbing.orbitTargetAt(geometry, s, { x = dx / radius, y = dy / radius, z = 0 },
                { bodyOffset = radius })
            if pose == nil then return end
            local error_distance = discovery.distance(pose.targetPosition, position)
            if best_error == nil or error_distance < best_error then best, best_error = pose, error_distance end
        end
        for s = low, high, 2 do consider(s) end
        if best ~= nil then
            local around = best.arclength
            for s = math.max(low, around - 2), math.min(high, around + 2), 0.25 do consider(s) end
        end
        if best == nil or best_error > constants.MANTLE_ABORT_RECOVERY then return nil end
        return best
    end

    -- After a leg ends as blocked, when the decision is already made: three
    -- thin rays along the leg from the body's feet, middle and head, carried
    -- on past the target by the teleport half-width (wider than the engine's
    -- body), name what lies in the way. For openmw.log only; the answers
    -- change nothing.
    local function mantleBlockerLine(leg, position)
        local dx, dy, dz = leg.target.x - position.x, leg.target.y - position.y, leg.target.z - position.z
        local length = math.sqrt(dx * dx + dy * dy + dz * dz)
        if length <= 1e-6 then return "in the way: not probed (the body is at the leg's target)" end
        local profile = mountState.clearanceProfile
        local beyond = (length + profile.teleportHalfWidth) / length
        local parts = {}
        for _, height in ipairs({ { "feet", 8 }, { "middle", profile.height / 2 }, { "head", profile.height - 8 } }) do
            local from = { x = position.x, y = position.y, z = position.z + height[2] }
            local to = { x = from.x + dx * beyond, y = from.y + dy * beyond, z = from.z + dz * beyond }
            local ray = castMountRay(from, to, 0)
            local text
            if ray == nil then
                text = "no answer"
            elseif not ray.hit then
                text = "clear"
            else
                local object = ray.hitObject
                local normal = ray.hitNormal
                text = string.format("hit %.1f along, at %s, normal %s, %s", discovery.distance(from, ray.hitPos),
                    pointText(ray.hitPos),
                    normal and string.format("(%.2f, %.2f, %.2f)", normal.x, normal.y, normal.z) or "-",
                    object and tostring(object.recordId) or "no object")
            end
            parts[#parts + 1] = string.format("%s (+%.0f): %s", height[1], height[2], text)
        end
        return string.format("in the way, on rays along the leg %.1f past the target: %s", profile.teleportHalfWidth,
            table.concat(parts, "; "))
    end

    -- 5.13: a blocked rise that kept its height asks GLOBAL to take the player
    -- back onto the rope (decision 4, A1); every other failure, and any doubt,
    -- is the protected release.
    local function failMantle(class, position)
        local mantle = assert(mountState.mantle)
        mountState.mantleStatus.lastFailure = class
        print(string.format("Rope Arrow: the mantle stopped: %s during %s.", class, tostring(mantle.state)))
        local now = simulationTime()
        print(mantleMoveDetail(mantle, position, now))
        mantle.detailLoggedAt = now
        local leg = mantle.leg and mantle.legs[mantle.leg]
        if class == "blocked" and leg ~= nil then print("Rope Arrow:   " .. mantleBlockerLine(leg, position)) end
        local pose = class == "blocked" and mantle.state == "rising" and recoverMantlePose(position) or nil
        if pose ~= nil then
            local recovered = { arclength = pose.arclength, outward = discovery.copyPoint(pose.outward),
                bodyOffset = pose.bodyOffset, targetPosition = discovery.copyPoint(pose.targetPosition) }
            local request, pending = buildMantleRequest("abort", { arclength = recovered.arclength,
                outward = discovery.copyPoint(recovered.outward), bodyOffset = recovered.bodyOffset,
                targetPosition = discovery.copyPoint(recovered.targetPosition) })
            if request ~= nil and pending ~= nil then
                pending.pose = recovered
                mantle.pending = pending
                mantle.state = "aborting"
                if sendMantleRequest(request) then return end
            end
        end
        detach("mantle_" .. class)
    end

    -- The end of the route (5.12). A stand lets go after one completion check
    -- from the actual position; a slope finish asks GLOBAL to accept its pose.
    local function finishMantleRoute(position)
        local mantle = assert(mountState.mantle)
        local plan = mantle.plan
        if plan.finish == "stand" then
            local report = {}
            local support
            if plan.narrow then
                -- 5.9: the support under the actual pose, with the signed
                -- errors and the yaw error for live checks.
                support = MantleSearch.narrowArrival(castMountRay, plan, position, report)
                local yaw = actorAngles()
                local yaw_error = yaw and math.deg(shortestAngle(yaw - math.atan2(plan.direction.x, plan.direction.y)))
                local line = string.format("%s; yaw error %s degrees.", MantleSearch.describeNarrowArrival(report),
                    yaw_error and string.format("%+.1f", yaw_error) or "unknown")
                if support ~= true then
                    mountState.mantleStatus.lastFailure = support == nil and "completion_unknown" or "completion"
                    mantle.failureLines = { line }
                    detach("mantle_completion")
                    return
                end
                print("Rope Arrow:   " .. line)
            else
                support = MantleSearch.standSupport(castMountRay, position, plan.direction,
                    mountState.clearanceProfile, plan.standDrop, report)
                if support ~= true then
                    mountState.mantleStatus.lastFailure = support == nil and "completion_unknown" or "completion"
                    mantle.failureLines = MantleSearch.describeSupport(report)
                    detach("mantle_completion")
                    return
                end
            end
            bump("mantlesStood")
            mountState.mantleStatus.lastOutcome = "stood"
            print("Rope Arrow: climbed over the ledge and let go.")
            detach("mantle")
            return
        end
        local pose = plan.pose
        local request, pending = buildMantleRequest("finish", { arclength = pose.arclength,
            outward = discovery.copyPoint(pose.outward), bodyOffset = pose.bodyOffset,
            targetPosition = discovery.copyPoint(pose.targetPosition) })
        if request ~= nil and pending ~= nil then
            pending.pose = pose
            mantle.pending = pending
            mantle.state = "finishing"
        end
        if request == nil or not sendMantleRequest(request) then
            mountState.mantleStatus.lastFailure = "finish_failed"
            detach("mantle_finish_failed")
        end
    end

    -- The settle (F2 R9.2, R10.2, O18): neutral controls after the last leg's
    -- arrival, until a neutral step must have run and been published, so the
    -- completion reads where the body is. Sinking and the total time come
    -- first (processMantle); then lateral, against the crossing's line; then
    -- the deadline, which applies only while readiness is missing; then
    -- readiness. The blocked window is suspended.
    function stage2.settle(mantle, position, now, dt)
        local crossing = mantle.legs[#mantle.legs]
        if legLateralError(crossing, position) > constants.MANTLE_LATERAL_ERROR then
            failMantle("lateral", position)
            return
        end
        local ready = MantleFinish.settleReady(mantle.settle)
        if not ready and now - mantle.settleAt > constants.MANTLE_SETTLE_LIMIT then
            failMantle("unsettled", position)
            return
        end
        if ready then
            -- O19 (R9.5, R10.2): M2 holds the settled pose, its effects owned,
            -- while its clip still plays; the clip held or no longer
            -- presented ends the wait, and so does the clip's planned end
            -- plus a margin, so a presentation fault cannot hold the body.
            local m2 = mantle.m2
            local bound = m2 ~= nil and mantle.finishAt ~= nil
                and mantle.finishAt + m2.clipLength + constants.MANTLE_CLIP_WAIT_MARGIN or nil
            local clip = m2 ~= nil and presentation.mantleClipState() or "absent"
            if clip == "playing" and bound ~= nil and now < bound then
                mantle.clipWaitAt = mantle.clipWaitAt or now
                noteHold("mantle_clip_wait")
                return
            end
            print(string.format("Rope Arrow:   settled after the crossing in %.2f s (%d frames)%s.",
                (mantle.clipWaitAt or now) - mantle.settleAt, mantle.settle.frames,
                mantle.clipWaitAt and string.format("; waited %.2f s for the mantle clip (%s)", now - mantle.clipWaitAt,
                    clip == "playing" and "its bound passed" or clip) or ""))
            finishMantleRoute(position)
            return
        end
        noteHold("mantle_settling")
        MantleFinish.settleNeutral(mantle.settle, dt)
    end

    -- M2's hang (R6.3, R7.4, R8.3, R9.2, R10.2, R10.6): neutral controls on
    -- the ledge hang until the hang time is up and the body is settled.
    -- Sinking and the total time come first (processMantle); then lateral,
    -- the horizontal distance from the rise's vertical line; then the
    -- readiness deadline; then the end. No blocked window and no abort: a
    -- failure here is the protected drift. Leaving it starts the fast rise in
    -- the same frame, with a fresh blocked window to its target; the highest
    -- point carries on, so a sag counts toward sinking. Returns true when the
    -- hang ended this frame.
    function stage2.hang(mantle, position, now, dt)
        local hang = mantle.legs[mantle.leg]
        local dx, dy = position.x - hang.from.x, position.y - hang.from.y
        if math.sqrt(dx * dx + dy * dy) > constants.MANTLE_LATERAL_ERROR then
            failMantle("lateral", position)
            return false
        end
        local ready = MantleFinish.settleReady(mantle.settle)
        if not ready and now - mantle.hangAt > constants.MANTLE_SETTLE_LIMIT then
            failMantle("unsettled", position)
            return false
        end
        if ready and now - mantle.hangAt >= mantle.plan.hangTime then
            mantle.leg = mantle.leg + 1
            local leg = mantle.legs[mantle.leg]
            mantle.state = leg.name
            mantle.windowAt = now
            mantle.windowRemaining = discovery.distance(position, leg.target)
            mountState.traversalPitchSide = nil
            if leg.fast and mantle.finishAt == nil then mantle.finishAt = now end
            print(string.format("Rope Arrow:   hung %.2f s, then the fast finish.", now - mantle.hangAt))
            return true
        end
        noteHold("mantle_hanging")
        MantleFinish.settleNeutral(mantle.settle, dt)
        return false
    end

    -- Native levitating flight along the route (5.11), steered each frame at
    -- the leg's target from the actual position. No collision query runs here:
    -- the engine resolves collision, and the rules below judge the result.
    local function processMantle(dt)
        local mantle = assert(mountState.mantle)
        if worldPaused() or not finiteNumber(dt) or dt <= 0 then return end
        -- F2 R9.1, R10.4: at the top of every frame, the bound on the travel
        -- not yet published, a diagnostic that never steers, and the estimate
        -- that does. Tests compare the bound with the body.
        local status = mountState.mantleStatus
        status.unpublishedBound = MantleFinish.bound(stage2.history)
        status.travelEstimate = MantleFinish.estimate(stage2.history)
        local now = simulationTime()
        local position = playerPosition()
        if position == nil then
            detach("invalid_climb_position")
            return
        end
        noteHold("mantling")
        mountState.animationState = "idle"
        local pending = mantle.pending
        if pending ~= nil and now - pending.requestedAt > constants.MANTLE_REPLY_TIMEOUT then
            if pending.kind ~= "start" then
                mountState.mantleStatus.lastFailure = pending.kind == "cancel" and "cancel_lost" or "no_reply"
                detach(pending.kind == "cancel" and "mantle_cancel_lost" or "mantle_no_reply")
                return
            end
            -- A silent start may still be accepted: cancel it, and hover.
            local request, cancel = buildMantleRequest("cancel", { cancelsSequence = pending.sequence })
            if request ~= nil and cancel ~= nil then
                mantle.pending = cancel
                mantle.state = "cancelling"
            end
            if request == nil or not sendMantleRequest(request) then
                detach("mantle_cancel_failed")
                return
            end
            bump("mantleCancelsSent")
        end
        -- Sinking (F3): a drop from the highest point reached overrides every
        -- other rule, including while a reply is pending.
        mantle.highest = math.max(mantle.highest, position.z)
        if position.z <= mantle.highest - constants.MANTLE_SINK_DROP then
            mountState.mantleStatus.lastFailure = "sinking"
            detach("mantle_sinking")
            return
        end
        if mantle.leg == nil or mantle.pending ~= nil then return end
        if now - mantle.startRequestedAt > mantle.plan.playerLimit then
            failMantle("timeout", position)
            return
        end
        if mantle.state == "settling" then
            stage2.settle(mantle, position, now, dt)
            return
        end
        local leg = mantle.legs[mantle.leg]
        if leg.name == "hanging" then
            if not stage2.hang(mantle, position, now, dt) then return end
            leg = mantle.legs[mantle.leg]
        else
            local arrived
            if leg.name == "rising" then
                -- The passing rule (F2 R7.3, O18): a rise has arrived once the
                -- feet Lua sees are at or above its top less 2. The body can
                -- be ahead of them (R9.1), and one frame can carry it over a
                -- band around the top (B25).
                arrived = position.z >= leg.target.z - constants.MANTLE_RISE_ARRIVAL
            else
                arrived = math.sqrt((leg.target.x - position.x) ^ 2 + (leg.target.y - position.y) ^ 2)
                        <= constants.MANTLE_ARRIVAL_HORIZONTAL
                    and math.abs(leg.target.z - position.z) <= constants.MANTLE_ARRIVAL_VERTICAL
            end
            if arrived then
                if mantle.leg == #mantle.legs then
                    mantle.state = "settling"
                    mantle.settle = MantleFinish.newSettle()
                    mantle.settleAt = now
                    stage2.settle(mantle, position, now, dt)
                    return
                end
                mantle.leg = mantle.leg + 1
                leg = mantle.legs[mantle.leg]
                mantle.state = leg.name
                mantle.highest = position.z
                mantle.windowAt = now
                mantle.windowRemaining = discovery.distance(position, leg.target)
                mountState.traversalPitchSide = nil
                if leg.fast and mantle.finishAt == nil then mantle.finishAt = now end
                -- Entering the hang (R7.4): the highest point starts again
                -- here, as at every leg change, and the blocked window is
                -- not used until the hang ends.
                if leg.name == "hanging" then
                    mantle.hangAt, mantle.settle = now, MantleFinish.newSettle()
                    if not stage2.hang(mantle, position, now, dt) then return end
                    leg = mantle.legs[mantle.leg]
                end
            end
        end
        local remaining = discovery.distance(position, leg.target)
        -- Progress is the reduction of the remaining distance (R7): sway or a
        -- slide does not count.
        if now - mantle.windowAt >= constants.MANTLE_PROGRESS_WINDOW then
            if mantle.windowRemaining - remaining < constants.MANTLE_MIN_PROGRESS then
                failMantle("blocked", position)
                return
            end
            mantle.windowAt = now
            mantle.windowRemaining = remaining
        end
        if legLateralError(leg, position) > constants.MANTLE_LATERAL_ERROR then
            failMantle("lateral", position)
            return
        end
        -- The stop (F2 R9.1, O18): the leg's speed, slowed as the leg's end
        -- comes within the travel the engine has not published yet. Along a
        -- rise that is the height left; past it the command holds.
        -- M2's fast legs cruise at the finish speed (R7.1, R7.2).
        local leg_speed = leg.fast and mantle.plan.finishSpeed or mantle.plan.plannedSpeed
        local along = leg.name == "rising" and leg.target.z - position.z or remaining
        local speed_limit = MantleFinish.commandSpeed(stage2.history, leg_speed, along, dt)
        if speed_limit <= 0 then
            noteHold("mantle_stopping")
            return
        end
        local magnitude = nativeMovementMagnitude(1, speed_limit / mountState.nativeSpeedScale.climb,
            constants.CLIMB_ENGINE_CONTROL_MAGNITUDE)
        if magnitude == 0 then
            noteHold("speed_unreadable")
            return
        end
        local facing = mantle.plan.direction
        local direction
        local correction = { x = 0, y = 0, z = 0 }
        if leg.name == "rising" then
            -- Straight up, looking up as climbing does. The forward error is
            -- steered through the held pitch side; the walk's sideways sway is
            -- corrected as a strafe toward the rise's line.
            local side = { x = -facing.y, y = facing.x }
            local lateral = (leg.target.x - position.x) * side.x + (leg.target.y - position.y) * side.y
            direction = { x = side.x * lateral, y = side.y * lateral,
                z = math.max(1, math.min(leg.target.z - position.z, constants.CLIMB_ENGINE_LOOKAHEAD)) }
            correction = { x = leg.target.x - position.x, y = leg.target.y - position.y, z = 0 }
        else
            direction = { x = leg.target.x - position.x, y = leg.target.y - position.y,
                z = leg.target.z - position.z }
        end
        if not driveNativeTraversal(direction, magnitude, facing, 1, correction, nil) then
            noteHold("alignment_failure")
            return
        end
        mountState.animationState = "climb"
    end

    -- Live-check aid (refuseNextReattach): a one-shot flag in a GameSession
    -- player section, which survives loading a save in the same process (E4).
    local liveCheckSection = nil
    local function liveCheck()
        if liveCheckSection == nil then
            local storage = require("openmw.storage")
            liveCheckSection = storage.playerSection("RopeArrowLiveCheck")
            liveCheckSection:setLifeTime(storage.LIFE_TIME.GameSession)
        end
        return liveCheckSection
    end

    local function takeReattachRefusal()
        local section = liveCheck()
        if section:get("refuseNextReattach") ~= true then
            return false
        end
        section:set("refuseNextReattach", false)
        return true
    end

    -- Waiting versus failing in reattach_pending (design 8.2). Missing
    -- prerequisites are waits; genuine loss is a protected release (detach).
    -- The deadline counts only active, unpaused simulation time.
    local function reattachFailure(now)
        local reattach = assert(mountState.reattach, "only while re-attaching")
        local active = observe.active()
        if active then
            reattach.elapsed = reattach.elapsed + math.max(0, now - reattach.lastTickAt)
        end
        reattach.lastTickAt = now
        if reattach.elapsed > constants.REATTACH_TIMEOUT then
            return "reattach_timeout"
        end
        if actorDead() then
            return "invalid_mount_context"
        end
        local descriptor = observe.descriptor()
        if not active or descriptor == nil then
            return nil
        end
        if descriptor.ropeId ~= reattach.record.ropeId
            or descriptor.generation ~= reattach.record.generation
        then
            return "reattach_rope_mismatch"
        end
        -- By the player's actual position: a stale attachment proves nothing.
        if not observe.ropeLive() then
            return "reattach_not_live"
        end
        if not observe.anchorPresent() then
            return "invalid_anchor"
        end
        local space = anchorProvider.spaceKeyForCell(self.cell)
        if space ~= nil and space ~= descriptor.spaceKey then
            return "reattach_space"
        end
        return nil
    end

    local function reattachValid(now)
        local failure = reattachFailure(now)
        if failure ~= nil then
            detach(failure)
            return false
        end
        return true
    end

    -- The first onFrame after a load, before the first real physics step
    -- (design 7, 8.3): the movement override is taken anew with neutral
    -- controls, and the combat block with the stance held at Nothing. The saved
    -- stance obligation is kept. No first- or third-person camera is needed.
    local function takeReattachHold()
        local reattach = assert(mountState.reattach, "only while re-attaching")
        if reattach.holdTaken then
            return true
        end
        local controls = I.Controls
        flowHold.take()
        if controls == nil or type(controls.overrideMovementControls) ~= "function"
            or not errors:attempt("player.takeReattachHold", controls.overrideMovementControls, true)
        then
            return false
        end
        mountState.movementOverrideOwned = true
        neutralizeMovement()
        controls.overrideCombatControls(true)
        mountState.combatOverrideOwned = true
        holdCombatBlock()
        reattach.holdTaken = true
        return true
    end

    -- PLAYER chooses the pose near the saved one (design 8.4). The saved
    -- limits bound the search; they are a preference, not an acceptance
    -- filter. GLOBAL's checks are the forward check and the admission distance.
    local function reattachPose(sample, record)
        local position = playerPosition()
        local pose = position and climbing.findOrbitTargetArclength(sample.points, position,
            record.outward, climbing.recoveryPolicy(record.arclength, record.outward,
                constants.CLIMB_MAX_AUTHORITY_ELAPSED, record.bodyOffset, record.limits))
        if pose == nil then
            pose = climbing.orbitTargetAt(sample.points, record.arclength, record.outward,
                { bodyOffset = record.bodyOffset })
        end
        return pose
    end

    local function sendReattachRequest(now, sample, restored)
        local reattach = assert(mountState.reattach, "only while re-attaching")
        local record = reattach.record
        if takeReattachRefusal() then
            detach("reattach_refused_for_check")
            return
        end
        local pose = reattachPose(sample, record)
        local sequence = nextMountSequence()
        if pose == nil or sequence == nil then
            detach("reattach_pose_unavailable")
            return
        end
        local request = {
            schemaVersion = constants.REATTACH_SCHEMA_VERSION,
            source = self.object,
            ropeId = record.ropeId,
            climbGeneration = mountState.climbGeneration,
            sequence = sequence,
            sampleGeneration = sample.solverGeneration,
            sampleSequence = sample.sequence,
            proposedSpaceKey = anchorProvider.spaceKeyForCell(self.cell),
            requestedAt = now,
            arclength = pose.arclength,
            outward = discovery.copyPoint(pose.outward),
            bodyOffset = pose.bodyOffset or record.bodyOffset,
            targetPosition = discovery.copyPoint(pose.targetPosition),
        }
        if contracts.validateReattachRequest(request, { expectedSource = self.object }) == nil then
            detach("reattach_pose_unavailable")
            return
        end
        if not errors:attempt("player.sendReattachRequest", core.sendGlobalEvent,
            constants.REATTACH_EVENT, request)
        then
            detach("reattach_request_failed")
            return
        end
        mountState.attachment.sequence = sequence
        -- Kept immutable until the reply: completion checks the frozen route the
        -- request used, not later heartbeats of the same route (S2).
        reattach.request = {
            sequence = sequence, requestedAt = now, solverGeneration = restored.solverGeneration,
            targetPosition = request.targetPosition, outward = request.outward,
            arclength = request.arclength, bodyOffset = request.bodyOffset,
            totalLength = pose.totalLength, segmentIndex = pose.segmentIndex, segmentT = pose.segmentT,
        }
        reattach.attempts = reattach.attempts + 1
        bump("reattachRequestsSent")
    end

    local function updateReattach(now)
        if not takeReattachHold() then
            detach("reattach_controls_unavailable")
            return
        end
        if worldPaused() or not reattachValid(now) then
            return
        end
        local reattach = assert(mountState.reattach, "only while re-attaching")
        if reattach.request ~= nil or now < reattach.nextRequestAt then
            return
        end
        local restored = observe.restoredRope()
        local sample = observe.sample()
        if restored == nil or sample == nil or sample.ropeId ~= reattach.record.ropeId
            or sample.solverGeneration ~= restored.solverGeneration
        then
            return
        end
        sendReattachRequest(now, sample, restored)
    end

    -- Entered from onLoad with a restorable attachment and an owned Levitate,
    -- which keeps the player hovering through the load (E13). The protective
    -- SlowFall is added before the first real physics step (design 8.5).
    local function enterReattach(record, camera_mode)
        mountState.phase = "reattach_pending"
        mountState.attachment = { ropeId = record.ropeId,
            climbGeneration = mountState.climbGeneration, sequence = 0 }
        mountState.stanceToRestore = record.stanceToRestore
        mountState.restoreStanceOption = record.restoreStanceOption
        mountState.reattach = {
            record = record,
            cameraMode = (camera_mode == cameraModes.FirstPerson or camera_mode == cameraModes.ThirdPerson)
                and camera_mode or nil,
            elapsed = 0, lastTickAt = simulationTime(), nextRequestAt = -math.huge,
            attempts = 0, holdTaken = false, request = nil, lastFailure = nil,
        }
        mountState.lastProtectionAttemptAt = simulationTime()
        acquireSlowFall()
        bump("reattachesStarted")
    end

    local function mountStateValid(now)
        if mountState.phase == "idle" then
            return true
        end
        if mountState.phase == "reattach_pending" then
            return reattachValid(now)
        end
        local attachment = mountState.attachment
        local current_space = anchorProvider.spaceKeyForCell(self.cell)
        if attachment == nil
            or observe.descriptor() == nil
            or observe.descriptor().ropeId ~= attachment.ropeId
            or current_space == nil
            or current_space ~= observe.descriptor().spaceKey
            or not observe.ropeLive()
            or not observe.anchorPresent()
            or actorDead()
        then
            detach("invalid_mount_context")
            return false
        end
        if mountState.phase == "mount_pending"
            and now - attachment.requestedAt
                > constants.MOUNT_PENDING_TIMEOUT
        then
            mountState.lastMountFailure = "mount_timeout"
            detach("mount_timeout")
            return false
        end
        if mountState.expectedTeleport
            and now > mountState.expectedTeleportUntil
        then
            mountState.expectedTeleport = false
        end
        expirePendingCorrection(now)
        return true
    end

    -- What sets the climbing speed, read for the motion recorder once per
    -- attachment while tracing is on.
    local motionContextGeneration
    local function motionContext()
        local attachment = mountState.attachment
        if attachment == nil or motionContextGeneration == attachment.climbGeneration then return nil end
        motionContextGeneration = attachment.climbGeneration
        local actor = types.Actor
        local mode = mountState.cameraProxy.initialMode or mountState.initialCameraMode
        return {
            cameraMode = mode == cameraModes.FirstPerson and "first"
                or mode == cameraModes.ThirdPerson and "third" or tostring(mode),
            speed = actor.stats.attributes.speed(self).modified,
            levitate = actor.activeEffects(self):getEffect(core.magic.EFFECT_TYPE.Levitate).magnitude,
            encumbrance = actor.getEncumbrance(self),
            capacity = actor.getCapacity(self),
            scale = self.scale,
            raceWeight = mountState.raceWeightOption == "on"
                and string.format("on:%.2f", mountState.raceWeight) or "off",
        }
    end

    -- Reads this frame's commanded controls, the actor's angles and the
    -- lower-body animation OpenMW reports. Runs only while motion tracing is on.
    local function recordMotion(dt)
        local animation = assert(animationApi)
        local counters = {}
        for _, name in ipairs(MotionTrace.COUNTERS) do counters[name] = metric(name) end
        local yaw, pitch = actorAngles()
        local position = playerPosition()
        local group = animation.getActiveGroup(self, animation.BONE_GROUP.LowerBody) or ""
        local group_time, group_completion, loop_count
        if group ~= "" then
            group_time = animation.getCurrentTime(self, group)
            group_completion = animation.getCompletion(self, group)
            loop_count = animation.getLoopCount(self, group)
        end
        local controls = self.controls
        local decision = mountState.lastClearanceDecision
        local descriptor = observe.descriptor()
        local intent = mountState.lastForwardInput - mountState.lastBackwardInput
        -- The rope's direction at the chest, to measure travel along the rope.
        local sample = observe.sample()
        local closest = sample and position
            and discovery.closestPoint(sample.points, pointAtHeight(position, constants.MOUNT_CHEST_HEIGHT))
        local travel = mountState.lastNativeTravel
        motionTrace:record({ at = simulationTime(), dt = dt,
            held = math.abs(intent) > constants.CLIMB_INPUT_DEADZONE, intent = intent,
            movement = controls.movement, sideMovement = controls.sideMovement,
            yawChange = controls.yawChange, pitchChange = controls.pitchChange,
            yaw = yaw, pitch = pitch, position = position,
            group = group, groupTime = group_time, groupCompletion = group_completion, loopCount = loop_count,
            counters = counters,
            bodyOffset = mountState.bodyOffset, positionError = mountState.lastPositionError,
            decision = decision, anchor = descriptor and descriptor.anchorPosition,
            correctionPending = mountState.pendingCorrection ~= nil,
            clearanceAdjusting = mountState.clearanceAdjustment ~= nil,
            clearanceBlocked = mountState.clearanceBlocked == true,
            descentStopped = mountState.clearance ~= nil and mountState.clearance.descentStop ~= nil,
            hold = mountState.frameHold, obstruction = mountState.frameObstruction,
            tangent = closest and closest.tangent, ropePoint = closest and closest.position,
            attachment = mountState.attachment and mountState.attachment.climbGeneration,
            facing = mountState.frameFacing,
            speedScale = { climb = mountState.nativeSpeedScale.climb, slide = mountState.nativeSpeedScale.slide },
            commandedSpeed = travel and travel.expected,
            context = motionContext() })
    end

    -- Readies a released or loaded stance once the camera release has
    -- finished and one whole frame has passed. The release forces the
    -- first-person view back (camera.setMode with force), and the engine
    -- applies that view change during a frame update. It rebuilds the player's
    -- animation and skips the draw animation's "equip attach" key, leaving a
    -- weapon drawn before it invisible (Camera::setMode, NpcAnimation::
    -- setViewMode, CharacterController::forceStateUpdate; owner's live check
    -- 2026-10-03). A release can also finish at once, outside this frame loop.
    local function readyPendingStance()
        local stance = mountState.pendingStanceRestore
        if stance == nil then return end
        local settling = mountState.phase ~= "idle" or worldPaused()
            or cameraRelease.pending ~= nil or mountState.cameraProxy.active
        if settling or not mountState.pendingStanceSettled then
            mountState.pendingStanceSettled = not settling
            return
        end
        mountState.pendingStanceRestore = nil
        if actorDead() then return end
        -- Spell does nothing without a selected spell or enchanted item.
        types.Actor.setStance(self, types.Actor.STANCE[stance])
        bump("stanceRestores")
    end

    -- The presenter's view of each frame: filled in place and read at once,
    -- never kept (borrowed, like the rope accessors).
    local presentationFrame = {}

    -- F2 R9.1, R10.4: every unpaused frame enters the command history: the
    -- world speed its written controls command, from the native speed they
    -- were computed with, corrected as the commands are (the larger of the
    -- two corrections, so it does not underestimate). Without a rope Rope
    -- Arrow commands nothing, and the frame keeps the carried-time bound.
    function stage2.recordCommand(dt)
        if worldPaused() or not finiteNumber(dt) or dt <= 0 then return end
        local speed = 0
        local native = mountState.frameNativeSpeed
        if mountState.phase ~= "idle" and mountState.movementOverrideOwned and native ~= nil then
            local controls = self.controls
            local movement, side = controls.movement or 0, controls.sideMovement or 0
            local scale = mountState.nativeSpeedScale
            speed = math.sqrt(movement * movement + side * side) * native * math.max(scale.climb, scale.slide)
        end
        MantleFinish.record(stage2.history, speed, dt)
    end

    -- The share of M2's fast finish that the feet Lua sees have covered, for
    -- the clip that follows the travel (the owner's choice, 2026-10-16): the
    -- fast legs before this one in full, this one by its projection, all of
    -- it once settling. It never falls back, so a sag does not run the clip
    -- backward.
    function stage2.finishProgress(mantle, position)
        if mantle.state == "settling" then
            mantle.finishProgress = 1
            return 1
        end
        local total, covered = 0, 0
        for index, leg in ipairs(mantle.legs) do
            if leg.fast then
                local dx, dy, dz = leg.target.x - leg.from.x, leg.target.y - leg.from.y, leg.target.z - leg.from.z
                local length = math.sqrt(dx * dx + dy * dy + dz * dz)
                total = total + length
                if index < mantle.leg then
                    covered = covered + length
                elseif index == mantle.leg and length > 0 then
                    local along = ((position.x - leg.from.x) * dx + (position.y - leg.from.y) * dy
                        + (position.z - leg.from.z) * dz) / length
                    covered = covered + math.max(0, math.min(length, along))
                end
            end
        end
        local share = total > 0 and covered / total or 1
        mantle.finishProgress = math.max(mantle.finishProgress or 0, share)
        return mantle.finishProgress
    end

    -- M2's stage for the presenter (R6.2, R7.5): the outward leg, the
    -- approach, the hang, or the finish (its fast legs, the settle and the
    -- clip wait); nil before the legs, and while aborting, cancelling or
    -- finishing on the rope.
    function stage2.presentedStage(mantle)
        if mantle == nil or mantle.m2 == nil or mantle.leg == nil then return nil end
        local state = mantle.state
        if state == "settling" then return "finish" end
        if state ~= "outward" and state ~= "rising" and state ~= "hanging" and state ~= "crossing" then return nil end
        local leg = mantle.legs[mantle.leg]
        if leg.name == "hanging" then return "hang" end
        if leg.fast then return "finish" end
        if leg.name == "outward" then return "outward" end
        return "approach"
    end

    local function updateMountedFrame(dt)
        if mountState.phase == "mounted" then pruneMantleHolds() end
        if mountState.phase == "idle" and not worldPaused() then
            local now = simulationTime()
            if now - (mountState.lastMovementRestoreAttemptAt or -math.huge)
                >= constants.CLIMB_GRAVITY_RESTORE_RETRY_INTERVAL then
                mountState.lastMovementRestoreAttemptAt = now
                releaseMovementOverride()
                if restoreControls(mountState.capturedControls) then mountState.capturedControls = nil end
            end
            if not cameraRelease.pending and (mountState.cameraProxy.active
                or mountState.cameraProxy.modeControlDisabled or mountState.cameraProxy.zoomDisabled) then
                endClimbCamera(false, "cleanup_retry")
            end
        end
        readyPendingStance()
        if cameraRelease.pending and not worldPaused() then cameraRelease:update(dt) end
        if mountState.combatOverrideOwned and mountState.phase ~= "idle" then holdCombatBlock() end
        if mountState.phase == "idle" and mountState.drift ~= nil then
            if not worldPaused() then advanceDrift(simulationTime()) end
        elseif mountState.phase == "idle"
            and mountState.gravitySuppressionOwned
            and simulationTime() - mountState.lastGravityRestoreAttemptAt
                >= constants.CLIMB_GRAVITY_RESTORE_RETRY_INTERVAL
        then
            releaseGravitySuppression()
        end
        -- A protected attachment keeps retrying its SlowFall (design 8.1), and
        -- so does a mantle, every phase of which is protected (mantle design
        -- 5.13, section 7): flight that fails mid-mantle sinks under SlowFall.
        local protected = mountState.phase == "reattach_pending" or mountState.phase == "mantling"
            or (mountState.attachment ~= nil and mountState.attachment.restored == true)
        if protected and not mountState.slowFallOwned
            and simulationTime() - (mountState.lastProtectionAttemptAt or -math.huge)
                >= constants.CLIMB_GRAVITY_RESTORE_RETRY_INTERVAL
        then
            mountState.lastProtectionAttemptAt = simulationTime()
            acquireSlowFall()
        end
        -- F2 R7.8: a boost a return to the rope could not take off.
        if stage2.boostOwed and mountState.phase == "mounted" and mountState.gravitySuppressionOwned
            and simulationTime() - (mountState.lastGravityRestoreAttemptAt or -math.huge)
                >= constants.CLIMB_GRAVITY_RESTORE_RETRY_INTERVAL
        then
            mountState.lastGravityRestoreAttemptAt = simulationTime()
            if modifyGravitySuppression(-stage2.boostOwed) then
                mountState.gravitySuppressionAmount = mountState.gravitySuppressionAmount - stage2.boostOwed
                stage2.boostOwed = nil
            end
        end
        if mountState.mantleProtectionOwed and mountState.phase == "mounted" and mountState.slowFallOwned
            and simulationTime() - (mountState.lastProtectionAttemptAt or -math.huge)
                >= constants.CLIMB_GRAVITY_RESTORE_RETRY_INTERVAL
        then
            mountState.lastProtectionAttemptAt = simulationTime()
            if releaseSlowFall() then mountState.mantleProtectionOwed = nil end
        end
        if mountState.phase == "reattach_pending" then
            updateReattach(simulationTime())
        end
        mountState.frameNativeSpeed = nil
        if mountState.phase ~= "idle"
            and mountState.movementOverrideOwned
        then
            neutralizeMovement()
            mountState.frameHold, mountState.frameObstruction, mountState.frameFacing = nil, nil, nil
            if mountState.phase == "mount_pending" then
                noteHold("mounting")
                completeMount()
            elseif mountState.phase == "mantling" then
                local started = framePerformance:start()
                processMantle(dt)
                framePerformance:finish("movement", started)
            else
                local started = framePerformance:start()
                processMountedMovement(dt)
                framePerformance:finish("movement", started)
            end
            if motionTrace.enabled and mountState.phase ~= "idle"
                and mountState.phase ~= "reattach_pending" and not worldPaused()
                and finiteNumber(dt) and dt > 0
            then
                recordMotion(dt)
            end
            if mountState.cameraProxy.active then
                local started = framePerformance:start()
                if not worldPaused() and finiteNumber(dt) and dt > 0 then
                    -- OpenMW 0.51 supplies a per-frame Number action, with +10
                    -- per scroll-in step and proportional controller input.
                    local zoom = input.getNumberActionValue("Zoom3rdPerson")
                    adjustClimbCameraZoom(-zoom * constants.CLIMB_CAMERA_ZOOM_STEP / 10)
                end
                local updated = updateClimbCamera(dt)
                framePerformance:finish("camera", started)
                if not updated then detach("camera_proxy_failed") end
            end
        end
        stage2.recordCommand(dt)
        -- F2: the presenter reads this frame's final outcome, after movement
        -- and camera handling (revision 1, section 4).
        local frame = presentationFrame
        frame.dt, frame.now, frame.paused = dt, simulationTime(), worldPaused()
        frame.phase = mountState.phase
        frame.generation = mountState.attachment and mountState.attachment.climbGeneration or nil
        frame.mantleState = mountState.mantle and mountState.mantle.state or nil
        -- The mantle's presentation (R7.5, O16): which mantle (its start's
        -- sequence), what kind (M2; a slope finish, "rope"; else today's,
        -- "m4"), M2's stage and clip rate, and the planned speed.
        local mantle = mountState.mantle
        frame.mantleSequence = mantle and mantle.sequence or nil
        frame.mantleKind = mantle and (mantle.m2 ~= nil and "m2" or mantle.plan.finish == "rope" and "rope" or "m4")
            or nil
        frame.mantleStage = stage2.presentedStage(mantle)
        frame.mantleClipRate = mantle and mantle.m2 and mantle.m2.clipRate or nil
        local finishPosition = frame.mantleStage == "finish" and playerPosition() or nil
        frame.mantleFinishProgress = finishPosition and stage2.finishProgress(mantle, finishPosition) or nil
        frame.mantleSpeed = mantle and mantle.plan.plannedSpeed or nil
        frame.travel, frame.hold = mountState.lastNativeTravel, mountState.frameHold
        frame.forward, frame.backward = mountState.lastForwardInput, mountState.lastBackwardInput
        local started = framePerformance:start()
        presentation.update(frame)
        framePerformance:finish("animation", started)
    end

    -- A choice from the rope-arrow window, carried out once the world runs.
    -- The rope must still be the one the window asked about.
    local function carryOutArrowChoice()
        local choice = arrowActivation.takeChoice(worldPaused())
        if choice == nil then
            return
        end
        local descriptor = observe.descriptor()
        if mountState.phase ~= "idle" or descriptor == nil
            or descriptor.ropeId ~= choice.ropeId or descriptor.generation ~= choice.generation
        then
            bump("arrowChoicesDropped")
            return
        end
        if choice.choice == "climb" then
            if not dependencies.deferMount() then attemptMount() end
        else
            core.sendGlobalEvent(constants.ARROW_PICK_UP_EVENT,
                { ropeId = choice.ropeId, generation = choice.generation })
        end
    end

    -- (first-person free look: FirstPersonView, at file scope)
    local function onFrame(dt)
        carryOutArrowChoice()
        FirstPersonView.before(mountState.phase, camera, self)
        if not framePerformance.enabled then
            updateMountedFrame(dt)
            FirstPersonView.after(self)
            return flowHold.reconcile()
        end
        framePerformance:beginFrame(dt)
        updateMountedFrame(dt)
        FirstPersonView.after(self)
        flowHold.reconcile()
        framePerformance:endFrame({ mountPhase = mountState.phase })
    end

    local function onTeleported()
        presentation.noteTeleport()
        -- A teleport sets both of the body's samples (actor.cpp:157-171):
        -- nothing it moved before is still unpublished.
        MantleFinish.clear(stage2.history)
        cameraRelease:abort("teleported")
        bump("teleports")
        -- Teleported distance is not native travel.
        mountState.lastNativeTravel = nil
        local now = simulationTime()
        local pending = mountState.pendingCorrection
        if pending ~= nil
            and now <= mountState.expectedTeleportUntil
        then
            local position = playerPosition()
            local distance = discovery.distance(position, pending.targetPosition)
            if distance ~= nil
                and distance <= (pending.reason == "clearance"
                    and constants.BODY_OFFSET_TELEPORT_CONFIRM_DISTANCE or constants.MOUNT_CONFIRM_DISTANCE)
            then
                confirmPendingCorrection(pending)
                return
            end
        end
        local attachment = mountState.attachment
        if pending == nil and mountState.expectedTeleport
            and now <= mountState.expectedTeleportUntil
            and attachment ~= nil
        then
            mountState.expectedTeleport = false
            local position = playerPosition()
            local distance = discovery.distance(
                position,
                attachment.targetPosition
            )
            if distance ~= nil
                and distance <= constants.MOUNT_CONFIRM_DISTANCE
            then
                bump("expectedMountTeleports")
                return
            end
        end
        if mountState.phase == "mount_pending"
            and attachment ~= nil
            and now - attachment.requestedAt
                <= constants.MOUNT_TELEPORT_GRACE
        then
            local position = playerPosition()
            local distance = discovery.distance(
                position,
                attachment.targetPosition
            )
            if distance ~= nil
                and distance <= constants.MOUNT_PLACEMENT_TOLERANCE
            then
                attachment.teleportObserved = true
                bump("expectedMountTeleports")
                completeMount()
                return
            end
        end
        -- Only a teleport that moved a held body invalidates the rope (its
        -- held point went with the body). Idle, detach finds nothing to
        -- release and returns false, and the deployed rope is unchanged:
        -- rebuilding it re-dropped and re-settled it from scratch (about 13 s
        -- of solver time) on every FLOW snap, Hookshot pull or door anywhere
        -- near it (2026-12-29).
        if detach(mountState.phase == "reattach_pending" and "reattach_teleported" or "teleported") == false then
            bump("idleTeleportsKeptRope")
            return
        end
        dependencies.resetRope()
    end

    -- The attachment held while saving (design 5.3): the pose GLOBAL last
    -- confirmed and the limits it was accepted with, the frozen route and the
    -- chain, how the rope resumes after letting go, and the stance obligation.
    -- While re-attaching, the loaded record is saved unchanged.
    local function savedAttachment()
        if mountState.phase == "reattach_pending" then
            return mountState.reattach.record
        end
        if mountState.phase ~= "mounted" and mountState.phase ~= "dismount_pending" then
            return nil
        end
        local attachment = mountState.attachment
        local descriptor = observe.descriptor()
        local rope = observe.ropeSnapshot()
        local limits = mountState.limits
        if attachment == nil or descriptor == nil or rope == nil or limits == nil
            or descriptor.ropeId ~= attachment.ropeId
            or mountState.confirmedArclength == nil or mountState.confirmedOutward == nil
        then
            return nil
        end
        return {
            ropeId = attachment.ropeId,
            generation = descriptor.generation,
            arclength = mountState.confirmedArclength,
            outward = discovery.copyPoint(mountState.confirmedOutward),
            bodyOffset = mountState.confirmedBodyOffset or attachment.bodyOffset,
            limits = { climbSpeed = limits.climbSpeed, descentSpeed = limits.descentSpeed },
            route = rope.route,
            chain = { ropeLength = rope.ropeLength, points = rope.points },
            -- T1: classified only for an original attachment, from the solver's
            -- guides; a restored one keeps the class it was loaded with.
            resume = attachment.restored and attachment.resume
                or (rope.activeGuides == 0 and "particles" or "rebuild"),
            stanceToRestore = mountState.stanceToRestore,
            restoreStanceOption = mountState.restoreStanceOption,
        }
    end

    local function onSave()
        local result = {
            -- 6 (step 10): the attachment and ownedSlowFall. 5 (step 5):
            -- ownedLevitate as a number replaced schema 4's boolean.
            schemaVersion = constants.PLAYER_SAVE_SCHEMA_VERSION,
            restoreMovementOverride = mountState.movementOverrideOwned,
            ownedLevitate = mountState.gravitySuppressionOwned
                and mountState.gravitySuppressionAmount or 0,
            ownedSlowFall = mountState.slowFallOwned and mountState.slowFallAmount or 0,
            restoreStance = stanceForRelease(mountState.phase == "mount_pending")
                or mountState.pendingStanceRestore,
            restoreCameraMode = mountState.cameraProxy.active
                and mountState.cameraProxy.initialMode
                or (cameraRelease.pending and cameraRelease.pending.mode)
                or (mountState.reattach and mountState.reattach.cameraMode),
            attachment = savedAttachment(),
            restoreCameraControls = mountState.cameraProxy.active
                or mountState.cameraProxy.modeControlDisabled
                or mountState.cameraProxy.zoomDisabled
                or cameraRelease.pending ~= nil,
        }
        local captured = mountState.capturedControls
        if captured ~= nil then
            local copy = {}
            for _, name in ipairs(CONTROL_SWITCH_NAMES) do
                copy[name] = captured[name]
            end
            result.restoreControls = copy
        end
        return result
    end

    local function savedAmount(data, key)
        local amount = type(data) == "table" and data[key] or nil
        if amount == nil then
            return 0
        end
        if not finiteNumber(amount) or amount < 0 or amount ~= math.floor(amount) then
            print("Rope Arrow: ignoring saved " .. key .. " = " .. tostring(amount)
                .. " (expected a whole number of at least 0).")
            return 0
        end
        return amount
    end

    -- Persistence design 7, 8.3, 9 and 11. OpenMW re-creates the player's
    -- scripts on load and does not save the built-in Controls overrides (E22):
    -- nothing is owned now, whatever the save says, and releasing one could
    -- clear another mod's. The Levitate and SlowFall the save still owns are
    -- engine state: adopted, never added again or released here. A restorable
    -- attachment is re-attached; any other owned Levitate drifts down.
    local function onLoad(data)
        framePerformance:setEnabled(false)
        flowHold.onLoad()
        local saved = type(data) == "table" and data or nil
        -- Schema 4 saved the fixed +10 as restoreGravitySuppression = true.
        local owned_levitate = savedAmount(saved, "ownedLevitate")
        if saved ~= nil and saved.ownedLevitate == nil and saved.restoreGravitySuppression == true then
            owned_levitate = constants.CLIMB_GRAVITY_SUPPRESSION_MAGNITUDE
        end
        local owned_slow_fall = savedAmount(saved, "ownedSlowFall")
        if not mountState.gravitySuppressionOwned and owned_levitate > 0 then
            mountState.gravitySuppressionOwned = true
            mountState.gravitySuppressionAmount = owned_levitate
        end
        if not mountState.slowFallOwned and owned_slow_fall > 0 then
            mountState.slowFallOwned = true
            mountState.slowFallAmount = owned_slow_fall
        end
        local record = nil
        if saved ~= nil and saved.schemaVersion == constants.PLAYER_SAVE_SCHEMA_VERSION
            and saved.attachment ~= nil
        then
            record = contracts.validateSavedAttachment(saved.attachment)
            if record == nil then
                print("Rope Arrow: the saved attachment is malformed; you drift down instead.")
            elseif not mountState.gravitySuppressionOwned then
                -- Without the mod's Levitate it cannot have been a valid hold.
                print("Rope Arrow: the saved attachment owns no Levitate; you drift down instead.")
                record = nil
            end
        end
        local restore_camera = mountState.cameraProxy.active
            or mountState.cameraProxy.modeControlDisabled
            or mountState.cameraProxy.zoomDisabled
            or cameraRelease.pending ~= nil
            or (saved ~= nil and saved.restoreCameraControls == true)
        -- Re-attaching keeps the loaded camera until it completes (design 8.3).
        if restore_camera and record == nil then
            if cameraRelease.pending then cameraRelease:abort("load")
            elseif mountState.cameraProxy.active or mountState.cameraProxy.modeControlDisabled
                or mountState.cameraProxy.zoomDisabled then endClimbCamera(false, "load")
            else cameraRelease:restore(saved.restoreCameraMode, true) end
            bump("reloadRestores")
        end
        -- Loading re-creates the player's scripts (luamanagerimp.cpp clear), and
        -- the built-in combat override is not saved, so it is already off.
        -- Releasing it here could clear an override another mod set in onLoad.
        -- A saved stance is readied on the first frame of the loaded game, not
        -- here, so it does not depend on when the save restores the player's
        -- own stats.
        mountState.combatOverrideOwned = false
        mountState.stanceToRestore = nil
        mountState.restoreStanceOption = nil
        mountState.pendingStanceRestore = nil
        mountState.pendingStanceSettled = false
        if record == nil and saved ~= nil and saved.restoreStance ~= nil then
            if data.restoreStance == "Weapon" or data.restoreStance == "Spell" then
                mountState.pendingStanceRestore = data.restoreStance
            else
                print("Rope Arrow: ignoring saved restoreStance = " .. tostring(data.restoreStance) .. ".")
            end
        end
        if mountState.capturedControls ~= nil then
            if restoreControls(mountState.capturedControls) then mountState.capturedControls = nil end
            bump("reloadRestores")
        elseif type(data) == "table"
            and type(data.restoreControls) == "table"
        then
            mountState.capturedControls = data.restoreControls
            if restoreControls(mountState.capturedControls) then mountState.capturedControls = nil end
            bump("reloadRestores")
        end
        mountState.phase = "idle"
        mountState.attachment = nil
        mountState.limits = nil
        mountState.lastControlAcquireError = nil
        mountState.initialCameraMode = nil
        mountState.expectedTeleport = false
        mountState.expectedTeleportUntil = -math.huge
        mountState.desiredArclength = nil
        mountState.confirmedArclength = nil
        mountState.confirmedOutward = nil
        mountState.bodyOffset = nil
        mountState.clearanceProfile = nil
        mountState.confirmedBodyOffset = nil
        mountState.lastAuthorityAt = nil
        mountState.clearanceAdjustment = nil
        mountState.nextClearanceCheckAt = nil
        mountState.clearanceBlocked = nil
        mountState.clearance = nil
        mountState.lastMountFailure = nil
        mountState.lastCorrectionAt = -math.huge
        mountState.pendingCorrection = nil
        mountState.lastProgressAt = -math.huge
        mountState.pendingProgress = nil
        mountState.topDismountLatched = false
        mountState.animationState = "idle"
        mountState.lastForwardInput = 0
        mountState.lastBackwardInput = 0
        mountState.lastLeftInput = 0
        mountState.lastRightInput = 0
        mountState.lastPositionError = nil
        mountState.lastNativeTravel = nil
        mountState.traversalPitchSide = nil
        mountState.reattach = nil
        mountState.drift = nil
        mountState.mantle = nil
        mountState.mantleOffer = nil
        mountState.mantleRefusals = {}
        mountState.mantleHolds = {}
        mountState.mantleSteep = nil
        mountState.mantleSteepShownAt = nil
        mountState.topExitLog = nil
        mountState.nextMantleSearchAt = nil
        mountState.mantleProtectionOwed = nil
        mountState.climbWindow = nil
        mountState.climbStalled = false
        advanceClimbGeneration()
        if record ~= nil then
            print(string.format("Rope Arrow: the save holds rope %s; re-attaching.", record.ropeId))
            enterReattach(record, saved.restoreCameraMode)
        elseif mountState.gravitySuppressionOwned or (saved ~= nil and saved.attachment ~= nil) then
            -- Schema 4 and 5 saves made while attached or grabbing, a save during
            -- a grab, or a saved attachment that cannot be restored (D3, 5.3).
            print(string.format("Rope Arrow: the save (schema %s) holds no restorable attachment; drifting down.",
                tostring(saved and saved.schemaVersion)))
            beginDriftDown(RESTORE_FAILED_MESSAGE)
        elseif mountState.slowFallOwned then
            -- A drift down saved after its Levitate was removed: a fresh settle.
            startDrift(true, nil)
            mountState.drift.levitateRemoved = true
        end
    end

    local inputRegistration = {
        activate = false,
        jump = false,
        error = nil,
    }

    local function onActivateTrigger()
        if mountState.phase == "reattach_pending" then
            bump("reattachInputsIgnored")
        elseif mountState.phase == "idle" then
            -- A press aimed at a rope arrow belongs to the arrow.
            if arrowActivation.takePress(observe.descriptor()) then return end
            -- Refused before a deferred grab is even scheduled (design 8.1).
            if protectionCleanupOpen() then attemptMount() return end
            if not dependencies.deferMount() then attemptMount() end
        else
            bump("freeReleases")
            detach("activate")
        end
    end

    local function onJumpTrigger()
        dependencies.cancelDeferredMount()
        if mountState.phase == "reattach_pending" then
            bump("reattachInputsIgnored")
        elseif mountState.phase ~= "idle" then
            bump("freeReleases")
            detach("jump")
        end
    end

    local function registerInputHandlers()
        input.registerTriggerHandler("Activate", async:callback(onActivateTrigger))
        inputRegistration.activate = true
        input.registerTriggerHandler("Jump", async:callback(onJumpTrigger))
        inputRegistration.jump = true
    end

    registerInputHandlers()
    local interface = {
        -- True from the grab to the end of the protective drift: another mod
        -- that moves the player (a hookshot, a mount) should not act meanwhile.
        holdsPlayer = function() return flowHold.holding() end,
        -- Live-check aid (design 12): the next re-attachment after a load is
        -- refused, as a failed one would be. Kept for this game session only.
        refuseNextReattach = function(enabled)
            liveCheck():set("refuseNextReattach", enabled == true)
            return true
        end,
        detachTraceText = function()
            local d=mountState.lastDetachSnapshot
            if not d then return "No detach recorded" end
            return string.format("reason=%s phase=%s rope=%s generation=%s pending=%s/%s sequence=%s age=%s arclength=%s confirmed=%s radius=%s confirmedRadius=%s targetRadius=%s error=%s rejection=%s/%s/%s detail=%s rejections=%s",
                d.reason,tostring(d.phase),tostring(d.ropeId),tostring(d.climbGeneration),
                tostring(d.pendingKind),tostring(d.pendingReason),tostring(d.pendingSequence),
                tostring(d.pendingAge),tostring(d.desiredArclength),tostring(d.confirmedArclength),
                tostring(d.bodyOffset),tostring(d.confirmedBodyOffset),tostring(d.pendingBodyOffset),tostring(d.positionError),
                tostring(d.rejectionRequest),tostring(d.rejectionReason),tostring(d.rejectionClass),
                tostring(d.rejectionDetail),tostring(d.progressRejections))
        end,
        setFrameProfilingEnabled = function(enabled) return framePerformance:setEnabled(enabled) end,
        framePerformance = function() return framePerformance:snapshot() end,
        setClearanceTracing = function(enabled)
            if type(enabled)~="boolean" then return false,"expected_boolean" end
            clearanceTrace.enabled=enabled
            if enabled then clearanceTrace.entries={} end
            return true
        end,
        clearanceTrace = function() return copyClearanceValue(clearanceTrace.entries) end,
        -- The last mantle searches, newest last: when, which situation and
        -- trigger, and why each refused (one line per refused edge).
        mantleTraceText = function(count)
            if count == nil then count = 5 end
            if not finiteNumber(count) or count < 1 or count > constants.MANTLE_TRACE_LENGTH or count % 1 ~= 0 then
                return nil, "expected_count_1_to_" .. constants.MANTLE_TRACE_LENGTH
            end
            local trace, lines = mountState.mantleTrace, {}
            for index = math.max(1, #trace - count + 1), #trace do
                local entry = trace[index]
                lines[#lines + 1] = string.format("t=%.2f %s/%s feet=(%.0f, %.0f, %.0f) %s", entry.at,
                    entry.situation, tostring(entry.trigger), entry.position.x, entry.position.y, entry.position.z,
                    entry.refusal and ("refused: " .. entry.refusal) or ("plan: " .. tostring(entry.finish)))
                for _, reason in ipairs(entry.reasons or {}) do lines[#lines + 1] = "    " .. reason end
            end
            return #lines > 0 and table.concat(lines, "\n") or "No mantle searches recorded."
        end,
        -- Writes the trace to openmw.log (this script's print logs at Info).
        logMantleTrace = function(count)
            local trace = mountState.mantleTrace
            count = count or #trace
            for index = math.max(1, #trace - count + 1), #trace do
                local entry = trace[index]
                print(string.format("Rope Arrow: mantle search t=%.2f %s/%s feet=(%.0f, %.0f, %.0f) %s", entry.at,
                    entry.situation, tostring(entry.trigger), entry.position.x, entry.position.y, entry.position.z,
                    entry.refusal and ("refused: " .. entry.refusal) or ("plan: " .. tostring(entry.finish))))
                for _, reason in ipairs(entry.reasons or {}) do print("Rope Arrow:     " .. reason) end
            end
            return #trace
        end,
        -- Enabling clears the record. Frames are recorded while attached.
        setMotionTracing = function(enabled)
            if type(enabled)~="boolean" then return false,"expected_boolean" end
            -- Required on first use: the trace is an opt-in diagnostic.
            if enabled and animationApi==nil then animationApi=require("openmw.animation") end
            motionTrace:setEnabled(enabled)
            motionContextGeneration = nil
            return true
        end,
        motionTraceSummary = function() return motionTrace:summary() end,
        motionTraceTotals = function() return motionTrace:totalsCopy() end,
        motionTraceText = function(count)
            if count==nil then count=20 end
            if not finiteNumber(count) or count<1 or count>MotionTrace.MAXIMUM_LINES or count%1~=0 then
                return nil,"expected_count_1_to_"..MotionTrace.MAXIMUM_LINES
            end
            return motionTrace:text(count)
        end,
        -- Only frames where something happened: an animation change or restart,
        -- a stop or start, a teleport, a body offset change or a clearance decision.
        motionTraceEvents = function(count)
            if count==nil then count=40 end
            if not finiteNumber(count) or count<1 or count>MotionTrace.MAXIMUM_LINES or count%1~=0 then
                return nil,"expected_count_1_to_"..MotionTrace.MAXIMUM_LINES
            end
            return motionTrace:text(count,true)
        end,
        -- Writes the capture to openmw.log with this script's print, which logs
        -- at Info level; a print typed in the console goes only to the console.
        -- mode "all" (default) or "events"; count defaults to every retained frame.
        logMotionTrace = function(mode, count)
            if mode==nil then mode="all" end
            if mode~="all" and mode~="events" then return nil,"expected_mode_all_or_events" end
            if count==nil then count=MotionTrace.CAPACITY end
            if not finiteNumber(count) or count<1 or count>MotionTrace.CAPACITY or count%1~=0 then
                return nil,"expected_count_1_to_"..MotionTrace.CAPACITY
            end
            local lines=motionTrace:lines(count,mode=="events")
            for _,text in ipairs(lines) do print(text) end
            return #lines
        end,
        clearanceTraceText = function(count)
            if count==nil then count=1 end
            if not finiteNumber(count) or count<1 or count>64 or count%1~=0 then
                return nil,"expected_count_1_to_64"
            end
            local entries=clearanceTrace.entries
            if #entries==0 then entries={mountState.lastClearanceDecision} end
            local function number(value) return type(value)=="number" and string.format("%.3f",value) or "-" end
            local function point(value)
                return value and "("..number(value.x)..","..number(value.y)..","..number(value.z)..")" or "-"
            end
            local lines={}
            for i=math.max(1,#entries-count+1),#entries do
                local d=entries[i]
                local hit=d.blocker or {}
                lines[#lines+1]=string.format(
                    "t=%s %s/%s body=%s goal=%s pos=%s probe=%s sphere=%s depth=%s hit=%s from=%s to=%s queries=%s",
                    number(d.at),d.reason or "-",d.status or "-",number(d.bodyOffset),number(d.goal),
                    point(d.position),hit.probe or "-",number(hit.radius),tostring(hit.refinementDepth or "-"),
                    point(hit.hitPosition),point(hit.from),point(hit.to),tostring(d.queries or "-"))
                if d.placementStage then
                    local placement=d.placementBlocker or {}
                    lines[#lines]=lines[#lines]..string.format(" placement=%s at radius %s: %s hit=%s from=%s to=%s",
                        d.placementStage,number(d.placementRadius),placement.probe or "-",
                        point(placement.hitPosition),point(placement.from),point(placement.to))
                end
            end
            return #lines>0 and table.concat(lines,"\n") or "No clearance decisions recorded."
        end,
        status = function()
            local arrowStatus = arrowActivation.status()
            local reattach = mountState.reattach
            return {
                persistence = "reattach_v4",
                reattach = reattach and { state = reattach.request and "requested" or "waiting",
                    ropeId = reattach.record.ropeId, attempts = reattach.attempts,
                    lastFailure = reattach.lastFailure, elapsed = reattach.elapsed }
                    or mountState.lastReattach,
                protected = mountState.phase == "reattach_pending"
                    or (mountState.attachment ~= nil and mountState.attachment.restored == true),
                ownedSlowFall = mountState.slowFallOwned and mountState.slowFallAmount or 0,
                protectionPending = mountState.drift ~= nil and mountState.drift.pendingAdd,
                cleanupPending = mountState.drift ~= nil,
                driftSettling = mountState.drift ~= nil and mountState.drift.settle,
                arrowChoiceOpen = arrowStatus.arrowChoiceOpen,
                arrowChoicePending = arrowStatus.arrowChoicePending,
                mountPhase = mountState.phase,
                mounted = mountState.phase == "mounted",
                mountPending = mountState.phase == "mount_pending",
                mountPlacementPolicy = "closest_verified",
                mountTeleportObserved = mountState.attachment and mountState.attachment.teleportObserved or false,
                mountAcknowledged = mountState.attachment and mountState.attachment.acknowledged or false,
                mountArclength = mountState.attachment
                    and mountState.attachment.arclength or nil,
                desiredArclength = mountState.desiredArclength,
                confirmedArclength = mountState.confirmedArclength,
                bodyOffset = mountState.bodyOffset,
                confirmedBodyOffset = mountState.confirmedBodyOffset,
                maximumBodyOffset = constants.MAX_BODY_OFFSET,
                clearanceAdjusting = mountState.clearanceAdjustment ~= nil,
                clearanceGoal = mountState.clearanceAdjustment and mountState.clearanceAdjustment.goal,
                bodyLift = mountState.bodyOffset and constants.bodyLift(mountState.bodyOffset),
                clearanceHalfWidth = mountState.clearanceProfile and mountState.clearanceProfile.halfWidth,
                clearanceHeight = mountState.clearanceProfile and mountState.clearanceProfile.height,
                clearanceMoveHalfWidth = mountState.clearanceProfile and mountState.clearanceProfile.teleportHalfWidth,
                clearanceFootAllowance = mountState.clearanceProfile and mountState.clearanceProfile.base,
                clearanceRetractMargin = mountState.clearanceProfile and mountState.clearanceProfile.retractMargin,
                clearanceLookahead = mountState.clearanceProfile and mountState.clearanceProfile.lookahead,
                clearanceMovePrecise = mountState.clearanceProfile and mountState.clearanceProfile.teleportRefine,
                clearanceBodyHalfExtents = mountState.clearanceProfile
                    and discovery.copyPoint(mountState.clearanceProfile.bodyHalfExtents) or nil,
                clearanceRecovery = "checked_teleports",
                clearanceCornerPolicy = "confirmed_waypoint",
                bottomStopPolicy = "hold_attached",
                descentStopReason = mountState.clearance and mountState.clearance.descentStop,
                traversalFacing = "clamped_while_moving",
                clearancePolicy = "verified_continuation",
                clearanceProbes = "refined_native_corridor",
                clearanceFinalGoal = mountState.clearanceAdjustment and mountState.clearanceAdjustment.finalGoal,
                clearanceTracing = clearanceTrace.enabled,
                lastClearanceDecision = copyClearanceValue(mountState.lastClearanceDecision),
                clearanceBlocked = mountState.clearanceBlocked == true,
                lastMountFailure = mountState.lastMountFailure,
                lastDetachReason = mountState.lastDetachReason,
                lastDetachSnapshot = copyClearanceValue(mountState.lastDetachSnapshot),
                rejectionHandling = "identity_first",
                lastMovementRejection = copyClearanceValue(mountState.lastRejection),
                climbProgressRejections = mountState.pendingProgress and mountState.pendingProgress.rejections or 0,
                attachmentRecovery = "continuous_candidates",
                progressValidation = "bounded_frame_travel",
                authorityPacing = "measured_speed",
                climbObservation = "follows_actor",
                traversalPitch = "held_near_vertical",
                traversalPitchSide = mountState.traversalPitchSide,
                nativeSpeedScaleClimb = mountState.nativeSpeedScale.climb,
                nativeSpeedScaleSlide = mountState.nativeSpeedScale.slide,
                speedEstimate = "scale_and_race_option",
                settingsSnapshot = "mount_result",
                combatBlock = "stance_then_no_attack",
                combatOverrideOwned = mountState.combatOverrideOwned,
                stanceToRestore = mountState.stanceToRestore,
                pendingStanceRestore = mountState.pendingStanceRestore,
                restoreStance = mountState.restoreStanceOption,
                ownedLevitate = mountState.gravitySuppressionOwned and mountState.gravitySuppressionAmount or 0,
                climbLimits = mountState.limits and {
                    climbSpeed = mountState.limits.climbSpeed,
                    descentSpeed = mountState.limits.descentSpeed,
                    mantleRopeGap = mountState.limits.mantleRopeGap,
                    mantleReach = mountState.limits.mantleReach,
                } or nil,
                mantleMode = choices.mantleMode,
                mantle = (function()
                    local status = copyClearanceValue(mountState.mantleStatus)
                    local mantle = mountState.mantle
                    status.state = mantle and mantle.state
                        or mountState.mantleOffer and "offered" or "none"
                    status.stage = stage2.presentedStage(mantle)
                    status.finishProgress = mantle and mantle.finishProgress
                    status.offer = mountState.mantleOffer and mountState.mantleOffer.situation or "none"
                    status.holds = #mountState.mantleHolds
                    return status
                end)(),
                climbRaceWeight = mountState.raceWeightOption,
                raceWeight = mountState.raceWeight,
                orbitOutward = mountState.attachment
                    and discovery.copyPoint(
                        mountState.attachment.preferredOutward
                    ) or nil,
                confirmedOrbitOutward = discovery.copyPoint(
                    mountState.confirmedOutward
                ),
                climbAnimationState = mountState.animationState,
                reactionObservation = reactions.status(),
                climbAnimation = presentation.status(),
                lastForwardInput = mountState.lastForwardInput,
                lastBackwardInput = mountState.lastBackwardInput,
                lastLeftInput = mountState.lastLeftInput,
                lastRightInput = mountState.lastRightInput,
                lastPositionError = mountState.lastPositionError,
                correctionPending = mountState.pendingCorrection ~= nil,
                correctionPendingReason = mountState.pendingCorrection
                    and mountState.pendingCorrection.reason or nil,
                climbProgressPending = mountState.pendingProgress ~= nil,
                mountSegmentIndex = mountState.attachment
                    and mountState.attachment.segmentIndex or nil,
                initialCameraMode = mountState.initialCameraMode,
                cameraProxyActive = mountState.cameraProxy.active,
                cameraProxyMode = mountState.cameraProxy.initialMode,
                cameraProxyDistance = mountState.cameraProxy.distance,
                cameraProxyCollisionDistance =
                    mountState.cameraProxy.collisionDistance,
                cameraReleasePolicy = "aligned_view",
                cameraReleasePending = cameraRelease.pending ~= nil,
                cameraReleasePhase = cameraRelease.pending and cameraRelease.pending.phase or "idle",
                cameraReleaseElapsed = cameraRelease.pending and cameraRelease.pending.elapsed or 0,
                cameraReleaseYaw = cameraRelease.pending and cameraRelease.pending.yaw,
                cameraReleasePitch = cameraRelease.pending and cameraRelease.pending.pitch,
                lastCameraReleaseReason = cameraRelease.lastReason,
                controlsOwned = mountState.movementOverrideOwned
                    or mountState.capturedControls ~= nil,
                movementOverrideOwned = mountState.movementOverrideOwned,
                gravitySuppressionOwned =
                    mountState.gravitySuppressionOwned,
                lastControlAcquireError =
                    mountState.lastControlAcquireError,
                activateHandlerRegistered = inputRegistration.activate,
                jumpHandlerRegistered = inputRegistration.jump,
                inputRegistrationError = inputRegistration.error,
            }
        end,
    }
    return {
        interface = interface,
        phase = function() return mountState.phase end,
        -- The held attachment's generation, or nil when no rope is held.
        attachedGeneration = function()
            local phase = mountState.phase
            if mountState.attachment ~= nil
                and (phase == "mounted" or phase == "mantling" or phase == "dismount_pending") then
                return mountState.attachment.climbGeneration
            end
            return nil
        end,
        detach = detach,
        attemptMount = attemptMount,
        validate = mountStateValid,
        onFrame = onFrame,
        onTeleported = onTeleported,
        onSave = onSave,
        onLoad = onLoad,
        onInactive = function() cameraRelease:abort("inactive"); detach("inactive") end,
        acceptMountResult = acceptMountResult,
        acceptClimbProgressResult = acceptClimbProgressResult,
        acceptMovementRejection = acceptMovementRejection,
        acceptMantleResult = acceptMantleResult,
        reattachRecord = function()
            return mountState.phase == "reattach_pending" and mountState.reattach.record or nil
        end,
        -- B28's C: whether a re-attach request waits for its reply, and the
        -- resume class a restore with physics rays settled on, which the
        -- attachment, and so a later save, keep (revision 4's R4.4).
        reattachRequestOutstanding = function()
            return mountState.phase == "reattach_pending" and mountState.reattach.request ~= nil
        end,
        setReattachResume = function(resume)
            assert(mountState.phase == "reattach_pending", "only while re-attaching")
            mountState.reattach.record.resume = resume
        end,
        onArrowChoice = function(payload)
            arrowActivation.onChoiceRequest(payload, mountState.phase == "idle")
        end,
        onUiModeChanged = arrowActivation.onUiModeChanged,
    }
end

return Controller
