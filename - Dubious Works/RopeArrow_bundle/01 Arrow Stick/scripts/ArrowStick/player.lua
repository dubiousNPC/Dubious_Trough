---@omw-context player

local core = require("openmw.core")
local self = require("openmw.self")
local types = require('openmw.types')
local camera = require('openmw.camera')
local I = require("openmw.interfaces")
local storage = require("openmw.storage")
local time = require("openmw_aux.time")

local camUtil = require("scripts.ArrowStick.utils.camera")
local anchorProvider = require("scripts.ArrowStick.anchorProvider")
local anchorShot = require("scripts.ArrowStick.anchorShot")
local renderImpact = require("scripts.ArrowStick.renderImpact")
local anchorRegistry = assert(anchorProvider.newRegistry())
local renderImpactRecords = {}

-- Runtime-only, per registered record. Enabling this experiment is deliberately
-- separate from the serialized registration/placement contracts.
anchorRegistry.interface.setRenderImpactPrototype = function(recordId, enabled)
    local policy = anchorRegistry.policyFor(recordId)
    if policy == nil or type(enabled) ~= "boolean" then return false end
    renderImpactRecords[policy.recordId] = enabled or nil
    return true
end
anchorRegistry.interface.renderImpactPrototypeEnabled = function(recordId)
    local policy = anchorRegistry.policyFor(recordId)
    return policy ~= nil and renderImpactRecords[policy.recordId] == true
end

local settings = storage.globalSection("SettingsArrowStick")
local fThrownWeaponMaxSpeed = core.getGMST("fThrownWeaponMaxSpeed")
local fProjectileMaxSpeed = core.getGMST("fProjectileMaxSpeed")
local fProjectileThrownStoreChance = core.getGMST("fProjectileThrownStoreChance")

local rotOffset = 0
local arrowId
local shotCounter = 0
local pendingAnchorShots = {}
local MAX_PENDING_ANCHOR_SHOTS = 8
local weapon = types.Actor.getEquipment(self, types.Actor.EQUIPMENT_SLOT.CarriedRight)
local arrow = types.Actor.getEquipment(self, types.Actor.EQUIPMENT_SLOT.Ammunition)

local delayedPlaceNewArrow = time.registerTimerCallback(
    "ArrowStick_PlaceNewArrow",
    function(params)
        core.sendGlobalEvent("ArrowStick_PlaceNewArrow", params)
    end
)

local function placeNewArrow()
    local xRot = camera.getPitch() - math.rad(rotOffset)
    local zRot = camUtil.getRotation(self.rotation).z -- math.rad(rotOffset2)
    local cast, cast2, cast3 = camUtil.getObjInCrosshairs(self, nil, false, nil, settings:get("enableScatter"))

    -- Fired arrows will go through solid items, so need to check if it would have hit an NPC,
    -- otherwise you can get it stuck in a bottle, but still hit someone.
    if not cast.hitPos
        or (cast.hitObject and (cast.hitObject.type == types.NPC or cast.hitObject.type == types.Creature))
        or (cast2.hitObject and (cast2.hitObject.type == types.NPC or cast2.hitObject.type == types.Creature))
    then
        return
    end

    local arrowPos = cast.hitPos
    local eventParams = {
        rotation = camUtil.createRotation(xRot, 0, zRot),
        id = arrowId,
        position = arrowPos,
        actor = self.object,
        waterPos = cast3.hitPos,
        -- for Impact Effects
        weapon = weapon,
        hitObj = cast.hitObject,
    }

    local weaponType = assert(weapon).type.record(weapon).type
    local isThrown = weaponType == types.Weapon.TYPE.MarksmanThrown
    local projectileSpeed = isThrown
        and fThrownWeaponMaxSpeed
        or fProjectileMaxSpeed
    local distanceDelta = self.position - arrowPos
    local distance = distanceDelta:length()

    time.newSimulationTimer(
        distance / projectileSpeed,
        delayedPlaceNewArrow,
        eventParams
    )
end

local function nextShotToken(consumer_id)
    shotCounter = shotCounter + 1
    if shotCounter > anchorProvider.MAX_SAFE_INTEGER then
        shotCounter = 1
    end
    return consumer_id .. ":" .. tostring(shotCounter)
end

-- Registered shots log each step (davurphy/rope-arrow#49, B28), so a shot
-- that leaves no anchor says why. Ordinary arrows log nothing.
local function logShot(text, ...)
    print("Arrow Stick: " .. string.format(text, ...))
end

local function describePoint(value)
    local point = anchorShot.point(value)
    if point == nil then return "(no position)" end
    return string.format("(%.0f, %.0f, %.0f)", point.x, point.y, point.z)
end

-- An objectless hit is terrain, or for the water ray the water.
local function describeRay(result, origin)
    if result == nil or result.hit ~= true then return "nothing" end
    local surface = result.hitObject ~= nil and tostring(result.hitObject) or "no object"
    local distance = anchorShot.distance(result.hitPos, origin)
    if distance == nil then return surface .. " at no position" end
    return string.format("%s at %.0f", surface, distance)
end

local function queueAnchorShot(policy)
    if #pendingAnchorShots >= MAX_PENDING_ANCHOR_SHOTS then
        logShot("fired %s, but %d shots already wait for their impact: no anchor.",
            policy.recordId, MAX_PENDING_ANCHOR_SHOTS)
        return
    end
    local shot = {
        recordId = assert(arrow).recordId,
        weapon = weapon,
        rotOffset = rotOffset,
        shotToken = nextShotToken(policy.consumerId),
        firingPosition = anchorProvider.plainVector(self.position),
        firingSpaceKey = anchorProvider.spaceKeyForCell(self.cell),
        renderImpactPrototype = renderImpactRecords[policy.recordId] == true,
    }
    pendingAnchorShots[#pendingAnchorShots + 1] = shot
    logShot("fired %s (shot %s), the player at %s.", shot.recordId, shot.shotToken,
        describePoint(shot.firingPosition))
end

local function placeRegisteredAnchor(shot)
    local xRot = camera.getPitch() - math.rad(shot.rotOffset)
    local zRot = camUtil.getRotation(self.rotation).z
    local rendering, physical, water, destination, origin, direction =
        camUtil.getObjInCrosshairs(
            self,
            nil,
            false,
            nil,
            settings:get("enableScatter")
        )
    local water_level = self.cell and self.cell.waterLevel or nil
    local parameters = {
        rendering = rendering,
        physical = physical,
        water = water,
        origin = origin,
        direction = direction,
        destination = destination,
        waterLevel = water_level,
        isActor = types.Actor.objectIsInstance,
        isStatic = types.Static.objectIsInstance,
        isValid = function(object) return object:isValid() end,
    }
    local impact, refusal
    local rays = shot.renderImpactPrototype and "rendering rays" or "physical rays"
    if shot.renderImpactPrototype then
        if (rendering.hit and rendering.hitObject == nil)
            or (physical.hit and physical.hitObject == nil) then
            parameters.terrain = camUtil.castTerrain(origin, destination)
        end
        impact, refusal = renderImpact.validate(parameters)
    else
        impact, refusal = anchorShot.validate(parameters)
    end
    if impact == nil then
        logShot("shot %s found no anchor (%s): %s. Rendering ray: %s; physical ray: %s; water: %s.",
            shot.shotToken, rays, tostring(refusal), describeRay(rendering, origin),
            describeRay(physical, origin), describeRay(water, origin))
        return
    end

    local space_key = anchorProvider.spaceKeyForCell(self.cell)
    if space_key == nil
        or space_key ~= shot.firingSpaceKey
        or shot.firingPosition == nil
        or type(fProjectileMaxSpeed) ~= "number"
        or fProjectileMaxSpeed <= 0
    then
        logShot("shot %s found no anchor: the space is %s (at the shot %s), the firing position %s, "
            .. "fProjectileMaxSpeed %s.", shot.shotToken, tostring(space_key), tostring(shot.firingSpaceKey),
            describePoint(shot.firingPosition), tostring(fProjectileMaxSpeed))
        return
    end
    local flight_time = impact.distance / fProjectileMaxSpeed
    if flight_time < 0
        or flight_time > anchorProvider.MAX_FLIGHT_TIME
    then
        logShot("shot %s found no anchor: its flight would take %.2f s (limit %d s).",
            shot.shotToken, flight_time, anchorProvider.MAX_FLIGHT_TIME)
        return
    end
    local fired_at = core.getSimulationTime()
    local request, request_refusal = anchorProvider.validatePlacementRequest({
        schemaVersion = anchorProvider.PLACEMENT_SCHEMA_VERSION,
        shotToken = shot.shotToken,
        source = self.object,
        recordId = shot.recordId,
        position = impact.position,
        normal = impact.normal,
        direction = impact.direction,
        proposedSpaceKey = space_key,
        hitCategory = impact.hitCategory,
        estimatedFlightTime = flight_time,
        firedAt = fired_at,
        firingPosition = shot.firingPosition,
        rayOrigin = anchorProvider.plainVector(origin),
    }, {
        expectedSource = self.object,
        expectedRecordId = shot.recordId,
        currentSpaceKey = space_key,
    })
    if request == nil then
        logShot("shot %s found no anchor: its placement request is refused: %s.",
            shot.shotToken, tostring(request_refusal))
        return
    end
    logShot("shot %s hit %s, %s at %s, %.0f from the camera (%s); the arrow is placed in %.2f s.",
        shot.shotToken, request.hitCategory, impact.hitObject ~= nil and tostring(impact.hitObject) or "no object",
        describePoint(request.position), impact.distance, rays, flight_time)

    time.newSimulationTimer(
        flight_time,
        delayedPlaceNewArrow,
        {
            rotation = camUtil.createRotation(xRot, 0, zRot),
            id = shot.recordId,
            position = impact.enginePosition or physical.hitPos,
            actor = self.object,
            waterPos = water and water.hitPos or nil,
            weapon = shot.weapon,
            hitObj = impact.hitObject,
            anchorRequest = request,
        }
    )
end

local function attackMade(groupName, key)
    if key == "shoot start" then
        -- gotta get them in advance
        -- otherwise last arrow won't stick
        weapon = types.Actor.getEquipment(self, types.Actor.EQUIPMENT_SLOT.CarriedRight)
        arrow  = types.Actor.getEquipment(self, types.Actor.EQUIPMENT_SLOT.Ammunition)
    elseif key == "shoot release" then
        if not (weapon and weapon.type == types.Weapon) then return end

        local weaponType = weapon.type.record(weapon).type
        local isBow      = weaponType == types.Weapon.TYPE.MarksmanBow
        local isCrossbow = weaponType == types.Weapon.TYPE.MarksmanCrossbow
        local isThrown   = weaponType == types.Weapon.TYPE.MarksmanThrown

        if isBow or isCrossbow then
            rotOffset = 0
        elseif isThrown then
            rotOffset = 180
            arrow = weapon
        else
            return
        end

        if not arrow then return end

        local anchor_policy = anchorRegistry.policyFor(arrow.recordId)
        local enchantedDisappeared = not settings:get("stickEnchanted")
            and arrow.type.records[arrow.recordId].enchant
        if enchantedDisappeared then
            if anchor_policy ~= nil then
                logShot("fired %s, but it is enchanted and Stick Enchanted Arrows is off: no anchor.",
                    anchor_policy.recordId)
            end
            return
        end

        if anchor_policy ~= nil then
            -- Registered ammunition is a bow/crossbow projectile. It bypasses
            -- ordinary stick chance, but retains the enchanted-ammo setting.
            if not (isBow or isCrossbow) then
                logShot("threw %s: only a bow or crossbow shot places an anchor.", anchor_policy.recordId)
                return
            end
            queueAnchorShot(anchor_policy)
            return
        end

        local stickChance = settings:get("stickChance") >= 0
            and settings:get("stickChance")
            or fProjectileThrownStoreChance
        local didntStick = math.random() > stickChance / 100
        if didntStick then return end

        arrowId = arrow.recordId
    end
end

local function onFrame()
    if arrowId then
        placeNewArrow()
        arrowId = nil
    end
    local queued = pendingAnchorShots
    pendingAnchorShots = {}
    for _, shot in ipairs(queued) do
        placeRegisteredAnchor(shot)
    end
end

local function onSave()
    return { shotCounter = shotCounter }
end

local function onLoad(data)
    data = data or {}
    local saved = data.shotCounter
    if type(saved) == "number"
        and saved >= 0
        and saved <= anchorProvider.MAX_SAFE_INTEGER
        and saved == math.floor(saved)
    then
        shotCounter = saved
    else
        shotCounter = 0
    end
    pendingAnchorShots = {}
    arrowId = nil
    renderImpactRecords = {}
end

I.AnimationController.addTextKeyHandler("bowandarrow", attackMade)
I.AnimationController.addTextKeyHandler("crossbow", attackMade)
I.AnimationController.addTextKeyHandler("throwweapon", attackMade)

return {
    interfaceName = anchorProvider.INTERFACE_NAME,
    interface = anchorRegistry.interface,
    engineHandlers = {
        onFrame = onFrame,
        onSave = onSave,
        onLoad = onLoad,
    }
}
