---@omw-context global
--[[
    whywalk_global.lua -- mount orchestration (01 Mounts). The rider pin is
    Core's (00 Core/scripts/WhyWalk/whywalk_pin.lua).

    THE MOUNT SCRIPT

    Registered CUSTOM, attached with addScript on mount and removed on
    dismount, so an unridden creature carries no WhyWalk code whatsoever.
]]

local I     = require('openmw.interfaces')
local types = require('openmw.types')
local util  = require('openmw.util')
local core  = require('openmw.core')

local shared = require('scripts.WhyWalk.whywalk_shared')

local TUNING = shared.TUNING

local EV = {
    REQUEST_MOUNT    = 'WhyWalk_RequestMount',
    REQUEST_DISMOUNT = 'WhyWalk_RequestDismount',
    CONTROL          = 'WhyWalk_Control',
    MOUNTED          = 'WhyWalk_Mounted',
    DISMOUNTED       = 'WhyWalk_Dismounted',
    MOUNT_REFUSED    = 'WhyWalk_MountRefused',
    PLAYER_SEATED    = 'WhyWalk_PlayerSeated',
    DISMOUNT_START   = 'WhyWalk_DismountStart',
}

local DEBUG = false

-- ---------------------------------------------------------------------------
-- SESSION
-- ---------------------------------------------------------------------------

local session = nil

-- ACTIVATION (2026-12-11). A press WhyWalk takes is not also an ordinary
-- activation of the creature (a companion's inventory, a script's dialogue):
-- the mount itself while ridden, and a creature the player has just claimed
-- with the mount chord or the Ride hotkey (WhyWalk_ClaimActivation, sent by
-- the player script at the press; the claim lasts half a second).
local activationClaims = {}
if I.Activation then I.Activation.addHandlerForType(types.Creature, function(obj, actor)
    if session and session.mount == obj and session.player == actor then return false end
    local t = activationClaims[obj.id]
    if t then
        activationClaims[obj.id] = nil
        if core.getSimulationTime() <= t then return false end
    end
end) end
local function onClaimActivation(data)
    if data and data.obj then activationClaims[data.obj.id] = core.getSimulationTime() + 0.5 end
end

local MOUNT_PIN = {}

local function newSession(player, mount, mountType, freeRide)
    return {
        player    = player,
        mount     = mount,
        mountType = mountType,
        profile   = shared.profileFor(mountType),
        freeRide  = freeRide == true,
        riderYawApplied = nil,

        allowInteriors = false,
        lastCell = nil,

    }
end

-- ---------------------------------------------------------------------------
-- THE RIDER PIN IS CORE'S (2026-11-24)
-- ---------------------------------------------------------------------------
-- 00 Core/scripts/WhyWalk/whywalk_pin.lua: the MWScript bridge, the teleport
-- fallback and the WhyWalkRiderPin interface. A ride holds it as MOUNT_PIN.
local function pin() return I.WhyWalkRiderPin end

local function placeRider(player, pos, yawDelta)
    local p = pin()
    if p then
        if p.place(MOUNT_PIN, player, pos, yawDelta) then return end
        return   -- another owner holds the player (a voyage): leave them be
    end
    -- No Core loaded: the plain teleport, as Core's own fallback does.
    if yawDelta and math.abs(yawDelta) > 1e-4 then
        player:teleport(player.cell or '', pos, util.transform.rotateZ(player.rotation:getYaw() + yawDelta))
    else
        player:teleport(player.cell or '', pos)
    end
end

local function releaseRider()
    local p = pin()
    if p then p.release(MOUNT_PIN) end
end

-- Shortest signed arc from a to b, so a heading crossing north hands over
-- a small delta rather than nearly a full turn.
local TWO_PI = math.pi * 2
local function yawDeltaBetween(a, b)
    local d = (b - a) % TWO_PI
    if d > math.pi then d = d - TWO_PI end
    return d
end

-- ---------------------------------------------------------------------------
-- GEOMETRY
-- ---------------------------------------------------------------------------

local function saddlePosition(mountPos, yaw, saddle)
    local sinY, cosY = math.sin(yaw), math.cos(yaw)
    -- forward is +Y in mount-local space, right is +X
    return mountPos + util.vector3(
        sinY * saddle.forward + cosY * saddle.right,
        cosY * saddle.forward - sinY * saddle.right,
        saddle.up)
end


-- ---------------------------------------------------------------------------
-- MOUNT / DISMOUNT
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------------------
-- INTERIOR GATE
-- ---------------------------------------------------------------------------
local function interiorAllowed(mount, allow)
    if allow then return true end
    local cell = mount and mount.cell
    if not cell then return true end
    return cell.isExterior ~= false
end

-- ---------------------------------------------------------------------------
-- MOUNT SCRIPT
-- ---------------------------------------------------------------------------
local MOUNT_SCRIPT = 'scripts/WhyWalk/whywalk_mount.lua'

local EV_MOUNT = {
    START   = 'WhyWalk_MountStart',
    STOP    = 'WhyWalk_MountStop',
    CONTROL = 'WhyWalk_MountControl',
}

local pendingStart = nil

-- Mount scripts told to stop, waiting to be removed. An event to a local
-- script is delivered on a LATER frame, and a script removed in the meantime
-- never gets it: removed in the same call, as it was, WhyWalk_MountStop was
-- never received, so the creature's AI was never switched back on. Every
-- creature ever ridden stood still for good after the dismount (a wolf no
-- longer fought, a tamed creature no longer followed), with its last
-- controls still set. Measured 2026-11-24: 0 of 1 stops received.
local REMOVE_AFTER_FRAMES = 3
local pendingRemoval = {}   -- mount id -> { mount, frames }

local function attachMountScript(mount, freeRide, player, profile, flies)
    if freeRide then return end
    if not mount or not mount:isValid() then return end
    -- ridden again before the old script went: keep it
    pendingRemoval[mount.id] = nil
    if not mount:hasScript(MOUNT_SCRIPT) then
        mount:addScript(MOUNT_SCRIPT)
    end
    pendingStart = {
        mount    = mount,
        player   = player,
        turnRate = profile.turnRate,
        flies    = flies == true,
    }
end

local function detachMountScript(mount, stop)
    pendingStart = nil
    if not mount or not mount:isValid() then return end
    if not mount:hasScript(MOUNT_SCRIPT) then return end
    mount:sendEvent(EV_MOUNT.STOP, stop or {})
    pendingRemoval[mount.id] = { mount = mount, frames = REMOVE_AFTER_FRAMES }
end

local function removeStoppedMountScripts()
    for id, p in pairs(pendingRemoval) do
        p.frames = p.frames - 1
        if p.frames <= 0 then
            pendingRemoval[id] = nil
            if p.mount:isValid() and p.mount:hasScript(MOUNT_SCRIPT) then
                p.mount:removeScript(MOUNT_SCRIPT)
            end
        end
    end
end

local function landingPoint(s)
    local yaw   = s.mount.rotation:getYaw()
    local right = util.vector3(math.cos(yaw), -math.sin(yaw), 0)
    return s.mount.position + right * TUNING.dismountClearance
end

local function doDismount(reason, landing)
    if not session then return end
    local s = session

    releaseRider()

    if s.player and s.player:isValid() and s.mount and s.mount:isValid() then
        local off = landing or landingPoint(s)
        s.player:teleport(s.player.cell or '', off, { onGround = true })
    end

    -- A mount downed by Best Friends Forever keeps its AI off: BFF switched it
    -- off for the downed state and switches it on at the revive.
    detachMountScript(s.mount, { keepAIOff = reason == 'downed' })

    if s.player and s.player:isValid() then
        s.player:sendEvent(EV.DISMOUNTED, { reason = reason })
    end

    if DEBUG then print("[WhyWalk] dismount: " .. tostring(reason)) end
    session = nil
end

-- THROWN (2026-12-12). A hit on the mount (whywalk_mount's I.Combat on-hit
-- handler sends WhyWalk_MountHit) may throw the rider. The chance, per hit:
--
--   load  = rider's encumbrance / the mount's capacity, capped at 1.5, /1.5
--   level = creature level / player level, capped at 2, /2
--   p = 0.10 + 0.35 load + 0.30 level - 0.15 Acrobatics/100 - 0.10 Luck/100
--   p = p x THROW_CHANCE x tamed factor, held to 0 .. 0.95
--
-- Load and level weigh most: an overloaded mount, or one stronger than you,
-- throws you most readily; Acrobatics and Luck keep you on. The tamed factor
-- comes from the player script (Lua Beast Tamer's level for the creature:
-- 1 untamed, falling to 0, never thrown, at WELL_TAMED_LEVEL). A mount that
-- goes down (Best Friends Forever's Immortality: BestFriendsForever_followerDown)
-- always throws. The rider lands beside the mount on the side away from the
-- attacker, and the player script plays the fall (FLOW's Stumble, or the
-- vanilla knockdown).
local THROW_W = { base = 0.10, load = 0.35, level = 0.30, acrobatics = 0.15, luck = 0.10 }
local function clamp(v, a, b) return math.max(a, math.min(b, v)) end

local function throwChance(s)
    local T = s.throw
    if not T or T.mode == 'throw_off' or (T.tamed and T.mode == 'throw_untamed') then return 0, nil end
    local p, m = s.player, s.mount
    local function try(f, d) local ok, v = pcall(f); return (ok and type(v) == 'number') and v or d end
    local enc = try(function() return types.Actor.getEncumbrance(p) end, 0)
    local cap = try(function() return types.Actor.getCapacity(m) end, 0)
    if cap <= 0 then cap = try(function() return types.Actor.stats.attributes.strength(m).modified * 5 end, 250) end
    local plvl = math.max(1, try(function() return types.Actor.stats.level(p).current end, 1))
    local mlvl = math.max(1, try(function() return types.Actor.stats.level(m).current end, 1))
    local acro = try(function() return types.NPC.stats.skills.acrobatics(p).modified end, 0)
    local luck = try(function() return types.Actor.stats.attributes.luck(p).modified end, 0)
    local parts = {
        load  = clamp(enc / math.max(1, cap), 0, 1.5) / 1.5,
        level = clamp(mlvl / plvl, 0, 2) / 2,
        acrobatics = clamp(acro / 100, 0, 1),
        luck  = clamp(luck / 100, 0, 1),
    }
    local raw = THROW_W.base + THROW_W.load * parts.load + THROW_W.level * parts.level
        - THROW_W.acrobatics * parts.acrobatics - THROW_W.luck * parts.luck
    local chance = clamp(raw * (tonumber(T.mult) or 1) * (tonumber(T.tamedFactor) or 1), 0, 0.95)
    parts.raw, parts.enc, parts.cap, parts.plvl, parts.mlvl = raw, enc, cap, plvl, mlvl
    return chance, parts
end

local function throwRider(s, attacker, impact, downed)
    if not (s and s.player:isValid() and s.mount:isValid()) then return end
    if s.transition then return end           -- already climbing on or off
    local yaw   = s.mount.rotation:getYaw()
    local right = util.vector3(math.cos(yaw), -math.sin(yaw), 0)
    local side  = 1
    if attacker and attacker:isValid() then
        local toA = attacker.position - s.mount.position
        side = (toA.x * right.x + toA.y * right.y) > 0 and -1 or 1
    end
    local away = right * side
    local landing = s.mount.position + away * (TUNING.dismountClearance * 1.4)
    local player, mount = s.player, s.mount
    doDismount(downed and 'downed' or 'thrown', landing)
    player:sendEvent('WhyWalk_Thrown', {
        mount = mount, attacker = attacker, impact = impact or 0.5, downed = downed == true,
        bearing = math.atan2(away.x, away.y),
    })
end

local function onMountHit(data)
    local s = session
    if not (s and data and data.mount == s.mount) or s.transition then return end
    local chance, parts = throwChance(s)
    local roll = math.random()
    if DEBUG or (s.throw and s.throw.debug) then
        print(string.format("[WhyWalk] mount hit (%.1f): chance %.2f roll %.2f", tonumber(data.damage) or 0, chance, roll))
    end
    s.player:sendEvent('WhyWalk_ThrowRoll', { chance = chance, roll = roll, parts = parts })
    if roll < chance then
        local hp = 1
        pcall(function() hp = types.Actor.stats.dynamic.health(s.mount).base end)
        throwRider(s, data.attacker, clamp((tonumber(data.damage) or 0) / math.max(1, hp * 0.2), 0.2, 1), false)
    end
end

local function onFollowerDown(data)
    local s = session
    if s and data and data.follower == s.mount then throwRider(s, nil, 1, true) end
end

-- Players Take a Seat currently holds (seated, lying or still getting up),
-- reported by the player script from Take a Seat's own events. Not saved: the
-- player script re-reports after every load.
local seatedPlayers = {}

local function onPlayerSeated(data)
    if not (data and data.player) then return end
    seatedPlayers[data.player.id] = data.seated == true or nil
end

local function onRequestMount(data)
    if session then return end
    local player, mount = data and data.player, data and data.mount
    if not player or not player:isValid() then return end
    if not mount or not mount:isValid() then return end
    if not types.Creature.objectIsInstance(mount) then return end
    if seatedPlayers[player.id] then
        player:sendEvent(EV.MOUNT_REFUSED, { reason = 'seated' })
        return
    end

    -- Barred BEFORE blacklisted: isBlacklisted() is also true for every
    -- compiled `ride = false` creature, and checked first it returned in
    -- silence, so no caller ever got WhyWalk_MountRefused (measured
    -- 2026-11-12: dremora, skeleton, golden saint, 0 of 3 events).
    local record = types.Creature.objectIsInstance(mount)
        and types.Creature.record(mount) or nil
    local barred, why = shared.barredFromRiding(mount.recordId, record)
    if barred and data.whitelisted ~= true then
        player:sendEvent(EV.MOUNT_REFUSED, { reason = 'notamount', detail = why })
        if DEBUG then
            print(string.format("[WhyWalk] %s refused as a mount: %s",
                                tostring(mount.recordId), tostring(why)))
        end
        return
    end
    if shared.isBlacklisted(mount.recordId) and data.whitelisted ~= true then
        player:sendEvent(EV.MOUNT_REFUSED, { reason = 'blacklisted' })
        return
    end

    -- "Free ride" off: an aggressive creature will not carry you -- one that
    -- would attack at this distance by Morrowind's own Fight test
    -- (whywalk_shared.isAggressive). Whitelisted creatures are exempt.
    -- Tamed creatures are exempt too (Lua Beast Tamer, I.Tamer.isTamed, read
    -- by the player script): taming is the explicit answer to "will it carry
    -- me", and outlives a Fight raised by a spell or another mod.
    if data.allowAggressive == false and data.tamedOnly == true
       and data.tamed ~= true and data.whitelisted ~= true then
        player:sendEvent(EV.MOUNT_REFUSED, { reason = 'untamed' })
        return
    end
    if data.allowAggressive == false and data.whitelisted ~= true and data.tamed ~= true then
        local ok, fight = pcall(function() return types.Actor.stats.ai.fight(mount).modified end)
        local base = tonumber(core.getGMST('iFightDistanceBase'))
        local mult = tonumber(core.getGMST('fFightDistanceMultiplier'))
        local dist = (mount.position - player.position):length()
        if ok and shared.isAggressive(fight, dist, base, mult) then
            player:sendEvent(EV.MOUNT_REFUSED, { reason = 'aggressive', fight = fight })
            return
        end
    end

    local mountType = data.mountType or shared.getMountType(mount.recordId)
    local freeRide  = data.freeRide == true or mountType == nil
    if freeRide and not TUNING.freeRideEnabled then return end
    -- EVERY creature is steered now (2026-11-15), not only the typed ones: a
    -- wolf or a bear ridden "free" kept its own AI and ignored W, AutoMove
    -- and Run. An unknown creature still needs freeRideEnabled to be ridden
    -- at all; once on, it takes the controller with the default profile.
    -- Fliers included (altitude on Sneak / Run, p37z-style), so a cliff racer
    -- no longer flies off on its own with the rider aboard.
    local flies = record and record.canFly == true
    freeRide = false

    if not interiorAllowed(mount, data.allowInteriors) then
        player:sendEvent(EV.MOUNT_REFUSED, { reason = 'interior' })
        return
    end

    session = newSession(player, mount, mountType, freeRide)

    local saddle, source = shared.chooseSaddle(mount.recordId, mountType, data.measuredUp,
        shared.saddleFromProfile(mount.recordId),
        -- the box only when nothing was measured: reading it logged a "no mount
        -- profile" line on every mount even though the measurement won
        (not mountType and data.measuredUp == nil) and shared.saddleFromBoundingBox(mount) or nil,
        data.measuredForward, data.fit)
    session.profile.saddle = saddle
    session.saddleSource = source
    session.baseBack = (source == 'measured') and data.measuredUp or nil

    session.category, session.animSet, session.flies = data.category, data.animSet, flies
    session.throw = data.throw
    attachMountScript(mount, freeRide, player, session.profile, flies)

    -- Climb on: the player is carried from where they stand to the saddle
    -- over the transition clip (MOUNT TRANSITIONS in whywalk_shared).
    local transition = nil
    if shared.MOUNT_TRANSITION.enabled and data.transition ~= false then
        local target = saddlePosition(mount.position, mount.rotation:getYaw(), saddle)
        local dx, dy = target.x - player.position.x, target.y - player.position.y
        local group, duration = shared.mountTransition(target.z - player.position.z,
            math.sqrt(dx * dx + dy * dy))
        session.transition = {
            kind = 'mount', t = 0, duration = duration,
            from = player.position, yaw = player.rotation:getYaw(),
        }
        session.riderYawApplied = player.rotation:getYaw()
        transition = { group = group, duration = duration }
    end

    player:sendEvent(EV.MOUNTED, {
        mount = mount, mountType = mountType, freeRide = freeRide,
        saddleUp = saddle.up, saddleSource = source, transition = transition,
        saddleForward = saddle.forward, category = data.category, animSet = data.animSet, flies = flies,
    })

    if DEBUG then
        print(string.format("[WhyWalk] mounted %s type=%s freeRide=%s",
            tostring(mount.recordId), tostring(mountType), tostring(freeRide)))
    end
end

-- Climb off: carried from the saddle to the ground beside the mount over the
-- dismount clip, then put down exactly where an instant dismount puts you.
local function onRequestDismount(data)
    local s = session
    if not s then return end
    if s.transition and s.transition.kind == 'dismount' then return end
    local T = shared.MOUNT_TRANSITION
    if not (T.enabled and data and data.animated ~= false)
       or not (s.player:isValid() and s.mount:isValid()) then
        return doDismount('player request')
    end
    detachMountScript(s.mount)          -- the mount stops where it is
    local landing = landingPoint(s)
    s.transition = {
        kind = 'dismount', t = 0, duration = T.dismount.duration,
        from = s.player.position, to = landing,
    }
    s.player:sendEvent(EV.DISMOUNT_START, { group = T.dismount.group, duration = T.dismount.duration })
end


-- The player script's running average of the back's height under the rider
-- (above the creature's origin) while riding. The seat follows the change
-- from the height measured when mounting, easing at SEAT_EASE units/second so
-- a correction is never a jump, and capped so an odd ray cannot throw the
-- rider off.
local SEAT_EASE = 40
local SEAT_CORRECTION_MAX = 40
local function onSeatBack(data)
    local s = session
    if not s or s.transition or not s.baseBack or not (data and type(data.back) == 'number') then return end
    if data.player and data.player ~= s.player then return end
    s.seatTarget = math.max(-SEAT_CORRECTION_MAX, math.min(SEAT_CORRECTION_MAX, data.back - s.baseBack))
end

-- The mount was asked to walk and did not (whywalk_mount.checkStall): the
-- seat moves back STALL_STEP, up to STALL_MAX in all. Logged once per ride.
local STALL_STEP, STALL_MAX = 8, 32
local function onMountStalled(data)
    local s = session
    if not s or s.transition or not (data and data.mount == s.mount) then return end
    s.stallShift = s.stallShift or 0
    if s.stallShift >= STALL_MAX then return end
    s.stallShift = s.stallShift + STALL_STEP
    s.profile.saddle = { forward = s.profile.saddle.forward - STALL_STEP, right = s.profile.saddle.right, up = s.profile.saddle.up }
    if s.stallShift == STALL_STEP then
        print(string.format("[WhyWalk] '%s' could not walk with the rider where they sat; moving the seat back (%d so far)",
            tostring(s.mount.recordId), s.stallShift))
    end
end

local function onControl(data)
    if not session then return end
    if data.player and data.player ~= session.player then return end
    local s = session

    if s.freeRide then return end
    if not s.mount:isValid() then return end

    s.mount:sendEvent(EV_MOUNT.CONTROL, {
        throttle = data.throttle,
        steer    = data.steer,
        gallop   = data.gallop,
        jump     = data.jump,
        climb    = data.climb,
        steering = data.steering,
    })
end

-- ---------------------------------------------------------------------------
-- THE PER-FRAME HANDLER
-- ---------------------------------------------------------------------------

-- The pin's MWScript globals are cleared after a load by Core's whywalk_pin.

local function onUpdate(dt)
    if next(pendingRemoval) then removeStoppedMountScripts() end
    -- Single early-out. Everything below is ride-only.
    if not session then return end

    local s = session

    if not s.mount:isValid() or not s.player:isValid() then
        doDismount('mount or player went invalid')
        return
    end

    local health = types.Actor.stats.dynamic.health(s.mount)
    if health.current <= 0 then
        doDismount('mount died')
        return
    end

    if core.isWorldPaused() or dt <= 0 then return end

    -- The controller starts BEFORE the climb, not after it: until START the
    -- creature runs its own AI, and a cliff racer flew off (3112 u/s on the
    -- arc) and a netch wandered while the rider was still climbing on.
    if pendingStart then
        local st = pendingStart
        pendingStart = nil
        if st.mount:isValid() and st.mount:hasScript(MOUNT_SCRIPT) then
            st.mount:sendEvent(EV_MOUNT.START, {
                player   = st.player,
                turnRate = st.turnRate,
                flies    = st.flies,
            })
        end
    end

    -- TRANSITIONS: the rider is on an arc, not on the saddle.
    local tr = s.transition
    if tr then
        tr.t = tr.t + dt
        local k = math.min(1, tr.t / tr.duration)
        local mountYaw = s.mount.rotation:getYaw()
        local pos
        if tr.kind == 'mount' then
            local target = saddlePosition(s.mount.position, mountYaw, s.profile.saddle)
            pos = shared.mountArc(tr.from, target, k, shared.MOUNT_TRANSITION.arcClearance)
            -- turn toward the mount's heading over the climb
            local want = s.riderYawApplied + yawDeltaBetween(s.riderYawApplied, mountYaw)
                * math.min(1, dt / math.max(dt, tr.duration - tr.t + dt))
            local d = yawDeltaBetween(s.riderYawApplied, want)
            s.riderYawApplied = want
            placeRider(s.player, util.vector3(pos.x, pos.y, pos.z), d)
            if k >= 1 then s.transition = nil end
            return
        else
            -- mirrored arc: across first, down last
            pos = shared.mountArc(tr.to, tr.from, 1 - k, shared.MOUNT_TRANSITION.arcClearance)
            placeRider(s.player, util.vector3(pos.x, pos.y, pos.z), 0)
            if k >= 1 then doDismount('player request', tr.to) end
            return
        end
    end


    if s.mount.cell ~= s.lastCell then
        s.lastCell = s.mount.cell
        if not interiorAllowed(s.mount, s.allowInteriors) then
            doDismount('entered an interior with interior riding off')
            return
        end
    end

    local mountPos = s.mount.position
    local mountYaw = s.mount.rotation:getYaw()

    if s.seatTarget then
        local cur = s.seatOffset or 0
        local d = s.seatTarget - cur
        local step = SEAT_EASE * dt
        s.seatOffset = cur + math.max(-step, math.min(step, d))
    end
    local riderPos = saddlePosition(mountPos, mountYaw, s.profile.saddle)
    if s.seatOffset then riderPos = riderPos + util.vector3(0, 0, s.seatOffset) end

    local drift = (s.player.position - riderPos):length()
    if drift > TUNING.maxRiderDrift then
        s.player:teleport(s.player.cell or '', riderPos,
                          util.transform.rotateZ(mountYaw))
        s.riderYawApplied = mountYaw
        return
    end

    local d = s.riderYawApplied and yawDeltaBetween(s.riderYawApplied, mountYaw) or 0
    s.riderYawApplied = mountYaw
    placeRider(s.player, riderPos, d)
end

-- ---------------------------------------------------------------------------
-- SAVE / LOAD
-- ---------------------------------------------------------------------------

local function onSave()
    if not session then return { riding = false } end
    return {
        riding    = true,
        player    = session.player,
        mount     = session.mount,
        mountType = session.mountType,
        freeRide  = session.freeRide,
        allowInteriors = session.allowInteriors,
        saddle    = session.profile.saddle,
        baseBack  = session.baseBack,
        seatOffset = session.seatOffset,
        animSet   = session.animSet,
        category  = session.category,
        flies     = session.flies,
    }
end

local function onLoad(data)
    session = nil
    pendingStart = nil
    pendingRemoval = {}
    local saved   = data and data.mount
    local resuming = (data and data.riding)
                     and data.player and data.player:isValid()
                     and saved and saved:isValid()

    if not resuming then
        if saved and saved:isValid() then detachMountScript(saved) end
        return
    end

    session = newSession(data.player, data.mount, data.mountType, data.freeRide)
    session.allowInteriors = data.allowInteriors == true
    session.lastCell = data.mount.cell
    -- the saddle that was fitted, not the type's default (it was lost on load)
    if type(data.saddle) == 'table' and data.saddle.up then session.profile.saddle = data.saddle end
    session.baseBack = type(data.baseBack) == 'number' and data.baseBack or nil
    session.seatOffset = type(data.seatOffset) == 'number' and data.seatOffset or nil
    session.animSet, session.category, session.flies = data.animSet, data.category, data.flies

    attachMountScript(data.mount, data.freeRide, data.player, session.profile, data.flies)

    data.player:sendEvent(EV.MOUNTED, {
        mount = data.mount, mountType = data.mountType, freeRide = data.freeRide,
        animSet = data.animSet, category = data.category, flies = data.flies,
    })
end

return {
    eventHandlers = {
        [EV.REQUEST_MOUNT]    = onRequestMount,
        [EV.REQUEST_DISMOUNT] = onRequestDismount,
        [EV.CONTROL]          = onControl,
        WhyWalk_SeatBack      = onSeatBack,
        WhyWalk_MountStalled  = onMountStalled,
        [EV.PLAYER_SEATED]    = onPlayerSeated,
        WhyWalk_ClaimActivation = onClaimActivation,
        WhyWalk_MountHit = onMountHit,
        BestFriendsForever_followerDown = onFollowerDown,
    },
    engineHandlers = {
        onUpdate = onUpdate,
        onSave   = onSave,
        onLoad   = onLoad,
    },
}
