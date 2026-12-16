---@omw-context player

-- Alpha.15 adapts the contact-path build's opaque filament joins to the
-- final stable slots of both tiled pages. A zero neighbor means no join.
local constants = require("scripts.beamfx.shared.constants")
local image = require("scripts.beamfx.shared.rope_image")
local shading = require("scripts.beamfx.shared.shading")
local filament = {}

local function validateTexture()
    local file, err = require("openmw.vfs").open(constants.SURFACE_TEXTURE)
    if not file then return false, err end
    local header = file:read(image.HEADER_BYTES)
    local size = file:seek("end")
    file:close()
    return image.validate(header, size)
end

local textureAvailable
function filament.textureAvailable()
    if textureAvailable == nil then
        local ok, valid, reason = pcall(validateTexture)
        textureAvailable = ok and valid == true
        if not textureAvailable then
            local log = require("scripts.beamfx.shared.log").new("player.filament")
            log.warn("Rope texture disabled (" .. tostring(ok and reason or valid) .. ")")
        end
    end
    return textureAvailable
end

-- Keep lengths in protocol precision until the final GPU upload.
function filament.move(surface, offset, x, y, z, ex, ey, ez)
    local dx, dy, dz = ex - x, ey - y, ez - z
    surface.span = math.sqrt(dx * dx + dy * dy + dz * dz) / surface.repeatLength
    surface.phase = (offset / surface.repeatLength) % 1
end

function filament.surface(segment)
    local s = segment.surface
    if not s or s.strength == 0 or not filament.textureAvailable() then return nil end
    local a, b = segment.startPos, segment.endPos
    local surface = { repeatLength = s.repeatLength, strength = s.strength }
    filament.move(surface, segment.longitudinal.pathOffset, a.x, a.y, a.z, b.x, b.y, b.z)
    return surface
end

-- Two 12-bit values per float are exact through a float32 uniform.
local function code(x)
    return math.floor(math.max(0, math.min(1, x)) * 4095 + 0.5)
end

function filament.light(value)
    if not value then return nil end
    local a, gain, exponent, scene = shading.planes(value)
    return {
        profile = code(a) + 4096 * code(gain / 2),
        light = code(exponent / 4) + 4096 * code(scene),
    }
end

local function eligible(s)
    return s.style == "filament" and s.baseOpacity == 1
        and s.startRadius > 0 and s.startRadius == s.endRadius
        and s.startFadeLength == 0 and s.endFadeLength == 0
        and s.longitudinal.mode == "solid"
end

local function compatible(a, b)
    local x, y = a.segment, b.segment
    if a.materialKey ~= b.materialKey
        or x.endPos.x ~= y.startPos.x or x.endPos.y ~= y.startPos.y
        or x.endPos.z ~= y.startPos.z or x.startRadius ~= y.startRadius
        or x.minPixelWidth ~= y.minPixelWidth or x.depthSoftness ~= y.depthSoftness
        or x.fogInfluence ~= y.fogInfluence
        or x.baseColor[1] ~= y.baseColor[1] or x.baseColor[2] ~= y.baseColor[2]
        or x.baseColor[3] ~= y.baseColor[3]
        or math.floor(a.lifecycle * 255 + 0.5) ~= math.floor(b.lifecycle * 255 + 0.5)
    then
        return false
    end
    if x.shading ~= y.shading and (not x.shading or not y.shading
        or x.shading.profile ~= y.shading.profile or x.shading.light ~= y.shading.light)
    then
        return false
    end
    local s, t = x.surface, y.surface
    if not s or not t then return s == t end
    local gap = (s.phase + s.span - t.phase) % 1
    return s.repeatLength == t.repeatLength and s.strength == t.strength
        and math.min(gap, 1 - gap) <= 0.0001
end

-- A page can be sorted differently from the source chain. Link each original
-- pair once, only if both records survived culling and palette admission.
function filament.connect(pages)
    local chains
    for i = 1, constants.SEGMENT_PAGE_COUNT do
        local page = pages[i]
        for _, item in ipairs(page.segments) do
            if item.slot and eligible(item.segment) then
                item.globalSlot = (i - 1) * constants.SEGMENT_PAGE_CAPACITY + item.slot
                item.materialKey = page.palettes[item.paletteIndex + 1].key
                item.joins = 0
                chains = chains or {}
                local chain = chains[item.compositeKey]
                if not chain then
                    chain = {}
                    chains[item.compositeKey] = chain
                end
                chain[item.order] = item
            end
        end
    end
    if not chains then return end
    for _, chain in pairs(chains) do
        for order, a in pairs(chain) do
            local b = chain[order + 1]
            if b and compatible(a, b) then
                a.joins = a.joins + b.globalSlot * 256
                b.joins = b.joins + a.globalSlot
            end
        end
    end
end

return filament
