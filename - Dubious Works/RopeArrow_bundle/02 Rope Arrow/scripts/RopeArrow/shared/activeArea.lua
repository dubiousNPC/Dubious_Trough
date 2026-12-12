---@omw-context none

-- The exterior active area and rope liveness (persistence design 10.2).
-- Callers pass plain positions, knots and space keys; nothing here touches
-- the engine.
local constants = require("scripts.RopeArrow.shared.constants")

local activeArea = {}

local EXTERIOR_PREFIX = "exterior:"

function activeArea.exteriorSpace(space_key)
    return type(space_key) == "string"
        and space_key:sub(1, #EXTERIOR_PREFIX) == EXTERIOR_PREFIX
end

-- Live means simulated, published and climbable. An interior rope is live
-- whenever the player is in its space. An exterior rope becomes live once the
-- player is within ACTIVE_ROPE_ENTER_RADIUS of its knot on both horizontal
-- axes, and stays live until either axis passes ACTIVE_ROPE_EXIT_RADIUS.
-- was_live is this rope's previous answer; a new rope starts not live. Not
-- live also returns why, for the log (B28): "unknown", "space", or "range"
-- with the player's reach from the knot and the radius it passed.
function activeArea.ropeLive(was_live, position, space_key, rope_space_key, knot)
    if position == nil or knot == nil or space_key == nil then
        return false, "unknown"
    end
    if space_key ~= rope_space_key then
        return false, "space"
    end
    if not activeArea.exteriorSpace(space_key) then
        return true
    end
    local reach = math.max(math.abs(position.x - knot.x), math.abs(position.y - knot.y))
    local radius = was_live and constants.ACTIVE_ROPE_EXIT_RADIUS
        or constants.ACTIVE_ROPE_ENTER_RADIUS
    -- A non-finite reach fails this comparison and counts as out of range.
    if reach <= radius then
        return true
    end
    return false, "range", reach, radius
end

-- Why a rope is not live, as a log phrase.
function activeArea.notLiveText(reason, reach, radius, space_key, rope_space_key)
    if reason == "space" then
        return string.format("the player is in %s, the rope in %s", tostring(space_key), tostring(rope_space_key))
    end
    if reason == "range" then
        return string.format("the player is %.0f from its knot on an axis, beyond %d", reach, radius)
    end
    return "the player's position or space is unknown"
end

local function pointInside(origin, point, limit)
    return math.abs(point.x - origin.x) <= limit
        and math.abs(point.y - origin.y) <= limit
end

-- Whether a collision query stays inside the active area around the player at
-- origin: both endpoints, padded by the query's resolved radius, within
-- ACTIVE_QUERY_EXTENT on each horizontal axis. The area is a convex square,
-- so the whole sweep then lies inside it. Interiors are active as a whole.
function activeArea.queryInside(origin, exterior, from, to, radius)
    if not exterior then
        return true
    end
    if origin == nil or from == nil or to == nil
        or type(radius) ~= "number" or not (radius >= 0)
    then
        return false
    end
    local limit = constants.ACTIVE_QUERY_EXTENT - radius
    return pointInside(origin, from, limit) and pointInside(origin, to, limit)
end

return activeArea
