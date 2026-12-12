---@omw-context player

-- Whether a combat reaction plays on the player: one observation per mounted
-- frame, read by the controller's stall window in every profile and by the
-- presenter's full-body fallback (F2, PROPOSAL R4.2, R4.4, R5.3; the owner's
-- O3: "Treat blocks like hits", "Stall path only").
--
-- OpenMW 0.51 plays a hit as prefix1, prefix2, ... up to the first missing
-- number (character.cpp:325-336), falls back from swimhit to hit (460-466),
-- and ends the hit when its group stops playing (412-424). A block plays
-- "shield" (450-457), whose equip and unequip uses count too, a recorded
-- conservatism (R4.2). The groups are counted again at every observation: a
-- rebuild keeps the animation object, the Lua API has no model generation,
-- and a source can add hit6 (R5.3). isPlaying and hasGroup throw without an
-- animation object (animationbindings.cpp:43-48), so that answer is unknown,
-- never "no reaction" (R4.4).
local ReactionObservation = {}

local HIT_PREFIXES = { "hit", "swimhit" }
local BLOCK_GROUP = "shield"

-- Group names by prefix and number, built once each: the names are fixed
-- strings, so they never go stale.
local groupNames = {}
local function groupName(prefix, number)
    local names = groupNames[prefix]
    if names == nil then
        names = {}
        groupNames[prefix] = names
    end
    local name = names[number]
    if name == nil then
        name = prefix .. number
        names[number] = name
    end
    return name
end

function ReactionObservation.new()
    local animation = require("openmw.animation")
    local self = require("openmw.self")
    ---@class RopeArrowReactionObservation
    ---@field state "clear"|"reaction"|"unknown"|nil The last observation's answer.
    ---@field group string|nil The reaction group it found playing.
    ---@field at number|nil The simulation time of the last observation.
    ---@field previousState "clear"|"reaction"|"unknown"|nil The observation before it.
    ---@field previousAt number|nil
    ---@field engineCalls integer The animation calls the last observation made.
    ---@field observations integer
    ---@field reactions integer Observations that found a reaction.
    ---@field unknowns integer Observations without an animation object.
    local observer = { engineCalls = 0, observations = 0, reactions = 0, unknowns = 0 }

    local function finish(state, group, calls)
        observer.state, observer.group, observer.engineCalls = state, group, calls
        observer.observations = observer.observations + 1
        if state == "reaction" then observer.reactions = observer.reactions + 1 end
        if state == "unknown" then observer.unknowns = observer.unknowns + 1 end
        return state
    end

    -- Records the previous answer, then observes now. Returns "clear",
    -- "reaction" or "unknown".
    function observer.observe(now)
        observer.previousState, observer.previousAt = observer.state, observer.at
        observer.at = now
        if not animation.hasAnimation(self) then return finish("unknown", nil, 1) end
        local calls = 1
        for _, prefix in ipairs(HIT_PREFIXES) do
            local number = 1
            while true do
                local group = groupName(prefix, number)
                calls = calls + 1
                if not animation.hasGroup(self, group) then break end
                calls = calls + 1
                if animation.isPlaying(self, group) then return finish("reaction", group, calls) end
                number = number + 1
            end
        end
        calls = calls + 1
        if animation.isPlaying(self, BLOCK_GROUP) then return finish("reaction", BLOCK_GROUP, calls) end
        return finish("clear", nil, calls)
    end

    function observer.status()
        return { state = observer.state, group = observer.group, at = observer.at,
            previousState = observer.previousState, engineCalls = observer.engineCalls,
            observations = observer.observations, reactions = observer.reactions, unknowns = observer.unknowns }
    end

    return observer
end

return ReactionObservation
