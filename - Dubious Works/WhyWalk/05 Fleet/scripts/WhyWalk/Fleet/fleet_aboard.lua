---@omw-context local
--[[
    fleet_aboard.lua -- on a deckhand, a follower, or an actor being asked

    Attached by fleet_global.lua (CUSTOM in WhyWalk_Fleet.omwscripts), with
    one of three roles:

      crew   a deckhand: stays put (no AI packages) and sits at their station
             for good. The script stays on them for life.
      probe  an actor near the player, asked whether it follows them. Only a
             local script can read an actor's AI; the answer goes back to the
             global script, which then keeps the actor as a guest or removes
             this script.
      guest  a follower seated for a voyage: sits until told to stand.

    Sitting is tier 0: the first group in fleet_hulls.SIT_GROUPS this actor's
    skeleton has, played over everything (Scripted priority, all bones) and
    re-issued if something else ends it.
]]

local self  = require('openmw.self')
local core  = require('openmw.core')
local anim  = require('openmw.animation')
local I     = require('openmw.interfaces')

local hulls = require('scripts.WhyWalk.Fleet.fleet_hulls')

local role = nil
local seated = false
local playing = nil
local recheck = 0

local RECHECK = 1.0   -- s between checks that the pose is still playing

local function sitGroup()
    for _, g in ipairs(hulls.SIT_GROUPS) do
        if anim.hasGroup(self, g.group) then return g end
    end
    return nil
end

local function playSit()
    local g = sitGroup()
    if not g then return end
    if playing and playing ~= g.group then anim.cancel(self, playing) end
    local opts = { priority = anim.PRIORITY.Scripted, blendMask = anim.BLEND_MASK.All }
    if g.hold then
        -- the end of a sit-down, held there (Core's wwsitd2)
        opts.startKey, opts.stopKey, opts.loops, opts.autoDisable = 'stop', 'stop', 0, false
    else
        opts.loops, opts.autoDisable = 999, false
    end
    anim.playBlended(self, g.group, opts)
    playing = g.group
end

local function stand()
    seated = false
    if playing then anim.cancel(self, playing) end
    playing = nil
end

local function sit()
    seated = true
    playSit()
end

-- Does this actor follow (or escort) `player`?
local function follows(player)
    local AI = I.AI
    if not AI or not AI.getActivePackage then return false end
    local pkg = AI.getActivePackage()
    if pkg and (pkg.type == 'Follow' or pkg.type == 'Escort') and pkg.target == player then return true end
    -- a follower waiting (Wander from "wait here") is not coming along
    local found = false
    if AI.forEachPackage then
        AI.forEachPackage(function(p)
            if (p.type == 'Follow' or p.type == 'Escort') and p.target == player then found = true end
        end)
    end
    return found
end

local function onRole(data)
    local r = data and data.role
    if r == 'crew' then
        role = 'crew'
        -- a deckhand keeps their station: no wandering off the deck
        if I.AI and I.AI.removePackages then I.AI.removePackages() end
        sit()
    elseif r == 'probe' then
        if role == 'crew' then return end
        role = 'probe'
        core.sendGlobalEvent('Fleet_FollowerReply', { actor = self.object, follows = follows(data.player) })
    elseif r == 'guest' then
        if role == 'crew' then return end
        role = 'guest'
    end
end

local function onSeat() sit() end
local function onStand()
    if role == 'crew' then return end
    stand()
end

local function onUpdate(dt)
    if not seated then return end
    recheck = recheck - dt
    if recheck > 0 then return end
    recheck = RECHECK
    if playing and not anim.isPlaying(self, playing) then playSit() end
end

local function onSave()
    return { role = role, seated = seated }
end

local function onLoad(data)
    role = data and data.role or nil
    playing = nil
    if role == 'crew' then
        sit()
    elseif role == 'guest' or role == 'probe' then
        -- a voyage does not survive a load: stand, and let the global script
        -- take this script off
        seated = false
        core.sendGlobalEvent('Fleet_GuestDone', { actor = self.object })
    end
end

return {
    eventHandlers = {
        Fleet_Role  = onRole,
        Fleet_Seat  = onSeat,
        Fleet_Stand = onStand,
    },
    engineHandlers = {
        onUpdate = onUpdate,
        onSave   = onSave,
        onLoad   = onLoad,
    },
}
