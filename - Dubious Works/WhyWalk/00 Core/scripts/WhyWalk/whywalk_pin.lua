---@omw-context global
--[[
    whywalk_pin.lua -- the rider pin: Core's (2026-11-24)

    Every WhyWalk module that carries the player -- Mounts' saddle, Caravans'
    howdah, Shipping's and Fleet's decks -- places them here, once per frame,
    through the WhyWalkRiderPin interface. It moved out of whywalk_global.lua
    when Mounts left Core; the interface and its behaviour are unchanged.

    TWO BACKENDS
      * MWScript (WhyWalk.esp, script WhyWalkRiderPin): Lua writes the target
        into five MWScript globals and the compiled script SetPos-es the
        player. SetPos fires no onTeleported and does not snap the weather at
        a region border, and it lands in the same frame -- which is what lets
        a passenger walk a moving deck.
      * Teleport: a Lua teleport every frame, when the plugin is absent or the
        bridge is seen not to be moving the player. It lands a frame late.

    ONE OWNER AT A TIME. place(owner, ...) claims the pin; a second owner is
    refused until the first releases it.
]]

local world = require('openmw.world')
local util  = require('openmw.util')

-- The MWScript globals WhyWalk.esp declares (docs/WhyWalk_RiderPin_mwscript.txt).
local MW = {
    active = "whywalk_active",
    x = "whywalk_x", y = "whywalk_y", z = "whywalk_z",
    yawDelta = "whywalk_yawdelta",
}
-- "mwscript" uses the bridge when it is there; "teleport" never does.
local BACKEND = "mwscript"

local owner = nil

-- ---------------------------------------------------------------------------
-- THE MWSCRIPT BRIDGE
-- ---------------------------------------------------------------------------
local mwBridge = nil
local function bridgeReady()
    if mwBridge ~= nil then return mwBridge end
    local player = world.players[1]
    if not player then return false end
    local g = world.mwscript.getGlobalVariables(player)
    -- pcall: reading an undeclared MWScript global raises; that IS the probe
    -- for "is WhyWalk.esp loaded", and false is the answer we want from it.
    local ok, value = pcall(function() return g[MW.yawDelta] end)
    mwBridge = (ok and value ~= nil) and g or false
    if not mwBridge then
        print("[WhyWalk] MWScript bridge unavailable ('" .. MW.yawDelta
              .. "' not found); falling back to the teleport backend. If you"
              .. " have an older WhyWalk.omwaddon, it declares whywalk_angle"
              .. " instead; add the whywalk_yawdelta global and recompile"
              .. " WhyWalkRiderPin to use the MWScript pin.")
    end
    return mwBridge
end

local BRIDGE_TRUST_DISTANCE = 96     -- world units; generous, this is one frame of lag
local BRIDGE_FAIL_FRAMES    = 20     -- ~0.3s at 60fps before declaring it dead

local bridgeLive       = nil         -- nil = unproven, true/false = decided
local bridgeLastTarget = nil
local bridgeMisses     = 0

local function bridgeStillLive(player)
    if bridgeLive == false then return false end
    if bridgeLastTarget == nil then return true end   -- nothing to judge yet
    local dx = player.position.x - bridgeLastTarget.x
    local dy = player.position.y - bridgeLastTarget.y
    if dx * dx + dy * dy <= BRIDGE_TRUST_DISTANCE * BRIDGE_TRUST_DISTANCE then
        bridgeLive, bridgeMisses = true, 0
        return true
    end
    bridgeMisses = bridgeMisses + 1
    if bridgeMisses < BRIDGE_FAIL_FRAMES then return true end
    bridgeLive = false
    print("[WhyWalk] The MWScript rider pin is not moving the player: for "
          .. BRIDGE_FAIL_FRAMES .. " frames running the player was more than "
          .. BRIDGE_TRUST_DISTANCE .. " units (horizontally) from the target."
          .. " Check that WhyWalk.esp is enabled in the load order and that no"
          .. " other mod is setting the player's position. Falling back to the"
          .. " Lua teleport pin.")
    return false
end

local function placeMWScript(player, pos, yawDelta)
    local g = bridgeReady()
    if not g then return false end
    if not bridgeStillLive(player) then return false end
    g[MW.active] = 1
    g[MW.x] = pos.x
    g[MW.y] = pos.y
    g[MW.z] = pos.z
    -- Written unconditionally; the MWScript applies it only in third person
    -- (PCGet3rdPerson), where SetAngle is free and always correct.
    g[MW.yawDelta] = math.deg(yawDelta or 0)
    bridgeLastTarget = pos
    return true
end

local function clearMWScript()
    bridgeLastTarget, bridgeMisses = nil, 0
    local g = bridgeReady()
    if not g then return end
    g[MW.active] = 0
end

local YAW_EPSILON = 1e-4

local function placeTeleport(player, pos, yawDelta)
    if yawDelta and math.abs(yawDelta) > YAW_EPSILON then
        local newYaw = player.rotation:getYaw() + yawDelta
        player:teleport(player.cell or '', pos, util.transform.rotateZ(newYaw))
    else
        player:teleport(player.cell or '', pos)
    end
end

local function placeRider(player, pos, yawDelta)
    if BACKEND == "mwscript" and placeMWScript(player, pos, yawDelta) then return end
    placeTeleport(player, pos, yawDelta)
end

-- ---------------------------------------------------------------------------
-- THE PIN'S MWSCRIPT GLOBALS ARE IN THE SAVE (2026-11-12).
-- ---------------------------------------------------------------------------
-- `whywalk_active` and the target are ordinary MWScript globals, so a save
-- taken while anything held the pin stores active = 1, and the compiled
-- script goes on SetPos-ing the player to that target after the load, every
-- frame, forever. The owner is not persisted, so nothing could release it.
-- Measured with Shipping: a save at sea, loaded, arrived at Gnaar Mok, and
-- the pin put the player straight back over the water 45,551 units away.
--
-- So the first frame after a load clears it, unless an owner resumed and took
-- the pin again in the meantime. Not in onLoad itself: the player whose
-- globals these are is not guaranteed to exist yet there.
local clearAfterLoad = false

local function onUpdate()
    if not clearAfterLoad then return end
    clearAfterLoad = false
    if owner == nil then clearMWScript() end
end

local function onLoad()
    clearAfterLoad = true
    owner = nil
    mwBridge = nil
end

-- ---------------------------------------------------------------------------
-- THE INTERFACE
-- ---------------------------------------------------------------------------
local RiderPin = {
    version = 2,

    ---Is the MWScript bridge there and moving the player? (Deck walking needs
    ---it: the teleport fallback lands a frame late.)
    ---@return boolean
    isBridged = function()
        return bridgeReady() ~= false and bridgeLive ~= false
    end,

    ---@param who any the owner token; any table
    ---@param player any
    ---@param pos any openmw.util.Vector3
    ---@param yawDelta number|nil radians; nil or ~0 leaves the facing alone
    ---@return boolean claimed
    place = function(who, player, pos, yawDelta)
        if owner ~= nil and owner ~= who then return false end
        owner = who
        placeRider(player, pos, yawDelta)
        return true
    end,

    ---Give the pin up. Safe to call when not holding it.
    release = function(who)
        if owner ~= who then return end
        owner = nil
        clearMWScript()
    end,

    ---Who holds it, for a module deciding whether it may take the player.
    isHeld = function() return owner ~= nil end,
}

return {
    interfaceName = 'WhyWalkRiderPin',
    interface = RiderPin,
    engineHandlers = {
        onUpdate = onUpdate,
        onLoad   = onLoad,
    },
}
