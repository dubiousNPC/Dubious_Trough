---@omw-context menu

-- The page only. Its groups are registered by settingsGlobal.lua so GLOBAL can
-- read them; they appear once a game is loaded.
local I = require("openmw.interfaces")

I.Settings.registerPage {
    key = "RopeArrow",
    l10n = "RopeArrow",
    name = "page_name",
    description = "page_description",
}

return {}
