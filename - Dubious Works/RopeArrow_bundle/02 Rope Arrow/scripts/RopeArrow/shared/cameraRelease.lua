---@omw-context none
local errors = require("scripts.RopeArrow.shared.errors").new()

-- A native camera must not take ownership until actor look angles agree with
-- the independent Static view. All engine access is supplied by PLAYER.
local constants = require("scripts.RopeArrow.shared.constants")
local Release = {}
Release.__index = Release

local function finite(v)
    return type(v) == "number" and v == v and math.abs(v) < math.huge
end

local function angle(v)
    return (v + math.pi) % (2 * math.pi) - math.pi
end

local function point(v)
    if type(v) ~= "table" and type(v) ~= "userdata" then return nil end
    if v and finite(v.x) and finite(v.y) and finite(v.z) then
        return { x = v.x, y = v.y, z = v.z }
    end
end

local function call(fn, ...)
    if type(fn) ~= "function" then return false end
    return errors:attempt("cameraRelease.call", fn, ...)
end

function Release.new(camera, controls, callbacks)
    return setmetatable({ camera = camera, controls = controls, callbacks = callbacks,
        pending = nil, lastReason = nil }, Release)
end

function Release:failure()
    self.callbacks.bump("cameraProxyRestoreFailures")
end

function Release:cancelRotation()
    -- Do not touch native walking/jump input after movement ownership ends.
    return errors:attempt("cameraRelease.Release:cancelRotation", function()
        self.controls.yawChange = 0
        self.controls.pitchChange = 0
    end)
end

function Release:finish(reason, fallback)
    local p = self.pending
    if not p then return true end
    self.lastReason = reason
    local camera = self.camera
    if p.phase == "aligning" then self:cancelRotation() end
    p.phase = "restoring"
    p.retryElapsed = 0
    local modeOK, mode = call(camera.getMode)
    if p.modePending and not p.forceMode and modeOK and mode ~= camera.MODE.Static then
        -- Another camera owner or an external teleport has already taken over.
        -- Do not repeatedly force our old mode over that owner's decision.
        p.modePending = false
    end
    if p.modePending then
        local switched = call(camera.setMode, p.mode, true)
        local checked, actual = call(camera.getMode)
        if switched and checked and actual == p.mode then
            p.modePending = false
            if fallback then
                -- Emergency cleanup may run in a frame whose Static angles
                -- are still locked. Match the actual actor, never the old orbit.
                local yaw, pitch = self.callbacks.angles()
                if finite(yaw) and finite(pitch) then
                    if not call(camera.setYaw, yaw) then self:failure() end
                    if not call(camera.setPitch, pitch) then self:failure() end
                end
            end
            -- No angle setter follows normal completion: in ThirdPerson it
            -- would recreate deferred rotation against a not-yet-moved actor.
            if not call(camera.instantTransition) then self:failure() end
        else self:failure() end
    end
    for _,entry in ipairs({ {"modeControlDisabled", "enableModeControl"},
        {"zoomDisabled", "enableZoom"} }) do
        if p[entry[1]] then
            if self.callbacks.enable(entry[2]) then p[entry[1]] = false
            else self:failure() end
        end
    end
    if not p.modePending and not p.modeControlDisabled and not p.zoomDisabled then
        self.pending = nil
        self.callbacks.bump("cameraReleaseCompletions")
        return true
    end
    return false
end

function Release:abort(reason)
    if not self.pending then return end
    self.callbacks.bump("cameraReleaseAborts")
    self:finish(reason or "interrupted", true)
end

function Release:begin(proxy, preserveView, reason)
    if self.pending then self:abort("replaced") end
    if self.pending then return false end
    local camera = self.camera
    local validMode = proxy.initialMode ~= nil and
        (proxy.initialMode == camera.MODE.FirstPerson or proxy.initialMode == camera.MODE.ThirdPerson)
    if not proxy.active and not proxy.modeControlDisabled and not proxy.zoomDisabled then return false end
    local position = self.callbacks.position()
    local ok, viewPosition = call(camera.getPosition)
    local p = { mode = proxy.initialMode, modePending = proxy.active and validMode,
        modeControlDisabled = proxy.modeControlDisabled, zoomDisabled = proxy.zoomDisabled,
        yaw = proxy.viewYaw, pitch = proxy.viewPitch, elapsed = 0, retryElapsed = 0,
        phase = "aligning", space = self.callbacks.space(), reason = reason,
        focusOffset = point(proxy.focusOffset), playerPosition = point(position),
        cameraPosition = ok and point(viewPosition) or nil }
    self.pending = p
    self.callbacks.bump("cameraReleaseStarts")
    local modeOK, mode = call(camera.getMode)
    if not preserveView or not p.modePending or not modeOK or mode ~= camera.MODE.Static
        or not finite(p.yaw) or not finite(p.pitch) or not p.playerPosition
        or not p.cameraPosition or not p.focusOffset or not self.callbacks.valid()
    then
        self:abort(reason or "invalid_context")
        return true
    end
    p.yaw = angle(p.yaw)
    p.pitch = math.max(-math.pi/2 + 1e-6, math.min(math.pi/2 - 1e-6, p.pitch))
    self:update(0)
    return true
end

function Release:followPlayer()
    local p = self.pending
    local position = self.callbacks.position()
    if not position then return false end
    local offset = { x = p.cameraPosition.x - p.playerPosition.x,
        y = p.cameraPosition.y - p.playerPosition.y, z = p.cameraPosition.z - p.playerPosition.z }
    local from = { x = position.x + p.focusOffset.x, y = position.y + p.focusOffset.y,
        z = position.z + p.focusOffset.z }
    local target = { x = position.x + offset.x, y = position.y + offset.y, z = position.z + offset.z }
    -- The short alignment wait follows actual falling/native movement and
    -- rechecks camera clearance; it never follows the detached rope target.
    local ok, checked = errors:attempt("cameraRelease.Release:followPlayer", self.callbacks.cameraPosition, from, target)
    return ok and checked ~= nil and call(self.camera.setStaticPosition, self.callbacks.vector(checked))
end

function Release:update(dt)
    local p = self.pending
    if not p then return end
    if not finite(dt) or dt < 0 then return end
    if p.phase == "restoring" then
        p.retryElapsed = p.retryElapsed + dt
        if p.retryElapsed >= constants.CLIMB_CAMERA_RELEASE_RETRY then self:finish(self.lastReason, true) end
        return
    end
    local modeOK, mode = call(self.camera.getMode)
    if not modeOK or mode ~= self.camera.MODE.Static or not self.callbacks.valid()
        or p.space ~= self.callbacks.space() then
        self:abort("context_changed")
        return
    end
    p.elapsed = p.elapsed + dt
    local yaw, pitch = self.callbacks.angles()
    if not finite(yaw) or not finite(pitch) then self:abort("invalid_actor_angles");return end
    local yawError, pitchError = angle(p.yaw-yaw), p.pitch-pitch
    if math.abs(yawError) <= constants.CLIMB_CAMERA_RELEASE_TOLERANCE
        and math.abs(pitchError) <= constants.CLIMB_CAMERA_RELEASE_TOLERANCE then
        self:finish("view_aligned", false)
        return
    end
    if p.elapsed >= constants.CLIMB_CAMERA_RELEASE_TIMEOUT then
        self.callbacks.bump("cameraReleaseTimeouts")
        self:abort("alignment_timeout")
        return
    end
    if not self:followPlayer() then self:abort("camera_clearance_failed");return end
    local queued = errors:attempt("cameraRelease.Release:update", function()
        self.controls.yawChange = yawError
        self.controls.pitchChange = pitchError
    end)
    if not queued then self:abort("rotation_failed") end
end

function Release:restore(mode, controls)
    if self.pending then self:abort("load");return end
    local valid = mode ~= nil and
        (mode == self.camera.MODE.FirstPerson or mode == self.camera.MODE.ThirdPerson)
    if not valid and not controls then return end
    self.pending = { mode = mode, modePending = valid, forceMode = true, phase = "aligning", elapsed = 0,
        modeControlDisabled = controls, zoomDisabled = controls }
    self:abort("load")
end

Release.lastError = function() return errors:snapshot() end
return Release
