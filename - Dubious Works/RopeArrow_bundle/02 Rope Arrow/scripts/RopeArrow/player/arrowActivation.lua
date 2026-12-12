---@omw-context player

-- Activate on a stuck rope arrow (owner decision 2026-10-03). OpenMW activates
-- whatever is under the crosshair, and this mod grabs the rope on the same
-- press. While the player is not on a rope, a press aimed at a rope arrow
-- belongs to the arrow and grabs nothing. With arrowActivation "pick_up",
-- OpenMW picks the arrow up. With "ask", GLOBAL holds OpenMW's pick-up of the
-- rope's own arrow and this module asks: climb the rope, or pick it up.
local ArrowActivation = {}

function ArrowActivation.new(dependencies)
    local async = require("openmw.async")
    local camera = require("openmw.camera")
    local core = require("openmw.core")
    local I = require("openmw.interfaces")
    local nearby = require("openmw.nearby")
    local self = require("openmw.self")
    local types = require("openmw.types")
    local util = require("openmw.util")
    local anchorProvider = require("scripts.ArrowStick.anchorProvider")
    local constants = require("scripts.RopeArrow.shared.constants")
    local contracts = require("scripts.RopeArrow.shared.contracts")
    local bump, now = dependencies.bump, dependencies.now

    -- The press this script saw aimed at the rope's own arrow, until GLOBAL
    -- answers; the open window; a choice waiting for the world to run again.
    local pressedArrow = nil
    local window = nil
    local pendingChoice = nil

    -- World::getFocusObject: iMaxActivateDist, plus Telekinesis for items,
    -- measured past the third-person camera distance.
    local function activationReach()
        local reach = core.getGMST("iMaxActivateDist")
        assert(type(reach) == "number", "OpenMW has no iMaxActivateDist")
        local telekinesis = types.Actor.activeEffects(self)
            :getEffect(core.magic.EFFECT_TYPE.Telekinesis).magnitude
        return reach + telekinesis * constants.TELEKINESIS_UNITS_PER_FOOT
            + camera.getThirdPersonDistance()
    end

    -- The engine's focus test: the first rendered object under the crosshair
    -- within reach, the player ignored. A rendering ray is allowed here: the
    -- Activate trigger runs while OpenMW processes input.
    local function aimedObject()
        local from = camera.getPosition()
        local direction = camera.viewportToWorldVector(util.vector2(0.5, 0.5))
        local reach = activationReach()
        local to = util.vector3(from.x + direction.x * reach, from.y + direction.y * reach,
            from.z + direction.z * reach)
        local result = nearby.castRenderingRay(from, to, { ignore = { self.object } })
        return result.hit and result.hitObject or nil
    end

    local function closeWindow()
        local open = window
        window = nil
        if open ~= nil then
            open.element:destroy()
        end
        return open
    end

    local function choose(choice)
        local open = closeWindow()
        if open == nil then
            return
        end
        I.UI.removeMode(I.UI.MODE.Interface)
        -- The window paused the world; the choice is carried out once it runs.
        pendingChoice = { choice = choice, ropeId = open.ropeId, generation = open.generation }
        bump("arrowChoicesMade")
    end

    -- The settings menu's padded box with a click handler.
    local function button(ui, templates, label, choice)
        return {
            template = templates.box,
            content = ui.content({
                {
                    template = templates.padding,
                    content = ui.content({
                        { template = templates.textNormal, props = { text = label } },
                    }),
                },
            }),
            events = { mouseClick = async:callback(function() choose(choice) end) },
        }
    end

    local function openWindow(press)
        local ui = require("openmw.ui")
        local templates = I.MWUI.templates
        window = { ropeId = press.ropeId, generation = press.generation }
        window.element = ui.create({
            layer = "Windows",
            -- boxSolid is a Container template.
            type = ui.TYPE.Container,
            template = templates.boxSolid,
            props = { relativePosition = util.vector2(0.5, 0.5), anchor = util.vector2(0.5, 0.5) },
            content = ui.content({
                {
                    template = templates.padding,
                    content = ui.content({
                        {
                            type = ui.TYPE.Flex,
                            props = { arrange = ui.ALIGNMENT.Center },
                            content = ui.content({
                                button(ui, templates, "Climb rope", "climb"),
                                { template = templates.interval },
                                button(ui, templates, "Pick up arrow", "pick_up"),
                            }),
                        },
                    }),
                },
            }),
        })
        I.UI.addMode(I.UI.MODE.Interface, { windows = {} })
        bump("arrowChoiceWindows")
    end

    local api = {}

    -- On an Activate press while not on a rope: true when the press belongs to
    -- a rope arrow under the crosshair, so the rope must not be grabbed.
    function api.takePress(descriptor)
        pressedArrow = nil
        if window ~= nil then
            return true
        end
        if descriptor == nil then
            return false
        end
        local object = aimedObject()
        if object == nil
            or anchorProvider.normalizedRecordId(object.recordId) ~= constants.ROPE_ARROW_RECORD_ID
        then
            return false
        end
        if object == descriptor.anchor then
            pressedArrow = { ropeId = descriptor.ropeId, generation = descriptor.generation, at = now() }
        end
        bump("arrowActivationPresses")
        return true
    end

    -- GLOBAL held OpenMW's pick-up of the rope's arrow. Ask only for the press
    -- this script saw aimed at that arrow while not on a rope.
    function api.onChoiceRequest(payload, idle)
        local press = pressedArrow
        pressedArrow = nil
        local request = contracts.validateArrowChoice(payload)
        if request == nil or press == nil or not idle or window ~= nil
            or request.ropeId ~= press.ropeId or request.generation ~= press.generation
            or now() - press.at > constants.ARROW_PRESS_MAX_AGE
        then
            bump("arrowChoiceRequestsIgnored")
            return
        end
        openWindow(press)
    end

    -- Escape, or anything else that leaves the Interface mode, cancels.
    function api.onUiModeChanged(data)
        if window ~= nil and (type(data) ~= "table" or data.newMode ~= I.UI.MODE.Interface) then
            closeWindow()
            bump("arrowChoicesCancelled")
        end
    end

    -- The choice to carry out, once the world runs again.
    function api.takeChoice(paused)
        if pendingChoice == nil or paused then
            return nil
        end
        local choice = pendingChoice
        pendingChoice = nil
        return choice
    end

    function api.status()
        return {
            arrowChoiceOpen = window ~= nil,
            arrowChoicePending = pendingChoice and pendingChoice.choice or nil,
        }
    end

    return api
end

return ArrowActivation
