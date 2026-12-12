---@omw-context global

local world = require("openmw.world")
local storage = require("openmw.storage")
local I = require("openmw.interfaces")
local core = require("openmw.core")
local types = require("openmw.types")

local IE = require("scripts.ArrowStick.utils.impactEffects")
local consts = require("scripts.ArrowStick.utils.consts")
local anchorProvider = require("scripts.ArrowStick.anchorProvider")
local anchorRegistry = assert(anchorProvider.newRegistry())

local settings = storage.globalSection("SettingsArrowStick")
local settingsImpactEffects = storage.globalSection("SettingsArrowStick_impactEffects")
local arrowDespawnScript = "scripts/ArrowStick/customArrow.lua"

local shotArrows = {}

local function placeOrdinaryArrow(data)
    local id = data.id
    local pos = data.position
    local rot = data.rotation
    local player = data.actor
    local waterPos = data.waterPos
    local hitWater = player.cell.waterLevel and pos.z < player.cell.waterLevel

    local material
    if I.impactEffects then
        material = IE.getMaterial(data.hitObj, hitWater)
        if settingsImpactEffects:get("impactEffects") then
            I.impactEffects.spawnEffect({
                material = material,
                hitPos = hitWater and waterPos or pos,
            })
        end
    end

    local waterCheck = hitWater and not settings:get("stickUnderwater")
    local materialCheck = material
        and settingsImpactEffects:get("checkMaterial")
        and consts.unstickableMaterials[material]
    local arrowSticked = not (waterCheck or materialCheck)

    local newArrow = world.createObject(id)
    newArrow:teleport(player.cell.name, pos, rot)
    if not arrowSticked then
        newArrow:setScale(0)
    end

    if arrowSticked and settings:get("despawnArrows") then
        newArrow:addScript(arrowDespawnScript)
        shotArrows[newArrow.id] = newArrow
    end

    core.sendGlobalEvent("ArrowStick_ArrowPlaced", {
        ---@diagnostic disable-next-line: assign-type-mismatch
        arrowSticked = arrowSticked,
        item = newArrow,
        -- for Impact Effects
        material = material,
    })
end

local function validObject(object)
    if object == nil then
        return false
    end
    local ok, result = pcall(function() return object:isValid() end)
    return ok and result == true
end

local function objectIsInstance(type_api, object)
    if type_api == nil or object == nil then
        return false
    end
    local ok, result = pcall(type_api.objectIsInstance, object)
    return ok and result == true
end

local function closePositions(left, right)
    left = anchorProvider.plainVector(left)
    right = anchorProvider.plainVector(right)
    if left == nil or right == nil then
        return false
    end
    local dx = left.x - right.x
    local dy = left.y - right.y
    local dz = left.z - right.z
    return dx * dx + dy * dy + dz * dz <= 1
end

local function registeredMaterial(data, hit_water)
    if not I.impactEffects then
        return nil
    end
    local ok, material = pcall(IE.getMaterial, data.hitObj, hit_water)
    if not ok then
        return nil
    end
    material = anchorProvider.sanitizeMaterial(material)
    if material ~= nil and settingsImpactEffects:get("impactEffects") then
        pcall(I.impactEffects.spawnEffect, {
            material = material,
            hitPos = hit_water and data.waterPos or data.position,
        })
    end
    return material
end

local function removeObject(object)
    if object ~= nil then
        pcall(function() object:remove() end)
    end
end

-- Registered shots log each step (davurphy/rope-arrow#49, B28), so a shot
-- that leaves no anchor says why. Ordinary arrows log nothing.
local function logShot(text, ...)
    print("Arrow Stick: " .. string.format(text, ...))
end

-- The timer payload is serialized data; read it without trusting its shape.
local function requestField(data, key)
    local request = data.anchorRequest
    return type(request) == "table" and rawget(request, key) or nil
end

local function shotName(data)
    local token = requestField(data, "shotToken")
    return type(token) == "string" and token or "(no token)"
end

local function describePoint(value)
    local point = anchorProvider.plainVector(value)
    if point == nil then return "(no position)" end
    return string.format("(%.0f, %.0f, %.0f)", point.x, point.y, point.z)
end

-- How late the placement runs against the impact time the shot predicted.
local function lateness(data, now)
    local fired_at = requestField(data, "firedAt")
    local flight_time = requestField(data, "estimatedFlightTime")
    if type(fired_at) ~= "number" or type(flight_time) ~= "number" or type(now) ~= "number" then
        return "unknown"
    end
    return string.format("%.2f s", now - (fired_at + flight_time))
end

local function placeRegisteredAnchor(data)
    local policy = anchorRegistry.policyFor(data.id)
    if policy == nil then
        logShot("shot %s placed no arrow: %s is not registered in GLOBAL.", shotName(data), tostring(data.id))
        return
    end

    local player = world.players[1]
    if player == nil
        or data.actor ~= player
        or not validObject(player)
        or not objectIsInstance(types.Player, player)
    then
        logShot("shot %s placed no arrow: its shooter is not the current player.", shotName(data))
        return
    end
    local space_key = anchorProvider.spaceKeyForCell(player.cell)
    if space_key == nil then
        logShot("shot %s placed no arrow: the player's space has no key.", shotName(data))
        return
    end
    local now = core.getSimulationTime()
    local request, request_refusal = anchorProvider.validatePlacementRequest(
        data.anchorRequest,
        {
            expectedSource = player,
            expectedRecordId = policy.recordId,
            currentSpaceKey = space_key,
            now = now,
        }
    )
    if request == nil then
        logShot("shot %s placed no arrow: its placement request is refused: %s (%s after its impact time).",
            shotName(data), tostring(request_refusal), lateness(data, now))
        return
    end
    if anchorProvider.normalizedRecordId(data.id) ~= request.recordId
        or not closePositions(data.position, request.position)
    then
        logShot("shot %s placed no arrow: the arrow %s at %s does not match the request's %s at %s.",
            shotName(data), tostring(data.id), describePoint(data.position), request.recordId,
            describePoint(request.position))
        return
    end

    if request.hitCategory == "static" then
        if not validObject(data.hitObj)
            or not objectIsInstance(types.Static, data.hitObj)
        then
            logShot("shot %s placed no arrow: the static it hit, %s, is gone or no longer a static.",
                shotName(data), tostring(data.hitObj))
            return
        end
    elseif data.hitObj ~= nil then
        logShot("shot %s placed no arrow: its terrain hit came with an object, %s.",
            shotName(data), tostring(data.hitObj))
        return
    end

    local water_level = player.cell.waterLevel
    local hit_water = type(water_level) == "number"
        and request.position.z < water_level
    if hit_water then
        logShot("shot %s placed no arrow: its impact at %s is under the water level %.0f.",
            shotName(data), describePoint(request.position), water_level)
        return
    end
    local material = registeredMaterial(data, false)

    local ok_create, new_arrow = pcall(world.createObject, request.recordId)
    if not ok_create or new_arrow == nil then
        logShot("shot %s placed no arrow: creating %s failed: %s.", shotName(data), request.recordId,
            tostring(new_arrow))
        return
    end
    local ok_teleport, teleport_error = pcall(function()
        new_arrow:teleport(player.cell.name, data.position, data.rotation)
    end)
    if not ok_teleport
        or not validObject(new_arrow)
        or not objectIsInstance(types.Weapon, new_arrow)
        or anchorProvider.normalizedRecordId(new_arrow.recordId)
            ~= request.recordId
    then
        logShot("shot %s placed no arrow: the new arrow could not be placed (%s); it is removed.",
            shotName(data), ok_teleport and "it is not a valid weapon of the record" or tostring(teleport_error))
        removeObject(new_arrow)
        return
    end

    local anchor_event, anchor_refusal = anchorProvider.validateAnchorPlacement({
        schemaVersion = anchorProvider.ANCHOR_SCHEMA_VERSION,
        shotToken = request.shotToken,
        source = player,
        item = new_arrow,
        recordId = request.recordId,
        position = request.position,
        normal = request.normal,
        direction = request.direction,
        firingPosition = request.firingPosition,
        rayOrigin = request.rayOrigin,
        proposedSpaceKey = request.proposedSpaceKey,
        hitCategory = request.hitCategory,
        material = material,
        estimatedFlightTime = request.estimatedFlightTime,
        placedAt = now,
    }, {
        expectedSource = player,
        expectedRecordId = policy.recordId,
        currentSpaceKey = space_key,
        now = now,
        validateItem = function(item)
            return item == new_arrow
                and validObject(item)
                and objectIsInstance(types.Weapon, item)
        end,
    })
    if anchor_event == nil then
        logShot("shot %s placed no arrow: its anchor event is refused: %s; the arrow is removed.",
            shotName(data), tostring(anchor_refusal))
        removeObject(new_arrow)
        return
    end
    logShot("shot %s placed its arrow at %s on %s %s, %s after its impact time; sent %s.",
        shotName(data), describePoint(request.position), request.hitCategory,
        data.hitObj ~= nil and tostring(data.hitObj) or "(no object)", lateness(data, now), policy.eventName)

    -- Preserve the existing sound/event integration for successful anchors,
    -- but registered arrows remain consumer-owned and never enter shotArrows.
    core.sendGlobalEvent("ArrowStick_ArrowPlaced", {
        arrowSticked = true,
        item = new_arrow,
        material = material,
    })
    core.sendGlobalEvent(policy.eventName, anchor_event)
end

local function placeNewArrow(data)
    if type(data) == "table" and data.anchorRequest ~= nil then
        placeRegisteredAnchor(data)
        return
    end
    placeOrdinaryArrow(data)
end

local function arrowPlaced(eventData)
    if I.impactEffects and I.impactEffects.playSoundEffect then
        I.impactEffects.playSoundEffect({
            material = eventData.material,
            soundTarget = eventData.item,
        })
    end

    if not eventData.arrowSticked then
        eventData.item:remove()
    end
end

local function onSave()
    return {
        shotArrows = shotArrows
    }
end

local function onLoad(saveData)
    shotArrows = saveData.shotArrows or {}
end

local function onActivate(obj, actor)
    if shotArrows[obj.id] then
        shotArrows[obj.id] = nil
    end
end

local function arrowInactive(id)
    local arrow = shotArrows[id]
    shotArrows[id] = nil
    if not arrow or not arrow:isValid() then return end
    arrow:remove()
    arrow:removeScript(arrowDespawnScript)
end

return {
    interfaceName = anchorProvider.INTERFACE_NAME,
    interface = anchorRegistry.interface,
    engineHandlers = {
        onActivate = onActivate,
        onSave = onSave,
        onLoad = onLoad,
    },
    eventHandlers = {
        ArrowStick_PlaceNewArrow = placeNewArrow,
        ArrowStick_ArrowInactive = arrowInactive,
        ArrowStick_ArrowPlaced = arrowPlaced,
    }
}
