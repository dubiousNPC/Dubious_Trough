---@omw-context global

-- Groups registered by a GLOBAL script live in global storage, which both
-- PLAYER and GLOBAL can read. GLOBAL validates climbing with these values.
local I = require("openmw.interfaces")
local configuration = require("scripts.RopeArrow.shared.configuration")

for _, group in ipairs(configuration.GROUPS) do
    I.Settings.registerGroup(configuration.groupOptions(group))
end

return {}
