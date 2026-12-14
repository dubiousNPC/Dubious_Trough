---@omw-context menu
-- Settings page. One hotkey, registered as an engine trigger and bound through
-- the "inputBinding" renderer
local I = require('openmw.interfaces')
local input = require('openmw.input')

local Poses = require('scripts.DubiousSitDown.poses')

I.Settings.registerPage {
    key = Poses.PAGE, l10n = Poses.L10N, name = 'page', description = 'page_help',
}

input.registerTrigger {
    key = Poses.TRIGGER,
    l10n = Poses.L10N,
    name = '',
    description = '',
}

I.Settings.registerGroup {
    key = Poses.CONTROLS_GROUP, page = Poses.PAGE, l10n = Poses.L10N, order = 0,
    name = 'controls', permanentStorage = true,
    settings = {
        {
            key = Poses.BINDING, renderer = 'inputBinding',
            argument = { key = Poses.TRIGGER, type = 'trigger' },
            name = 'hotkey', description = 'hotkey_help',
            default = Poses.BINDING,
        },
    },
}

I.Settings.registerGroup {
    key = Poses.SETTINGS_GROUP, page = Poses.PAGE, l10n = Poses.L10N, order = 1,
    name = 'poses', permanentStorage = true,
    settings = {
        {
            key = 'Favourite', renderer = 'DubiousSitDown_dropdown_V1',
            argument = { items = Poses.KEYS, l10n = Poses.L10N, width = 170 },
            name = 'favourite', description = 'favourite_help',
            default = Poses.DEFAULT,
        },
        { key = 'Transitions', renderer = 'checkbox', name = 'transitions',
          description = 'transitions_help', default = true },
        { key = 'StandOnMove', renderer = 'checkbox', name = 'standOnMove',
          description = 'standOnMove_help', default = true },
        { key = 'Notify', renderer = 'checkbox', name = 'notify',
          description = 'notify_help', default = false },
    },
}
