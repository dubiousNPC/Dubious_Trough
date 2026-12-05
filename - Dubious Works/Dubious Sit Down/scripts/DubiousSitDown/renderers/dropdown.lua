---@diagnostic disable: missing-fields
---@omw-context menu
-- Drop-down list settings renderer, written in the style of Bor's Drop-in Utils
-- (https://github.com/OpenMW-Mod-Collection/DropinUtils), which has no
-- drop-down of its own. Free to reuse; rename the key if you edit it, as the
-- Drop-in Utils README asks, so two different copies never override each other.
local I = require("openmw.interfaces")
local core = require("openmw.core")
local async = require("openmw.async")
local ui = require("openmw.ui")
local util = require("openmw.util")
local ambient = require("openmw.ambient")

local RENDERER_KEY = 'DubiousSitDown_dropdown_V1'

-- ============================================================================
-- USAGE (settings config entry):
--   {
--      key = 'FAVOURITE',
--      name = 'Favourite',
--      renderer = 'DubiousSitDown_dropdown_V1',
--      default = 'optionA',
--      argument = {
--         items = { 'optionA', 'optionB', 'optionC' },  -- REQUIRED, stored values
--         l10n = 'MyMod',   -- OPTIONAL, items are looked up as l10n keys
--         width = 170,      -- OPTIONAL, default 170 (the settings page's value column is narrow)
--      },
--   },
-- RESULTING STORED VALUE: one of argument.items (a string)
-- ============================================================================

local ROW_HEIGHT = 18
local ARROW = ui.texture({ path = 'textures/omw_menu_scroll_down.dds' })

local function colorFromGMST(gmst)
   local s = core.getGMST(gmst)
   local n = {}
   for part in tostring(s):gmatch('([^,]+)') do
      if #n == 3 then break end
      n[#n + 1] = (tonumber(part:match('^%s*(.-)%s*$')) or 0) / 255
   end
   return util.color.rgb(n[1] or 1, n[2] or 1, n[3] or 1)
end

local NORMAL = colorFromGMST('fontcolor_color_normal')
local OVER = colorFromGMST('fontcolor_color_normal_over')
local ACTIVE = colorFromGMST('fontcolor_color_active')

local function text(label, color)
   return ui.create {
      template = I.MWUI.templates.textNormal,
      props = {
         text = label,
         textColor = color,
         relativePosition = util.vector2(0, 0.5),
         anchor = util.vector2(0, 0.5),
      },
   }
end

-- A fixed-width cell, so the header and every row are the same width and the
-- open list lines up under the header instead of overflowing the page.
local function hoverable(widget, rest, width, onClick)
   return {
      type = ui.TYPE.Widget,
      props = { size = util.vector2(width, ROW_HEIGHT) },
      content = ui.content { widget },
      events = {
         focusGain = async:callback(function()
            widget.layout.props.textColor = OVER; widget:update()
         end),
         focusLoss = async:callback(function()
            widget.layout.props.textColor = rest; widget:update()
         end),
         mouseClick = async:callback(function()
            ambient.playSound('menu click', {})
            onClick()
         end),
      },
   }
end

I.Settings.registerRenderer(RENDERER_KEY, function(value, set, args)
   args = args or {}
   local items = args.items or {}
   local width = args.width or 170
   local translate = args.l10n and core.l10n(args.l10n) or function(k) return k end
   local open = false

   -- One element owns the whole widget, so opening and closing only rebuild it.
   local root = ui.create {
      type = ui.TYPE.Flex,
      props = { horizontal = false, arrange = ui.ALIGNMENT.Start },
      content = ui.content {},
   }

   local rebuild

   local function header()
      local label = text(translate(tostring(value)), NORMAL)
      return {
         template = I.MWUI.templates.box,
         content = ui.content {
            {
               template = I.MWUI.templates.padding,
               content = ui.content {
                  {
                     type = ui.TYPE.Flex,
                     props = { horizontal = true, arrange = ui.ALIGNMENT.Center },
                     content = ui.content {
                        hoverable(label, NORMAL, width - 14, function() open = not open; rebuild() end),
                        {
                           type = ui.TYPE.Image,
                           props = { resource = ARROW, size = util.vector2(12, 12) },
                           events = {
                              mouseClick = async:callback(function()
                                 ambient.playSound('menu click', {})
                                 open = not open; rebuild()
                              end),
                           },
                        },
                     },
                  },
               },
            },
         },
      }
   end

   local function list()
      local rows = ui.content {}
      for _, item in ipairs(items) do
         local current = item == value
         local color = current and ACTIVE or NORMAL
         local label = text(translate(item), color)
         rows:add(hoverable(label, color, width, function()
            open = false
            if item ~= value then
               value = item
               set(item)
            end
            rebuild()
         end))
      end
      return {
         template = I.MWUI.templates.box,
         content = ui.content {
            {
               template = I.MWUI.templates.padding,
               content = ui.content {
                  { type = ui.TYPE.Flex, props = { horizontal = false }, content = rows },
               },
            },
         },
      }
   end

   rebuild = function()
      local content = ui.content { header() }
      if open then content:add(list()) end
      root.layout.content = content
      root:update()
   end

   rebuild()
   return {
      type = ui.TYPE.Flex,
      props = { horizontal = false, arrange = ui.ALIGNMENT.End },
      content = ui.content { root },
   }
end)
