---@omw-context player
-- Dubious Sit Down - OpenMW 0.51 / 0.52. Standalone: ships its own clips.
--
-- Poses are played with animation.playBlended. A queued (playQueued) animation
-- is a scripted animation: the engine saves it, replays it on load and blocks
-- movement, which is how the old version left players stuck lying down.

local self = require('openmw.self')
local anim = require('openmw.animation')
local async = require('openmw.async')
local core = require('openmw.core')
local input = require('openmw.input')
local storage = require('openmw.storage')
local types = require('openmw.types')
local ui = require('openmw.ui')
local I = require('openmw.interfaces')

local Poses = require('scripts.DubiousSitDown.poses')

local settings = storage.playerSection(Poses.SETTINGS_GROUP)
local l10n = core.l10n(Poses.L10N)

local P, B, BG = anim.PRIORITY, anim.BLEND_MASK, anim.BONE_GROUP
local function split(legs, upper)
    return { [BG.LowerBody] = legs, [BG.Torso] = upper, [BG.LeftArm] = upper, [BG.RightArm] = upper }
end
-- Same split as Take a Seat's seat and bed profiles.
local IDLE = { sit = split(P.Block, P.Movement), lie = split(P.Scripted, P.Movement) }
local TRANSITION = { sit = split(P.Knockdown, P.Weapon), lie = split(P.Scripted, P.Movement) }
local IDLE_LOOPS = 100000
local ONE_SHOT_FALLBACK = 1.5
local ONE_SHOT_MARGIN = 0.25
local KEY_DEFER = 0.12 -- real seconds: long enough to see a menu the same key opened

local ALL_GROUPS = {}
do
    local seen = {}
    local function add(g) if g and not seen[g] then seen[g] = true; ALL_GROUPS[#ALL_GROUPS + 1] = g end end
    for _, k in ipairs(Poses.KEYS) do
        add(k); add(Poses.BY_KEY[k].enter); add(Poses.BY_KEY[k].exit)
    end
end

local active = nil        -- { key, kind, exit }
local phase = nil         -- 'enter' | 'idle'
local token = 0           -- bumps on every start/stop; stale timers do nothing
local tick = 0
local pending = nil       -- { at, next } a hotkey press waiting one beat

local function get(key, fallback)
    local v = settings:get(key)
    if v == nil then return fallback end
    return v
end

local function diagnostic(message)
    print('[Dubious Sit Down] ' .. message)
    if get('Notify', false) then ui.showMessage('Dubious Sit Down: ' .. message) end
end

local function favourite()
    local k = get('Favourite', Poses.DEFAULT)
    if Poses.BY_KEY[k] then return k end
    return Poses.DEFAULT
end

-- ---------------------------------------------------------------------------
-- PLAYBACK
-- ---------------------------------------------------------------------------
local function clipLength(group)
    local t0 = anim.getTextKeyTime(self, group .. ': start')
    local t1 = anim.getTextKeyTime(self, group .. ': stop')
    if type(t0) == 'number' and type(t1) == 'number' and t1 > t0 then
        return (t1 - t0) + ONE_SHOT_MARGIN
    end
    return ONE_SHOT_FALLBACK
end

-- hold = true keeps the clip's last frame until something replaces it. The sit-down
-- clip must hold: if it drops at its end, the engine's standing idle takes the body
-- until the pose loop starts, so the player stands back up and then snaps into the pose.
local function playOneShot(group, kind, hold)
    anim.playBlended(self, group, { loops = 0, priority = TRANSITION[kind], blendMask = B.All, autoDisable = not hold })
    return clipLength(group)
end

local function playIdle()
    if not active then return end
    -- the held sit-down clip outranks the idle; drop it in the same frame so the
    -- engine blends from its last frame straight into the pose
    if active.enter then anim.cancel(self, active.enter) end
    anim.playBlended(self, active.key, {
        loops = IDLE_LOOPS, forceLoop = true, priority = IDLE[active.kind],
        blendMask = B.All, autoDisable = false,
    })
    phase = 'idle'
end

local function cancelAll()
    for _, g in ipairs(ALL_GROUPS) do anim.cancel(self, g) end
end

-- A save made by the old version holds its pose in the engine's scripted
-- queue. Its detd_* clips are gone with this version; clear whatever is left.
local function orphanedOldPose()
    for _, n in ipairs({ 'LowerBody', 'Torso' }) do
        local g = anim.getActiveGroup(self, BG[n])
        if g and g:find('^detd_sit') then return g end
    end
    return nil
end

local function stopPose(silent, reason)
    pending = nil
    if active == nil then
        if orphanedOldPose() then anim.clearAnimationQueue(self, true) end
        return
    end
    local was = active
    active, phase = nil, nil
    token = token + 1
    cancelAll()
    if reason ~= 'takeover' and get('Transitions', true) and was.exit and anim.hasGroup(self, was.exit) then
        playOneShot(was.exit, was.kind)
    end
    if not silent then diagnostic('Standing up' .. (reason and (' (' .. reason .. ')') or '') .. '.') end
end

local function canPose()
    -- Take a Seat is optional; if it is installed and has seated the player, it owns the body.
    if I.TakeASeat and I.TakeASeat.isBusy and I.TakeASeat.isBusy() then
        return false, 'Take a Seat is using the body'
    end
    if types.Actor.getStance(self) ~= types.Actor.STANCE.Nothing then
        return false, 'a weapon or spell is readied'
    end
    if types.Actor.isSwimming(self) or not types.Actor.isOnGround(self) then
        return false, 'not standing on the ground'
    end
    return true
end

local function startPose(key, restoring)
    local pose = Poses.BY_KEY[key]
    if not pose then return end
    if not anim.hasGroup(self, key) then
        diagnostic(key .. ' is missing on this skeleton. Is "Use additional animation sources" on '
            .. '(Options > Animations)?')
        return
    end
    local ok, why = canPose()
    if not ok then diagnostic('Not posing: ' .. why .. '.'); return end
    local fromPose = active ~= nil
    if active then stopPose(true, 'takeover') end
    cancelAll()
    if orphanedOldPose() then anim.clearAnimationQueue(self, true) end
    active = { key = key, kind = pose.kind, enter = pose.enter, exit = pose.exit }
    token = token + 1
    local my = token
    -- From another pose, go straight to the new loop and let the blend rules ease it:
    -- the sit-down clip starts from standing, so playing it here pulls the body up first.
    if not restoring and not fromPose and get('Transitions', true) and pose.enter and anim.hasGroup(self, pose.enter) then
        phase = 'enter'
        local len = playOneShot(pose.enter, pose.kind, true)
        async:newUnsavableSimulationTimer(len, function()
            if token == my and active then playIdle() end
        end)
    else
        playIdle()
    end
    diagnostic(l10n(key) .. '.')
end

local function nextPose(key)
    for i, k in ipairs(Poses.KEYS) do
        if k == key then return Poses.KEYS[i % #Poses.KEYS + 1] end
    end
    return Poses.DEFAULT
end

-- ---------------------------------------------------------------------------
-- THE HOTKEY
-- ---------------------------------------------------------------------------
local function onHotkey()
    if I.UI.getMode() ~= nil or core.isWorldPaused() then return end
    pending = { at = core.getRealTime(), next = input.isAltPressed() or input.isControllerButtonPressed(input.CONTROLLER_BUTTON.Back) }
end

local function runHotkey(cycle)
    if cycle then
        local key = nextPose(active and active.key or favourite())
        settings:set('Favourite', key)
        startPose(key, false)
    elseif active then
        stopPose(false)
    else
        startPose(favourite(), false)
    end
end

input.registerTriggerHandler(Poses.TRIGGER, async:callback(onHotkey))

local function onFrame()
    if pending == nil then return end
    if I.UI.getMode() ~= nil or core.isWorldPaused() then
        diagnostic('Hotkey ignored: the same key opened a menu.')
        pending = nil
        return
    end
    if core.getRealTime() - pending.at < KEY_DEFER then return end
    local cycle = pending.next
    pending = nil
    runHotkey(cycle)
end

-- Moving stands up, like Take a Seat.
local STANDUP_ACTIONS = { 'MoveForward', 'MoveBackward', 'MoveLeft', 'MoveRight', 'Jump' }
local function standOnMove()
    if active and phase == 'idle' and get('StandOnMove', true) then stopPose(true, 'move') end
end
for _, key in ipairs(STANDUP_ACTIONS) do
    if input.actions and input.actions[key] then
        input.registerActionHandler(key, async:callback(function(value)
            if value == true or (type(value) == 'number' and math.abs(value) > 0.5) then standOnMove() end
        end))
    elseif input.triggers and input.triggers[key] then
        input.registerTriggerHandler(key, async:callback(function()
            if I.UI.getMode() == nil then standOnMove() end
        end))
    end
end

-- Only while posed: re-issue a pose a model rebuild dropped (first/third
-- person, Rest), and stand up when a weapon or spell is readied.
local function onUpdate(dt)
    if active == nil then return end
    tick = tick + (dt or 0)
    if tick < 0.2 then return end
    tick = 0
    if types.Actor.getStance(self) ~= types.Actor.STANCE.Nothing then
        stopPose(true, 'stance'); return
    end
    if phase == 'idle' and anim.getActiveGroup(self, BG.LowerBody) ~= active.key
        and not anim.isPlaying(self, active.key) then
        playIdle()
    end
end

-- ---------------------------------------------------------------------------
-- SAVE / LOAD
-- ---------------------------------------------------------------------------
local function onSave()
    return { version = 3, pose = active and active.key or nil }
end

local function onLoad(data)
    active, phase, pending, tick = nil, nil, nil, 0
    token = token + 1
    local my = token
    local restore = data and type(data.pose) == 'string' and data.pose or nil
    -- The skeleton and the engine's restored animation queue exist a moment
    -- after onLoad; act then.
    async:newUnsavableSimulationTimer(0.3, function()
        if token ~= my then return end
        local orphan = orphanedOldPose()
        if orphan then
            anim.clearAnimationQueue(self, true)
            anim.cancel(self, orphan)
            diagnostic('Cleared a pose (' .. orphan .. ') left in the save by an older version.')
        end
        if restore and Poses.BY_KEY[restore] then startPose(restore, true) end
    end)
end

return {
    engineHandlers = {
        onFrame = onFrame,
        onUpdate = onUpdate,
        onSave = onSave,
        onLoad = onLoad,
    },
    eventHandlers = {
        TakeASeat_Seated = function() if active then stopPose(true, 'takeover') end end,
        BC_StartPerformanceSuccess = function() if active then stopPose(true, 'takeover') end end,
    },
}
