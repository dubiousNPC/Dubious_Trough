---@omw-context player

-- The climbing animation presenter (F2 stage 1, #17): Rope Arrow's own rope
-- clips while the player holds a rope, decided from the controller's final
-- frame (revision 1, sections 4 to 8, as PROPOSAL revisions 2 to 5 amend
-- them; the rules are scripts/RopeArrow/shared/climbPresentation.lua). It
-- owns only its clips: it never moves the player, writes controls, detaches,
-- or cancels another owner's animation. A presentation failure suppresses the
-- presentation for that climb, and climbing goes on.
local ClimbPresentation = require("scripts.RopeArrow.shared.climbPresentation")

local ClimbAnimation = {}

local GROUPS, BONES = ClimbPresentation.GROUPS, ClimbPresentation.BONES
local MANTLE_GROUPS, MANTLE_CLIPS = ClimbPresentation.MANTLE_GROUPS, ClimbPresentation.MANTLE_CLIPS
local MANTLE_GROUP, LEDGE_HANG = ClimbPresentation.MANTLE_GROUP, ClimbPresentation.LEDGE_HANG
-- The fallback's latch: a player section that lives for the game session, so
-- a quickload does not re-arm Full body and repeat the warning (R3.2, R4.1).
local LATCH_SECTION = "RopeArrowAnimation"
local LATCH_KEY = "fullBodyFallback"
-- Set in the same section once Full body has moved the body this session
-- (B27, #48). "Player movement ignores animation" is read by character.cpp
-- (2724) and written only by the launcher (settingspage.cpp 566), so it holds
-- for the session: once it has let Full body move the body, a later stop is
-- the world, which Hybrid would not undo, and the fallback is off.
local MOVED_KEY = "fullBodyMoved"
-- The same two for first person (2026-12-28), which plays Full body too and
-- falls back on its own: its clips have no root motion, so it moves the body
-- only with "player movement ignores animation" on.
local FP_LATCH_KEY = "fullBodyFallbackFirstPerson"
local FP_MOVED_KEY = "fullBodyMovedFirstPerson"
-- No animation object for this long while attached suppresses the
-- presentation (R4.3: "wait, bounded, then suppress"). Preference.
local MODEL_WAIT = 1.0
-- The uint32 maximum number of additional loops, exactly representable in
-- Lua (revision 1, section 6).
local LOOPS = 4294967295
-- A longer interval between two samples is a gap, not an observation.
local MAXIMUM_INTERVAL = 0.25
-- Intervals the cadence's window can hold: 0.1 s at up to 640 frames a second.
local WINDOW_CAPACITY = 64
local INPUT_DEADZONE = require("scripts.RopeArrow.shared.constants").CLIMB_INPUT_DEADZONE

function ClimbAnimation.new(dependencies)
    local animation = require("openmw.animation")
    local I = require("openmw.interfaces")
    local self = require("openmw.self")
    local types = require("openmw.types")
    local reactions, bump = dependencies.reactions, dependencies.bump
    local finiteNumber = dependencies.finiteNumber
    -- The mantle clip's choice (O14: at random, as Parkourwind does); tests
    -- pass their own.
    local random = dependencies.random or math.random
    -- The attachment generation while a rope is held, else nil; notices are
    -- hints received during an attachment (R4.3).
    local attachedGeneration = dependencies.attachedGeneration
    -- Whether the view is first person (2026-12-17: the climb keeps it; the
    -- first-person clips have no root motion). Tests pass their own.
    local firstPerson = dependencies.firstPerson or function() return false end

    local priorities = {}
    for name, profile in pairs(ClimbPresentation.PROFILES) do
        local table = {}
        for bone, priority in pairs(profile) do
            table[animation.BONE_GROUP[bone]] = assert(animation.PRIORITY[priority], priority)
        end
        priorities[name] = table
    end

    local latchSection
    local function latch()
        if latchSection == nil then
            local storage = require("openmw.storage")
            latchSection = storage.playerSection(LATCH_SECTION)
            latchSection:setLifeTime(storage.LIFE_TIME.GameSession)
        end
        return latchSection
    end

    local presenter = {
        -- Armed at every script start: reloadlua keeps the animation object,
        -- so an owned clip can outlive the script that played it (revision
        -- 1, section 6). A load makes a new object, which this also covers.
        sweepPending = true,
        -- A release that found no animation object owes a cancel.
        cancelOwed = false,
        frames = 0,
        -- Advanced by every teleport: a sample across one is not travel.
        epoch = 0,
        -- Pending notices by kind ("hint" from AnimRefresh, "local" from
        -- Rope Arrow's own switch out of first person), each stamped with
        -- the attachment generation and the frame that recorded it.
        notices = {},
        -- Local switches per generation, each one reconstruction's credit.
        localCredits = { generation = nil, count = 0 },
        current = nil,
        assetsLogged = false,
        mantleAssetsLogged = false,
    }

    local function cancelOwnedGroups()
        for _, group in ipairs(ClimbPresentation.SWEPT_GROUPS) do animation.cancel(self, group) end
    end

    local function noticePending(generation, sinceFrame)
        local found = false
        for kind, notice in pairs(presenter.notices) do
            -- A notice recorded before a detach and handled after it.
            if notice.generation ~= generation then
                presenter.notices[kind] = nil
            elseif sinceFrame == nil or notice.frame >= sinceFrame then
                found = true
            end
        end
        return found
    end

    local function retireNotices()
        for kind in pairs(presenter.notices) do presenter.notices[kind] = nil end
    end

    local function recordNotice(kind)
        local generation = attachedGeneration()
        if generation == nil then return false end
        bump(kind == "local" and "animationLocalNotices" or "animationRefreshNotices")
        local notice = presenter.notices[kind]
        if notice ~= nil and notice.generation == generation then
            notice.frame = presenter.frames -- duplicates coalesce
            return true
        end
        presenter.notices[kind] = { generation = generation, frame = presenter.frames }
        return true
    end

    -- beginClimbCamera's switch to Static from first person: the model is
    -- rebuilt in the world update after it (camera.cpp:217-245, 346-368), so
    -- this is the only notice whose origin is known (R4.3, R5.4).
    function presenter.noteLocalSwitch()
        if not recordNotice("local") then return end
        local generation = attachedGeneration()
        local credits = presenter.localCredits
        if credits.generation ~= generation then credits.generation, credits.count = generation, 0 end
        credits.count = credits.count + 1
        local current = presenter.current
        if current ~= nil and current.generation == generation then current.credits = current.credits + 1 end
    end

    function presenter.noteTeleport()
        presenter.epoch = presenter.epoch + 1
    end

    -- Player-facing selection changes clear the latch (R4.1); nothing else
    -- does: not a load, a script start, or Hybrid becoming effective.
    function presenter.clearLatch()
        latch():set(LATCH_KEY, nil)
        latch():set(FP_LATCH_KEY, nil)
        presenter.fpHybrid = nil
    end

    local function firstPersonHybrid()
        if presenter.fpHybrid == nil then presenter.fpHybrid = latch():get(FP_LATCH_KEY) == true end
        return presenter.fpHybrid
    end

    local function suppress(current, reason, detail)
        current.suppressed = reason
        bump("animationSuppressions")
        if current.clip ~= nil then
            if animation.hasAnimation(self) then animation.cancel(self, current.clip) else presenter.cancelOwed = true end
            current.clip = nil
        end
        if reason == "missing" then
            if presenter.assetsLogged then return end
            presenter.assetsLogged = true
            print(string.format("Rope Arrow: the climbing animations are not loaded (no %s group): turn on OpenMW's"
                .. " \"Use Additional Animation Sources\" (Launcher > Settings > Visuals > Animations). Climbing works"
                .. " without them.", tostring(detail)))
            return
        end
        print(string.format("Rope Arrow: the climbing animation stops for this climb (%s%s).", reason,
            detail and ": " .. detail or ""))
    end

    local function startAttachment(generation)
        local selected = dependencies.selectedProfile()
        assert(ClimbPresentation.validProfile(selected), "unknown animation profile " .. tostring(selected))
        local latched = latch():get(LATCH_KEY)
        local credits = presenter.localCredits
        local current = {
            generation = generation, selected = selected,
            upClip = assert(ClimbPresentation.ASCENT_GROUPS[dependencies.selectedAscent()], "unknown ascent animation"),
            profile = ClimbPresentation.effectiveProfile(selected, latched),
            suppressed = nil, assetsChecked = false, durations = {},
            -- One reconstruction per attachment, plus one per local switch
            -- (R4.3); hints never add any.
            credits = 1 + (credits.generation == generation and credits.count or 0),
            clip = nil, rate = 0, phase = 0, phases = {},
            reconstructing = false, waitingSince = nil,
            owners = {}, verdict = nil,
            -- The previous sample, flat: its position, time, command and
            -- context (revision 1, section 4).
            previous = false, previousX = 0, previousY = 0, previousZ = 0, previousAt = 0,
            previousEpoch = 0, previousFrame = 0, previousDirection = nil, previousHeadingX = 0,
            previousHeadingY = 0, previousHeadingZ = 0, previousSpeed = 0, previousLowerOwned = false,
            previousChanged = false,
            -- The cadence's window of intervals, a ring.
            windowDuration = {}, windowProgress = {}, windowDirection = {}, windowHead = 0, windowCount = 0,
            intent = nil, episodeAt = 0, lastProgressAt = nil,
            fallback = ClimbPresentation.newFallbackWindow(),
            -- Stage 2: the mantle groups' check (nil until made, once per
            -- attachment), their lengths, whether the clip is the one-shot,
            -- and the mantle being presented.
            mantleAssets = nil, mantleDurations = {}, oneShot = false,
            ---@type {sequence: integer|nil, clip: string|nil, progress: number, clipState: string}|nil
            mantle = nil,
        }
        presenter.current = current
        bump("animationAttachments")
        return current
    end

    -- A mantle group keeps no phase: the ledge hang starts each hang from 0,
    -- and a mantle clip each mantle from its beginning (R7.5), which the
    -- cancel also needs, as play() does not restart a group still in the map.
    local function releaseClip(current)
        if current.clip == nil then return end
        if animation.hasAnimation(self) then animation.cancel(self, current.clip) else presenter.cancelOwed = true end
        if not MANTLE_GROUP[current.clip] then current.phases[current.clip] = current.phase end
        current.clip, current.oneShot = nil, false
        bump("animationCancels")
    end

    -- Every detach path (revision 1, section 8): before detach's idle guard
    -- and its camera return, so even the render-failure path, which detaches
    -- and rethrows before the frame step, releases.
    function presenter.release()
        local current = presenter.current
        presenter.current = nil
        retireNotices()
        if current ~= nil then releaseClip(current) end
    end

    -- Plays a clip at a rate from a phase, and checks that it plays: a request
    -- a handler skipped, or one that was evicted at once, is a failed
    -- acquisition, never retried (revision 1, section 6; R5.2).
    -- The profile a clip plays and is judged by (ClimbPresentation.clipProfile).
    local function clipProfileOf(current, clip)
        return ClimbPresentation.clipProfile(current.profile, clip, firstPerson(), firstPersonHybrid())
    end

    local function play(current, clip, rate, phase)
        if phase >= 1 - 1e-6 or phase < 0 then phase = 0 end -- start point 1 can stop the clip
        I.AnimationController.playBlendedAnimation(clip, { priority = priorities[clipProfileOf(current, clip)],
            blendMask = animation.BLEND_MASK.All, loops = LOOPS, forceLoop = true, autoDisable = false,
            speed = rate, startPoint = phase })
        current.clip, current.rate, current.phase = clip, rate, phase
        if not animation.isPlaying(self, clip) then
            suppress(current, "skipped", clip)
            return false
        end
        return true
    end

    local function apply(current, clip, rate)
        if current.clip ~= clip then
            local phase = current.phases[clip] or 0
            releaseClip(current)
            if play(current, clip, rate, phase) then bump("animationClipChanges") end
        elseif current.rate ~= rate then
            animation.setSpeed(self, clip, rate)
            current.rate = rate
        end
    end

    local function checkAssets(current)
        current.assetsChecked = true
        -- The first-person set has one ascent (pwropeup): Ascent 2 climbs on it there.
        if current.upClip ~= GROUPS.up and not animation.hasGroup(self, current.upClip)
            and animation.hasGroup(self, GROUPS.up) then
            print(string.format("Rope Arrow: %s is missing in this view, so climbing up plays %s.",
                current.upClip, GROUPS.up))
            current.upClip = GROUPS.up
        end
        for _, group in ipairs({ GROUPS.idle, GROUPS.down, current.upClip }) do
            if not animation.hasGroup(self, group) then
                suppress(current, "missing", group)
                return false
            end
            local start = animation.getTextKeyTime(self, group .. ": start")
            local stop = animation.getTextKeyTime(self, group .. ": stop")
            if not (finiteNumber(start) and finiteNumber(stop) and start >= 0 and stop > start) then
                suppress(current, "invalid_group", group)
                return false
            end
            current.durations[group] = stop - start
        end
        return true
    end

    -- The mantle clip's one-shot (R7.5): it stops at its stop key and, with
    -- autoDisable off, holds its last pose (animation.cpp:1375, 1405-1408). A
    -- state that exists answers getCompletion, playing or held; a missing one
    -- answers nil (animationbindings.cpp:162-167), which is the acquisition's
    -- check. A skipped request is a failed acquisition, never retried.
    local function playOneShot(current, clip, rate, progress)
        I.AnimationController.playBlendedAnimation(clip, { priority = priorities[clipProfileOf(current, clip)],
            blendMask = animation.BLEND_MASK.All, loops = 0, forceLoop = false, autoDisable = false,
            speed = rate, startPoint = progress })
        current.clip, current.rate, current.oneShot = clip, rate, true
        if animation.getCompletion(self, clip) == nil then
            suppress(current, "skipped", clip)
            return false
        end
        return true
    end

    -- The mantle groups, once per attachment, as the rope's are checked: never
    -- by playing one (R6.6, R7.8). Without them M2 is off and the rope
    -- presentation goes on, with one line.
    local function checkMantleAssets(current)
        current.mantleAssets = true
        for _, group in ipairs(MANTLE_GROUPS) do
            local start, stop
            if animation.hasGroup(self, group) then
                start = animation.getTextKeyTime(self, group .. ": start")
                stop = animation.getTextKeyTime(self, group .. ": stop")
            end
            if not (finiteNumber(start) and finiteNumber(stop) and start >= 0 and stop > start) then
                current.mantleAssets = false
                if not presenter.mantleAssetsLogged then
                    presenter.mantleAssetsLogged = true
                    print(string.format("Rope Arrow: the mantle animations are not loaded (no playable %s group), so"
                        .. " mantles use today's presentation. The climbing animations go on.", group))
                end
                return false
            end
            current.mantleDurations[group] = stop - start
        end
        return true
    end

    -- The gate (R7.8): can this attachment present M2 now? A current check,
    -- never the stored verdict: the start runs inside the movement, before
    -- this frame's update, so the first frames after a grab and a rebuild in
    -- progress answer no, and the mantle is today's. Returns true, or false
    -- and why.
    function presenter.mantleReady()
        local current = presenter.current
        local generation = attachedGeneration()
        if current == nil or generation == nil or current.generation ~= generation then
            return false, "not_presented"
        end
        if current.profile ~= "full_body" then
            return false, current.selected == "full_body" and "latched" or "profile"
        end
        if current.suppressed then return false, "suppressed" end
        if not current.assetsChecked then return false, "not_presented" end
        if noticePending(current.generation) then return false, "rebuild" end
        if not animation.hasAnimation(self) then return false, "no_animation_object" end
        if current.mantleAssets == nil then checkMantleAssets(current) end
        if not current.mantleAssets then return false, "missing" end
        return true
    end

    -- For the clip wait (O19, R10.2): the mantle clip as the last update saw
    -- it: "playing", "held" at its end, or "absent" (lost, suppressed,
    -- released, or never played: degraded M2 has none to wait for).
    function presenter.mantleClipState()
        local current = presenter.current
        if current == nil or current.suppressed or current.mantle == nil then return "absent" end
        return current.mantle.clipState
    end

    -- The intent from the inputs the controller read this frame.
    local function intentOf(frame)
        local movement = (frame.forward or 0) - (frame.backward or 0)
        if movement > INPUT_DEADZONE then return "climb" end
        if movement < -INPUT_DEADZONE then return "slide" end
        return nil
    end

    -- The command Rope Arrow wrote this frame: lastNativeTravel with nonzero
    -- controls (a turn-only frame writes zeros; revision 1, section 4).
    local function commandOf(frame)
        local travel = frame.travel
        if travel == nil or travel.heading == nil then return nil end
        local controls = self.controls
        if (controls.movement or 0) == 0 and (controls.sideMovement or 0) == 0 then return nil end
        return travel
    end

    local function addToWindow(current, duration, progress, direction)
        current.windowHead = current.windowHead % WINDOW_CAPACITY + 1
        current.windowDuration[current.windowHead] = duration
        current.windowProgress[current.windowHead] = progress
        current.windowDirection[current.windowHead] = direction
        current.windowCount = math.min(WINDOW_CAPACITY, current.windowCount + 1)
    end

    -- The smoothed speed along the commands of one direction over the last
    -- OBSERVATION_WINDOW, and whether the window holds any such interval.
    local function windowSpeed(current, direction)
        local duration, progress, observed = 0, 0, false
        local index = current.windowHead
        for _ = 1, current.windowCount do
            if duration >= ClimbPresentation.OBSERVATION_WINDOW then break end
            if current.windowDirection[index] == direction then
                observed = true
                duration = duration + current.windowDuration[index]
                progress = progress + current.windowProgress[index]
            else
                break
            end
            index = (index - 2) % WINDOW_CAPACITY + 1
        end
        if duration <= 0 then return 0, observed end
        return progress / duration, observed
    end

    -- The clip and rate for this frame (revision 1, section 5; R3.4).
    local function decide(current, intent, command, now, profile)
        if intent == nil then return GROUPS.idle, 1 end
        local clip = intent == "climb" and current.upClip or GROUPS.down
        profile = clipProfileOf(current, clip)
        if profile == "full_body" then
            -- Root motion (2026-12-17): the clip moves the body, so its rate is
            -- the commanded speed's, never the observed travel's, which it sets.
            if command ~= nil and command.direction == intent then
                current.lastProgressAt = now
                return clip, ClimbPresentation.rootMotionRate(command.expected, clip)
            end
            if current.clip ~= nil and current.clip ~= GROUPS.idle
                and now - (current.lastProgressAt or current.episodeAt) <= ClimbPresentation.SHORT_HOLD_GRACE then
                return current.clip, 0 -- a short hold freezes the phase
            end
            return GROUPS.idle, 1
        end
        local speed, observed = windowSpeed(current, intent)
        if speed > ClimbPresentation.PROGRESS_SPEED then
            current.lastProgressAt = now
            if clip == current.upClip then return clip, ClimbPresentation.ascentRate(speed, clip) end
            return clip, ClimbPresentation.descentRate(profile)
        end
        if not observed and command ~= nil and command.direction == intent
            and now - current.episodeAt <= ClimbPresentation.PROVISIONAL_TIME then
            if clip == current.upClip then
                return clip, ClimbPresentation.ascentRate(command.expected, clip)
            end
            return clip, ClimbPresentation.descentRate(profile)
        end
        if current.clip ~= nil and current.clip ~= GROUPS.idle and now - (current.lastProgressAt or current.episodeAt)
            <= ClimbPresentation.SHORT_HOLD_GRACE then
            return current.clip, 0 -- a short hold freezes the phase
        end
        return GROUPS.idle, 1
    end

    local function fallBack(current, now)
        if firstPerson() then
            -- first person alone: its clips have no root motion (see FP_LATCH_KEY)
            latch():set(FP_LATCH_KEY, true)
            presenter.fpHybrid = true
            bump("animationFallbacks")
            local clip, rate, phase = current.clip, current.rate, current.phase
            releaseClip(current)
            current.fallback.restart()
            print(string.format("Rope Arrow: first-person full-body climbing made no progress for %.2f s ('player"
                .. " movement ignores animation' is off?), so first person climbs Hybrid this session.",
                ClimbPresentation.FALLBACK_TIME))
            if clip ~= nil then play(current, clip, rate, phase) end
            current.fallbackAt = now
            return
        end
        latch():set(LATCH_KEY, current.selected)
        bump("animationFallbacks")
        local clip, rate, phase = current.clip, current.rate, current.phase
        releaseClip(current)
        current.profile = "hybrid"
        current.fallback.restart()
        print(string.format("Rope Arrow: full-body climbing made no progress for %.2f s, so the animation profile is"
            .. " Hybrid until it is changed in the menu.", ClimbPresentation.FALLBACK_TIME))
        require("openmw.ui").showMessage(ClimbPresentation.FALLBACK_MESSAGE)
        if clip ~= nil then play(current, clip, rate, phase) end
        current.fallbackAt = now
    end

    -- What this mantle frame shows (R6.2, R7.5, O16), or nil for vanilla,
    -- which is M4: Hybrid, Off, a stand without M2, and an abort or a cancel
    -- in progress. Full body only. M2 by its stage: the outward leg on the
    -- rope's idle, the approach climbing up at the planned speed's rate, the
    -- hang on the ledge hang, the finish on this mantle's clip, a one-shot. A
    -- slope finish (O16): climbing up while rising, the idle while crossing,
    -- settling and finishing, at today's speed. Returns the clip, its rate,
    -- and whether it is the one-shot.
    local function mantleClip(current, frame, mantle)
        if current.profile ~= "full_body" then return nil, 0, false end
        local state, kind, speed = frame.mantleState, frame.mantleKind, frame.mantleSpeed or 0
        local stage = kind == "m2" and frame.mantleStage
            or kind == "rope" and (state == "rising" and "approach"
                or (state == "outward" or state == "crossing" or state == "settling" or state == "finishing")
                and "outward")
            or nil
        if stage == "outward" then return GROUPS.idle, 1, false end
        if stage == "approach" then
            local up = current.upClip
            if clipProfileOf(current, up) == "full_body" then
                return up, ClimbPresentation.rootMotionRate(speed, up), false
            end
            return up, ClimbPresentation.ascentRate(speed, up), false
        end
        if stage == "hang" then return LEDGE_HANG, ClimbPresentation.LEDGE_HANG_RATE, false end
        if stage == "finish" then
            return mantle.clip, assert(frame.mantleClipRate, "an M2 finish carries its clip's rate"), true
        end
        return nil, 0, false
    end

    -- A mantle's presentation (R7.5): the stage's clip, with stage 1's health
    -- and reconstruction rules, the one-shot judged held or lost by
    -- getCompletion, its progress never wrapping. No fallback window runs: a
    -- mantle is not a climb.
    local function presentMantle(current, frame, present, now, dt)
        local mantle = current.mantle
        if mantle == nil or mantle.sequence ~= frame.mantleSequence then
            mantle = { sequence = frame.mantleSequence, clip = nil, progress = 0, clipState = "absent" }
            current.mantle = mantle
        end
        -- One variant per mantle, chosen as its finish starts (O14).
        if frame.mantleKind == "m2" and frame.mantleStage == "finish" and mantle.clip == nil then
            mantle.clip = MANTLE_CLIPS[random(#MANTLE_CLIPS)]
        end
        local clip, rate, oneShot = mantleClip(current, frame, mantle)
        if clip == nil then
            releaseClip(current)
            mantle.clipState = "absent"
            return
        end
        if not present then
            current.waitingSince = current.waitingSince or now
            if now - current.waitingSince >= MODEL_WAIT then suppress(current, "no_animation_object") end
            mantle.clipState = "absent"
            return
        end
        current.waitingSince = nil
        if not current.assetsChecked and not checkAssets(current) then return end
        if MANTLE_GROUP[clip] and current.mantleAssets == nil and not checkMantleAssets(current) then
            suppress(current, "missing_mantle", clip)
            mantle.clipState = "absent"
            return
        end

        local owners = current.owners
        for _, bone in ipairs(BONES) do owners[bone] = animation.getActiveGroup(self, animation.BONE_GROUP[bone]) end
        local playing, held, completion = false, false, nil
        if current.clip ~= nil and current.oneShot then
            completion = animation.getCompletion(self, current.clip)
            playing = completion ~= nil
            held = playing and not animation.isPlaying(self, current.clip)
        elseif current.clip ~= nil then
            playing = animation.isPlaying(self, current.clip)
        end
        -- A held clip is judged as a playing one: its last pose must show.
        local verdict, bone, group = ClimbPresentation.assess(owners, clipProfileOf(current, current.clip),
            current.clip, playing)
        current.verdict = verdict
        if verdict == "conflict" then
            suppress(current, "conflict", string.format("%s is played by %s", bone, tostring(group)))
            mantle.clipState = "absent"
            return
        end
        -- The progress, or the phase, the clip has reached by now.
        if playing and current.oneShot then
            mantle.progress = ClimbPresentation.oneShotProgress(mantle.progress, dt, current.rate,
                current.mantleDurations[current.clip])
        elseif playing then
            local cycle = current.durations[current.clip] or current.mantleDurations[current.clip]
            current.phase = (current.phase + dt * current.rate / cycle) % 1
        end
        -- The clip follows the travel (the owner's choice, 2026-10-16): during
        -- M2's finish its speed brings its completion to the share of the fast
        -- finish the body has covered, so it pauses when the body pauses at
        -- the rise's top and ends as the body arrives, at any frame rate.
        if oneShot and clip == current.clip and playing and not held and frame.mantleFinishProgress ~= nil then
            rate = ClimbPresentation.followRate(completion, frame.mantleFinishProgress, dt,
                current.mantleDurations[clip], frame.mantleClipRate)
        end

        local function acquire()
            local phase = clip == LEDGE_HANG and 0 or (current.phases[clip] or 0)
            local acquired
            if oneShot then acquired = playOneShot(current, clip, rate, mantle.progress)
            else acquired = play(current, clip, rate, phase) end
            if acquired then bump("animationClipChanges") end
            mantle.clipState = oneShot and acquired and "playing" or "absent"
        end
        if current.clip == nil then
            acquire()
            return
        end
        if verdict == "healthy" then
            retireNotices() -- health retires hints (R3.1, R5.4)
            current.reconstructing = false
            if current.clip ~= clip then
                releaseClip(current)
                acquire()
            elseif current.rate ~= rate then
                animation.setSpeed(self, clip, rate)
                current.rate = rate
            end
            if current.oneShot then mantle.clipState = held and "held" or "playing" end
            return
        end
        -- Absent with no foreign owner in sight (R4.3): a reconstruction plays
        -- it again at its progress (from 1 after its end: held at once).
        mantle.clipState = "absent"
        if current.reconstructing then
            suppress(current, "reconstruction_failed", current.clip)
            return
        end
        if current.credits > 0 and noticePending(current.generation) then
            current.credits = current.credits - 1
            retireNotices()
            current.reconstructing = true
            bump("animationReconstructions")
            local lost, lostOneShot = current.clip, current.oneShot
            current.clip = nil
            if lostOneShot then
                if playOneShot(current, lost, current.rate, mantle.progress) then
                    mantle.clipState = mantle.progress >= 1 and "held" or "playing"
                end
            else
                play(current, lost, current.rate, current.phase)
            end
            return
        end
        suppress(current, "lost", current.clip) -- an unexplained loss: degraded M2, the motion goes on
    end

    local function updatePresentation(frame)
        presenter.frames = presenter.frames + 1
        local dt, now = frame.dt, frame.now
        local current = presenter.current
        if frame.paused or not finiteNumber(dt) or dt <= 0 then
            if current ~= nil then current.previous = false end -- a pause is a gap
            return
        end
        local phase = frame.phase
        local attached = phase == "mounted" or phase == "dismount_pending" or phase == "mantling"
        -- Without a rope and with nothing owed, no engine call at all.
        if not attached and not presenter.sweepPending and not presenter.cancelOwed then
            if current ~= nil then presenter.release() end
            return
        end
        local present = animation.hasAnimation(self)
        -- Deferred until the object exists; it precedes any acquisition.
        if present and (presenter.sweepPending or presenter.cancelOwed) then
            if presenter.sweepPending then bump("animationSweeps") end
            cancelOwnedGroups()
            presenter.sweepPending, presenter.cancelOwed = false, false
            if current ~= nil then current.clip = nil end
        end
        if not attached then
            if current ~= nil then presenter.release() end
            return
        end
        if current == nil or current.generation ~= frame.generation then
            if current ~= nil then presenter.release() end
            current = startAttachment(frame.generation)
        end
        if current.profile == "off" or current.suppressed then return end
        -- The mantle's legs (R2.3, R7.5): M2's and a slope finish's clips in
        -- Full body; otherwise released, vanilla, as today (M4).
        if phase == "mantling" and frame.mantleState ~= "pending" then
            presentMantle(current, frame, present, now, dt)
            current.previous = false
            return
        end
        -- Back on the rope after a mantle (an abort, a slope finish): its
        -- clip goes before the rope's decision takes over.
        if current.clip ~= nil and MANTLE_GROUP[current.clip] then releaseClip(current) end
        current.mantle = nil
        if not present then
            current.waitingSince = current.waitingSince or now
            if now - current.waitingSince >= MODEL_WAIT then suppress(current, "no_animation_object") end
            current.previous = false
            return
        end
        current.waitingSince = nil
        -- Nothing in the frame of a switch out of first person (R3.1): the
        -- notice recorded since the last update means the rebuild is still to
        -- come, and the first-person model has none of the clips: it loads
        -- animations/xbase_anim.1st/ only (npcanimation.cpp:493-529).
        local switch = presenter.notices["local"]
        if switch ~= nil and switch.generation == current.generation and switch.frame >= presenter.frames - 1 then
            return
        end
        if not current.assetsChecked and not checkAssets(current) then return end

        -- This frame's sample, paired with the previous frame's command.
        local position = self.position
        local command = commandOf(frame)
        local intent = intentOf(frame)
        local valid = current.previous and current.previousEpoch == presenter.epoch
            and now > current.previousAt and now - current.previousAt <= MAXIMUM_INTERVAL
        local duration, path, progress = 0, 0, 0
        if valid then
            duration = now - current.previousAt
            local dx = position.x - current.previousX
            local dy = position.y - current.previousY
            local dz = position.z - current.previousZ
            path = math.sqrt(dx * dx + dy * dy + dz * dz)
            if current.previousDirection ~= nil then
                progress = dx * current.previousHeadingX + dy * current.previousHeadingY + dz * current.previousHeadingZ
            end
        end
        if intent ~= current.intent then
            current.intent, current.episodeAt, current.lastProgressAt = intent, now, nil
            current.windowCount = 0
        end
        if valid then addToWindow(current, duration, progress, current.previousDirection) end

        -- Who owns each bone, then the verdict (R5.2), on every frame the
        -- presenter should own a clip (R4.3).
        local owners = current.owners
        for _, bone in ipairs(BONES) do owners[bone] = animation.getActiveGroup(self, animation.BONE_GROUP[bone]) end
        local playing = current.clip ~= nil and animation.isPlaying(self, current.clip)
        local verdict, bone, group = ClimbPresentation.assess(owners, clipProfileOf(current, current.clip),
            current.clip, playing)
        current.verdict = verdict
        local lowerOwned = current.clip ~= nil and owners.LowerBody == current.clip

        -- The full-body fallback (R3.2, R4.1, R4.2, R5.1): eligible intervals
        -- only, with the reaction observed at both ends.
        if current.profile == "full_body" and verdict == "healthy" then
            local eligible = valid and current.previousDirection ~= nil and current.previousLowerOwned
                and lowerOwned and not current.previousChanged
                and reactions.state == "clear" and reactions.previousState == "clear"
                and reactions.at == now and reactions.previousAt == current.previousAt
                and not noticePending(current.generation, current.previousFrame)
                and types.Actor.canMove(self)
            -- per view: third person's proof says nothing about first person's clips
            local fp = firstPerson()
            local movedKey = fp and FP_MOVED_KEY or MOVED_KEY
            presenter.moved = presenter.moved or {}
            if presenter.moved[movedKey] == nil then presenter.moved[movedKey] = latch():get(movedKey) == true end
            if eligible and progress > 0 and not presenter.moved[movedKey] then
                current.movedProgress = current.movedProgress or {}
                current.movedProgress[movedKey] = (current.movedProgress[movedKey] or 0) + progress
                if current.movedProgress[movedKey] >= ClimbPresentation.FALLBACK_PROOF then
                    presenter.moved[movedKey] = true
                    latch():set(movedKey, true)
                    print("Rope Arrow: full-body climbing moves the body" .. (fp and " in first person" or "")
                        .. ", so its fallback is off until OpenMW restarts.")
                end
            end
            presenter.fullBodyMoved = presenter.moved[MOVED_KEY]
            if presenter.moved[movedKey] then
                current.fallback.restart()
            else
                local fired = current.fallback.add(eligible and duration or nil,
                    eligible and current.previousSpeed * duration or 0, path)
                if fired then fallBack(current, now) end
            end
        elseif current.profile == "full_body" then
            current.fallback.restart()
        end

        -- Record this frame's sample for the next interval.
        current.previous = true
        current.previousX, current.previousY, current.previousZ = position.x, position.y, position.z
        current.previousAt, current.previousEpoch, current.previousFrame = now, presenter.epoch, presenter.frames
        current.previousChanged = command ~= nil and current.previousDirection ~= nil
            and command.direction ~= current.previousDirection
        current.previousDirection = command and command.direction or nil
        if command ~= nil then
            current.previousHeadingX, current.previousHeadingY = command.heading.x, command.heading.y
            current.previousHeadingZ, current.previousSpeed = command.heading.z, command.expected
        end
        current.previousLowerOwned = lowerOwned

        if current.suppressed then return end
        if verdict == "conflict" then
            suppress(current, "conflict", string.format("%s is played by %s", bone, tostring(group)))
            return
        end
        -- The phase each clip has reached, for a reconstruction.
        if playing then
            local cycle = current.durations[current.clip]
            current.phase = (current.phase + dt * current.rate / cycle) % 1
        end
        local clip, rate = decide(current, intent, command, now, current.profile)
        if current.clip == nil then
            -- The first acquisition after a grab, or after the mantle's legs.
            if play(current, clip, rate, current.phases[clip] or 0) then bump("animationAcquisitions") end
            return
        end
        if verdict == "healthy" then
            retireNotices() -- health retires hints (R3.1, R5.4)
            current.reconstructing = false
            apply(current, clip, rate)
            return
        end
        -- Absent with no foreign owner in sight (R4.3).
        if current.reconstructing then
            suppress(current, "reconstruction_failed", current.clip)
            return
        end
        if current.credits > 0 and noticePending(current.generation) then
            current.credits = current.credits - 1
            retireNotices()
            current.reconstructing = true
            current.fallback.restart()
            bump("animationReconstructions")
            local lost = current.clip
            current.clip = nil
            play(current, lost, current.rate, current.phase)
            return
        end
        suppress(current, "lost", current.clip) -- an unexplained loss; no cause claimed
    end

    -- The clip a rebuild can take: present at the end of the last frame step.
    -- Cleared while the step runs, so the step's own clip changes (which run
    -- the same handler chain) are never read as a rebuild.
    presenter.watchClip = nil

    function presenter.update(frame)
        presenter.watchClip = nil
        updatePresentation(frame)
        local current = presenter.current
        if current ~= nil and not current.suppressed and current.clip ~= nil
            and animation.getCompletion(self, current.clip) ~= nil
        then
            presenter.watchClip = current.clip
        end
    end

    -- A model rebuild (a view switch, vampirism, werewolf, a race change)
    -- clears every animation state and replays the engine's own groups through
    -- I.AnimationController's playBlended handlers, inside the rebuild, before
    -- this frame's Lua (FLOW v1.3e, Hookshot's beta; animrefresh-v7 doc). A
    -- watched clip whose state is gone at that moment was taken by a rebuild:
    -- the hint is recorded then, so the next frame step finds it pending
    -- beside the loss, where AnimRefresh's timer-borne hint arrives frames
    -- after it. Each sighting earns one reconstruction. Cost: nothing unless a clip is watched; then one
    -- getCompletion per engine play. Never returns false, so the engine's
    -- own play always happens.
    function presenter.watchRebuilds()
        if presenter.rebuildWatch then return true end
        local controller = I.AnimationController
        if controller == nil or type(controller.addPlayBlendedAnimationHandler) ~= "function" then
            print("Rope Arrow: this OpenMW has no playBlended animation handlers (0.50+), so the climbing"
                .. " animation sees only Rope Arrow's own camera switches.")
            return false
        end
        presenter.rebuildWatch = true
        controller.addPlayBlendedAnimationHandler(function()
            local clip = presenter.watchClip
            if clip == nil or animation.getCompletion(self, clip) ~= nil then return end
            presenter.watchClip = nil
            if not recordNotice("hint") then return end
            bump("animationRebuildsSeen")
            -- A seen rebuild, not a guess: it earns its own reconstruction,
            -- as Rope Arrow's own camera switches do (noteLocalSwitch). The
            -- one-per-attachment credit stays the limit for unexplained loss.
            local current = presenter.current
            if current ~= nil and current.generation == attachedGeneration() then
                current.credits = current.credits + 1
            end
        end)
        return true
    end

    -- Whether this frame's climbing travel comes from a clip's root motion
    -- (Full body in a third-person view): the controller then climbs and
    -- descends only forward, facing up or down (climb_core's forwardOnly).
    function presenter.rootMotion()
        local current = presenter.current
        return current ~= nil and not current.suppressed and current.profile == "full_body" and not firstPerson()
    end

    function presenter.status()
        local current = presenter.current
        local owners = {}
        if current ~= nil then for bone, group in pairs(current.owners) do owners[bone] = group end end
        return {
            profile = current and current.profile, selected = current and current.selected,
            firstPerson = firstPerson(), rootMotion = presenter.rootMotion(),
            ascentClip = current and current.upClip,
            clip = current and current.clip, rate = current and current.rate, phase = current and current.phase,
            suppressed = current and current.suppressed, credits = current and current.credits,
            verdict = current and current.verdict, owners = owners,
            hint = presenter.notices.hint ~= nil, localSwitch = presenter.notices["local"] ~= nil,
            cancelOwed = presenter.cancelOwed,
            fallbackTime = current and current.fallback.time, fallbackPath = current and current.fallback.path,
            fallbackCommanded = current and current.fallback.commanded,
            latched = latch():get(LATCH_KEY), fullBodyMoved = latch():get(MOVED_KEY) == true,
            oneShot = current and current.oneShot, mantleAssets = current and current.mantleAssets,
            mantleClip = current and current.mantle and current.mantle.clip,
            mantleProgress = current and current.mantle and current.mantle.progress,
            mantleClipState = presenter.mantleClipState(),
        }
    end

    return presenter
end

return ClimbAnimation
