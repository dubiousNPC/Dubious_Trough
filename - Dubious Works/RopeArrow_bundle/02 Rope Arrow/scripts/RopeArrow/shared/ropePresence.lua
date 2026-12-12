---@omw-context global | player

-- Whether a rope's anchor is still the arrow its descriptor placed
-- (persistence design 10.1). GLOBAL and PLAYER share this one predicate.
-- An absent anchor ends its rope for good, even if the arrow comes back.
local anchorProvider = require("scripts.ArrowStick.anchorProvider")
local constants = require("scripts.RopeArrow.shared.constants")

local ropePresence = {}

-- Saved and placed positions are engine floats; Arrow Stick places the arrow
-- within this of the reported impact.
ropePresence.POSITION_TOLERANCE = 1

-- weapon is the calling context's types.Weapon. Returns true, or false and
-- the first check that failed.
function ropePresence.anchorPresent(descriptor, weapon)
    local anchor = descriptor.anchor
    -- Every other property of an object that no longer exists raises.
    if anchor == nil or anchor:isValid() ~= true then
        return false, "gone"
    end
    local count = anchor.count
    if type(count) ~= "number" or count <= 0 then
        return false, "count"
    end
    -- No cell: picked up (a new inventory stack keeps the arrow's reference),
    -- inside a container, or not placed yet.
    local cell = anchor.cell
    if cell == nil then
        return false, "no_cell"
    end
    if anchorProvider.spaceKeyForCell(cell) ~= descriptor.spaceKey then
        return false, "space"
    end
    if weapon.objectIsInstance(anchor) ~= true
        or anchorProvider.normalizedRecordId(anchor.recordId) ~= constants.ROPE_ARROW_RECORD_ID
    then
        return false, "record"
    end
    local position = anchorProvider.plainVector(anchor.position)
    local expected = descriptor.anchorPosition
    if position == nil then
        return false, "moved"
    end
    local dx = position.x - expected.x
    local dy = position.y - expected.y
    local dz = position.z - expected.z
    if dx * dx + dy * dy + dz * dz
        > ropePresence.POSITION_TOLERANCE * ropePresence.POSITION_TOLERANCE
    then
        return false, "moved"
    end
    return true
end

return ropePresence
