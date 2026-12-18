---@omw-context none

-- Menu-editable settings. Stored values are external input: each is checked
-- here before it replaces its default. Numbers form part of the validated
-- settings table, which must still pass contracts.validateSettings. Choices
-- (select settings) are returned separately and are PLAYER's, except
-- arrowActivation, which GLOBAL also reads. The rope's appearance (F17) is
-- GLOBAL's alone, in a table of its own (contracts.validateAppearance).

local constants = require("scripts.RopeArrow.shared.constants")
local contracts = require("scripts.RopeArrow.shared.contracts")

local configuration = {
    PAGE_KEY = "RopeArrow",
    L10N = "RopeArrow",
    APPEARANCE_GROUP = "SettingsRopeArrowAppearance",
}

-- Ranges repeat contracts.validateSettings; the settings tests keep them equal.
-- A setting with items is a choice: one of the items, each also an l10n key.
-- Settings marked clearance are PLAYER-only sizes (the obstacle checks and the
-- mantle's tuning), kept out of the validated settings table
-- (constants.defaultClearanceSettings). Settings marked appearance, the select
-- included, form the appearance table (constants.defaultAppearanceSettings).
-- A number marked integer accepts whole numbers only.
configuration.GROUPS = {
    {
        key = "SettingsRopeArrowClimbing",
        name = "climbing_group_name",
        description = "climbing_group_description",
        order = 1,
        settings = {
            { key = "climbSpeed", minimum = 16, maximum = 512 },
            { key = "descentSpeed", minimum = 16, maximum = 512 },
            { key = "grabRadius", minimum = 32, maximum = 256 },
            -- States OpenMW's "normalise race speed", which Lua cannot read:
            -- "on" when it is false and race weight scales movement.
            { key = "climbRaceWeight", items = { "off", "on" }, default = "off" },
            -- Step 5: ready the stance held at the grab again after letting go.
            { key = "restoreStance", items = { "off", "on" }, default = "off" },
            -- Activate on the rope's own arrow while not on the rope (owner
            -- decision 2026-10-03). GLOBAL also reads this choice.
            { key = "arrowActivation", items = { "pick_up", "ask" }, default = "pick_up" },
            -- Step 7 (mantle design, section 9; owner, 2026-10-06): how a ledge
            -- that stops the climb is taken. PLAYER's choice.
            { key = "mantleMode", items = { "prompt", "automatic", "off" }, default = "prompt" },
            -- The rope-to-edge distance; GLOBAL enforces it from the
            -- attachment's snapshot (the mount result's limits).
            { key = "mantleRopeGap", minimum = constants.MANTLE_ROPE_GAP_MINIMUM,
                maximum = constants.MANTLE_ROPE_GAP_MAXIMUM },
            -- The hand reach from the chest; enforced the same way (reach
            -- setting proposal, owner 2026-10-08).
            { key = "mantleReach", minimum = constants.MANTLE_REACH_MINIMUM,
                maximum = constants.MANTLE_REACH_MAXIMUM },
        },
    },
    {
        key = "SettingsRopeArrowRope",
        name = "rope_group_name",
        description = "rope_group_description",
        order = 2,
        settings = {
            { key = "ropeLength", minimum = 256, maximum = constants.MAX_ROPE_LENGTH },
        },
    },
    {
        -- F17 (Rope Arrow #41, the F17 proposal's section 6; the owner's O3,
        -- O4 and O9): the rope's light, which GLOBAL publishes on every
        -- segment, a still rope's as well. The two numbers shape only the
        -- fixed light; GLOBAL disables them outside Fixed. PLAYER never reads
        -- this group.
        key = configuration.APPEARANCE_GROUP,
        name = "appearance_group_name",
        description = "appearance_group_description",
        order = 3,
        settings = {
            { key = "lighting", items = { "scene", "fixed", "off" }, default = "scene", appearance = true },
            { key = "shadingStrength", minimum = 0, maximum = 100, integer = true, appearance = true },
            { key = "highlightWidth", minimum = 0, maximum = 100, integer = true, appearance = true },
        },
    },
    {
        -- F2 (Rope Arrow #17, PROPOSAL R2.11; the owner's O1: "Menu choice,
        -- safe default"): how the player is animated on a rope. PLAYER's
        -- choice, applied at the next grab like the climbing settings.
        key = "SettingsRopeArrowAnimation",
        name = "animation_group_name",
        description = "animation_group_description",
        order = 4,
        settings = {
            { key = "animationProfile", items = { "off", "hybrid", "full_body" }, default = "full_body" },
            { key = "ascentAnimation", items = { "ascent_1", "ascent_2" }, default = "ascent_1" },
            -- F2 stage 2 (O12): Full body's mantle finishes at this speed, or
            -- at the climb's when that is faster. PLAYER's alone.
            { key = "mantleFinishSpeed", minimum = constants.MANTLE_FINISH_SPEED_MINIMUM,
                maximum = constants.MANTLE_FINISH_SPEED_MAXIMUM, clearance = true },
        },
    },
    {
        key = "SettingsRopeArrowRays",
        name = "rays_group_name",
        description = "rays_group_description",
        order = 5,
        settings = {
            { key = "ropeContactRays", items = { "physics", "rendering" }, default = "physics" },
            { key = "arrowImpactRays", items = { "physics", "rendering" }, default = "physics" },
        },
    },
    {
        key = "SettingsRopeArrowClearance",
        name = "clearance_group_name",
        description = "clearance_group_description",
        order = 6,
        settings = {
            { key = "clearanceHeight", minimum = 96, maximum = 256, clearance = true },
            { key = "clearanceFootAllowance", minimum = 0, maximum = 64, clearance = true },
            { key = "clearanceClimbWidth", minimum = 4, maximum = 64, clearance = true },
            -- B20 (owner's W1, 2026-10-11; W11 and W13, revision 6): the checked
            -- body's size and height from the collision shape, or
            -- clearanceMoveWidth and clearanceHeight ("Checked body size from").
            { key = "clearanceMoveWidthMode", items = { "collision_shape", "fixed" },
                default = "collision_shape", clearance = true },
            { key = "clearanceMoveWidth", minimum = 8, maximum = 96, clearance = true },
            { key = "clearanceRetractMargin", minimum = 0, maximum = 48, clearance = true },
            { key = "clearanceLookahead", minimum = 8, maximum = 96, clearance = true },
            { key = "clearanceMovePrecision", items = { "coarse", "precise" },
                default = "coarse", clearance = true },
            { key = "clearanceBodyFloor", items = { "collision_box", "settings_only" },
                default = "collision_box", clearance = true },
        },
    },
    {
        -- Step 7's thresholds (owner, 2026-10-06: "make those tuning values
        -- available in the mod menu"). PLAYER's search; GLOBAL's own bound is
        -- the widest the menu allows.
        key = "SettingsRopeArrowMantleTuning",
        name = "mantle_tuning_group_name",
        description = "mantle_tuning_group_description",
        order = 7,
        settings = {
            { key = "mantleLandingStep", minimum = constants.MANTLE_SAME_SURFACE, maximum = 48, clearance = true },
            { key = "mantleSlopeRise", minimum = 0, maximum = constants.MANTLE_SLOPE_RISE_MAXIMUM, clearance = true },
            { key = "mantleLandingRange", minimum = 32, maximum = constants.MANTLE_LANDING_RANGE_MAXIMUM,
                clearance = true },
            { key = "mantleCrossingLimit", minimum = constants.MANTLE_CROSS_CLEARANCE,
                maximum = constants.MANTLE_CROSSING_LIMIT_MAXIMUM, clearance = true },
            { key = "mantleMinFooting", minimum = constants.MANTLE_NARROW_MIN_FOOTING_MINIMUM,
                maximum = constants.MANTLE_NARROW_MIN_FOOTING_MAXIMUM, clearance = true },
        },
    },
}

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function isItem(setting, value)
    for _, item in ipairs(setting.items) do
        if value == item then return true end
    end
    return false
end

-- A number setting's renderer argument (OpenMW 0.51's number renderer: min,
-- max, integer, disabled). I.Settings.updateRendererArgument replaces the
-- whole argument, so GLOBAL builds its updates here too.
function configuration.numberArgument(setting, disabled)
    return { min = setting.minimum, max = setting.maximum, integer = setting.integer, disabled = disabled }
end

local function numberDefaults(setting)
    if setting.appearance then return constants.defaultAppearanceSettings() end
    if setting.clearance then return constants.defaultClearanceSettings() end
    return constants.defaultSettings()
end

function configuration.groupOptions(group)
    local settings = {}
    for _, setting in ipairs(group.settings) do
        local option = {
            key = setting.key,
            name = setting.key .. "_name",
            description = setting.key .. "_description",
        }
        if setting.items then
            option.renderer = "select"
            option.default = setting.default
            option.argument = { l10n = configuration.L10N, items = setting.items }
        else
            option.renderer = "number"
            option.default = numberDefaults(setting)[setting.key]
            option.argument = configuration.numberArgument(setting)
        end
        settings[#settings + 1] = option
    end
    return {
        key = group.key,
        page = configuration.PAGE_KEY,
        l10n = configuration.L10N,
        name = group.name,
        description = group.description,
        order = group.order,
        permanentStorage = true,
        settings = settings,
    }
end

-- stored_value(groupKey, settingKey) returns the stored value, or nil when the
-- player never changed it. Returns validated settings, the rejected entries,
-- the choices, the obstacle-check sizes, and the rope's appearance.
function configuration.read(stored_value)
    local values = constants.defaultSettings()
    local choices = {}
    local clearance = constants.defaultClearanceSettings()
    local appearance = constants.defaultAppearanceSettings()
    local rejected = {}
    for _, group in ipairs(configuration.GROUPS) do
        for _, setting in ipairs(group.settings) do
            local value = stored_value(group.key, setting.key)
            if setting.items then
                local target = setting.appearance and appearance or setting.clearance and clearance or choices
                target[setting.key] = setting.default
                if value ~= nil and isItem(setting, value) then
                    target[setting.key] = value
                elseif value ~= nil then
                    rejected[#rejected + 1] = { key = setting.key, value = value,
                        expected = "one of " .. table.concat(setting.items, ", "),
                        default = setting.default }
                end
            elseif value ~= nil then
                local target = setting.appearance and appearance or setting.clearance and clearance or values
                -- The menu's integer flag only filters typing; storage can
                -- hold anything, so whole numbers are checked here.
                if finiteNumber(value) and value >= setting.minimum and value <= setting.maximum
                    and (not setting.integer or value == math.floor(value))
                then
                    target[setting.key] = value
                else
                    rejected[#rejected + 1] = { key = setting.key, value = value,
                        expected = string.format("%s from %s to %s",
                            setting.integer and "a whole number" or "a number",
                            tostring(setting.minimum), tostring(setting.maximum)),
                        default = target[setting.key] }
                end
            end
        end
    end
    -- Every accepted number lies inside a range validateSettings accepts, and
    -- every accepted appearance value inside validateAppearance's.
    return assert(contracts.validateSettings(values)), rejected, choices, clearance,
        assert(contracts.validateAppearance(appearance))
end

-- The two numbers that shape only the fixed light, with their full renderer
-- arguments: disabled while Lighting is not Fixed (the F17 proposal's
-- section 6, O3). OpenMW 0.51's renderers honour argument.disabled.
function configuration.appearanceArguments(appearance)
    local updates = {}
    for _, group in ipairs(configuration.GROUPS) do
        for _, setting in ipairs(group.settings) do
            if setting.appearance and not setting.items then
                updates[#updates + 1] = { groupKey = group.key, settingKey = setting.key,
                    argument = configuration.numberArgument(setting, appearance.lighting ~= "fixed") }
            end
        end
    end
    return updates
end

function configuration.rejectionMessages(rejected)
    local messages = {}
    for _, entry in ipairs(rejected) do
        messages[#messages + 1] = string.format(
            "Rope Arrow: ignoring setting %s = %s (expected %s); using %s.",
            entry.key, tostring(entry.value), entry.expected, tostring(entry.default))
    end
    return messages
end

-- storage is the context's openmw.storage module; both PLAYER and GLOBAL read
-- the global sections that settingsGlobal.lua registers.
function configuration.openSections(storage)
    local sections = {}
    for _, group in ipairs(configuration.GROUPS) do
        sections[group.key] = storage.globalSection(group.key)
    end
    return sections
end

-- Returns the validated settings, the choices, the obstacle-check sizes and
-- the rope's appearance: read's results less the rejections, printed here.
function configuration.readSections(sections)
    local values, rejected, choices, clearance, appearance = configuration.read(function(group_key, setting_key)
        return sections[group_key]:get(setting_key)
    end)
    for _, message in ipairs(configuration.rejectionMessages(rejected)) do
        print(message)
    end
    return values, choices, clearance, appearance
end

-- Consumers hold a reference to one settings table; update it in place.
function configuration.copyInto(target, source)
    for key, value in pairs(source) do
        target[key] = value
    end
end

return configuration
