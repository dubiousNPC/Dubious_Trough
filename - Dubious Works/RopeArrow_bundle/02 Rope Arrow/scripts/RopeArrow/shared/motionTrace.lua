---@omw-context none

-- Opt-in frame-by-frame record of mounted movement, for live diagnosis of
-- interrupted climbing animations, distance adjustments and climbing stops. The
-- controller supplies each unpaused frame's facts: the native controls it
-- commanded, the actor's position, yaw and pitch as read that frame, the
-- lower-body animation group OpenMW reports with its time, completion and
-- remaining loop count, the controller counters, the body offset, any new
-- clearance decision, the rope's arrow impact, a few status flags, the hold that
-- stopped the frame, the first failed body check, the rope's direction and
-- nearest centre point at the actor, the facing correction, and the measured
-- speed scales. Counts cover every frame since tracing was enabled; frame lines
-- keep the most recent CAPACITY frames.

local MotionTrace = {}

MotionTrace.CAPACITY = 900
MotionTrace.MAXIMUM_LINES = 120

-- Counters whose change in a frame explains what the controller did. A frame
-- lists the ones that rose.
MotionTrace.COUNTERS = {
    "traversalAlignmentHolds",
    "traversalPitchSideChanges",
    "climbAuthorityHolds",
    "climbProgressLimitHolds",
    "climbClearanceFailures",
    "climbClearanceFrames",
    "clearanceTeleportsSent",
    "realignmentTeleportsSent",
    "rejoinsDeferredAlongRope",
    "climbObservationClamps",
    "nativeTraversalAlignmentFailures",
    "nativeSpeedReadFailures",
    "topDismountAttempts",
    "nativeTraversalFrames",
    "nativeOrbitFrames",
    "teleports",
}

-- Why a frame with movement input commanded no movement, when the controller
-- named no hold. Checked in order.
local STOP_REASONS = {
    { "turning", function(frame) return frame.rose.traversalAlignmentHolds end },
    { "waiting_for_authority", function(frame) return frame.rose.climbAuthorityHolds end },
    { "waiting_for_progress", function(frame) return frame.rose.climbProgressLimitHolds end },
    { "rejoin_teleport", function(frame) return frame.rose.realignmentTeleportsSent end },
    { "teleport_pending", function(frame) return frame.correctionPending end },
    { "clearance_adjusting", function(frame) return frame.clearanceAdjusting end },
    { "clearance_blocked", function(frame) return frame.clearanceBlocked end },
    { "descent_stopped", function(frame) return frame.descentStopped end },
    { "top_exit", function(frame) return frame.rose.topDismountAttempts end },
    { "speed_unreadable", function(frame) return frame.rose.nativeSpeedReadFailures end },
    { "orbiting", function(frame) return frame.rose.nativeOrbitFrames end },
}

-- How the clearance planner answered: a decision reason, grouped.
local OUTCOMES = {
    current_route = "clear",
    rejoin = "detour",
    outset = "detour",
    top_exit = "detour",
    retract = "retract",
    clearance_blocked = "no_route",
    no_landing = "no_route",
    query_unknown = "unknown",
    invalid_geometry = "unknown",
    plan_invalidated = "invalidated",
}
local DIRECTION_ORDER = { "ahead", "above", "below", "beside", "inside", "unknown", "none" }
local OUTCOME_ORDER = { "clear", "detour", "retract", "no_route", "unknown", "invalidated", "other", "none" }

local TURN_THRESHOLD = 0.01
local BODY_OFFSET_EVENT = 0.5
-- A commanded frame that moved the actor less than this fraction of the
-- commanded distance along the rope is pushing without progress.
local NO_PROGRESS_FRACTION = 0.1
local INTENT_DEADZONE = 0.05

local function movementGroup(group)
    return type(group) == "string"
        and (group:find("^walk") or group:find("^run") or group:find("^swim")
            or group:find("^sneak") or group:find("^turn")) ~= nil
end

-- A movement group that carries the actor, as opposed to turning in place.
local function travelGroup(group)
    return movementGroup(group) and not group:find("^turn") and not group:find("^swimturn")
end

local function shortestAngle(value)
    while value > math.pi do value = value - 2 * math.pi end
    while value < -math.pi do value = value + 2 * math.pi end
    return value
end

local function commandState(frame)
    local forward, side = frame.movement or 0, frame.sideMovement or 0
    if forward == 0 and side == 0 then return "stopped" end
    -- OpenMW 0.51 character.cpp: strafing when |x| > 2|y|.
    if math.abs(side) > 2 * math.abs(forward) then return side > 0 and "right" or "left" end
    return forward >= 0 and "forward" or "back"
end

local function increment(map, key)
    map[key] = (map[key] or 0) + 1
end

local function number(value, format)
    return type(value) == "number" and string.format(format or "%.1f", value) or "-"
end

local function point(value)
    if type(value) ~= "table" then return "-" end
    return "(" .. number(value.x) .. "," .. number(value.y) .. "," .. number(value.z) .. ")"
end

local function distance(left, right)
    return math.sqrt((left.x - right.x) ^ 2 + (left.y - right.y) ^ 2 + (left.z - right.z) ^ 2)
end

local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = copy(item) end
    return result
end

-- Horizontal distance and height of a position relative to the arrow impact.
local function fromArrow(position, anchor)
    if type(position) ~= "table" or type(anchor) ~= "table" then return nil end
    return math.sqrt((position.x - anchor.x) ^ 2 + (position.y - anchor.y) ^ 2), position.z - anchor.z
end

local function blockerText(label, blocker, anchor)
    if type(blocker) ~= "table" or not (blocker.probe or blocker.hitPosition) then return "" end
    local text = " " .. label .. "=" .. tostring(blocker.probe or "-") .. "@" .. point(blocker.hitPosition)
    if type(blocker.hitPosition) == "table" and type(anchor) == "table" then
        text = text .. " " .. label .. "FromArrow=" .. number(distance(blocker.hitPosition, anchor))
    end
    return text
end

local function decisionText(decision, anchor)
    local text = string.format("%s/%s body=%s goal=%s ropeDistance=%s", tostring(decision.reason or "-"),
        tostring(decision.status or "-"), number(decision.bodyOffset), number(decision.goal),
        number(decision.chestToRopeDistance))
        .. blockerText("hit", decision.blocker, anchor)
        .. blockerText("retractHit", decision.retractionBlocker, anchor)
    if decision.routeStage then
        text = text .. " routeStage=" .. decision.routeStage .. blockerText("routeHit", decision.routeBlocker, anchor)
    end
    -- The first route the placement check refused (B20), with its ray.
    if decision.placementStage then
        local blocker = type(decision.placementBlocker) == "table" and decision.placementBlocker or {}
        text = text .. " placementStage=" .. decision.placementStage .. " placementRadius="
            .. number(decision.placementRadius) .. blockerText("placementHit", blocker, anchor)
            .. " placementRay=" .. point(blocker.from) .. "->" .. point(blocker.to)
    end
    return text
end

local function obstructionText(obstruction)
    return string.format("%s:%s h=%s r=%s %s", tostring(obstruction.source or "-"),
        tostring(obstruction.probe or "-"), number(obstruction.height, "%.0f"),
        number(obstruction.horizontal, "%.0f"), tostring(obstruction.direction or "unknown"))
end

-- Where a failed body check's hit lies, relative to the body at `from` that
-- the check moved toward `to`. profile gives the checked box: halfWidth (a
-- square footprint), base and height above the feet. height is the hit's
-- height above the feet; horizontal its distance from the vertical line
-- through them. direction: "ahead" for a hit above the box while moving up or
-- below it while moving down; "above", "below"; "beside" outside the
-- footprint; "inside" within the box. A result without a hit position (an
-- unknown query) has no location.
function MotionTrace.obstruction(blocker, from, to, profile)
    if type(blocker) ~= "table" then return nil end
    local result = { probe = blocker.probe, status = blocker.status }
    local hit = blocker.hitPosition
    if type(hit) ~= "table" or type(from) ~= "table" or type(profile) ~= "table" then return result end
    local x, y, z = hit.x - from.x, hit.y - from.y, hit.z - from.z
    result.height = z
    result.horizontal = math.sqrt(x * x + y * y)
    local rise = type(to) == "table" and to.z - from.z or 0
    local width, base, height = profile.halfWidth or 0, profile.base or 0, profile.height or 0
    if math.abs(x) > width or math.abs(y) > width then
        result.direction = "beside"
    elseif z > height then
        result.direction = rise > 0 and "ahead" or "above"
    elseif z < base then
        result.direction = rise < 0 and "ahead" or "below"
    else
        result.direction = "inside"
    end
    return result
end

-- The planner's answer as a group, and for a refused route which check
-- refused it.
function MotionTrace.outcome(decision)
    if type(decision) ~= "table" then return "none", nil end
    local outcome = OUTCOMES[decision.reason] or "other"
    if outcome ~= "no_route" then return outcome, nil end
    return outcome, decision.routeStage or (decision.reason == "no_landing" and "landing" or "none")
end

function MotionTrace.new()
    local trace = { enabled = false }

    function trace:reset()
        self.frames = {}
        self.next = 1
        self.count = 0
        self.previousCounters = nil
        self.previousFrame = nil
        self.lastDecision = nil
        self.lastDecisionSignature = nil
        self.stop = nil
        self.episode = nil
        self.aroundAttachment, self.aroundReference = nil, nil
        self.totals = {
            frames = 0, seconds = 0, heldFrames = 0,
            movingFrames = 0, stoppedHeldFrames = 0, commandStops = 0, commandStarts = 0,
            directionChanges = 0, stopReasons = {},
            groupChanges = 0, movementStarts = 0, movementStops = 0, groupFrames = {},
            loopWraps = 0, reentries = 0, resets = 0, unclassified = 0, restarts = 0, reentryCauses = {},
            movingTurns = 0, largestMovingTurn = 0, largestMovingResidual = 0, largestPreTurnError = 0,
            turned = 0, largestTurn = 0, turnFrames = 0, pitchSideChanges = 0,
            firstZ = nil, lastZ = nil,
            smallestBodyOffset = nil, largestBodyOffset = nil, clearanceTeleports = 0, rejoinTeleports = 0,
            anchor = nil,
            holds = {}, obstructions = 0, teleports = 0,
            progress = 0, commandedTravel = 0, pushingFrames = 0, pushingSeconds = 0,
            stops = 0, stopTable = {}, noRouteStages = {},
            context = nil,
        }
    end

    function trace:setEnabled(enabled)
        self.enabled = enabled
        if enabled then self:reset() end
    end

    -- A stop is a run of frames with movement input held and no movement
    -- commanded. It is counted once it ends, by its first obstruction and by the
    -- first planner decision made during it, else the one in force when it began.
    local function finishStop(totals, stop)
        local direction = stop.obstruction and (stop.obstruction.direction or "unknown") or "none"
        local outcome, stage = MotionTrace.outcome(stop.decision or stop.decisionInForce)
        totals.stops = totals.stops + 1
        totals.stopTable[direction] = totals.stopTable[direction] or {}
        increment(totals.stopTable[direction], outcome)
        if stage then increment(totals.noRouteStages, stage) end
    end

    -- Physical travel along the rope between two recorded frames belongs to the
    -- earlier frame's command: OpenMW applies onFrame controls in that frame's
    -- physics. Travel across a teleport is not native travel.
    local function measureProgress(totals, previous, frame)
        if not previous or type(previous.position) ~= "table" or type(frame.position) ~= "table"
            or type(previous.tangent) ~= "table" or frame.rose.teleports
        then
            return
        end
        local intent = previous.intent or 0
        -- Climbing moves toward the knot, against the tangent.
        local sign = intent > INTENT_DEADZONE and -1 or intent < -INTENT_DEADZONE and 1 or 0
        if sign == 0 then return end
        local along = (frame.position.x - previous.position.x) * previous.tangent.x
            + (frame.position.y - previous.position.y) * previous.tangent.y
            + (frame.position.z - previous.position.z) * previous.tangent.z
        previous.progress = sign * along
        totals.progress = totals.progress + previous.progress
        if previous.command ~= "stopped" and type(previous.commandedSpeed) == "number" then
            local commanded = previous.commandedSpeed * (previous.dt or 0)
            totals.commandedTravel = totals.commandedTravel + commanded
            if previous.progress < NO_PROGRESS_FRACTION * commanded then
                previous.pushing = true
                previous.event = true
                totals.pushingFrames = totals.pushingFrames + 1
                totals.pushingSeconds = totals.pushingSeconds + (previous.dt or 0)
            end
        end
    end

    -- Animation evidence from OpenMW's own loop bookkeeping. A movement group
    -- starts with the maximum loop count and loses one per wrap, so a positive
    -- drop between frames of one group is ordinary looping, however far the
    -- time moved. Time going back with comparable counts and no drop is a reset;
    -- without comparable counts it is unclassified. A carrying group active
    -- again after another group, within one input episode (one held direction
    -- on one attachment), is an observed re-entry: the walk → turn → walk the
    -- owner saw. An animation state can survive under another, so a re-entry
    -- is not called a reset.
    local function classifyAnimation(self, totals, previous, frame, group)
        if previous then
            local previousGroup = previous.group or ""
            if group ~= previousGroup then
                totals.groupChanges = totals.groupChanges + 1
                frame.animationEvent = "change"
                if movementGroup(group) then totals.movementStarts = totals.movementStarts + 1 end
                if movementGroup(previousGroup) then totals.movementStops = totals.movementStops + 1 end
            elseif group ~= "" then
                local comparable = type(previous.loopCount) == "number" and type(frame.loopCount) == "number"
                local wraps = comparable and math.max(0, previous.loopCount - frame.loopCount) or 0
                local backward = type(frame.groupTime) == "number" and type(previous.groupTime) == "number"
                    and frame.groupTime < previous.groupTime - 1e-3
                if wraps > 0 then
                    totals.loopWraps = totals.loopWraps + wraps
                    frame.animationEvent = "wrap"
                elseif backward and comparable then
                    totals.resets = totals.resets + 1
                    frame.animationEvent = "reset"
                elseif backward then
                    totals.unclassified = totals.unclassified + 1
                    frame.animationEvent = "unclassified"
                end
            end
        end

        local intent = frame.intent or 0
        local key = frame.held and (tostring(frame.attachment) .. (intent > 0 and ":up" or ":down")) or nil
        if key == nil then
            self.episode = nil
        else
            local episode = self.episode
            if episode == nil or episode.key ~= key then
                episode = { key = key }
                self.episode = episode
            end
            if travelGroup(group) then
                if episode.travel == group and episode.interruption then
                    local cause = episode.interruption.group .. "/" .. episode.interruption.reason
                    totals.reentries = totals.reentries + 1
                    increment(totals.reentryCauses, cause)
                    frame.animationEvent = "reentry"
                    frame.reentryCause = cause
                end
                episode.travel, episode.interruption = group, nil
            elseif episode.travel and episode.interruption == nil then
                local pitchSide = frame.rose.traversalPitchSideChanges
                    or (previous and previous.rose and previous.rose.traversalPitchSideChanges)
                episode.interruption = {
                    group = group ~= "" and group or "(none)",
                    reason = frame.hold or frame.stopReason
                        or (previous and (previous.hold or previous.stopReason))
                        or (pitchSide and "pitch_side") or "none",
                }
            end
        end
        totals.restarts = totals.reentries + totals.resets
    end

    -- A decision is printed only when what it says changes: the planner
    -- replaces its decision every 0.15 s even when the answer is the same.
    local function decisionSignature(decision)
        local blocker = type(decision.blocker) == "table" and decision.blocker.probe or "-"
        return table.concat({ tostring(decision.reason), tostring(decision.status), number(decision.goal),
            number(decision.bodyOffset), tostring(decision.routeStage), tostring(blocker),
            tostring(decision.placementStage), number(decision.placementRadius) }, "|")
    end

    -- frame: at, dt, held (movement input), intent (forward minus backward),
    -- movement, sideMovement, yawChange, pitchChange, position, yaw, pitch,
    -- group, groupTime, groupCompletion, loopCount (the group's remaining loops,
    -- or nil), counters, bodyOffset, positionError,
    -- decision (the controller's last clearance decision), anchor (the arrow
    -- impact), correctionPending, clearanceAdjusting, clearanceBlocked,
    -- descentStopped, hold (the hold that stopped this frame, if any),
    -- obstruction (MotionTrace.obstruction of the first failed body check),
    -- tangent (the rope's direction at the actor, toward the tail), ropePoint
    -- (the rope centre nearest the chest), attachment (the climb generation),
    -- facing (preTurnError, turn, residual, moving), speedScale (climb, slide),
    -- commandedSpeed (units per second, when traversal was commanded), and
    -- context (camera mode, Speed, Levitate, encumbrance, scale; new attachments).
    function trace:record(frame)
        local totals = self.totals
        local previous = self.previousFrame
        frame.rose = {}
        local names = {}
        if self.previousCounters then
            for _, name in ipairs(MotionTrace.COUNTERS) do
                if (frame.counters[name] or 0) > (self.previousCounters[name] or 0) then
                    frame.rose[name] = true
                    names[#names + 1] = name
                end
            end
        end
        self.previousCounters = frame.counters
        frame.risen = table.concat(names, ",")
        frame.command = commandState(frame)
        frame.z = type(frame.position) == "table" and frame.position.z or nil
        totals.anchor = frame.anchor or totals.anchor
        if frame.context then totals.context = copy(frame.context) end
        frame.context = nil
        frame.arrowDistance, frame.arrowHeight = fromArrow(frame.position, totals.anchor)
        -- The controller replaces its last decision, never edits it: a new
        -- table is a new decision. The first frame shows the one in force.
        local decisionInForce = self.lastDecision
        local newDecision = frame.decision ~= self.lastDecision and frame.decision or nil
        if newDecision then
            local signature = decisionSignature(newDecision)
            if signature ~= self.lastDecisionSignature then
                frame.decisionText = decisionText(newDecision, totals.anchor)
            end
            self.lastDecisionSignature = signature
        end
        self.lastDecision = frame.decision
        frame.decision = nil
        if type(frame.ropePoint) == "table" and type(frame.position) == "table" then
            local angle = math.atan2(frame.position.x - frame.ropePoint.x, frame.position.y - frame.ropePoint.y)
            if self.aroundAttachment ~= frame.attachment or self.aroundReference == nil then
                self.aroundAttachment, self.aroundReference = frame.attachment, angle
            end
            frame.around = shortestAngle(angle - self.aroundReference)
        end
        local facing = frame.facing
        if type(facing) == "table" then
            totals.largestPreTurnError = math.max(totals.largestPreTurnError, math.abs(facing.preTurnError or 0))
            if facing.moving then
                totals.largestMovingResidual = math.max(totals.largestMovingResidual, math.abs(facing.residual or 0))
                if (facing.turn or 0) ~= 0 then
                    totals.movingTurns = totals.movingTurns + 1
                    totals.largestMovingTurn = math.max(totals.largestMovingTurn, math.abs(facing.turn))
                end
            end
        end

        totals.frames = totals.frames + 1
        totals.seconds = totals.seconds + (frame.dt or 0)
        totals.firstZ = totals.firstZ or frame.z
        totals.lastZ = frame.z or totals.lastZ
        if frame.held then totals.heldFrames = totals.heldFrames + 1 end
        if frame.hold then increment(totals.holds, frame.hold) end
        if frame.obstruction then totals.obstructions = totals.obstructions + 1 end
        if frame.rose.teleports then totals.teleports = totals.teleports + 1 end
        measureProgress(totals, previous, frame)
        if frame.command == "stopped" then
            if frame.held then
                totals.stoppedHeldFrames = totals.stoppedHeldFrames + 1
                frame.stopReason = frame.hold or "other"
                if not frame.hold then
                    for _, entry in ipairs(STOP_REASONS) do
                        if entry[2](frame) then frame.stopReason = entry[1] break end
                    end
                end
                increment(totals.stopReasons, frame.stopReason)
                if previous and previous.command ~= "stopped" then
                    totals.commandStops = totals.commandStops + 1
                    frame.commandEvent = "stop"
                end
            end
        else
            totals.movingFrames = totals.movingFrames + 1
            if previous and previous.command == "stopped" then
                totals.commandStarts = totals.commandStarts + 1
                frame.commandEvent = "start"
            end
            if previous and previous.command ~= "stopped" and previous.command ~= frame.command then
                totals.directionChanges = totals.directionChanges + 1
                frame.commandEvent = "direction"
            end
        end
        if frame.held and frame.command == "stopped" then
            local stop = self.stop
            if stop == nil then
                stop = { decisionInForce = decisionInForce }
                self.stop = stop
            end
            stop.obstruction = stop.obstruction or frame.obstruction
            stop.decision = stop.decision or newDecision
        elseif self.stop then
            finishStop(totals, self.stop)
            self.stop = nil
        end

        local turn = math.abs(frame.yawChange or 0)
        totals.turned = totals.turned + turn
        totals.largestTurn = math.max(totals.largestTurn, turn)
        if turn > TURN_THRESHOLD then totals.turnFrames = totals.turnFrames + 1 end
        if frame.rose.traversalPitchSideChanges then totals.pitchSideChanges = totals.pitchSideChanges + 1 end
        if frame.rose.clearanceTeleportsSent then totals.clearanceTeleports = totals.clearanceTeleports + 1 end
        if frame.rose.realignmentTeleportsSent then totals.rejoinTeleports = totals.rejoinTeleports + 1 end
        if type(frame.bodyOffset) == "number" then
            totals.smallestBodyOffset = math.min(totals.smallestBodyOffset or math.huge, frame.bodyOffset)
            totals.largestBodyOffset = math.max(totals.largestBodyOffset or -math.huge, frame.bodyOffset)
            if previous and type(previous.bodyOffset) == "number"
                and math.abs(frame.bodyOffset - previous.bodyOffset) > BODY_OFFSET_EVENT
            then
                frame.bodyOffsetEvent = true
            end
        end

        local group = frame.group or ""
        increment(totals.groupFrames, group ~= "" and group or "(none)")
        classifyAnimation(self, totals, previous, frame, group)
        frame.event = frame.animationEvent ~= nil or frame.commandEvent ~= nil or frame.bodyOffsetEvent == true
            or frame.decisionText ~= nil or frame.rose.clearanceTeleportsSent == true
            or frame.rose.realignmentTeleportsSent == true or frame.rose.traversalPitchSideChanges == true
            or frame.obstruction ~= nil

        self.frames[self.next] = frame
        self.next = self.next % MotionTrace.CAPACITY + 1
        self.count = math.min(self.count + 1, MotionTrace.CAPACITY)
        self.previousFrame = frame
    end

    local function sortedCounts(map)
        local keys = {}
        for key in pairs(map) do keys[#keys + 1] = key end
        table.sort(keys, function(a, b) return map[a] > map[b] or (map[a] == map[b] and a < b) end)
        local parts = {}
        for _, key in ipairs(keys) do parts[#parts + 1] = key .. "=" .. map[key] end
        return #parts > 0 and table.concat(parts, " ") or "-"
    end

    -- Stops so far, including one still in progress.
    local function stopTotals(self)
        local totals = self.totals
        if not self.stop then return totals.stops, totals.stopTable, totals.noRouteStages end
        local current = { stops = totals.stops, stopTable = copy(totals.stopTable),
            noRouteStages = copy(totals.noRouteStages) }
        finishStop(current, self.stop)
        return current.stops, current.stopTable, current.noRouteStages
    end

    local function stopTableText(stopTable)
        local rows = {}
        for _, direction in ipairs(DIRECTION_ORDER) do
            local row = stopTable[direction]
            if row then
                local cells = {}
                for _, outcome in ipairs(OUTCOME_ORDER) do
                    if row[outcome] then cells[#cells + 1] = outcome .. "=" .. row[outcome] end
                end
                rows[#rows + 1] = direction .. "[" .. table.concat(cells, " ") .. "]"
            end
        end
        return #rows > 0 and table.concat(rows, " ") or "-"
    end

    local function contextText(context)
        if type(context) ~= "table" then return "-" end
        return string.format("camera=%s speed=%s levitate=%s encumbrance=%s/%s scale=%s raceWeight=%s",
            tostring(context.cameraMode or "-"), number(context.speed), number(context.levitate),
            number(context.encumbrance), number(context.capacity), number(context.scale, "%.3f"),
            tostring(context.raceWeight or "-"))
    end

    function trace:summary()
        local totals = self.totals
        if not totals or totals.frames == 0 then return "Motion trace: no mounted frames recorded" end
        local climbed = (totals.lastZ or 0) - (totals.firstZ or 0)
        local stops, stopTable, noRouteStages = stopTotals(self)
        return table.concat({
            string.format("frames=%d seconds=%.2f inputHeld=%d moving=%d climbedZ=%.1f",
                totals.frames, totals.seconds, totals.heldFrames, totals.movingFrames, climbed),
            -- restarts = reentries + resets: interruptions and resets, never
            -- ordinary loop wraps.
            string.format("animation: changes=%d movementStarts=%d movementStops=%d loopWraps=%d reentries=%d"
                .. " resets=%d unclassified=%d restarts=%d groups: %s",
                totals.groupChanges, totals.movementStarts, totals.movementStops, totals.loopWraps,
                totals.reentries, totals.resets, totals.unclassified, totals.restarts,
                sortedCounts(totals.groupFrames)),
            string.format("facing: movingTurns=%d largestMovingTurn=%.3f largestMovingResidual=%.3f"
                .. " largestPreTurnError=%.3f reentryCauses: %s",
                totals.movingTurns, totals.largestMovingTurn, totals.largestMovingResidual,
                totals.largestPreTurnError, sortedCounts(totals.reentryCauses)),
            string.format("commands: stops=%d starts=%d stoppedWhileHeld=%d directionChanges=%d stopReasons: %s",
                totals.commandStops, totals.commandStarts, totals.stoppedHeldFrames, totals.directionChanges,
                sortedCounts(totals.stopReasons)),
            string.format("turning: total=%.1fdeg largest=%.1fdeg framesTurning=%d pitchSideChanges=%d",
                math.deg(totals.turned), math.deg(totals.largestTurn), totals.turnFrames, totals.pitchSideChanges),
            string.format("distance: bodyOffset=%s..%s clearanceTeleports=%d rejoinTeleports=%d arrowImpact=%s",
                number(totals.smallestBodyOffset), number(totals.largestBodyOffset), totals.clearanceTeleports,
                totals.rejoinTeleports, point(totals.anchor)),
            string.format("holds: %s", sortedCounts(totals.holds)),
            string.format("progress: alongRope=%.1f commanded=%.1f pushingWithoutProgress=%d frames %.2fs teleports=%d",
                totals.progress, totals.commandedTravel, totals.pushingFrames, totals.pushingSeconds, totals.teleports),
            string.format("stops=%d by first obstruction and planner: %s noRoute: %s obstructionFrames=%d",
                stops, stopTableText(stopTable), sortedCounts(noRouteStages), totals.obstructions),
            "context: " .. contextText(totals.context),
        }, "\n")
    end

    function trace:totalsCopy()
        local result = copy(self.totals)
        local stops, stopTable, noRouteStages = stopTotals(self)
        result.stops, result.stopTable, result.noRouteStages = stops, copy(stopTable), copy(noRouteStages)
        return result
    end

    local function facingText(facing)
        if type(facing) ~= "table" then return "" end
        return string.format(" facing=%.3f/%.3f/%.3f%s", facing.preTurnError or 0, facing.turn or 0,
            facing.residual or 0, facing.moving and "" or "/held")
    end

    local function positionText(frame)
        if type(frame.position) ~= "table" then return "" end
        local text = string.format(" xy=(%.1f,%.1f)", frame.position.x, frame.position.y)
        if type(frame.ropePoint) == "table" then
            text = text .. string.format("/(%.1f,%.1f)", frame.ropePoint.x, frame.ropePoint.y)
        end
        return text .. (frame.around and string.format(" around=%.3f", frame.around) or "")
    end

    local function scaleText(frame)
        local scales = frame.speedScale
        if type(scales) ~= "table" then return "" end
        local intent = frame.intent or 0
        local scale = intent > INTENT_DEADZONE and scales.climb or intent < -INTENT_DEADZONE and scales.slide or nil
        return scale and string.format(" scale=%.3f", scale) or ""
    end

    -- nextProgress: travel along the rope from this frame to the next recorded
    -- one. With background physics it can still come from earlier commands.
    local function line(frame)
        return string.format(
            "t=%.3f dt=%.4f held=%s cmd=%s(%.2f,%.2f) yaw=%.3f dyaw=%.3f pitch=%.3f z=%s body=%s err=%s arrow=%s/%s anim=%s@%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s",
            frame.at or 0, frame.dt or 0, frame.held and "y" or "n", frame.command,
            frame.movement or 0, frame.sideMovement or 0, frame.yaw or 0, frame.yawChange or 0,
            frame.pitch or 0, number(frame.z), number(frame.bodyOffset), number(frame.positionError),
            number(frame.arrowDistance, "%.0f"), number(frame.arrowHeight, "%.0f"),
            frame.group ~= "" and frame.group or "-",
            frame.groupTime and string.format("%.2f", frame.groupTime) or "-",
            type(frame.loopCount) == "number" and string.format(" loops=%.0f", frame.loopCount) or "",
            frame.animationEvent and (" " .. frame.animationEvent) or "",
            frame.reentryCause and ("(" .. frame.reentryCause .. ")") or "",
            frame.commandEvent and (" " .. frame.commandEvent) or "",
            frame.stopReason and (" stop=" .. frame.stopReason) or "",
            frame.risen ~= "" and (" rose=" .. frame.risen) or "",
            facingText(frame.facing),
            positionText(frame),
            scaleText(frame),
            frame.decisionText and (" decision=" .. frame.decisionText) or "",
            frame.hold and frame.stopReason == nil and (" hold=" .. frame.hold) or "",
            frame.obstruction and (" obstruction=" .. obstructionText(frame.obstruction)) or "",
            frame.progress and (" nextProgress=" .. number(frame.progress, "%.2f")) or "",
            frame.pushing and " pushing" or "")
    end

    -- The most recent count frames, or only those where something happened.
    function trace:text(count, eventsOnly)
        local lines = {}
        for index = self.count, 1, -1 do
            if #lines >= count then break end
            local slot = (self.next - 1 - (self.count - index) - 1) % MotionTrace.CAPACITY + 1
            local frame = self.frames[slot]
            if not eventsOnly or frame.event then table.insert(lines, 1, line(frame)) end
        end
        return #lines > 0 and table.concat(lines, "\n") or "Motion trace: no mounted frames recorded"
    end

    -- Every line of a capture for the log: a coverage header, the summary,
    -- then the most recent count retained frames (all of them, or events only)
    -- in order. Only CAPACITY frames are retained; the header says how many
    -- earlier frames were overwritten.
    function trace:lines(count, eventsOnly)
        local totals = self.totals
        local first = self.frames[self.count < MotionTrace.CAPACITY and 1 or self.next]
        local last = self.previousFrame
        local result = {
            string.format("Rope Arrow motion trace: retained %d of %d recorded frames, %d overwritten, t=%s..%s",
                self.count, totals.frames, totals.frames - self.count,
                number(first and first.at, "%.3f"), number(last and last.at, "%.3f")),
        }
        for summaryLine in self:summary():gmatch("[^\n]+") do result[#result + 1] = summaryLine end
        local selected = {}
        for index = self.count, 1, -1 do
            if #selected >= count then break end
            local slot = (self.next - 1 - (self.count - index) - 1) % MotionTrace.CAPACITY + 1
            local frame = self.frames[slot]
            if not eventsOnly or frame.event then table.insert(selected, 1, line(frame)) end
        end
        for _, frameLine in ipairs(selected) do result[#result + 1] = frameLine end
        result[#result + 1] = "Rope Arrow motion trace: end"
        return result
    end

    trace:reset()
    return trace
end

return MotionTrace
