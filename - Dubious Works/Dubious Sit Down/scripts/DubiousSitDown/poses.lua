---@omw-context all
-- The poses Dubious Sit Down offers. The clips (from Take a Seat, bundled in
-- this mod's animations/ folder) cover every skeleton (male, female, beast, and first person, where the
-- clip itself lowers the view). Order here is the order in the drop-down.
--
-- kind: 'sit' | 'lie'. enter/exit: one-shot transitions, skipped if this
-- skeleton lacks them (the beast third-person set has no rasitd1).
local M = {}

M.KEYS = {
    'rasit6', 'rasit8', 'rasit7', 'rasit5', 'rasit1', 'rasit4', 'rasit2', 'rasit3',
    'rasitf1', 'rasitf2', 'rasitf',
    'sleept1', 'sleept2', 'sleept3', 'sleept4',
}

local SIT = { kind = 'sit', enter = 'rasitd1', exit = 'rasitup1' }
M.BY_KEY = {}
for _, k in ipairs(M.KEYS) do
    if k:find('^sleept') then
        M.BY_KEY[k] = { kind = 'lie', enter = 'sleepte' .. k:sub(-1), exit = 'getup1' }
    else
        M.BY_KEY[k] = SIT
    end
end

M.DEFAULT = 'rasit6'

M.SETTINGS_GROUP = 'SettingsDubiousSitDown'
M.CONTROLS_GROUP = 'SettingsDubiousSitDownControls'
M.TRIGGER = 'DubiousSitDown_PoseHotkey'
M.BINDING = 'DubiousSitDown_PoseHotkeyBinding'
M.L10N = 'DubiousSitDown'
M.PAGE = 'DubiousSitDown'

return M
