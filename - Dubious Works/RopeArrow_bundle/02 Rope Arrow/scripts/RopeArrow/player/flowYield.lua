---@omw-context player
-- FLOW (I.Flow, optional) reads any airborne frame as its own jump, so it
-- stands down while Rope Arrow holds the player: from the grab, through a
-- mantle or a re-attachment, to the end of the protective drift.
--
-- The yield is taken BEFORE overrideMovementControls(true): standing down
-- releases FLOW's own hold on that one shared flag, and that release must land
-- first. FLOW drops every yield on load, so `yielded` is never saved.
--
-- reconcile() runs once a frame after the frame's own work. It catches every
-- way a hold ends (release, detach, drift landing, failed re-attachment)
-- without a call at each of them, and re-takes the yield after a load while
-- a hold is still owed.

local I = require("openmw.interfaces")

local OWNER = "RopeArrow"

return function(mountState, errors)
    local yielded = false

    local function holding()
        return mountState.phase ~= "idle"
            or mountState.movementOverrideOwned
            or mountState.gravitySuppressionOwned
            or mountState.slowFallOwned
            or mountState.drift ~= nil
    end

    local function take()
        if yielded then return end
        local flow = I.Flow
        if flow == nil or type(flow.yield) ~= "function" then return end
        if errors:attempt("player.yieldFlow", flow.yield, OWNER) then yielded = true end
    end

    local function release()
        if not yielded then return end
        yielded = false
        local flow = I.Flow
        if flow ~= nil and type(flow.resume) == "function" then
            errors:attempt("player.resumeFlow", flow.resume, OWNER)
        end
    end

    return {
        holding = holding,
        take = take,
        reconcile = function() if holding() then take() else release() end end,
        onLoad = function() yielded = false end,
        -- Resume at once, not at the end of the frame: a hand-off to FLOW's
        -- Mantle needs FLOW back before it is asked.
        resumeNow = release,
        isYielded = function() return yielded end,
    }
end
