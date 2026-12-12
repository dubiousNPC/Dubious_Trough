---@omw-context none

-- F16's rope image check. OpenMW binds its warning image when a texture file
-- fails to load, which would draw the rope untextured and bright instead of
-- failing; a lane that samples the image checks its header and size first.
-- The layout is the one tools/dds.py writes: the legacy DDS header,
-- uncompressed A8R8G8B8, a complete mip chain, 128 header bytes then every
-- level in turn.
local constants = require("scripts.beamfx.shared.constants")

local rope_image = {}

rope_image.HEADER_BYTES = 128

local MAGIC = "DDS "
local HEADER_SIZE = 124
local PIXEL_FORMAT_SIZE = 32
-- DDSD_CAPS | DDSD_HEIGHT | DDSD_WIDTH | DDSD_PITCH | DDSD_PIXELFORMAT | DDSD_MIPMAPCOUNT
local HEADER_FLAGS = 0x2100F
-- DDPF_RGB | DDPF_ALPHAPIXELS
local PIXEL_FLAGS = 0x41
local BITS_PER_PIXEL = 32
local RED_MASK = 0x00FF0000
local GREEN_MASK = 0x0000FF00
local BLUE_MASK = 0x000000FF
local ALPHA_MASK = 0xFF000000
-- DDSCAPS_COMPLEX | DDSCAPS_TEXTURE | DDSCAPS_MIPMAP
local CAPS = 0x401008

local function expectedSize()
    local width = constants.SURFACE_TEXTURE_WIDTH
    local height = constants.SURFACE_TEXTURE_HEIGHT
    local size = rope_image.HEADER_BYTES
    for _ = 1, constants.SURFACE_TEXTURE_MIP_LEVELS do
        size = size + width * height * 4
        width = math.max(1, math.floor(width / 2))
        height = math.max(1, math.floor(height / 2))
    end
    return size
end

rope_image.EXPECTED_SIZE = expectedSize()

-- The little-endian unsigned 32-bit field at a zero-based byte offset.
local function field(header, offset)
    local first, second, third, fourth = string.byte(header, offset + 1, offset + 4)
    return first + second * 256 + third * 65536 + fourth * 16777216
end

local function hasFlags(value, flags)
    -- Lua 5.1 has no bitwise operators: each flag bit is tested
    -- arithmetically (every value here is below 2^32).
    local bit = 1
    while bit <= flags do
        if flags % (bit * 2) >= bit and value % (bit * 2) < bit then
            return false
        end
        bit = bit * 2
    end
    return true
end

-- Returns true when header (the file's first 128 bytes, or fewer when the
-- file is shorter) and size (the file's length in bytes) describe BeamFX's
-- rope image; otherwise false and a short reason.
function rope_image.validate(header, size)
    if type(header) ~= "string" or #header == 0 then
        return false, "truncated header"
    end
    if header:sub(1, #MAGIC) ~= MAGIC then
        return false, "not a DDS file"
    end
    if #header < rope_image.HEADER_BYTES then
        return false, "truncated header"
    end
    if field(header, 4) ~= HEADER_SIZE or field(header, 76) ~= PIXEL_FORMAT_SIZE then
        return false, "not a DDS file"
    end
    local height, width = field(header, 12), field(header, 16)
    if width ~= constants.SURFACE_TEXTURE_WIDTH or height ~= constants.SURFACE_TEXTURE_HEIGHT then
        return false, string.format("%dx%d expected, found %dx%d",
            constants.SURFACE_TEXTURE_WIDTH, constants.SURFACE_TEXTURE_HEIGHT, width, height)
    end
    local levels = field(header, 28)
    if levels ~= constants.SURFACE_TEXTURE_MIP_LEVELS then
        return false, string.format("%d mip levels expected, found %d",
            constants.SURFACE_TEXTURE_MIP_LEVELS, levels)
    end
    if not hasFlags(field(header, 8), HEADER_FLAGS) or not hasFlags(field(header, 108), CAPS) then
        return false, "wrong header flags"
    end
    if field(header, 80) ~= PIXEL_FLAGS
        or field(header, 84) ~= 0
        or field(header, 88) ~= BITS_PER_PIXEL
        or field(header, 92) ~= RED_MASK
        or field(header, 96) ~= GREEN_MASK
        or field(header, 100) ~= BLUE_MASK
        or field(header, 104) ~= ALPHA_MASK
        or field(header, 20) ~= width * 4
    then
        return false, "wrong pixel format"
    end
    if size ~= rope_image.EXPECTED_SIZE then
        return false, string.format("size %s bytes, expected %d", tostring(size), rope_image.EXPECTED_SIZE)
    end
    return true
end

return rope_image
