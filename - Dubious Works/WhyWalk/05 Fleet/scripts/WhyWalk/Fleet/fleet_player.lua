---@omw-context player
--[[
    fleet_player.lua -- the stations, the HUD, the harbour menu, the rays

    The global script sails the ship; this script is the player's hands and
    eyes on it:

      * WHERE YOU STAND ABOARD (2026-11-26). Four times a second a ray under
        your feet says whether you stand on one of your hulls; if so, your
        place in her frame says which station you are at (fleet_logic.zoneAt).
        Activate on the hull does what that station does (the global script
        decides; the engine's activation tells it where you stand):
          - the TILLER and the MAST are taken the same way (2026-11-27):
            Activate locks you there and overrides movement; Activate again
            (wherever you look) lets go. The pose is Core's vessel layer
            ('stand'); FLOW is yielded.
              tiller: [Move Left] / [Move Right] work the rudder, [Move
                      Backward] with the sails furled backs her; let go and
                      she holds her course.
              mast:   [Move Forward] held hauls the sail up, [Move Backward]
                      lets it down (Fleet_Sail), with FLOW's hand-over-hand
                      rope clips on the upper body. At anchor too: set
                      canvas, then weigh.
          - the ANCHOR: Activate weighs or drops it (the session's switch).
        A SharedTooltip card (when that mod is installed, and the setting is
        on) names the station and what its keys do.
      * THE RAYS the global script cannot cast, under way: what you stand on
        while walking her deck (as Shipping), and the bumper -- rays ahead of
        the bow and soundings of the bed -- ten times a second.
      * THE HARBOUR MENU (Sneak + Activate on a shipmaster), and the mooring
        search for a ship just bought: rings of spots around the player, each
        tested at seven points of the hull's outline for depth (the heightmap)
        and for anything in the way (a ray from above the masthead).

    No UI Toolkit: the menu and HUD are plain openmw.ui.
]]

local core      = require('openmw.core')
local self      = require('openmw.self')
local types     = require('openmw.types')
local ui        = require('openmw.ui')
local util      = require('openmw.util')
local input     = require('openmw.input')
local async     = require('openmw.async')
local nearby    = require('openmw.nearby')
local storage   = require('openmw.storage')
local animation = require('openmw.animation')
local I         = require('openmw.interfaces')

local hulls = require('scripts.WhyWalk.Fleet.fleet_hulls')
local logic = require('scripts.WhyWalk.Fleet.fleet_logic')
local windm = require('scripts.WhyWalk.Fleet.fleet_wind')

hulls.prepare()

local L10N = 'WhyWalkFleet'
local l10n = core.l10n(L10N)

local EV = {
    SNEAK = 'Fleet_Sneak', BUY = 'Fleet_Buy', HARBOUR = 'Fleet_Harbour',
    HELM = 'Fleet_Helm', SAIL = 'Fleet_Sail', SETTINGS = 'Fleet_Settings',
    LEAVE_HELM = 'Fleet_LeaveHelm', FOOTING = 'Fleet_Footing', BUMPER = 'Fleet_Bumper',
}
local POSE = { START = 'WhyWalk_AnimVesselStart', HELM = 'WhyWalk_AnimVesselHelm',
               STOP = 'WhyWalk_AnimVesselStop' }

local BUMPER_PERIOD = 0.1
local LOOK_PERIOD = 0.25      -- s between looks at where you stand aboard
local FOOTING_REACH = 300

-- ---------------------------------------------------------------------------
-- SETTINGS
-- ---------------------------------------------------------------------------
local GROUP = 'SettingsWhyWalkFleet'
local PAGE = 'WhyWalkFleet'
I.Settings.registerPage {
    key = PAGE, l10n = L10N,
    name = 'settings_page_name', description = 'settings_page_description',
}
I.Settings.registerGroup {
    key = GROUP, page = PAGE, l10n = L10N,
    name = 'settings_group_name', description = 'settings_group_description',
    permanentStorage = true, order = 5,
    settings = {
        { key = 'zoneTooltips', renderer = 'checkbox', default = true,
          name = 'settings_tooltips_name', description = 'settings_tooltips_description' },
        { key = 'showHints', renderer = 'checkbox', default = true,
          name = 'settings_hints_name', description = 'settings_hints_description' },
        { key = 'anchorAnywhere', renderer = 'checkbox', default = false,
          name = 'settings_anchor_name', description = 'settings_anchor_description' },
        -- the wind in the sky (2026-12-27)
        { key = 'windSource', renderer = 'select', default = 'fleet',
          argument = { l10n = L10N, items = { 'fleet', 'sky' } },
          name = 'settings_wind_source_name', description = 'settings_wind_source_description' },
        -- the sailing HUD (2026-12-11)
        { key = 'hudShow', renderer = 'checkbox', default = true,
          name = 'settings_hud_show_name', description = 'settings_hud_show_description' },
        { key = 'hudLocked', renderer = 'checkbox', default = true,
          name = 'settings_hud_locked_name', description = 'settings_hud_locked_description' },
        { key = 'hudX', renderer = 'number', default = 50, argument = { min = 0, max = 100 },
          name = 'settings_hud_x_name', description = 'settings_hud_xy_description' },
        { key = 'hudY', renderer = 'number', default = 97, argument = { min = 0, max = 100 },
          name = 'settings_hud_y_name', description = 'settings_hud_xy_description' },
        { key = 'hudTextSize', renderer = 'number', default = 16, argument = { integer = true, min = 10, max = 32 },
          name = 'settings_hud_size_name', description = 'settings_hud_size_description' },
        { key = 'hudBackground', renderer = 'checkbox', default = true,
          name = 'settings_hud_bg_name', description = 'settings_hud_bg_description' },
        { key = 'hudLineName', renderer = 'checkbox', default = true,
          name = 'settings_hud_line_name_name', description = 'settings_hud_line_name_description' },
        { key = 'hudLineHelm', renderer = 'checkbox', default = true,
          name = 'settings_hud_line_helm_name', description = 'settings_hud_line_helm_description' },
        { key = 'hudLineWind', renderer = 'checkbox', default = true,
          name = 'settings_hud_line_wind_name', description = 'settings_hud_line_wind_description' },
        { key = 'hudLineHull', renderer = 'checkbox', default = true,
          name = 'settings_hud_line_hull_name', description = 'settings_hud_line_hull_description' },
        { key = 'blacklist', renderer = 'whywalk_textSet_V1', default = {}, argument = { lower = true },
          name = 'settings_blacklist_name', description = 'settings_blacklist_description' },
    },
}
local settings = storage.playerSection(GROUP)

-- "Compact sailing HUD" became the per-line switches (2026-12-29).
if settings:get('hudCompact') == true then
    settings:set('hudLineWind', false)
    settings:set('hudLineHull', false)
end
if settings:get('hudCompact') ~= nil then settings:set('hudCompact', nil) end

local function setting(key, default)
    local v = settings:get(key)
    if v == nil then return default end
    return v
end

local function sendSettings()
    core.sendGlobalEvent(EV.SETTINGS, { player = self.object, anchorAnywhere = setting('anchorAnywhere', false),
        windSource = setting('windSource', 'fleet'), blacklist = settings:getCopy('blacklist') or {} })
end

-- ---------------------------------------------------------------------------
-- STATE
-- ---------------------------------------------------------------------------
local roster = {}           -- from Fleet_Roster
local sailing = false       -- a session is running for this player
local stationKind = nil     -- 'tiller' or 'mast' while locked at one
local canWalk = true        -- the pin bridge: without it the tiller hauls too
local vessel = nil          -- the hull object under way
local hullId = nil
local status = nil          -- the last Fleet_Status
local sailsOf = {}          -- ship id -> sails, at anchor (Fleet_Sails, the roster)
local controlsLocked = false
local lastFooting = nil
local bumperT, lookT = 0, 0
local held = { forward = 0, back = 0, left = 0, right = 0 }
local sentRudder, sentBack = nil, nil
local poseTurn = nil
local here = nil            -- { entry (roster row), hull, zone } where you stand aboard
local hauling = 0           -- the direction sent to Fleet_Sail
local haulClip = nil

-- ---------------------------------------------------------------------------
-- MESSAGES
-- ---------------------------------------------------------------------------
-- Instructions and routine news; "Hint messages" mutes these, never a refusal
-- or damage.
local HINTS = { msg_helm = true, msg_mast = true, msg_anchor_down = true, msg_anchor_up = true,
                msg_rescued = true, msg_anchor_where = true }
local function say(key, args)
    if HINTS[key] and not setting('showHints', true) then return end
    ui.showMessage(l10n(key, args or {}))
end

local function onMessage(data)
    if not data or not data.key then return end
    say(data.key, data.args)
end

-- ---------------------------------------------------------------------------
-- FLOW, CONTROLS, POSE, THE OTHER STATION MODS
-- ---------------------------------------------------------------------------
local FLOW_OWNER = 'WhyWalk.Fleet'
local flowYielded = false
local function flowYield(on)
    if on == flowYielded then return end
    flowYielded = on
    local F = I.Flow
    if not (F and F.yield and F.resume) then return end
    if on then F.yield(FLOW_OWNER) else F.resume(FLOW_OWNER) end
end

-- overrideMovementControls is one shared flag: written only when ours
-- changes, so another mod's hold survives.
local function lockControls(on)
    if on == controlsLocked then return end
    I.Controls.overrideMovementControls(on)
    controlsLocked = on
end

-- Take a Seat and Back to Work hold the player at their own stations.
local function otherStationBusy()
    for _, name in ipairs({ 'TakeASeat', 'BackToWork' }) do
        local api = I[name]
        if api and api.isBusy then
            if api.isBusy() == true then return true end
        end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- THE STATIONS' KEYS
-- ---------------------------------------------------------------------------
local function amount(v)
    if type(v) == 'number' then return v end
    return v and 1 or 0
end

-- THE MAST. Move Forward held hauls the sail up, Move Backward lets it down;
-- at the tiller too when nobody can walk her deck under way (no pin bridge).
local HAUL_CLIP = { [1] = 'pwropeup', [-1] = 'pwropedwn' }

local function haulPose(dir)
    local want = stationKind == 'mast' and HAUL_CLIP[dir] or nil
    if want == haulClip then return end
    if haulClip then animation.cancel(self, haulClip) end
    haulClip = nil
    if want and animation.hasGroup(self, want) then
        animation.playBlended(self, want, {
            priority = animation.PRIORITY.Scripted, blendMask = animation.BLEND_MASK.UpperBody,
            loops = -1, forceLoop = true, autoDisable = false,
        })
        haulClip = want
    end
end

local function canHaul()
    return stationKind == 'mast' or (stationKind == 'tiller' and not canWalk)
end

local function sendSail()
    local dir = 0
    if canHaul() and not I.UI.getMode() and not otherStationBusy() then
        dir = util.clamp(held.forward - held.back, -1, 1)
        dir = (dir > 0.5 and 1) or (dir < -0.5 and -1) or 0
    end
    if dir ~= hauling then
        hauling = dir
        if here then
            core.sendGlobalEvent(EV.SAIL, { player = self.object, shipId = here.entry.id, dir = dir })
        end
    end
    haulPose(dir)
end

-- THE TILLER. Move Left / Right: the rudder; Move Backward: back her.
local function sendHelm()
    if stationKind ~= 'tiller' then return end
    local rudder = util.clamp(held.right - held.left, -1, 1)
    local back = held.back > 0.5
    if rudder ~= sentRudder or back ~= sentBack then
        sentRudder, sentBack = rudder, back
        core.sendGlobalEvent(EV.HELM, { player = self.object, rudder = rudder, back = back })
    end
    local turn = (rudder > 0 and 1) or (rudder < 0 and -1) or 0
    if turn ~= poseTurn then
        poseTurn = turn
        self.object:sendEvent(POSE.HELM, { turn = turn, throttle = 0, fast = false })
    end
end

local function onKeys()
    if not stationKind then return end
    sendHelm()
    sendSail()
end

input.registerActionHandler('MoveForward',  async:callback(function(v) held.forward = amount(v); onKeys() end))
input.registerActionHandler('MoveBackward', async:callback(function(v) held.back    = amount(v); onKeys() end))
input.registerActionHandler('MoveLeft',     async:callback(function(v) held.left    = amount(v); onKeys() end))
input.registerActionHandler('MoveRight',    async:callback(function(v) held.right   = amount(v); onKeys() end))

local sneakDown = false
input.registerActionHandler('Sneak', async:callback(function(v)
    local on = amount(v) > 0.5
    if on == sneakDown then return end
    sneakDown = on
    core.sendGlobalEvent(EV.SNEAK, { player = self.object, on = on })
end))

local function seedHeld()
    held.forward = input.isActionPressed(input.ACTION.MoveForward) and 1 or 0
    held.back    = input.isActionPressed(input.ACTION.MoveBackward) and 1 or 0
    held.left    = input.isActionPressed(input.ACTION.MoveLeft) and 1 or 0
    held.right   = input.isActionPressed(input.ACTION.MoveRight) and 1 or 0
end

-- Activate while locked at a station leaves it, wherever you look (the
-- engine's activation of the hull does too, when you look at her; the
-- global script counts one).
input.registerTriggerHandler('Activate', async:callback(function()
    if stationKind and not I.UI.getMode() then
        core.sendGlobalEvent(EV.LEAVE_HELM, { player = self.object })
    end
end))

-- ---------------------------------------------------------------------------
-- WHERE YOU STAND ABOARD
-- ---------------------------------------------------------------------------
local function rosterEntry(obj)
    if not obj then return nil end
    for _, s in ipairs(roster) do if s.object == obj then return s end end
    return nil
end

-- A hull's heading from its rotation, which the global script sets as
-- rotateZ(YAW_SIGN * (heading + yawOffset)), then heel: the Z angle of a
-- ZYX decomposition is that first turn.
local YAW_SIGN = (util.transform.rotateZ(0.5):getYaw() > 0) and 1 or -1
local function headingOf(obj, hull)
    return (YAW_SIGN * obj.rotation:getYaw() - hull.yawOffset) % (2 * math.pi)
end

local function look()
    if #roster == 0 then here = nil; return end
    local p = self.position
    local hit = nearby.castRay(p + util.vector3(0, 0, 40), p - util.vector3(0, 0, FOOTING_REACH),
        { collisionType = nearby.COLLISION_TYPE.World, ignore = self.object })
    local entry = hit.hit and rosterEntry(hit.hitObject)
    if stationKind and here and not entry then return end   -- locked: keep the station
    if not entry then here = nil; return end
    local hull = hulls.HULLS[entry.hullId]
    local o = entry.object.position
    local lx, ly = logic.toShip(o.x, o.y, headingOf(entry.object, hull), p.x, p.y)
    local zone = logic.zoneAt(hull, lx, ly, p.z - o.z)
    if stationKind then zone = stationKind end
    here = { entry = entry, hull = hull, zone = zone }
end

-- ---------------------------------------------------------------------------
-- THE STATION CARD (SharedTooltip)
-- ---------------------------------------------------------------------------
-- SharedTooltip draws item cards; a station is shown as one with its name
-- and a custom line, built on a vanilla misc record that is always there.
-- Without SharedTooltip, a plain box says the same.
local CARD_ITEMS = {
    mast = { 'misc_de_cloth10', 'misc_com_bucket_01' },
    tiller = { 'misc_com_wood_spoon_02', 'misc_com_bucket_01' },
    anchor = { 'misc_com_iron_ladle', 'misc_com_bucket_01' },
}
local card, cardKey = nil, nil

local function cardItem(zone)
    for _, id in ipairs(CARD_ITEMS[zone] or {}) do
        if types.Miscellaneous.records[id] then return id end
    end
    return nil
end

local function hideCard()
    if card then card:destroy(); card = nil end
    cardKey = nil
end

local function anchoredNow()
    if sailing and status then return status.anchored == true end
    return true
end

local function sailsNow()
    if sailing and status then return status.sails or 0 end
    return here and (sailsOf[here.entry.id] or here.entry.sails) or 0
end

local function cardText(zone)
    local name = l10n('zone_' .. zone)
    local line
    local sails = math.floor(sailsNow() + 0.5)
    if zone == 'mast' then
        line = stationKind == 'mast' and l10n('zone_mast_held', { sails = sails })
            or l10n('zone_mast_take', { sails = sails })
    elseif zone == 'tiller' then
        line = stationKind == 'tiller' and l10n(canWalk and 'zone_tiller_held' or 'zone_tiller_held_haul',
            { sails = sails }) or l10n('zone_tiller_take')
    elseif zone == 'anchor' then
        line = anchoredNow() and l10n('zone_anchor_weigh') or l10n('zone_anchor_drop')
    end
    return name, line
end

-- SharedTooltip's custom line is one line of text; the rest of a card's
-- lines go through its line chain, which every tooltip runs, so ours answer
-- only on our own cards (context.source).
local CARD_SOURCE = 'WhyWalkFleet'
local MAX_LINES = 4
local linesRegistered = false
local function registerLines(ST)
    if linesRegistered or not ST.registerLine then return end
    linesRegistered = true
    for i = 2, MAX_LINES do
        ST.registerLine {
            id = 'WhyWalkFleet_line' .. i, priority = 900 + i,
            func = function(ctx)
                if ctx.source ~= CARD_SOURCE or not ctx.fleetLines then return nil end
                return ctx.fleetLines[i]
            end,
        }
    end
end

local function splitLines(text)
    local out = {}
    for l in (text .. '\n'):gmatch('(.-)\n') do
        if l ~= '' and #out < MAX_LINES then out[#out + 1] = l end
    end
    return out
end

local function showCard(zone)
    local name, line = cardText(zone)
    local key = zone .. '|' .. name .. '|' .. line
    if key == cardKey and card then return end
    hideCard()
    cardKey = key
    local inner
    local ST = I.SharedTooltip
    local item = cardItem(zone)
    if ST and ST.createLayout and item then
        local lines = splitLines(line)
        registerLines(ST)
        inner = ST.createLayout(item, { name = name, value = 0, weight = 0, customLine = lines[1] },
            nil, { source = CARD_SOURCE, fleetLines = lines })
    end
    if not inner then
        inner = {
            template = I.MWUI.templates.boxTransparent,
            content = ui.content {
                { template = I.MWUI.templates.padding, content = ui.content {
                    { type = ui.TYPE.Flex, props = { arrange = ui.ALIGNMENT.Center }, content = ui.content {
                        { type = ui.TYPE.Text, template = I.MWUI.templates.textHeader, props = { text = name } },
                        { type = ui.TYPE.Text, template = I.MWUI.templates.textNormal,
                          props = { text = line, multiline = true, textAlignH = ui.ALIGNMENT.Center } },
                    } },
                } },
            },
        }
    end
    -- the card itself goes on the HUD layer (a plain wrapper widget would
    -- have no size, and clip it away)
    local props = {}
    for k, v in pairs(inner.props or {}) do props[k] = v end
    props.relativePosition = util.vector2(0.5, 0.58)
    props.anchor = util.vector2(0.5, 0)
    props.position = nil
    inner.props = props
    inner.layer = 'HUD'
    card = ui.create(inner)
end

local function updateCard()
    local zone = here and here.zone
    local hudOn = I.UI.isHudVisible()
    if not zone or not setting('zoneTooltips', true) or I.UI.getMode() or not hudOn then
        return hideCard()
    end
    showCard(zone)
end

-- ---------------------------------------------------------------------------
-- THE HUD (under way)
-- ---------------------------------------------------------------------------
local hud = nil
local lastHudStatus = nil
local hudDrag = nil      -- { from = mouse position at press, x, y = HUD position then }

local function hudText(s)
    local lines = {}
    if setting('hudLineName', true) then
        local mode = s.anchored and l10n('hud_anchored') or (s.reverse and l10n('hud_astern') or '')
        lines[#lines + 1] = string.format('%s   %s', s.name or '', mode)
    end
    if setting('hudLineHelm', true) then
        lines[#lines + 1] = l10n('hud_line', {
            sails = math.floor(s.sails + 0.5),
            rudder = logic.rudderText(s.rudder),
            speed = string.format('%.1f', s.speedf),
            ups = math.floor(logic.unitsPerSecond(s.speedf) + 0.5),
        })
    end
    if setting('hudLineWind', true) and s.windFrom and s.offWind then
        -- the wind against the bow: where it comes from, and the point of sail
        lines[#lines + 1] = l10n('hud_wind', {
            bearing = l10n('bearing_' .. windm.bearing(s.heading, s.windFrom)),
            speed = string.format('%.1f', s.windSpeed or 0),
            off = math.floor(s.offWind + 0.5),
            point = l10n('point_' .. (s.point or 'beam_reach')),
            mult = string.format('%.2f', s.windMult or 1),
        })
    end
    if setting('hudLineHull', true) then
        lines[#lines + 1] = l10n('hud_hull', { hp = s.hp, durability = s.durability,
                                      crew = s.crew, crewWanted = s.crewWanted })
    end
    return table.concat(lines, '\n')
end

local function hideHud()
    if hud then hud:destroy(); hud = nil end
end

-- Where the HUD sits: settings hudX / hudY, percent of the screen. The
-- anchor follows the position (0 % pins its left or top edge, 100 % its
-- right or bottom), so it stays on screen wherever it is put. Unlocked, it
-- sits on the Modal layer and a left-button drag (with any menu open, so the
-- cursor shows) moves it, saving on release, as FLOW 1.4's debug HUD and
-- TimeHUD do. Locked, it is back on the HUD layer and takes no clicks.
local function hudPos()
    local x = math.max(0, math.min(100, tonumber(setting('hudX', 50)) or 50)) / 100
    local y = math.max(0, math.min(100, tonumber(setting('hudY', 97)) or 97)) / 100
    if hudDrag then x, y = hudDrag.x, hudDrag.y end
    return x, y
end

local showHud
local function hudEvents()
    if setting('hudLocked', true) then return nil end
    local function screen()
        return ui.screenSize()
    end
    return {
        mousePress = async:callback(function(e)
            if e.button ~= 1 then return end
            local x, y = hudPos()
            hudDrag = { from = e.position, x0 = x, y0 = y, x = x, y = y }
        end),
        mouseMove = async:callback(function(e)
            if not hudDrag then return end
            local sz = screen()
            local d = e.position - hudDrag.from
            hudDrag.x = math.max(0, math.min(1, hudDrag.x0 + d.x / sz.x))
            hudDrag.y = math.max(0, math.min(1, hudDrag.y0 + d.y / sz.y))
            if lastHudStatus then showHud(lastHudStatus) end
        end),
        mouseRelease = async:callback(function(e)
            if not hudDrag or e.button ~= 1 then return end
            local x, y = hudDrag.x, hudDrag.y
            hudDrag = nil
            settings:set('hudX', math.floor(x * 1000 + 0.5) / 10)
            settings:set('hudY', math.floor(y * 1000 + 0.5) / 10)
        end),
    }
end

showHud = function(s)
    lastHudStatus = s
    if not setting('hudShow', true) then return hideHud() end
    if not I.UI.isHudVisible() then return hideHud() end
    local text = hudText(s)
    if text == '' then return hideHud() end
    local x, y = hudPos()
    local locked = setting('hudLocked', true)
    local size = math.floor(tonumber(setting('hudTextSize', 16)) or 16)
    local boxed = setting('hudBackground', true) or not locked
    local layout = {
        layer = locked and 'HUD' or 'Modal',
        -- text only: a Flex sizes itself to the text (a bare widget has no size)
        type = (not boxed) and ui.TYPE.Flex or nil,
        template = boxed and I.MWUI.templates.boxTransparent or nil,
        props = { relativePosition = util.vector2(x, y), anchor = util.vector2(x, y) },
        events = hudEvents(),
        content = ui.content {
            { type = ui.TYPE.Text, template = I.MWUI.templates.textNormal,
              props = { text = text, multiline = true, textSize = size,
                        textAlignH = ui.ALIGNMENT.Center } },
        },
    }
    if hud then hud.layout = layout; hud:update() else hud = ui.create(layout) end
end

-- ---------------------------------------------------------------------------
-- THE HARBOUR MENU
-- ---------------------------------------------------------------------------
local menu = nil
local menuRows = nil

local function closeMenu()
    if menu then menu:destroy(); menu = nil end
    menuRows = nil
    if I.UI.getMode() == 'Interface' then I.UI.setMode() end
end

local SAIL_OUT = 1500   -- the clear water a new mooring needs ahead of the bow

local function clearAhead(hull, x, y, heading, water)
    local bx, by = logic.toWorld(x, y, heading, 0, hull.ship.bowY)
    local fx, fy = math.sin(heading), math.cos(heading)
    local from = util.vector3(bx, by, water + 60)
    local res = nearby.castRay(from, from + util.vector3(fx, fy, 0) * SAIL_OUT,
        { collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap,
          ignore = self.object })
    if res.hit then return false end
    for _, f in ipairs({ 0.5, 1 }) do
        local bed = core.land.getHeightAt(util.vector3(bx + fx * SAIL_OUT * f, by + fy * SAIL_OUT * f, 0), self.cell)
        if bed and logic.isShoal(hull, water - bed) then return false end
    end
    return true
end

-- The mooring search. Returns x, y, heading, or nil.
local function findMooring(hull)
    local cell = self.cell
    if not cell or not cell.isExterior or not cell.hasWater then return nil end
    local water = cell.waterLevel or 0
    local p = self.position
    local up = util.vector3(0, 0, 1)
    local others = {}
    for _, r in ipairs(roster) do
        if r.object and r.object:isValid() and hulls.HULLS[r.hullId] then
            others[#others + 1] = { x = r.object.position.x, y = r.object.position.y, hull = hulls.HULLS[r.hullId] }
        end
    end
    for _, c in ipairs(logic.mooringCandidates(p.x, p.y)) do
        local ok = logic.clearOfOthers(hull, c.x, c.y, others)
        local depths = {}
        local pts = logic.outlinePoints(hull, c.x, c.y, c.heading)
        for i, q in ipairs(pts) do
            local bed = core.land.getHeightAt(util.vector3(q.x, q.y, 0), cell)
            depths[i] = bed and (water - bed) or nil
        end
        if ok and not logic.deepEnough(hull, depths) then ok = false end
        if ok then
            for _, q in ipairs(pts) do
                local top = util.vector3(q.x, q.y, water + 900)
                local hit = nearby.castRay(top, top - up * 920,
                    { collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.Actor,
                      ignore = self.object })
                if hit.hit then ok = false; break end
            end
        end
        if ok then
            -- room to sail out: clear water ahead of the bow, one way or the other
            for _, heading in ipairs({ c.heading, (c.heading + math.pi) % (2 * math.pi) }) do
                if clearAhead(hull, c.x, c.y, heading, water) then return c.x, c.y, heading end
            end
        end
    end
    return nil
end

local function buy(offer, shipmaster)
    local hull = hulls.HULLS[offer.hullId]
    if not hull then return end
    local x, y, heading = findMooring(hull)
    if not x then return ui.showMessage(l10n('msg_no_mooring')) end
    core.sendGlobalEvent(EV.BUY, { player = self.object, hullId = offer.hullId,
        x = x, y = y, heading = heading, shipmaster = shipmaster })
end

local function choose(row)
    if not row then return end
    local shipmaster = row.shipmaster
    closeMenu()
    if row.kind == 'buy' then
        buy(row.offer, shipmaster)
    elseif row.kind then
        core.sendGlobalEvent(EV.HARBOUR, { player = self.object, action = row.kind,
            shipId = row.shipId, shipmaster = shipmaster })
    end
end

local function menuLine(i, text, enabled)
    local row = menuRows[i]
    return {
        type = ui.TYPE.Text,
        template = enabled and I.MWUI.templates.textNormal or I.MWUI.templates.textHeader,
        props = { text = string.format('%d.  %s', i, text) },
        events = enabled and { mouseClick = async:callback(function() choose(row) end) } or nil,
    }
end

local function onOpenHarbour(data)
    if not data then return end
    closeMenu()
    menuRows = {}
    local lines = {}
    local gold = data.gold or 0
    local function add(row, text, enabled)
        row.shipmaster = data.shipmaster
        menuRows[#menuRows + 1] = row
        lines[#lines + 1] = menuLine(#menuRows, text, enabled)
    end
    for _, o in ipairs(data.offers or {}) do
        add({ kind = 'buy', offer = o },
            l10n('menu_buy', { name = o.name, price = o.price, crew = o.crew }), o.price <= gold)
    end
    for _, s in ipairs(data.ships or {}) do
        if s.repair and s.repair > 0 then
            add({ kind = 'repair', shipId = s.id }, l10n('menu_repair', { name = s.name, price = s.repair }),
                s.repair <= gold)
        end
        add({ kind = 'sell', shipId = s.id }, l10n('menu_sell', { name = s.name, price = s.sell }), not s.sailing)
    end
    add({ kind = nil }, l10n('menu_close'), true)

    local content = {
        { type = ui.TYPE.Text, template = I.MWUI.templates.textHeader,
          props = { text = l10n('menu_title', { gold = gold }) } },
        { type = ui.TYPE.Text, template = I.MWUI.templates.textNormal,
          props = { text = data.wind and l10n('menu_wind', { quarter = l10n('quarter_' .. data.wind.quarter),
              speed = string.format('%.1f', data.wind.speed or 0) }) or '' } },
        { props = { size = util.vector2(0, 8) } },
    }
    for _, l in ipairs(lines) do content[#content + 1] = l end
    I.UI.setMode('Interface', { windows = {} })
    menu = ui.create {
        layer = 'Windows',
        template = I.MWUI.templates.boxSolidThick,
        props = { relativePosition = util.vector2(0.5, 0.5), anchor = util.vector2(0.5, 0.5) },
        content = ui.content {
            { type = ui.TYPE.Flex, props = { arrange = ui.ALIGNMENT.Start },
              content = ui.content {
                  { template = I.MWUI.templates.padding,
                    content = ui.content { { type = ui.TYPE.Flex, content = ui.content(content) } } },
              } },
        },
    }
end

local function onUiModeChanged(data)
    if menu and data and data.newMode ~= 'Interface' then
        if menu then menu:destroy(); menu = nil end
        menuRows = nil
    end
end

-- ---------------------------------------------------------------------------
-- THE ROSTER
-- ---------------------------------------------------------------------------
local function onRoster(data)
    roster = (data and data.ships) or {}
    for _, s in ipairs(roster) do sailsOf[s.id] = s.sails end
end

local function onSails(data)
    if data and data.shipId then sailsOf[data.shipId] = data.sails end
end

-- ---------------------------------------------------------------------------
-- THE STATIONS AND THE SESSION
-- ---------------------------------------------------------------------------
local function onHelmTaken(data)
    if otherStationBusy() then
        return core.sendGlobalEvent(EV.LEAVE_HELM, { player = self.object })
    end
    stationKind = (data and data.station) or 'tiller'
    canWalk = not (data and data.canWalk == false)
    flowYield(true)
    lockControls(true)
    seedHeld()
    sentRudder, sentBack, poseTurn, hauling = nil, nil, nil, 0
    self.object:sendEvent(POSE.START, { stance = 'stand' })
    look()
    onKeys()
    say(stationKind == 'mast' and 'msg_mast' or 'msg_helm')
end

local function onHelmLeft()
    held.forward, held.back = 0, 0
    sendSail()
    stationKind = nil
    haulPose(0)
    lockControls(false)
    lastFooting = nil
    self.object:sendEvent(POSE.STOP, {})
    if not sailing then flowYield(false) end
    look()
end

local function onUnderWay(data)
    sailing = true
    vessel, hullId = data and data.object, data and data.hullId
    flowYield(true)
end

local function onSessionEnded()
    sailing = false
    vessel, hullId, status = nil, nil, nil
    if not stationKind then flowYield(false) end
    hideHud()
end

local function onStatus(data)
    status = data
    if data and data.shipId then sailsOf[data.shipId] = data.sails end
    if sailing and data then showHud(data) end
end

local function onRescued()
    say('msg_rescued')
    lastFooting = nil
end

-- What the player stands on, while walking a deck under way.
local function reportFooting()
    if not sailing or stationKind or not (vessel and vessel:isValid()) then return end
    local p = self.position
    local hit = nearby.castRay(p + util.vector3(0, 0, 40), p - util.vector3(0, 0, FOOTING_REACH),
        { collisionType = nearby.COLLISION_TYPE.World, ignore = self.object })
    local onVessel = hit.hit and hit.hitObject ~= nil and hit.hitObject == vessel
    local swimming = types.Actor.isSwimming(self)
    local key = (onVessel and 'v' or '-') .. (swimming and 's' or '-')
    if key == lastFooting then return end
    lastFooting = key
    core.sendGlobalEvent(EV.FOOTING, { onVessel = onVessel, swimming = swimming })
end

-- The bumper: anything solid ahead within the contact distance, or the bed
-- shallower than the hull draws.
local function bumper()
    local s = status
    if not (sailing and s and vessel and vessel:isValid() and hullId) then return end
    if math.abs(s.speedf) <= logic.TUNING.restSpeed then return end
    local hull = hulls.HULLS[hullId]
    local o = vessel.position
    local water = (self.cell and self.cell.waterLevel) or 0
    local contact = logic.contactDistance(s.speedf)
    local hit, ground = false, false
    local z = water + 60
    for _, r in ipairs(logic.bumperRays(hull, o.x, o.y, s.heading, s.speedf)) do
        local from = util.vector3(r.x, r.y, z)
        local to = from + util.vector3(r.dx, r.dy, 0) * r.len
        local res = nearby.castRay(from, to, {
            collisionType = nearby.COLLISION_TYPE.World + nearby.COLLISION_TYPE.HeightMap,
            ignore = vessel })
        if res.hit and res.hitObject ~= self.object then
            local d = (res.hitPos - from):length() - r.back
            if d <= contact then
                hit = true
                print(string.format('[WhyWalk Fleet] bumper: %s %.0f ahead',
                    res.hitObject and res.hitObject.recordId or 'terrain', d))
                break
            end
        end
    end
    if not hit and self.cell and self.cell.isExterior then
        for _, q in ipairs(logic.soundings(hull, o.x, o.y, s.heading, s.speedf)) do
            local bed = core.land.getHeightAt(util.vector3(q.x, q.y, 0), self.cell)
            if bed and logic.isShoal(hull, water - bed) then
                ground = true
                print(string.format('[WhyWalk Fleet] bumper: aground, %.0f deep', water - bed))
                break
            end
        end
    end
    if hit or ground then
        core.sendGlobalEvent(EV.BUMPER, { player = self.object, hit = hit, ground = ground })
    end
end

local function onUpdate(dt)
    lookT = lookT - dt
    if lookT <= 0 then
        lookT = LOOK_PERIOD
        look()
        updateCard()
    end
    if not sailing then return end
    reportFooting()
    bumperT = bumperT - dt
    if bumperT <= 0 then
        bumperT = BUMPER_PERIOD
        bumper()
    end
end

local function onKeyPress(key)
    if menuRows and key.symbol and key.symbol:match('^%d$') then
        local n = tonumber(key.symbol)
        if n and n >= 1 and menuRows[n] then choose(menuRows[n]) end
    end
end

settings:subscribe(async:callback(function(_, key)
    if key == nil or key == 'anchorAnywhere' or key == 'windSource' or key == 'blacklist' then sendSettings() end
    if (key == nil or tostring(key):find('^hud')) and sailing and lastHudStatus then
        -- the layer changes with the lock: build it afresh
        hideHud(); showHud(lastHudStatus)
    end
    if key == nil or key == 'zoneTooltips' then hideCard() end
end))

-- ---------------------------------------------------------------------------
-- SAVE / LOAD
-- ---------------------------------------------------------------------------
local function onSave()
    return { controlsLocked = controlsLocked }
end

local function onLoad(data)
    -- a voyage does not survive a load (the global script anchors her), and
    -- nobody stays at a station
    controlsLocked = data and data.controlsLocked == true or false
    lockControls(false)
    -- a 2026-11-26 save, saved standing at the mast, held combat controls
    if data and data.combatLocked then I.Controls.overrideCombatControls(false) end
    sailing, stationKind, vessel, hullId, status = false, nil, nil, nil, nil
    lastFooting, menu, menuRows, hud, card, cardKey, here = nil, nil, nil, nil, nil, nil, nil
    hauling, haulClip = 0, nil
    flowYielded = true
    flowYield(false)
    self.object:sendEvent(POSE.STOP, {})
    core.sendGlobalEvent(EV.SNEAK, { player = self.object, on = false })
    sendSettings()
end

return {
    eventHandlers = {
        Fleet_OpenHarbour   = onOpenHarbour,
        Fleet_Roster        = onRoster,
        Fleet_HelmTaken     = onHelmTaken,
        Fleet_HelmLeft      = onHelmLeft,
        Fleet_UnderWay      = onUnderWay,
        Fleet_SessionEnded  = onSessionEnded,
        Fleet_Status        = onStatus,
        Fleet_Sails         = onSails,
        Fleet_Message       = onMessage,
        Fleet_Rescued       = onRescued,
        UiModeChanged       = onUiModeChanged,
    },
    engineHandlers = {
        onUpdate   = onUpdate,
        onKeyPress = onKeyPress,
        onSave     = onSave,
        onLoad     = onLoad,
        onInit     = sendSettings,
    },
}
