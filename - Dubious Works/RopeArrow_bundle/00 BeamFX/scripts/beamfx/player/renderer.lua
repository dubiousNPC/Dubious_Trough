---@omw-context player

local camera = require("openmw.camera")
local core = require("openmw.core")
local self = require("openmw.self")
local ui = require("openmw.ui")
local util = require("openmw.util")

local constants = require("scripts.beamfx.shared.constants")
local beam_styles = require("scripts.beamfx.shared.styles")
local log = require("scripts.beamfx.shared.log").new("player.renderer")
local protocol = require("scripts.beamfx.shared.protocol")
local space = require("scripts.beamfx.shared.space")
local protocol_state = require("scripts.beamfx.player.protocol_state")
local render_backend = require("scripts.beamfx.player.render_backend")
local scheduler = require("scripts.beamfx.player.scheduler")

local filament = require("scripts.beamfx.player.filament")

local beam_renderer = {}

local SHADER_NAME = constants.SHADER_RESOURCE
local ELECTRIC_SHADER_NAME = constants.ELECTRIC_SHADER_RESOURCE
local TILED_SHADER_NAME = constants.TILED_SHADER_RESOURCE or "beamfx_tiled_v11"
local MAX_SHADER_SEGMENTS = constants.SEGMENT_CAPACITY
local LEGACY_SHADER_SEGMENTS = constants.LEGACY_SEGMENT_CAPACITY or 64
local SEGMENTS_PER_PAGE = constants.SEGMENT_PAGE_CAPACITY or 64
local TILED_PAGE_COUNT = constants.SEGMENT_PAGE_COUNT or 2
local MAX_SHADER_PALETTES = beam_styles.PALETTE_CAPACITY
local PALETTES_PER_PAGE = constants.PALETTES_PER_PAGE or 16
local TILED_PALETTE_CAPACITY = constants.TILED_PALETTE_CAPACITY or 32
local SHADER_RETRY_SECONDS = 5
-- Shader ABI 11 uploads records in 16-record chunks. Stock OpenMW 0.51 charges
-- roughly ten microseconds per uploaded vec4 and leaks the replaced values, so
-- every array is re-sent only when its contents actually changed.
local RECORDS_PER_CHUNK = constants.RECORD_CHUNK_SIZE or 16
local CHUNKS_PER_PAGE = SEGMENTS_PER_PAGE / RECORDS_PER_CHUNK
local TILED_CHUNK_COUNT = TILED_PAGE_COUNT * CHUNKS_PER_PAGE
local ANCHOR_GRID = 1024
local ANCHOR_REACH = 2048
local UNUSED_RECORD_ENVELOPE = -1
-- Enabling a technique makes OpenMW rebuild the post-processing chain, which
-- hitches. Keep the idle technique enabled briefly so repeated casts reuse it;
-- with both page counts at zero it is a single early-out pass.
local SHADER_LINGER_SECONDS = 4
local UINT8_MAX = 255
local UINT10_MAX = 1023
local UINT12_MAX = 4095
local UINT16_MAX = 65535
local FEATURE_DISTANCE_MIN = 0.01
local FEATURE_DISTANCE_MAX = 1000000
local SCREEN_BOUNDS_QUANTIZATION = 63
local SCREEN_BOUNDS_BASE_MARGIN = 0.025
local SCREEN_BOUNDS_NEAR_DISTANCE = 8
-- Shader ABI 6 uses the compact dense-plasma scalar as cumulative path
-- distance. Values below the public path-offset range are disabled sentinels.
local PLASMA_NOISE_DISABLED = -2000000
local FEATURE_DISTANCE_LOG_MIN = math.log(FEATURE_DISTANCE_MIN) / math.log(2)
local FEATURE_DISTANCE_LOG_SPAN =
    math.log(FEATURE_DISTANCE_MAX / FEATURE_DISTANCE_MIN) / math.log(2)
local LONGITUDINAL_MODE_ID = {
    solid = 0,
    travel = 1,
    pulse = 2,
    dash = 3,
}
local ZERO_VECTOR4 = util.vector4(0, 0, 0, 0)

-- A uniform array with a numeric shadow copy. setSlot only allocates a vector
-- and marks the array dirty when a value really changes; uploadSlotArray then
-- skips arrays that are clean for the lane's current upload epoch.
local function newSlotArray(name, size)
    local numbers = {}
    local vectors = {}
    for index = 1, size * 4 do
        numbers[index] = 0
    end
    for index = 1, size do
        vectors[index] = ZERO_VECTOR4
    end
    return {
        name = name,
        size = size,
        numbers = numbers,
        vectors = vectors,
        dirty = true,
        epoch = -1,
    }
end

local function setSlot(array, index, x, y, z, w)
    local base = index * 4 - 3
    local numbers = array.numbers
    if numbers[base] ~= x
        or numbers[base + 1] ~= y
        or numbers[base + 2] ~= z
        or numbers[base + 3] ~= w
    then
        numbers[base] = x
        numbers[base + 1] = y
        numbers[base + 2] = z
        numbers[base + 3] = w
        if x == 0 and y == 0 and z == 0 and w == 0 then
            array.vectors[index] = ZERO_VECTOR4
        else
            array.vectors[index] = util.vector4(x, y, z, w)
        end
        array.dirty = true
    end
end

local function uploadSlotArray(shader, array, epoch)
    if not array.dirty and array.epoch == epoch then
        return 0
    end
    shader:setVector4Array(array.name, array.vectors)
    array.dirty = false
    array.epoch = epoch
    return 1
end

local VIEWPORT_CENTER = util.vector2(0.5, 0.5)
local VIEWPORT_RIGHT = util.vector2(1, 0.5)
local VIEWPORT_TOP = util.vector2(0.5, 0)

local ok_postprocessing, loaded_postprocessing = pcall(
    require,
    "openmw.postprocessing"
)
---@type openmw.postprocessing|nil
local postprocessing = ok_postprocessing and loaded_postprocessing or nil

local state = {
    beams = {},
    protocol = protocol_state.new({
        tombstoneLimit = constants.MAX_RENDERER_TOMBSTONES,
    }),
    scheduler = scheduler.new(),
    fallbackScheduler = scheduler.new(),
    resyncHandler = nil,
    projection = {},
    viewportWidth = nil,
    viewportHeight = nil,
    coverageLegacyPreferred = false,
    lanes = {
        tiled = {
            name = TILED_SHADER_NAME,
            backend = "tiled_v11",
            uploadEpoch = 0,
            sentScalars = {},
            shader = nil,
            shaderLoadFailed = false,
            shaderFailureLogged = false,
            uploadFailureLogged = false,
            shaderRequested = false,
            shaderRequestedAt = nil,
            lastShaderEnableAttemptAt = nil,
            nextShaderRetryAt = 0,
            nextUploadRetryAt = 0,
            lastUploadedCount = 0,
            paletteSignature = nil,
        },
        core = {
            name = SHADER_NAME,
            backend = "legacy_v6",
            shader = nil,
            shaderLoadFailed = false,
            shaderFailureLogged = false,
            uploadFailureLogged = false,
            shaderRequested = false,
            shaderRequestedAt = nil,
            lastShaderEnableAttemptAt = nil,
            nextShaderRetryAt = 0,
            nextUploadRetryAt = 0,
            lastUploadedCount = 0,
            paletteSignature = nil,
        },
        electric = {
            name = ELECTRIC_SHADER_NAME,
            backend = "legacy_v6",
            shader = nil,
            shaderLoadFailed = false,
            shaderFailureLogged = false,
            uploadFailureLogged = false,
            shaderRequested = false,
            shaderRequestedAt = nil,
            lastShaderEnableAttemptAt = nil,
            nextShaderRetryAt = 0,
            nextUploadRetryAt = 0,
            lastUploadedCount = 0,
            paletteSignature = nil,
        },
    },
    overflowLogged = false,
    paletteOverflowLogged = false,
    diagnostics = {
        retainedBeams = 0,
        retainedSegments = 0,
        eligibleSegments = 0,
        renderedSegments = 0,
        culledBySpace = 0,
        culledByViewport = 0,
        culledDefinitelyBehind = 0,
        culledByCapacity = 0,
        culledByPalette = 0,
        paletteBackfilledSegments = 0,
        paletteCount = 0,
        paletteOverflow = false,
        uploadHealthy = true,
        backend = "none",
        backendReason = "no_segments",
        coverageRatio = 0,
        tiledBackendAvailable = false,
        tiledBackendActive = false,
        fallbackActive = false,
        page0Segments = 0,
        page1Segments = 0,
        page0Palettes = 0,
        page1Palettes = 0,
        estimatedScreenCoverage = 0,
        estimatedTileReferences = 0,
        fullScreenBoundSegments = 0,
    },
    uniforms = {
        starts = {},
        ends = {},
        featureState = {},
        plasmaFlowSpeed = {},
        plasmaNoise = {},
        paletteOuter = {},
        paletteCore = {},
        paletteBaseShape = {},
        paletteLongitudinal = {},
        featureScalars = {},
        plasmaFlowScalars = {},
        plasmaNoiseScalars = {},
        electricBoundsScalars = {},
    },
    tiledUniforms = {
        chunks = {},
        recordSlots = {},
        paletteSlots = {},
        occupied = {},
        anchor = {},
        filamentLight = newSlotArray("bfxFilamentLight", MAX_SHADER_SEGMENTS / 2),
        paletteOuter = newSlotArray(
            "bfxPaletteOuterCore",
            TILED_PALETTE_CAPACITY
        ),
        paletteCore = newSlotArray(
            "bfxPaletteCoreGeometry",
            TILED_PALETTE_CAPACITY
        ),
        paletteBaseShape = newSlotArray(
            "bfxPaletteBaseShape",
            TILED_PALETTE_CAPACITY
        ),
        paletteLongitudinal = newSlotArray(
            "bfxPaletteLongitudinal",
            TILED_PALETTE_CAPACITY
        ),
    },
    idleSince = nil,
    selectionPressure = false,
}

for index = 1, LEGACY_SHADER_SEGMENTS do
    state.uniforms.starts[index] = ZERO_VECTOR4
    state.uniforms.ends[index] = ZERO_VECTOR4
end
for index = 1, MAX_SHADER_PALETTES do
    state.uniforms.featureState[index] = ZERO_VECTOR4
    state.uniforms.plasmaFlowSpeed[index] = ZERO_VECTOR4
    state.uniforms.plasmaNoise[index] = ZERO_VECTOR4
    state.uniforms.paletteOuter[index] = ZERO_VECTOR4
    state.uniforms.paletteCore[index] = ZERO_VECTOR4
    state.uniforms.paletteBaseShape[index] = ZERO_VECTOR4
    state.uniforms.paletteLongitudinal[index] = ZERO_VECTOR4
end

for chunk_index = 1, TILED_CHUNK_COUNT do
    local prefix = "bfxR" .. tostring(chunk_index - 1)
    state.tiledUniforms.chunks[chunk_index] = {
        starts = newSlotArray(prefix .. "Start", RECORDS_PER_CHUNK),
        ends = newSlotArray(prefix .. "End", RECORDS_PER_CHUNK),
        states = newSlotArray(prefix .. "State", RECORDS_PER_CHUNK),
    }
end

local function now()
    local ok, raw_value = pcall(core.getSimulationTime)
    local value = ok and tonumber(raw_value) or nil
    if value ~= nil
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
    then
        return value
    end
    -- Lifecycle state is simulation-time based. If the engine clock is
    -- temporarily unavailable, fail closed instead of advancing on wall time.
    return 0
end

local function currentSpaceKey()
    local ok_cell, cell = pcall(function()
        if self.cell ~= nil then
            return self.cell
        end
        return self.object and self.object.cell or nil
    end)
    if not ok_cell or cell == nil then
        return nil
    end
    local ok_key, key = pcall(space.spaceKeyForCell, cell)
    if not ok_key or not space.isValidKey(key) then
        return nil
    end
    return key
end

local function clamp(value, minimum, maximum)
    return math.max(minimum, math.min(maximum, tonumber(value) or minimum))
end

local function quantizeUnit(value, maximum)
    return math.floor(clamp(value, 0, 1) * maximum + 0.5)
end

local function positiveModulo(value, modulus)
    if modulus <= 0 then
        return 0
    end
    local result = value % modulus
    if result < 0 then
        result = result + modulus
    end
    return result
end

local function encodeFeatureDistance(value)
    value = tonumber(value) or 0
    if value <= 0 then
        return 0
    end
    local exponent = math.log(clamp(
        value,
        FEATURE_DISTANCE_MIN,
        FEATURE_DISTANCE_MAX
    )) / math.log(2)
    local normalized = (exponent - FEATURE_DISTANCE_LOG_MIN)
        / FEATURE_DISTANCE_LOG_SPAN
    return 1 + math.floor(clamp(normalized, 0, 1) * (UINT10_MAX - 1) + 0.5)
end

local function packRgb888(color)
    local red = quantizeUnit(color and color[1] or 0, UINT8_MAX)
    local green = quantizeUnit(color and color[2] or 0, UINT8_MAX)
    local blue = quantizeUnit(color and color[3] or 0, UINT8_MAX)
    return red + green * 256 + blue * 65536
end

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function vector3(value)
    if value == nil then
        return nil
    end
    local x = tonumber(value.x or value[1])
    local y = tonumber(value.y or value[2])
    local z = tonumber(value.z or value[3])
    if not finiteNumber(x) or not finiteNumber(y) or not finiteNumber(z) then
        return nil
    end
    x = x or 0
    y = y or 0
    z = z or 0
    if math.abs(x) > constants.MAX_ABS_COORDINATE
        or math.abs(y) > constants.MAX_ABS_COORDINATE
        or math.abs(z) > constants.MAX_ABS_COORDINATE
    then
        return nil
    end
    return util.vector3(x, y, z)
end

local function copyProtocolSegment(segment, beam, index)
    local start_pos = vector3(segment and segment.startPos)
    local end_pos = vector3(segment and segment.endPos)
    if start_pos == nil or end_pos == nil then
        return nil
    end
    local surface
    if segment.surface ~= nil then
        surface = filament.surface(segment)
        state.diagnostics.surfaceTextureAvailable = filament.textureAvailable()
    end
    return {
        id = tostring(index),
        surface = surface,
        shading = filament.light(segment.shading),
        startPos = start_pos,
        endPos = end_pos,
        width = segment.startRadius,
        startRadius = segment.startRadius,
        endRadius = segment.endRadius,
        minPixelWidth = segment.minPixelWidth,
        startFadeLength = segment.startFadeLength,
        endFadeLength = segment.endFadeLength,
        depthSoftness = segment.depthSoftness,
        fogInfluence = segment.fogInfluence,
        coreRatio = segment.coreRatio,
        color = {
            segment.outerColor[1],
            segment.outerColor[2],
            segment.outerColor[3],
        },
        coreColor = {
            segment.coreColor[1],
            segment.coreColor[2],
            segment.coreColor[3],
        },
        baseColor = {
            segment.baseColor[1],
            segment.baseColor[2],
            segment.baseColor[3],
        },
        baseOpacity = segment.baseOpacity,
        intensity = segment.intensity,
        opacity = segment.opacity,
        style = segment.style,
        styleScale = segment.styleScale,
        plasmaFlowSpeed = segment.plasmaFlowSpeed,
        plasmaNoise = segment.plasmaNoise,
        seed = segment.seed,
        longitudinal = segment.longitudinal,
        serial = segment.serial,
        animationStartedAt = beam.animationStartedAt,
        createdAt = segment.createdAt or beam.createdAt,
        fadeStartAt = segment.fadeStartAt,
        expiresAt = segment.expiresAt,
    }
end

local function shaderEnabled(lane)
    if lane.shader == nil or type(lane.shader.isEnabled) ~= "function" then
        return false
    end
    local ok, enabled = pcall(function() return lane.shader:isEnabled() end)
    return ok and enabled == true
end

local function postprocessingAvailable()
    return postprocessing ~= nil
        and type(postprocessing.load) == "function"
end

local function ensureShader(lane, current_time)
    if lane.shader ~= nil then
        return lane.shader
    end
    if not postprocessingAvailable() then
        if not lane.shaderFailureLogged then
            lane.shaderFailureLogged = true
            log.warn("Beam shader unavailable: openmw.postprocessing is not available")
        end
        return nil
    end
    if current_time < lane.nextShaderRetryAt then
        return nil
    end

    local shader_loader = postprocessing and postprocessing.load or nil
    if type(shader_loader) ~= "function" then
        return nil
    end
    local ok, shader_or_err = pcall(shader_loader, lane.name)
    if not ok or shader_or_err == nil then
        lane.shaderLoadFailed = true
        lane.nextShaderRetryAt = current_time + SHADER_RETRY_SECONDS
        if not lane.shaderFailureLogged then
            lane.shaderFailureLogged = true
            log.warn(string.format("Beam shader load failed name=%s err=%s", lane.name, tostring(shader_or_err)))
        end
        return nil
    end

    lane.shader = shader_or_err
    lane.shaderLoadFailed = false
    lane.shaderFailureLogged = false
    lane.paletteSignature = nil
    log.info(string.format(
        "Beam shader loaded name=%s capacity=%d palettes=%d",
        lane.name,
        lane.backend == "tiled_v11" and MAX_SHADER_SEGMENTS
            or LEGACY_SHADER_SEGMENTS,
        lane.backend == "tiled_v11" and TILED_PALETTE_CAPACITY
            or MAX_SHADER_PALETTES
    ))
    return lane.shader
end

local function requestShaderEnable(lane, current_time)
    local shader = lane.shader
    if shaderEnabled(lane) then
        lane.shaderRequested = true
        return true
    end
    if lane.lastShaderEnableAttemptAt == nil
        or current_time - lane.lastShaderEnableAttemptAt
            >= SHADER_RETRY_SECONDS
    then
        local ok, err = pcall(function() shader:enable() end)
        -- Uniform sets made while postprocessing was off were dropped by the
        -- engine, so every enable attempt starts a fresh upload epoch.
        lane.uploadEpoch = (lane.uploadEpoch or 0) + 1
        if ok and lane.shaderRequestedAt == nil then
            lane.shaderRequestedAt = current_time
        end
        lane.shaderRequested = ok
        lane.lastShaderEnableAttemptAt = current_time
        if ok then
            lane.shaderFailureLogged = false
        elseif not lane.shaderFailureLogged then
            lane.shaderFailureLogged = true
            log.warn(string.format(
                "Beam shader enable failed name=%s err=%s",
                lane.name,
                tostring(err)
            ))
        end
    end
    if lane.shaderRequested
        and current_time - (lane.shaderRequestedAt or current_time) >= 1
        and not shaderEnabled(lane)
        and not lane.shaderFailureLogged
    then
        lane.shaderFailureLogged = true
        log.warn(string.format(
            "Beam shader did not enable name=%s; postprocessing may be disabled or the shader may have failed to compile",
            lane.name
        ))
    end
    return lane.shaderRequested
end

local function disableShader(lane, preserve_upload_failure)
    if lane.shader == nil then
        return
    end
    pcall(function()
        if lane.backend == "tiled_v11" then
            lane.shader:setInt("bfxPage0SegmentCount", 0)
            lane.shader:setInt("bfxPage1SegmentCount", 0)
        else
            lane.shader:setInt("bfxSegmentCount", 0)
        end
    end)
    -- A failed zero-count upload must not prevent the independent disable
    -- attempt; either operation can fail on a broken postprocessor.
    pcall(function()
        lane.shader:disable()
    end)
    -- Whatever was uploaded can no longer be trusted once the technique has
    -- left the chain; a new epoch makes the next enable re-send everything.
    lane.uploadEpoch = (lane.uploadEpoch or 0) + 1
    lane.shaderRequested = false
    lane.shaderRequestedAt = nil
    lane.lastShaderEnableAttemptAt = nil
    lane.lastUploadedCount = 0
    lane.paletteSignature = nil
    if preserve_upload_failure ~= true then
        lane.uploadFailureLogged = false
        lane.nextUploadRetryAt = 0
    end
end

local function laneActive(lane)
    return lane.shaderRequested
        or shaderEnabled(lane)
        or lane.lastUploadedCount > 0
end

local function disableAllShaders(preserve_upload_failure)
    disableShader(state.lanes.tiled, preserve_upload_failure)
    disableShader(state.lanes.core, preserve_upload_failure)
    disableShader(state.lanes.electric, preserve_upload_failure)
    state.diagnostics.renderedSegments = 0
    state.diagnostics.culledByPalette = 0
    state.diagnostics.paletteCount = 0
    state.diagnostics.paletteOverflow = false
    state.diagnostics.backend = "none"
    state.diagnostics.backendReason = "no_segments"
    state.diagnostics.coverageRatio = 0
    state.diagnostics.tiledBackendActive = false
    state.diagnostics.fallbackActive = false
    state.diagnostics.page0Segments = 0
    state.diagnostics.page1Segments = 0
    state.diagnostics.page0Palettes = 0
    state.diagnostics.page1Palettes = 0
    state.diagnostics.estimatedScreenCoverage = 0
    state.diagnostics.estimatedTileReferences = 0
    state.diagnostics.fullScreenBoundSegments = 0
    state.coverageLegacyPreferred = false
end

local function timelineOpacity(fade_start_at, expires_at, current_time)
    expires_at = tonumber(expires_at)
    if expires_at ~= nil and current_time >= expires_at then
        return 0
    end
    fade_start_at = tonumber(fade_start_at)
    if expires_at ~= nil
        and fade_start_at ~= nil
        and current_time > fade_start_at
    then
        local duration = math.max(0.0001, expires_at - fade_start_at)
        return clamp((expires_at - current_time) / duration, 0, 1)
    end
    return 1
end

local function segmentLifecycle(segment, beam, current_time)
    local expires_at = tonumber(segment.expiresAt)
    local fade_start_at = tonumber(segment.fadeStartAt)
    local segment_factor = timelineOpacity(
        fade_start_at,
        expires_at,
        current_time
    )
    local beam_factor = 1
    local beam_fade_start_at = tonumber(beam and beam.fadeStartAt)
    local beam_expires_at = tonumber(beam and beam.expiresAt)
    if fade_start_at ~= beam_fade_start_at
        or expires_at ~= beam_expires_at
    then
        beam_factor = timelineOpacity(
            beam_fade_start_at,
            beam_expires_at,
            current_time
        )
    end
    return segment_factor * beam_factor
end

local function viewportRay(screen_position)
    if type(camera.viewportToWorldVector) ~= "function" then
        return nil
    end
    local ok, direction = pcall(
        camera.viewportToWorldVector,
        screen_position
    )
    if not ok or direction == nil then
        return nil
    end
    local x = tonumber(direction.x)
    local y = tonumber(direction.y)
    local z = tonumber(direction.z)
    if not finiteNumber(x)
        or not finiteNumber(y)
        or not finiteNumber(z)
    then
        return nil
    end
    return x, y, z
end

local function cameraProjectionContext(camera_pos)
    local forward_x, forward_y, forward_z = viewportRay(VIEWPORT_CENTER)
    local right_ray_x, right_ray_y, right_ray_z = viewportRay(VIEWPORT_RIGHT)
    local top_ray_x, top_ray_y, top_ray_z = viewportRay(VIEWPORT_TOP)
    if forward_x == nil or right_ray_x == nil or top_ray_x == nil then
        return nil
    end

    local forward_length = math.sqrt(
        forward_x * forward_x
        + forward_y * forward_y
        + forward_z * forward_z
    )
    if forward_length <= 0.000001 then
        return nil
    end
    forward_x = forward_x / forward_length
    forward_y = forward_y / forward_length
    forward_z = forward_z / forward_length

    local right_forward = right_ray_x * forward_x
        + right_ray_y * forward_y
        + right_ray_z * forward_z
    local right_x = right_ray_x - forward_x * right_forward
    local right_y = right_ray_y - forward_y * right_forward
    local right_z = right_ray_z - forward_z * right_forward
    local horizontal_scale = math.sqrt(
        right_x * right_x + right_y * right_y + right_z * right_z
    )
    if horizontal_scale <= 0.000001 then
        return nil
    end
    right_x = right_x / horizontal_scale
    right_y = right_y / horizontal_scale
    right_z = right_z / horizontal_scale

    local top_forward = top_ray_x * forward_x
        + top_ray_y * forward_y
        + top_ray_z * forward_z
    local up_x = top_ray_x - forward_x * top_forward
    local up_y = top_ray_y - forward_y * top_forward
    local up_z = top_ray_z - forward_z * top_forward
    local vertical_scale = math.sqrt(
        up_x * up_x + up_y * up_y + up_z * up_z
    )
    if vertical_scale <= 0.000001 then
        return nil
    end
    up_x = up_x / vertical_scale
    up_y = up_y / vertical_scale
    up_z = up_z / vertical_scale

    local calibration_uncertain = true
    local world_to_viewport = camera.worldToViewportVector
    local viewport_width = state.viewportWidth
    local viewport_height = state.viewportHeight
    if type(world_to_viewport) == "function"
        and finiteNumber(viewport_width)
        and viewport_width > 0
        and finiteNumber(viewport_height)
        and viewport_height > 0
    then
        local function calibrationSample(x, y, z)
            local ok, screen_x, screen_y = pcall(function()
                local screen = world_to_viewport(util.vector3(
                    camera_pos.x + x * 1024,
                    camera_pos.y + y * 1024,
                    camera_pos.z + z * 1024
                ))
                if screen == nil then
                    return nil, nil
                end
                return tonumber(screen.x), tonumber(screen.y)
            end)
            if not ok
                or not finiteNumber(screen_x)
                or not finiteNumber(screen_y)
            then
                return nil, nil
            end
            return screen_x / viewport_width,
                1 - screen_y / viewport_height
        end
        local center_x, center_y = calibrationSample(
            forward_x,
            forward_y,
            forward_z
        )
        local right_x_screen, right_y_screen = calibrationSample(
            right_ray_x,
            right_ray_y,
            right_ray_z
        )
        local top_x_screen, top_y_screen = calibrationSample(
            top_ray_x,
            top_ray_y,
            top_ray_z
        )
        calibration_uncertain = render_backend.projectionCalibrationUncertain({
            centerX = center_x,
            centerY = center_y,
            rightX = right_x_screen,
            rightY = right_y_screen,
            topX = top_x_screen,
            topY = top_y_screen,
            toleranceX = 2 / viewport_width,
            toleranceY = 2 / viewport_height,
        })
    end

    local projection = state.projection
    projection.cameraX = camera_pos.x
    projection.cameraY = camera_pos.y
    projection.cameraZ = camera_pos.z
    projection.forwardX = forward_x
    projection.forwardY = forward_y
    projection.forwardZ = forward_z
    projection.rightX = right_x
    projection.rightY = right_y
    projection.rightZ = right_z
    projection.upX = up_x
    projection.upY = up_y
    projection.upZ = up_z
    projection.horizontalScale = horizontal_scale
    projection.verticalScale = vertical_scale
    -- Stock OpenMW 0.51's viewportToWorldVector reconstructs only FOV/aspect;
    -- it does not include the separately exposed projection offset. Default
    -- offsets are zero. Any shifted, missing, or unreadable value therefore
    -- disables hard viewport rejection for this frame so culling stays safe.
    local offset_getter = camera.getProjectionOffset
    local offset_ok, offset_x, offset_y = false, nil, nil
    if type(offset_getter) == "function" then
        offset_ok, offset_x, offset_y = pcall(function()
            local offset = offset_getter()
            if offset == nil then
                return nil, nil
            end
            return tonumber(offset.x), tonumber(offset.y)
        end)
    end
    local offsets_finite = offset_ok
        and finiteNumber(offset_x)
        and finiteNumber(offset_y)
    local normalized_offset_x = tonumber(offset_x) or 0
    local normalized_offset_y = tonumber(offset_y) or 0
    projection.projectionUncertain = calibration_uncertain
        or not offsets_finite
        or math.abs(normalized_offset_x) > 0.000001
        or math.abs(normalized_offset_y) > 0.000001
    return projection
end

local function projectPosition(position, projection)
    if position == nil or projection == nil then
        return nil
    end
    local relative_x = position.x - projection.cameraX
    local relative_y = position.y - projection.cameraY
    local relative_z = position.z - projection.cameraZ
    local depth = relative_x * projection.forwardX
        + relative_y * projection.forwardY
        + relative_z * projection.forwardZ
    if not finiteNumber(depth) or math.abs(depth) <= 0.000001 then
        return nil, nil, depth
    end
    local horizontal = relative_x * projection.rightX
        + relative_y * projection.rightY
        + relative_z * projection.rightZ
    local vertical = relative_x * projection.upX
        + relative_y * projection.upY
        + relative_z * projection.upZ
    local x = 0.5 + horizontal
        / (2 * depth * projection.horizontalScale)
    local y = 0.5 + vertical
        / (2 * depth * projection.verticalScale)
    if not finiteNumber(x) or not finiteNumber(y) then
        return nil, nil, depth
    end
    return x, y, depth
end

local function projectPackedSegment(packed, projection)
    if packed.screenProjectionReady == true then
        return packed.screenStartX,
            packed.screenStartY,
            packed.screenStartDepth,
            packed.screenEndX,
            packed.screenEndY,
            packed.screenEndDepth
    end
    local segment = packed.segment
    local start_x, start_y, start_depth = projectPosition(
        segment.startPos,
        projection
    )
    local end_x, end_y, end_depth = projectPosition(
        segment.endPos,
        projection
    )
    packed.screenProjectionReady = true
    packed.screenStartX = start_x
    packed.screenStartY = start_y
    packed.screenStartDepth = start_depth
    packed.screenEndX = end_x
    packed.screenEndY = end_y
    packed.screenEndDepth = end_depth
    return start_x, start_y, start_depth, end_x, end_y, end_depth
end

local function refreshViewportDimensions()
    local ok, size = pcall(ui.screenSize)
    local width = ok and size and tonumber(size.x) or nil
    local height = ok and size and tonumber(size.y) or nil
    if not finiteNumber(width) or width <= 0
        or not finiteNumber(height) or height <= 0
    then
        state.viewportWidth = nil
        state.viewportHeight = nil
        return false
    end
    state.viewportWidth = width
    state.viewportHeight = height
    return true
end

local function fullScreenBounds()
    return 0, 0, 1, 1
end

local function segmentVisualEnvelope(segment)
    local maximum_radius = math.max(
        0,
        tonumber(segment.startRadius) or tonumber(segment.width) or 0,
        tonumber(segment.endRadius) or tonumber(segment.startRadius) or 0
    )
    local style = segment.style
    if style == "electric" then
        return maximum_radius
            + math.max(0, tonumber(segment.styleScale) or 0) * 1.25
    elseif style == "plasma" then
        local emitter_radius = (tonumber(segment.seed) or 0) % 16 == 0
            and 20
            or 0
        return math.max(maximum_radius * 1.45, emitter_radius)
    elseif style == "filament" then
        -- The derivative corridor is at most one world unit when no explicit
        -- pixel floor is requested. The fixed screen margin below covers the
        -- public 32-pixel floor at ordinary viewport sizes.
        return maximum_radius + 1
    end
    return maximum_radius
end

local function cacheScreenBounds(
    packed,
    minimum_x,
    minimum_y,
    maximum_x,
    maximum_y,
    uncertain
)
    packed.screenMinimumX = minimum_x
    packed.screenMinimumY = minimum_y
    packed.screenMaximumX = maximum_x
    packed.screenMaximumY = maximum_y
    packed.screenBoundsUncertain = uncertain == true
    packed.screenCoverage = math.max(0, maximum_x - minimum_x)
        * math.max(0, maximum_y - minimum_y)
end

-- Returns "visible", "offscreen", or "behind". Only mathematically certain
-- exclusions are rejected. Missing projection data, near-plane crossings, and
-- volumes which could reach across the eye plane deliberately fail open.
local function classifyScreenBounds(packed, projection)
    local start_x, start_y, start_depth, end_x, end_y, end_depth =
        projectPackedSegment(packed, projection)
    local segment = packed.segment
    local result = render_backend.classifyBounds({
        startX = start_x,
        startY = start_y,
        startDepth = start_depth,
        endX = end_x,
        endY = end_y,
        endDepth = end_depth,
        horizontalScale = projection and projection.horizontalScale or nil,
        verticalScale = projection and projection.verticalScale or nil,
        worldMargin = segmentVisualEnvelope(segment),
        minPixelWidth = segment.minPixelWidth,
        viewportWidth = state.viewportWidth,
        viewportHeight = state.viewportHeight,
        nearGuard = SCREEN_BOUNDS_NEAR_DISTANCE,
        baseMargin = SCREEN_BOUNDS_BASE_MARGIN,
        antialiasPixels = 2,
        projectionUncertain = projection
            and projection.projectionUncertain == true,
    })
    if result.status == "visible" then
        cacheScreenBounds(
            packed,
            result.minimumX,
            result.minimumY,
            result.maximumX,
            result.maximumY,
            result.uncertain
        )
    end
    return result.status
end

local function packedScreenBounds(packed)
    if packed.screenMinimumX == nil then
        return fullScreenBounds()
    end
    return packed.screenMinimumX,
        packed.screenMinimumY,
        packed.screenMaximumX,
        packed.screenMaximumY
end

local function packScreenBounds(minimum_x, minimum_y, maximum_x, maximum_y)
    local minimum_x_q = math.floor(
        clamp(minimum_x, 0, 1) * SCREEN_BOUNDS_QUANTIZATION
    )
    local minimum_y_q = math.floor(
        clamp(minimum_y, 0, 1) * SCREEN_BOUNDS_QUANTIZATION
    )
    local maximum_x_q = math.ceil(
        clamp(maximum_x, 0, 1) * SCREEN_BOUNDS_QUANTIZATION
    )
    local maximum_y_q = math.ceil(
        clamp(maximum_y, 0, 1) * SCREEN_BOUNDS_QUANTIZATION
    )
    return minimum_x_q
        + minimum_y_q * 64
        + maximum_x_q * 4096
        + maximum_y_q * 262144
end

local function distanceSquaredToSegment(point, start_pos, end_pos)
    local segment_x = end_pos.x - start_pos.x
    local segment_y = end_pos.y - start_pos.y
    local segment_z = end_pos.z - start_pos.z
    local length_squared = segment_x * segment_x
        + segment_y * segment_y
        + segment_z * segment_z
    if not finiteNumber(length_squared) then
        return math.huge
    end
    local point_x = point.x - start_pos.x
    local point_y = point.y - start_pos.y
    local point_z = point.z - start_pos.z
    if length_squared <= 0.000001 then
        return point_x * point_x + point_y * point_y + point_z * point_z
    end
    local projected = point_x * segment_x
        + point_y * segment_y
        + point_z * segment_z
    if not finiteNumber(projected) then
        return math.huge
    end
    local fraction = clamp(projected / length_squared, 0, 1)
    local offset_x = segment_x * fraction - point_x
    local offset_y = segment_y * fraction - point_y
    local offset_z = segment_z * fraction - point_z
    local distance_squared = offset_x * offset_x
        + offset_y * offset_y
        + offset_z * offset_z
    return finiteNumber(distance_squared)
            and distance_squared
        or math.huge
end

local function retainedStateCounts()
    local beam_count = 0
    local segment_count = 0
    for _, beam in pairs(state.beams) do
        beam_count = beam_count + 1
        segment_count = segment_count + #(beam.segments or {})
    end
    return beam_count, segment_count
end

-- Nearest-first ordering decides which records keep exact palettes and page
-- space when capacity or palettes run out.
local function compareByDistance(left, right)
    if left.viewportPriority ~= right.viewportPriority then
        return left.viewportPriority < right.viewportPriority
    end
    if left.distanceSquared ~= right.distanceSquared then
        return left.distanceSquared < right.distanceSquared
    end
    if left.beamId ~= right.beamId then
        return left.beamId < right.beamId
    end
    return left.order < right.order
end

-- With nothing left out, an order that does not depend on the camera keeps page
-- and palette assignment identical from frame to frame, so nothing re-uploads.
local function compareStable(left, right)
    if left.viewportPriority ~= right.viewportPriority then
        return left.viewportPriority < right.viewportPriority
    end
    if left.beamId ~= right.beamId then
        return left.beamId < right.beamId
    end
    return left.order < right.order
end

local function collectSegments(camera_pos, current_time, current_space_key)
    local packed = {}
    local expired_beams = {}
    local active_count = 0
    local culled_by_space = 0
    local culled_by_viewport = 0
    local culled_definitely_behind = 0
    if current_space_key == nil then
        local retained_beams, retained_segments = retainedStateCounts()
        culled_by_space = retained_segments
        state.diagnostics.retainedBeams = retained_beams
        state.diagnostics.retainedSegments = retained_segments
        state.diagnostics.eligibleSegments = 0
        state.diagnostics.renderedSegments = 0
        state.diagnostics.culledBySpace = culled_by_space
        state.diagnostics.culledByViewport = 0
        state.diagnostics.culledDefinitelyBehind = 0
        state.diagnostics.culledByCapacity = 0
        state.diagnostics.culledByPalette = 0
        return packed, active_count
    end
    refreshViewportDimensions()
    local projection = cameraProjectionContext(camera_pos)
    for id, beam in pairs(state.beams) do
        if beam.expiresAt ~= nil and current_time >= beam.expiresAt then
            expired_beams[#expired_beams + 1] = id
        elseif beam.spaceKey ~= current_space_key then
            -- State is retained for later space re-entry, but the player
            -- independently fails closed every frame.
            culled_by_space =
                culled_by_space + #(beam.segments or {})
        else
            local segments = beam.segments or {}
            render_backend.compactExpired(segments, current_time)
            for index, segment in ipairs(segments) do
                active_count = active_count + 1
                local lifecycle = segmentLifecycle(
                    segment,
                    beam,
                    current_time
                )
                local opacity = clamp(segment.opacity or 1, 0, 1)
                    * lifecycle
                local base_opacity = clamp(segment.baseOpacity or 0, 0, 1)
                if lifecycle > 0 and (opacity > 0 or base_opacity > 0) then
                    local candidate = {
                        segment = segment,
                        opacity = opacity,
                        lifecycle = lifecycle,
                        viewportPriority = 0,
                        distanceSquared = distanceSquaredToSegment(
                            camera_pos,
                            segment.startPos,
                            segment.endPos
                        ),
                        beamId = beam.sortKey or tostring(id),
                        producerKey = beam.producerKey,
                        priority = beam.priority or "normal",
                        freshness = tonumber(segment.createdAt)
                            or tonumber(beam.createdAt)
                            or 0,
                        compositeKey = beam.compositeRenderKey
                            or beam.sortKey
                            or tostring(id),
                        order = index,
                        -- A segment keeps its serial while others before
                        -- it expire or are evicted, so keying the shader
                        -- slot on it leaves that slot's data untouched.
                        -- Segments without one fall back to position.
                        slotId = segment.serial or -index,
                    }
                    local visibility = classifyScreenBounds(
                        candidate,
                        projection
                    )
                    if visibility == "visible" then
                        packed[#packed + 1] = candidate
                    elseif visibility == "behind" then
                        culled_definitely_behind =
                            culled_definitely_behind + 1
                    else
                        culled_by_viewport = culled_by_viewport + 1
                    end
                end
            end
            if #segments == 0 then
                expired_beams[#expired_beams + 1] = id
            end
        end
    end
    for _, id in ipairs(expired_beams) do
        state.beams[id] = nil
    end

    local selected, schedule_stats, remaining = scheduler.select(
        packed,
        MAX_SHADER_SEGMENTS,
        state.scheduler
    )
    table.sort(
        selected,
        state.selectionPressure and compareByDistance or compareStable
    )
    local retained_beams, retained_segments = retainedStateCounts()
    state.diagnostics.retainedBeams = retained_beams
    state.diagnostics.retainedSegments = retained_segments
    state.diagnostics.eligibleSegments = #packed
    state.diagnostics.renderedSegments = #selected
    state.diagnostics.culledBySpace = culled_by_space
    state.diagnostics.culledByViewport = culled_by_viewport
    state.diagnostics.culledDefinitelyBehind = culled_definitely_behind
    state.diagnostics.culledByCapacity =
        math.max(0, #packed - #selected)
    return selected, active_count, schedule_stats, projection, remaining
end

local function quantized(value, scale)
    return math.floor((tonumber(value) or 0) * scale + 0.5)
end

local function segmentLength(segment)
    local direction = segment.endPos - segment.startPos
    return math.sqrt(math.max(0, direction:dot(direction)))
end

local function longitudinalProfile(segment)
    local longitudinal = segment.longitudinal or {
        mode = "solid",
        pathOffset = 0,
    }
    local mode = longitudinal.mode or "solid"
    local mode_id = LONGITUDINAL_MODE_ID[mode] or 0
    local taper = segment.endRadius ~= segment.startRadius
    local reverse_travel = mode == "travel"
        and (tonumber(longitudinal.speed) or 0) < 0
    local shape = encodeFeatureDistance(segment.startFadeLength)
        + encodeFeatureDistance(segment.endFadeLength) * 1024
        + mode_id * 1048576
        + (taper and 4194304 or 0)
        + (reverse_travel and 8388608 or 0)
    local end_radius = taper and segment.endRadius or 0
    local primary = 0
    local secondary = 0

    if mode == "travel" then
        -- Travel phase uses the high bit as an off-path discriminator:
        -- 0 is before the segment, 1..32767 is an active local head, and
        -- 32768..65535 is after the segment or in loop delay. The ignored
        -- low payload in the latter range still advances diagnostically.
        local visible_length = math.max(
            FEATURE_DISTANCE_MIN,
            tonumber(longitudinal.visibleLength) or FEATURE_DISTANCE_MIN
        )
        primary = visible_length
        local head_ratio = clamp(
            (tonumber(longitudinal.headFadeLength) or 0) / visible_length,
            0,
            1
        )
        local tail_ratio = clamp(
            (tonumber(longitudinal.tailFadeLength) or 0) / visible_length,
            0,
            1
        )
        secondary = quantizeUnit(head_ratio, UINT12_MAX)
            + quantizeUnit(tail_ratio, UINT12_MAX) * 4096
    elseif mode == "pulse" then
        local period = math.max(
            FEATURE_DISTANCE_MIN,
            tonumber(longitudinal.period) or FEATURE_DISTANCE_MIN
        )
        local pulse_length = clamp(
            longitudinal.pulseLength,
            FEATURE_DISTANCE_MIN,
            period
        )
        local fade_ratio = clamp(
            (tonumber(longitudinal.fadeLength) or 0)
                / math.max(pulse_length, FEATURE_DISTANCE_MIN),
            0,
            0.5
        )
        primary = period
        secondary = quantizeUnit(pulse_length / period, UINT10_MAX)
            + quantizeUnit(fade_ratio * 2, 127) * 1024
            + quantizeUnit(longitudinal.carrierLevel or 0, 127) * 131072
    elseif mode == "dash" then
        local dash_length = math.max(
            FEATURE_DISTANCE_MIN,
            tonumber(longitudinal.dashLength) or FEATURE_DISTANCE_MIN
        )
        local cycle_length = dash_length
            + math.max(0, tonumber(longitudinal.gapLength) or 0)
        local fade_ratio = clamp(
            (tonumber(longitudinal.fadeLength) or 0) / dash_length,
            0,
            0.5
        )
        primary = cycle_length
        secondary = quantizeUnit(dash_length / cycle_length, UINT12_MAX)
            + quantizeUnit(fade_ratio * 2, UINT12_MAX) * 4096
    end

    return {
        mode = mode,
        modeId = mode_id,
        taper = taper,
        reverseTravel = reverse_travel,
        shape = shape,
        endRadius = end_radius,
        primary = primary,
        secondary = secondary,
    }
end

local function paletteEntry(segment)
    if segment.paletteEntry ~= nil then
        return segment.paletteEntry
    end
    local longitudinal = longitudinalProfile(segment)
    local base_opacity = clamp(segment.baseOpacity or 0, 0, 1)
    local fog_influence = clamp(segment.fogInfluence or 0, 0, 1)
    local base_opacity_byte = base_opacity > 0
        and math.max(1, quantizeUnit(base_opacity, UINT8_MAX))
        or 0
    local fog_influence_byte = fog_influence > 0
        and math.max(1, quantizeUnit(fog_influence, UINT8_MAX))
        or 0
    local base_shape = {
        packRgb888(segment.baseColor),
        base_opacity_byte + fog_influence_byte * 256,
        math.max(0, tonumber(segment.minPixelWidth) or 0),
        math.max(0, tonumber(segment.depthSoftness) or 0),
    }
    local entry = {
        color = segment.color,
        coreColor = segment.coreColor,
        coreRatio = segment.coreRatio,
        styleScale = segment.styleScale,
        baseColor = segment.baseColor,
        baseOpacity = base_opacity,
        fogInfluence = fog_influence,
        minPixelWidth = segment.minPixelWidth,
        depthSoftness = segment.depthSoftness,
        startFadeLength = segment.startFadeLength,
        endFadeLength = segment.endFadeLength,
        endRadius = segment.endRadius,
        baseShape = base_shape,
        longitudinal = longitudinal,
    }
    entry.classKey = table.concat({
        longitudinal.mode,
        base_opacity > 0 and "base" or "nobase",
        fog_influence > 0 and "fog" or "nofog",
        entry.minPixelWidth > 0 and "pixel" or "nopixel",
        entry.depthSoftness > 0 and "soft" or "hard",
        entry.startFadeLength > 0 and "startfade" or "nostartfade",
        entry.endFadeLength > 0 and "endfade" or "noendfade",
        longitudinal.taper and "taper" or "notaper",
        longitudinal.reverseTravel and "reverse" or "forward",
    }, ":")
    entry.key = string.format(
        "%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d",
        quantized(entry.color[1], 1024),
        quantized(entry.color[2], 1024),
        quantized(entry.color[3], 1024),
        quantized(entry.coreColor[1], 1024),
        quantized(entry.coreColor[2], 1024),
        quantized(entry.coreColor[3], 1024),
        quantized(entry.coreRatio, 1024),
        quantized(entry.styleScale, 16),
        base_opacity > 0 and base_shape[1] or 0,
        base_shape[2],
        quantized(base_shape[3], 1024),
        quantized(base_shape[4], 1024),
        longitudinal.shape,
        quantized(longitudinal.endRadius, 1024),
        quantized(longitudinal.primary, 1024)
    )
    entry.key = entry.key .. ":" .. tostring(longitudinal.secondary)
    segment.paletteEntry = entry
    return entry
end

local function paletteDistance(left, right)
    local distance = 0
    for channel = 1, 3 do
        local outer_delta = left.color[channel] - right.color[channel]
        local core_delta = left.coreColor[channel] - right.coreColor[channel]
        distance = distance + outer_delta * outer_delta + core_delta * core_delta
    end
    local ratio_delta = (left.coreRatio - right.coreRatio) * 4
    local scale_delta = (left.styleScale - right.styleScale) / 64
    local feature_distance = 0
    if left.baseOpacity > 0 then
        local base_opacity_delta = left.baseOpacity - right.baseOpacity
        feature_distance = feature_distance
            + base_opacity_delta * base_opacity_delta
        for channel = 1, 3 do
            local base_delta =
                left.baseColor[channel] - right.baseColor[channel]
            feature_distance = feature_distance + base_delta * base_delta
        end
    end
    if left.fogInfluence > 0 then
        local fog_delta = left.fogInfluence - right.fogInfluence
        feature_distance = feature_distance + fog_delta * fog_delta
    end
    if left.minPixelWidth > 0 then
        local pixel_delta =
            (left.minPixelWidth - right.minPixelWidth) / 32
        feature_distance = feature_distance + pixel_delta * pixel_delta
    end
    if left.depthSoftness > 0 then
        local depth_delta =
            (left.depthSoftness - right.depthSoftness) / 512
        feature_distance = feature_distance + depth_delta * depth_delta
    end
    if left.startFadeLength > 0 then
        local start_fade_delta = (
            left.startFadeLength - right.startFadeLength
        ) / FEATURE_DISTANCE_MAX
        feature_distance = feature_distance
            + start_fade_delta * start_fade_delta
    end
    if left.endFadeLength > 0 then
        local end_fade_delta = (
            left.endFadeLength - right.endFadeLength
        ) / FEATURE_DISTANCE_MAX
        feature_distance = feature_distance
            + end_fade_delta * end_fade_delta
    end
    if left.longitudinal.taper then
        local end_radius_delta =
            (left.endRadius - right.endRadius) / 512
        feature_distance = feature_distance
            + end_radius_delta * end_radius_delta
    end
    if left.longitudinal.mode ~= "solid" then
        local logarithmic_scale = math.log(1 + FEATURE_DISTANCE_MAX)
        local primary_delta = (
            math.log(1 + math.max(0, left.longitudinal.primary))
                - math.log(1 + math.max(0, right.longitudinal.primary))
        ) / logarithmic_scale
        local secondary_delta = (
            left.longitudinal.secondary - right.longitudinal.secondary
        ) / 16777215
        feature_distance = feature_distance
            + primary_delta * primary_delta
            + secondary_delta * secondary_delta
    end
    return distance
        + ratio_delta * ratio_delta
        + scale_delta * scale_delta
        + feature_distance
end

local function nearestPaletteIndex(entry, palettes)
    local best_index = nil
    local best_distance = math.huge
    for index, candidate in ipairs(palettes) do
        if candidate.classKey == entry.classKey then
            local distance = paletteDistance(entry, candidate)
            if distance < best_distance then
                best_index = index
                best_distance = distance
            end
        end
    end
    return best_index
end

local function buildPalettes(segments, count, requested_capacity)
    local palette_capacity = math.max(
        0,
        math.floor(tonumber(requested_capacity) or MAX_SHADER_PALETTES)
    )
    local palettes = {}
    local by_key = {}
    local by_class = {}
    local overflow = false

    local function add(entry)
        local existing = by_key[entry.key]
        if existing ~= nil then
            return existing
        end
        if #palettes >= palette_capacity then
            return nil
        end
        local palette_index = #palettes + 1
        palettes[palette_index] = entry
        by_key[entry.key] = palette_index
        by_class[entry.classKey] = true
        return palette_index
    end

    -- Reserve one profile for every discrete behavior class before spending
    -- spare entries on closer color/shape matches. Overflow may approximate
    -- continuous values, but can never turn a mode or opt-in feature into
    -- another behavior.
    for index = 1, count do
        local packed = segments[index]
        local entry = paletteEntry(packed.segment)
        if not by_class[entry.classKey] and add(entry) == nil then
            overflow = true
        end
    end
    for index = 1, count do
        local entry = paletteEntry(segments[index].segment)
        if by_key[entry.key] == nil and add(entry) == nil then
            overflow = true
        end
    end

    local renderable = {}
    for index = 1, count do
        local packed = segments[index]
        local entry = paletteEntry(packed.segment)
        local palette_index = by_key[entry.key]
            or nearestPaletteIndex(entry, palettes)
        if palette_index ~= nil then
            packed.paletteIndex = palette_index - 1
            renderable[#renderable + 1] = packed
        else
            overflow = true
        end
    end
    return palettes, overflow, renderable
end

local function paletteSignature(palettes)
    local keys = {}
    for index, entry in ipairs(palettes) do
        keys[index] = entry.key
    end
    return table.concat(keys, "|")
end

local function writePaletteArrays(palettes)
    local outer = state.uniforms.paletteOuter
    local core = state.uniforms.paletteCore
    local base_shape = state.uniforms.paletteBaseShape
    local longitudinal = state.uniforms.paletteLongitudinal
    for index, entry in ipairs(palettes) do
        outer[index] = util.vector4(
            entry.color[1],
            entry.color[2],
            entry.color[3],
            entry.coreRatio
        )
        core[index] = util.vector4(
            entry.coreColor[1],
            entry.coreColor[2],
            entry.coreColor[3],
            entry.styleScale
        )
        base_shape[index] = util.vector4(
            entry.baseShape[1],
            entry.baseShape[2],
            entry.baseShape[3],
            entry.baseShape[4]
        )
        longitudinal[index] = util.vector4(
            entry.longitudinal.shape,
            entry.longitudinal.endRadius,
            entry.longitudinal.primary,
            entry.longitudinal.secondary
        )
    end
    for index = #palettes + 1, MAX_SHADER_PALETTES do
        outer[index] = ZERO_VECTOR4
        core[index] = ZERO_VECTOR4
        base_shape[index] = ZERO_VECTOR4
        longitudinal[index] = ZERO_VECTOR4
    end
end

local function longitudinalPhase(segment, current_time)
    local longitudinal = segment.longitudinal or { mode = "solid" }
    local mode = longitudinal.mode or "solid"
    if mode == "solid" then
        return 0
    end

    local animation_started_at = tonumber(segment.animationStartedAt) or current_time
    local age = math.max(0, current_time - animation_started_at)
    local speed = tonumber(longitudinal.speed) or 0
    local path_offset = tonumber(longitudinal.pathOffset) or 0

    if mode == "travel" then
        local visible_length = math.max(
            FEATURE_DISTANCE_MIN,
            tonumber(longitudinal.visibleLength) or FEATURE_DISTANCE_MIN
        )
        local travel_distance = math.abs(speed) * age
        local loop_length = 0
        if longitudinal.loop == true then
            loop_length = math.max(
                FEATURE_DISTANCE_MIN,
                tonumber(longitudinal.loopLength) or segmentLength(segment)
            )
            local active_distance = loop_length + visible_length
            local delay_distance = math.abs(speed)
                * math.max(0, tonumber(longitudinal.loopDelay) or 0)
            local cycle_distance = active_distance + delay_distance
            travel_distance = positiveModulo(travel_distance, cycle_distance)
            if travel_distance >= active_distance then
                return 32768 + (
                    math.floor(travel_distance * 257 + 0.5) % 32768
                )
            end
        end

        local current_segment_length = segmentLength(segment)
        local oriented_path_offset = path_offset
        if speed < 0 and longitudinal.loop == true then
            -- Reverse travel begins at loopLength and visits connected
            -- segments in decreasing path-coordinate order. The shader flips
            -- local segment T; this offset supplies the matching global order.
            oriented_path_offset = loop_length
                - (path_offset + current_segment_length)
        end
        local local_head = travel_distance - oriented_path_offset
        local active_local_length = current_segment_length + visible_length
        if local_head <= 0 then
            return 0
        end
        if local_head >= active_local_length then
            return 32768 + (
                math.floor(math.abs(local_head) * 257 + 0.5) % 32768
            )
        end
        return math.max(
            1,
            math.min(
                32767,
                math.floor(
                    local_head / active_local_length * 32767 + 0.5
                )
            )
        )
    end

    local period
    if mode == "pulse" then
        period = tonumber(longitudinal.period) or FEATURE_DISTANCE_MIN
    else
        period = (tonumber(longitudinal.dashLength) or FEATURE_DISTANCE_MIN)
            + math.max(0, tonumber(longitudinal.gapLength) or 0)
    end
    period = math.max(FEATURE_DISTANCE_MIN, period)
    -- The shader adds this offset to distance along the segment. Subtracting
    -- speed*time makes a positive speed move the visible pattern toward the
    -- segment end while pathOffset keeps adjacent segments continuous.
    local phase_distance = positiveModulo(
        path_offset - speed * age,
        period
    )
    return math.floor(phase_distance / period * UINT16_MAX + 0.5)
end

local function writeSegmentState(segments, count, current_time, electric_lane)
    local packed_values = state.uniforms.featureScalars
    local plasma_flow_speeds = state.uniforms.plasmaFlowScalars
    local plasma_noise_state = state.uniforms.plasmaNoiseScalars
    for index = 1, count do
        local packed = segments[index]
        local lifecycle = quantizeUnit(packed.lifecycle or 1, UINT8_MAX)
        local phase = longitudinalPhase(packed.segment, current_time)
        packed_values[index] = lifecycle + phase * 256
        if electric_lane ~= true and packed.segment.style == "plasma" then
            plasma_flow_speeds[index] = clamp(
                tonumber(packed.segment.plasmaFlowSpeed)
                    or constants.DEFAULT_PLASMA_FLOW_SPEED,
                constants.MIN_PLASMA_FLOW_SPEED,
                constants.MAX_PLASMA_FLOW_SPEED
            )
            if packed.segment.plasmaNoise == true then
                local longitudinal = packed.segment.longitudinal or {}
                plasma_noise_state[index] = clamp(
                    tonumber(longitudinal.pathOffset) or 0,
                    -FEATURE_DISTANCE_MAX,
                    FEATURE_DISTANCE_MAX
                )
            else
                plasma_noise_state[index] = PLASMA_NOISE_DISABLED
            end
        elseif electric_lane ~= true then
            plasma_flow_speeds[index] = 0
            plasma_noise_state[index] = PLASMA_NOISE_DISABLED
        end
    end
    for index = count + 1, LEGACY_SHADER_SEGMENTS do
        packed_values[index] = 0
        if electric_lane ~= true then
            plasma_flow_speeds[index] = 0
            plasma_noise_state[index] = PLASMA_NOISE_DISABLED
        end
    end

    local feature_state = state.uniforms.featureState
    local plasma_flow_speed = state.uniforms.plasmaFlowSpeed
    local plasma_noise = state.uniforms.plasmaNoise
    for block = 1, MAX_SHADER_PALETTES do
        local offset = (block - 1) * 4
        feature_state[block] = util.vector4(
            packed_values[offset + 1],
            packed_values[offset + 2],
            packed_values[offset + 3],
            packed_values[offset + 4]
        )
        if electric_lane ~= true then
            plasma_flow_speed[block] = util.vector4(
                plasma_flow_speeds[offset + 1],
                plasma_flow_speeds[offset + 2],
                plasma_flow_speeds[offset + 3],
                plasma_flow_speeds[offset + 4]
            )
            plasma_noise[block] = util.vector4(
                plasma_noise_state[offset + 1],
                plasma_noise_state[offset + 2],
                plasma_noise_state[offset + 3],
                plasma_noise_state[offset + 4]
            )
        end
    end
end

local function writeElectricBounds(
    segments,
    count,
    projection
)
    local packed_bounds = state.uniforms.electricBoundsScalars
    local union_minimum_x = 1
    local union_minimum_y = 1
    local union_maximum_x = 0
    local union_maximum_y = 0
    for index = 1, count do
        local minimum_x, minimum_y, maximum_x, maximum_y =
            packedScreenBounds(segments[index])
        packed_bounds[index] = packScreenBounds(
            minimum_x,
            minimum_y,
            maximum_x,
            maximum_y
        )
        union_minimum_x = math.min(union_minimum_x, minimum_x)
        union_minimum_y = math.min(union_minimum_y, minimum_y)
        union_maximum_x = math.max(union_maximum_x, maximum_x)
        union_maximum_y = math.max(union_maximum_y, maximum_y)
    end
    for index = count + 1, LEGACY_SHADER_SEGMENTS do
        packed_bounds[index] = 0
    end

    for block = 1, MAX_SHADER_PALETTES do
        local offset = (block - 1) * 4
        state.uniforms.plasmaFlowSpeed[block] = util.vector4(
            packed_bounds[offset + 1],
            packed_bounds[offset + 2],
            packed_bounds[offset + 3],
            packed_bounds[offset + 4]
        )
    end
    if count <= 0 then
        return util.vector4(0, 0, 0, 0)
    end
    return util.vector4(
        union_minimum_x,
        union_minimum_y,
        union_maximum_x,
        union_maximum_y
    )
end

-- The ABI 6 fallback keeps its original fixed-size arrays, which the two legacy
-- lanes share. Each lane compares against its own copy of what it last sent so
-- an unchanged array is not uploaded again.
local function uploadLegacyArray(lane, shader, name, values, size)
    local shadows = lane.shadows
    if shadows == nil then
        shadows = {}
        lane.shadows = shadows
    end
    local shadow = shadows[name]
    local changed = false
    if shadow == nil or shadow.epoch ~= lane.uploadEpoch then
        shadow = shadow or {}
        shadows[name] = shadow
        changed = true
    end
    for index = 1, size do
        local value = values[index]
        local base = index * 4 - 3
        local x, y, z, w = value.x, value.y, value.z, value.w
        if shadow[base] ~= x
            or shadow[base + 1] ~= y
            or shadow[base + 2] ~= z
            or shadow[base + 3] ~= w
        then
            shadow[base] = x
            shadow[base + 1] = y
            shadow[base + 2] = z
            shadow[base + 3] = w
            changed = true
        end
    end
    if changed then
        shader:setVector4Array(name, values)
        shadow.epoch = lane.uploadEpoch
    end
end

local function uploadLane(
    lane,
    camera_pos,
    segments,
    current_time,
    electric_lane,
    projection
)
    local shader = lane.shader
    if not shaderEnabled(lane) then
        lane.uploadEpoch = (lane.uploadEpoch or 0) + 1
    end
    local candidate_count = math.min(#segments, LEGACY_SHADER_SEGMENTS)
    local palettes, palette_overflow, renderable = buildPalettes(
        segments,
        candidate_count
    )
    segments = renderable
    local count = #segments
    local new_palette_signature = paletteSignature(palettes)
    local palette_changed = new_palette_signature ~= lane.paletteSignature
    if palette_changed then
        writePaletteArrays(palettes)
    end

    local starts = state.uniforms.starts
    local ends = state.uniforms.ends
    writeSegmentState(segments, count, current_time, electric_lane)
    local electric_union_bounds = nil
    if electric_lane == true then
        electric_union_bounds = writeElectricBounds(
            segments,
            count,
            projection
        )
    end
    for index = 1, count do
        local packed = segments[index]
        local segment = packed.segment
        local start_relative = segment.startPos - camera_pos
        local end_relative = segment.endPos - camera_pos
        local metadata = beam_styles.encodeMetadata(
            segment.style,
            packed.paletteIndex,
            packed.opacity,
            segment.intensity,
            segment.seed
        )
        starts[index] = util.vector4(
            start_relative.x,
            start_relative.y,
            start_relative.z,
            segment.startRadius
        )
        ends[index] = util.vector4(
            end_relative.x,
            end_relative.y,
            end_relative.z,
            metadata
        )
    end
    for index = count + 1, lane.lastUploadedCount do
        starts[index] = ZERO_VECTOR4
        ends[index] = ZERO_VECTOR4
    end

    local ok, err = pcall(function()
        if palette_changed then
            shader:setVector4Array("bfxPaletteOuterCore", state.uniforms.paletteOuter)
            shader:setVector4Array("bfxPaletteCoreGeometry", state.uniforms.paletteCore)
            shader:setVector4Array(
                "bfxPaletteBaseShape",
                state.uniforms.paletteBaseShape
            )
            shader:setVector4Array(
                "bfxPaletteLongitudinal",
                state.uniforms.paletteLongitudinal
            )
        end
        uploadLegacyArray(
            lane,
            shader,
            "bfxSegmentStartRadius",
            starts,
            LEGACY_SHADER_SEGMENTS
        )
        uploadLegacyArray(
            lane,
            shader,
            "bfxSegmentEndMetadata",
            ends,
            LEGACY_SHADER_SEGMENTS
        )
        uploadLegacyArray(
            lane,
            shader,
            "bfxSegmentFeatureState",
            state.uniforms.featureState,
            MAX_SHADER_PALETTES
        )
        uploadLegacyArray(
            lane,
            shader,
            "bfxSegmentPlasmaFlowSpeed",
            state.uniforms.plasmaFlowSpeed,
            MAX_SHADER_PALETTES
        )
        if electric_lane ~= true then
            uploadLegacyArray(
                lane,
                shader,
                "bfxSegmentPlasmaNoise",
                state.uniforms.plasmaNoise,
                MAX_SHADER_PALETTES
            )
        end
        if electric_lane == true then
            shader:setVector4(
                "bfxElectricUnionBounds",
                electric_union_bounds
            )
        end
        shader:setInt("bfxSegmentCount", count)
    end)
    if not ok then
        if not lane.uploadFailureLogged then
            lane.uploadFailureLogged = true
            log.warn(string.format(
                "Beam shader uniform upload failed name=%s err=%s",
                lane.name,
                tostring(err)
            ))
        end
        return false, 0, false, 0
    end
    lane.uploadFailureLogged = false
    lane.nextUploadRetryAt = 0

    lane.lastUploadedCount = count
    if palette_changed then
        lane.paletteSignature = new_palette_signature
    end
    return true, #palettes, palette_overflow, count
end

-- Persistent slot allocation. A record keeps the slot it was given for as long
-- as it stays selected, so adding or removing one beam re-uploads one 16-record
-- chunk instead of shifting every later record. The compositor's additive,
-- join-safe and nearest-base composition are all order independent.
local function newSlotAllocator(capacity)
    return {
        capacity = capacity,
        byKey = {},
        owner = {},
        seen = {},
        stamp = 0,
        high = 0,
    }
end

local function resetSlotAllocator(allocator)
    allocator.byKey = {}
    allocator.owner = {}
    allocator.seen = {}
    allocator.stamp = 0
    allocator.high = 0
end

-- entries: array of tables. keyOf(entry) returns the primary key and an
-- optional secondary key. Writes entry.slot (1-based) and returns the highest
-- occupied slot.
local function assignSlots(allocator, entries, count, keyOf)
    allocator.stamp = allocator.stamp + 1
    local stamp = allocator.stamp
    local by_key = allocator.byKey
    local owner = allocator.owner
    local seen = allocator.seen
    local pending = nil
    for index = 1, count do
        local entry = entries[index]
        local primary, secondary = keyOf(entry)
        secondary = secondary or 0
        local slots = by_key[primary]
        local slot = slots and slots[secondary] or nil
        if slot ~= nil and seen[slot] ~= stamp then
            seen[slot] = stamp
            entry.slot = slot
        else
            entry.slot = nil
            pending = pending or {}
            pending[#pending + 1] = entry
        end
    end
    for slot = 1, allocator.high do
        local current = owner[slot]
        if current ~= nil and seen[slot] ~= stamp then
            local slots = by_key[current.primary]
            if slots ~= nil then
                slots[current.secondary] = nil
                if next(slots) == nil then
                    by_key[current.primary] = nil
                end
            end
            owner[slot] = nil
        end
    end
    if pending ~= nil then
        local cursor = 1
        for _, entry in ipairs(pending) do
            while owner[cursor] ~= nil do
                cursor = cursor + 1
            end
            if cursor > allocator.capacity then
                break
            end
            local primary, secondary = keyOf(entry)
            secondary = secondary or 0
            owner[cursor] = { primary = primary, secondary = secondary }
            local slots = by_key[primary]
            if slots == nil then
                slots = {}
                by_key[primary] = slots
            end
            slots[secondary] = cursor
            seen[cursor] = stamp
            entry.slot = cursor
        end
    end
    local high = 0
    for slot = allocator.capacity, 1, -1 do
        if owner[slot] ~= nil then
            high = slot
            break
        end
    end
    allocator.high = high
    return high
end

for page_index = 1, TILED_PAGE_COUNT do
    state.tiledUniforms.recordSlots[page_index] =
        newSlotAllocator(SEGMENTS_PER_PAGE)
    state.tiledUniforms.paletteSlots[page_index] =
        newSlotAllocator(PALETTES_PER_PAGE)
    state.tiledUniforms.occupied[page_index] = {}
end

local function recordSlotKey(packed)
    return packed.compositeKey, packed.slotId or packed.order
end

local function paletteSlotKey(entry)
    return entry.key
end

local function segmentCoordinates(segment)
    local cached = segment.coordinateCache
    if cached == nil then
        local start_pos = segment.startPos
        local end_pos = segment.endPos
        cached = {
            start_pos.x,
            start_pos.y,
            start_pos.z,
            end_pos.x,
            end_pos.y,
            end_pos.z,
        }
        segment.coordinateCache = cached
    end
    return cached
end

local function segmentEnvelopeRadius(segment)
    local cached = segment.envelopeCache
    if cached == nil then
        cached = segmentVisualEnvelope(segment)
        segment.envelopeCache = cached
    end
    return cached
end

-- Positions are uploaded relative to a world anchor that only moves when the
-- camera has travelled a long way from it. The shader adds anchor - eye using
-- the engine's own eye position, so a static beam needs no upload of any kind
-- while the player walks or turns.
local function tiledAnchorOffset(camera_pos)
    local anchor = state.tiledUniforms.anchor
    local camera_x = camera_pos.x
    local camera_y = camera_pos.y
    local camera_z = camera_pos.z
    if anchor.x == nil
        or math.abs(camera_x - anchor.x) > ANCHOR_REACH
        or math.abs(camera_y - anchor.y) > ANCHOR_REACH
        or math.abs(camera_z - anchor.z) > ANCHOR_REACH
    then
        anchor.x = math.floor(camera_x / ANCHOR_GRID + 0.5) * ANCHOR_GRID
        anchor.y = math.floor(camera_y / ANCHOR_GRID + 0.5) * ANCHOR_GRID
        anchor.z = math.floor(camera_z / ANCHOR_GRID + 0.5) * ANCHOR_GRID
    end
    return anchor.x, anchor.y, anchor.z
end

local function writeTiledPalettes(page_index, palettes)
    local uniforms = state.tiledUniforms
    local allocator = uniforms.paletteSlots[page_index]
    assignSlots(allocator, palettes, #palettes, paletteSlotKey)
    local offset = (page_index - 1) * PALETTES_PER_PAGE
    for _, entry in ipairs(palettes) do
        local target_index = offset + entry.slot
        setSlot(
            uniforms.paletteOuter,
            target_index,
            entry.color[1],
            entry.color[2],
            entry.color[3],
            entry.coreRatio
        )
        setSlot(
            uniforms.paletteCore,
            target_index,
            entry.coreColor[1],
            entry.coreColor[2],
            entry.coreColor[3],
            entry.styleScale
        )
        setSlot(
            uniforms.paletteBaseShape,
            target_index,
            entry.baseShape[1],
            entry.baseShape[2],
            entry.baseShape[3],
            entry.baseShape[4]
        )
        setSlot(
            uniforms.paletteLongitudinal,
            target_index,
            entry.longitudinal.shape,
            entry.longitudinal.endRadius,
            entry.longitudinal.primary,
            entry.longitudinal.secondary
        )
    end
end

-- Neighbor references only become known after both pages own their final slots.
-- The composite shader reads one pair of packed lighting values per lit slot.
local function writeFilamentLight(uniforms, slot, light)
    local array = uniforms.filamentLight
    local index = math.floor((slot + 1) / 2)
    local base = (index - 1) * 4
    if slot % 2 == 1 then
        setSlot(array, index, light.profile, light.light,
            array.numbers[base + 3], array.numbers[base + 4])
    else
        setSlot(array, index, array.numbers[base + 1], array.numbers[base + 2],
            light.profile, light.light)
    end
    uniforms.hasLighting = true
end

-- Writes one page's records into its four 16-record chunks. Returns the page
-- count the shader must iterate (the highest occupied slot), the number of
-- live records, and the union of their conservative screen bounds.
local function writeTiledPage(
    page_index,
    segments,
    palettes,
    anchor_x,
    anchor_y,
    anchor_z,
    current_time
)
    local uniforms = state.tiledUniforms
    local count = math.min(#segments, SEGMENTS_PER_PAGE)
    local high = uniforms.recordSlots[page_index].high
    local first_chunk = (page_index - 1) * CHUNKS_PER_PAGE
    local chunks = uniforms.chunks
    local occupied = uniforms.occupied[page_index]
    for slot = 1, high do
        occupied[slot] = false
    end
    local union_minimum_x = 1
    local union_minimum_y = 1
    local union_maximum_x = 0
    local union_maximum_y = 0

    for index = 1, count do
        local packed = segments[index]
        local slot = packed.slot
        if slot ~= nil then
            occupied[slot] = true
            local segment = packed.segment
            local chunk = chunks[
                first_chunk + math.floor((slot - 1) / RECORDS_PER_CHUNK) + 1
            ]
            local local_slot = (slot - 1) % RECORDS_PER_CHUNK + 1
            local coordinates = segmentCoordinates(segment)
            local palette = palettes[packed.paletteIndex + 1]
            local metadata = beam_styles.encodeMetadata(
                segment.style,
                palette.slot - 1,
                packed.opacity,
                segment.intensity,
                segment.seed
            )
            setSlot(
                chunk.starts,
                local_slot,
                coordinates[1] - anchor_x,
                coordinates[2] - anchor_y,
                coordinates[3] - anchor_z,
                segment.startRadius
            )
            setSlot(
                chunk.ends,
                local_slot,
                coordinates[4] - anchor_x,
                coordinates[5] - anchor_y,
                coordinates[6] - anchor_z,
                metadata
            )
            local feature = quantizeUnit(packed.lifecycle or 1, UINT8_MAX)
                + longitudinalPhase(segment, current_time) * 256
            local plasma_flow = 0
            local plasma_noise = PLASMA_NOISE_DISABLED
            if segment.style == "filament" then
                -- Solid filaments reuse the longitudinal phase and plasma fields.
                -- Each integer stays within the exact 24-bit float range.
                plasma_noise = packed.joins or 0
                if segment.surface then
                    local surface = segment.surface
                    feature = feature + quantizeUnit(surface.phase, UINT16_MAX) * 256
                    plasma_flow = surface.span
                    plasma_noise = plasma_noise + quantizeUnit(surface.strength, UINT8_MAX) * 65536
                end
                if segment.shading then
                    plasma_flow = -1 - plasma_flow
                    writeFilamentLight(uniforms, (page_index - 1) * SEGMENTS_PER_PAGE + slot,
                        segment.shading)
                end
            elseif segment.style == "plasma" then
                plasma_flow = clamp(
                    tonumber(segment.plasmaFlowSpeed)
                        or constants.DEFAULT_PLASMA_FLOW_SPEED,
                    constants.MIN_PLASMA_FLOW_SPEED,
                    constants.MAX_PLASMA_FLOW_SPEED
                )
                if segment.plasmaNoise == true then
                    local longitudinal = segment.longitudinal or {}
                    plasma_noise = clamp(
                        tonumber(longitudinal.pathOffset) or 0,
                        -FEATURE_DISTANCE_MAX,
                        FEATURE_DISTANCE_MAX
                    )
                end
            end
            setSlot(
                chunk.states,
                local_slot,
                feature,
                plasma_flow,
                plasma_noise,
                segmentEnvelopeRadius(segment)
            )
            local minimum_x, minimum_y, maximum_x, maximum_y =
                packedScreenBounds(packed)
            union_minimum_x = math.min(union_minimum_x, minimum_x)
            union_minimum_y = math.min(union_minimum_y, minimum_y)
            union_maximum_x = math.max(union_maximum_x, maximum_x)
            union_maximum_y = math.max(union_maximum_y, maximum_y)
        end
    end
    -- A freed slot below the page count stays inside the shader's loop. Its
    -- negative envelope tells the staging pass to give it no screen footprint.
    for slot = 1, high do
        if not occupied[slot] then
            local chunk = chunks[
                first_chunk + math.floor((slot - 1) / RECORDS_PER_CHUNK) + 1
            ]
            setSlot(
                chunk.states,
                (slot - 1) % RECORDS_PER_CHUNK + 1,
                0,
                0,
                PLASMA_NOISE_DISABLED,
                UNUSED_RECORD_ENVELOPE
            )
        end
    end
    return high,
        count,
        union_minimum_x,
        union_minimum_y,
        union_maximum_x,
        union_maximum_y
end

-- Scalar uniforms are cheap to set, but stock OpenMW 0.51 still writes every
-- set into its settings document, so unchanged values are not re-sent either.
local function sendTiledScalar(lane, key, sender, ...)
    local sent = lane.sentScalars
    local previous = sent[key]
    local count = select("#", ...)
    local changed = previous == nil or previous.epoch ~= lane.uploadEpoch
    if not changed then
        for index = 1, count do
            if previous[index] ~= (select(index, ...)) then
                changed = true
                break
            end
        end
    end
    if not changed then
        return
    end
    sender(...)
    previous = previous or {}
    for index = 1, count do
        previous[index] = (select(index, ...))
    end
    previous.epoch = lane.uploadEpoch
    sent[key] = previous
end

local function sendTiledCounts(lane, shader, count0, count1)
    sendTiledScalar(lane, "count0", function(value)
        shader:setInt("bfxPage0SegmentCount", value)
    end, count0)
    sendTiledScalar(lane, "count1", function(value)
        shader:setInt("bfxPage1SegmentCount", value)
    end, count1)
end

local function uploadTiled(lane, camera_pos, pages, current_time)
    local shader = lane.shader
    -- OpenMW silently drops uniform sets while postprocessing is off, and a
    -- technique that is not in the chain may have been reset. Only trust the
    -- recorded upload state while the technique is verifiably enabled.
    if not shaderEnabled(lane) then
        lane.uploadEpoch = lane.uploadEpoch + 1
    end
    local epoch = lane.uploadEpoch
    local uniforms = state.tiledUniforms
    local anchor_x, anchor_y, anchor_z = tiledAnchorOffset(camera_pos)

    local page_palette_counts = {}
    local palette_overflow = false
    local palette_count = 0
    local counts = {}
    local union_minimum_x = 1
    local union_minimum_y = 1
    local union_maximum_x = 0
    local union_maximum_y = 0
    local total_count = 0
    for page_index = 1, TILED_PAGE_COUNT do
        local page = pages[page_index] or { segments = {} }
        local palettes, overflow, renderable = buildPalettes(
            page.segments or {},
            math.min(#(page.segments or {}), SEGMENTS_PER_PAGE),
            PALETTES_PER_PAGE
        )
        pages[page_index] = page
        page.segments = renderable
        page.palettes = palettes
        assignSlots(uniforms.recordSlots[page_index], renderable, #renderable, recordSlotKey)
        page_palette_counts[page_index] = #palettes
        palette_count = palette_count + #palettes
        palette_overflow = palette_overflow or overflow
        writeTiledPalettes(page_index, palettes)
    end
    filament.connect(pages)
    uniforms.hasLighting = false
    for page_index = 1, TILED_PAGE_COUNT do
        local page = pages[page_index]
        local high, live, minimum_x, minimum_y, maximum_x, maximum_y =
            writeTiledPage(
                page_index,
                page.segments,
                page.palettes,
                anchor_x,
                anchor_y,
                anchor_z,
                current_time
            )
        counts[page_index] = high
        total_count = total_count + live
        if live > 0 then
            union_minimum_x = math.min(union_minimum_x, minimum_x)
            union_minimum_y = math.min(union_minimum_y, minimum_y)
            union_maximum_x = math.max(union_maximum_x, maximum_x)
            union_maximum_y = math.max(union_maximum_y, maximum_y)
        end
    end
    -- Snap the union outward so sub-pixel camera motion does not change it.
    if total_count > 0 then
        union_minimum_x = math.floor(clamp(union_minimum_x, 0, 1) * 64) / 64
        union_minimum_y = math.floor(clamp(union_minimum_y, 0, 1) * 64) / 64
        union_maximum_x = math.ceil(clamp(union_maximum_x, 0, 1) * 64) / 64
        union_maximum_y = math.ceil(clamp(union_maximum_y, 0, 1) * 64) / 64
    else
        union_minimum_x, union_minimum_y = 0, 0
        union_maximum_x, union_maximum_y = 0, 0
    end

    local uploaded_arrays = 0
    local ok, err = pcall(function()
        uploaded_arrays = uploaded_arrays
            + uploadSlotArray(shader, uniforms.paletteOuter, epoch)
            + uploadSlotArray(shader, uniforms.paletteCore, epoch)
            + uploadSlotArray(shader, uniforms.paletteBaseShape, epoch)
            + uploadSlotArray(shader, uniforms.paletteLongitudinal, epoch)
        if uniforms.hasLighting then
            uploaded_arrays = uploaded_arrays + uploadSlotArray(shader, uniforms.filamentLight, epoch)
        end
        for page_index = 1, TILED_PAGE_COUNT do
            local used_chunks = math.ceil(
                (counts[page_index] or 0) / RECORDS_PER_CHUNK
            )
            local first_chunk = (page_index - 1) * CHUNKS_PER_PAGE
            for chunk_index = first_chunk + 1, first_chunk + used_chunks do
                local chunk = uniforms.chunks[chunk_index]
                uploaded_arrays = uploaded_arrays
                    + uploadSlotArray(shader, chunk.starts, epoch)
                    + uploadSlotArray(shader, chunk.ends, epoch)
                    + uploadSlotArray(shader, chunk.states, epoch)
            end
        end
        sendTiledCounts(lane, shader, counts[1] or 0, counts[2] or 0)
        sendTiledScalar(lane, "anchor", function(x, y, z)
            shader:setVector3("bfxAnchor", util.vector3(x, y, z))
        end, anchor_x, anchor_y, anchor_z)
        sendTiledScalar(lane, "union", function(x0, y0, x1, y1)
            shader:setVector4(
                "bfxBeamUnionBounds",
                util.vector4(x0, y0, x1, y1)
            )
        end,
            union_minimum_x,
            union_minimum_y,
            union_maximum_x,
            union_maximum_y
        )
    end)
    state.diagnostics.uploadedArrays = uploaded_arrays
    if not ok then
        if not lane.uploadFailureLogged then
            lane.uploadFailureLogged = true
            log.warn(string.format(
                "Beam tiled shader uniform upload failed name=%s err=%s",
                lane.name,
                tostring(err)
            ))
        end
        return false, 0, false, 0, counts, page_palette_counts
    end

    lane.uploadFailureLogged = false
    lane.nextUploadRetryAt = 0
    lane.lastUploadedCount = total_count
    return true,
        palette_count,
        palette_overflow,
        total_count,
        counts,
        page_palette_counts
end

local function serviceTiled(lane, pages, camera_pos, current_time)
    local total = 0
    for page_index = 1, TILED_PAGE_COUNT do
        total = total + #((pages[page_index] or {}).segments or {})
    end
    if total == 0 then
        if laneActive(lane) then
            disableShader(lane)
        end
        return true, 0, false, 0, { 0, 0 }, { 0, 0 }
    end
    if ensureShader(lane, current_time) == nil then
        return false, 0, false, 0, { 0, 0 }, { 0, 0 }
    end
    state.diagnostics.tiledBackendAvailable = true
    if current_time < lane.nextUploadRetryAt then
        return false, 0, false, 0, { 0, 0 }, { 0, 0 }
    end
    if not requestShaderEnable(lane, current_time) then
        return false, 0, false, 0, { 0, 0 }, { 0, 0 }
    end
    local ok, palette_count, palette_overflow, uploaded_count, counts,
        page_palette_counts =
        uploadTiled(lane, camera_pos, pages, current_time)
    if not ok then
        disableShader(lane, true)
        lane.nextUploadRetryAt = current_time + SHADER_RETRY_SECONDS
        return false, 0, false, 0, { 0, 0 }, { 0, 0 }
    end
    return true,
        palette_count,
        palette_overflow,
        uploaded_count,
        counts,
        page_palette_counts
end

local function splitRenderLanes(segments)
    local core_segments = {}
    local electric_segments = {}
    for _, packed in ipairs(segments) do
        if packed.segment.style == "electric" then
            electric_segments[#electric_segments + 1] = packed
        else
            core_segments[#core_segments + 1] = packed
        end
    end
    return core_segments, electric_segments
end

local function prepareTiledPages(selected, remaining)
    for _, collection in ipairs({ selected or {}, remaining or {} }) do
        for _, candidate in ipairs(collection) do
            local entry = paletteEntry(candidate.segment)
            candidate.paletteClassKey = entry.classKey
            candidate.paletteKey = entry.key
            candidate.paletteBackfill = nil
        end
    end
    local pages, packed, stats = scheduler.packPages(
        selected,
        remaining,
        {
            pageCount = TILED_PAGE_COUNT,
            pageCapacity = SEGMENTS_PER_PAGE,
            paletteCapacity = PALETTES_PER_PAGE,
            classKey = function(candidate)
                return candidate.paletteClassKey
            end,
            paletteKey = function(candidate)
                return candidate.paletteKey
            end,
        }
    )
    local coverage = 0
    local tile_references = 0
    local full_screen_bounds = 0
    local tile_columns = state.viewportWidth ~= nil
        and math.max(1, math.ceil(state.viewportWidth / 16))
        or nil
    local tile_rows = state.viewportHeight ~= nil
        and math.max(1, math.ceil(state.viewportHeight / 16))
        or nil
    for _, candidate in ipairs(packed) do
        coverage = coverage + (tonumber(candidate.screenCoverage) or 1)
        if tile_columns ~= nil and tile_rows ~= nil then
            local minimum_x, minimum_y, maximum_x, maximum_y =
                packedScreenBounds(candidate)
            local first_x = math.max(
                0,
                math.min(tile_columns - 1, math.floor(minimum_x * tile_columns))
            )
            local first_y = math.max(
                0,
                math.min(tile_rows - 1, math.floor(minimum_y * tile_rows))
            )
            local last_x = math.max(
                first_x,
                math.min(tile_columns - 1, math.ceil(maximum_x * tile_columns) - 1)
            )
            local last_y = math.max(
                first_y,
                math.min(tile_rows - 1, math.ceil(maximum_y * tile_rows) - 1)
            )
            tile_references = tile_references
                + (last_x - first_x + 1) * (last_y - first_y + 1)
        end
        if candidate.screenBoundsUncertain == true then
            full_screen_bounds = full_screen_bounds + 1
        end
    end
    return pages,
        packed,
        stats,
        coverage,
        full_screen_bounds,
        tile_references
end

local function fallbackSelection(selected, remaining)
    local candidates = {}
    for _, candidate in ipairs(selected or {}) do
        candidates[#candidates + 1] = candidate
    end
    for _, candidate in ipairs(remaining or {}) do
        candidates[#candidates + 1] = candidate
    end
    local fallback = scheduler.select(
        candidates,
        LEGACY_SHADER_SEGMENTS,
        state.fallbackScheduler
    )
    table.sort(fallback, function(left, right)
        if left.viewportPriority ~= right.viewportPriority then
            return left.viewportPriority < right.viewportPriority
        end
        if left.distanceSquared ~= right.distanceSquared then
            return left.distanceSquared < right.distanceSquared
        end
        if left.beamId ~= right.beamId then
            return left.beamId < right.beamId
        end
        return left.order < right.order
    end)
    return fallback
end

local function serviceLane(
    lane,
    segments,
    camera_pos,
    current_time,
    electric_lane,
    projection
)
    if #segments == 0 then
        if laneActive(lane) then
            disableShader(lane)
        end
        return true, 0, false, 0
    end

    if ensureShader(lane, current_time) == nil then
        return false, 0, false, 0
    end
    if current_time < lane.nextUploadRetryAt then
        return false, 0, false, 0
    end
    if not requestShaderEnable(lane, current_time) then
        return false, 0, false, 0
    end
    local ok, palette_count, palette_overflow, uploaded_count = uploadLane(
        lane,
        camera_pos,
        segments,
        current_time,
        electric_lane,
        projection
    )
    if not ok then
        disableShader(lane, true)
        lane.nextUploadRetryAt = current_time + SHADER_RETRY_SECONDS
        return false, 0, false, 0
    end
    return true, palette_count, palette_overflow, uploaded_count
end

local function updateCapacityDiagnostics(
    active_count,
    rendered_count,
    capacity_culled_count,
    palette_culled_count
)
    local eligible_count = tonumber(state.diagnostics.eligibleSegments) or 0
    state.diagnostics.renderedSegments = rendered_count
    state.diagnostics.culledByCapacity = math.max(0, capacity_culled_count)
    state.diagnostics.culledByPalette = math.max(0, palette_culled_count)
    if eligible_count > rendered_count and not state.overflowLogged then
        state.overflowLogged = true
        log.warn(string.format(
            "Beam visual capacity reached eligible=%d rendered=%d active=%d; gameplay remains active",
            eligible_count,
            rendered_count,
            active_count
        ))
    elseif eligible_count <= rendered_count then
        state.overflowLogged = false
    end
end

local function hasAnyBeams()
    return next(state.beams) ~= nil
end

-- Called every frame that has nothing to draw. The legacy lanes are disabled at
-- once; the tiled technique is first zeroed and only disabled after it has
-- stayed idle for SHADER_LINGER_SECONDS.
local function idleShaders()
    if laneActive(state.lanes.core) then
        disableShader(state.lanes.core)
    end
    if laneActive(state.lanes.electric) then
        disableShader(state.lanes.electric)
    end
    local tiled = state.lanes.tiled
    if laneActive(tiled) then
        local enabled = tiled.shader ~= nil and shaderEnabled(tiled)
        local real_time = core.getRealTime()
        if state.idleSince == nil then
            state.idleSince = real_time
            if enabled then
                pcall(sendTiledCounts, tiled, tiled.shader, 0, 0)
            end
            tiled.lastUploadedCount = 0
        end
        if not enabled
            or real_time - state.idleSince >= SHADER_LINGER_SECONDS
        then
            disableShader(tiled)
            state.idleSince = nil
        end
    end
    state.diagnostics.renderedSegments = 0
    state.diagnostics.culledByPalette = 0
    state.diagnostics.paletteCount = 0
    state.diagnostics.paletteOverflow = false
    state.diagnostics.backend = "none"
    state.diagnostics.backendReason = "no_segments"
    state.diagnostics.coverageRatio = 0
    state.diagnostics.tiledBackendActive = false
    state.diagnostics.fallbackActive = false
    state.diagnostics.page0Segments = 0
    state.diagnostics.page1Segments = 0
    state.diagnostics.page0Palettes = 0
    state.diagnostics.page1Palettes = 0
    state.diagnostics.estimatedScreenCoverage = 0
    state.diagnostics.estimatedTileReferences = 0
    state.diagnostics.fullScreenBoundSegments = 0
    state.coverageLegacyPreferred = false
end

local function disableWhenEmpty()
    if not hasAnyBeams() then
        idleShaders()
    end
end

local function removeRenderKeys(keys)
    for _, key in ipairs(keys or {}) do
        state.beams[key] = nil
    end
end

local function clearFrameworkBeams()
    state.beams = {}
    scheduler.reset(state.scheduler)
    scheduler.reset(state.fallbackScheduler)
    disableWhenEmpty()
end

function beam_renderer.beginRendererSession(renderer_session)
    local accepted, err = protocol_state.beginRendererSession(
        state.protocol,
        renderer_session
    )
    if not accepted then
        return false, err
    end
    clearFrameworkBeams()
    return true
end

local function handleProtocolResult(result)
    removeRenderKeys(result and result.removedKeys)
    if result and result.clear then
        clearFrameworkBeams()
    end
    if result and result.requestResync and type(state.resyncHandler) == "function" then
        pcall(state.resyncHandler, result.resyncReason or "renderer_resync")
    end
end

local function renderBeamFromPacket(packet)
    local lifecycle = packet.lifecycle
    local beam = {
        id = packet.compositeRenderKey,
        sortKey = packet.compositeRenderKey,
        compositeRenderKey = packet.compositeRenderKey,
        producerKey = protocol.producerKey(packet),
        revision = packet.revision,
        animationStartedAt = packet.animationStartedAt,
        createdAt = lifecycle.createdAt,
        fadeStartAt = lifecycle.fadeStartAt,
        expiresAt = lifecycle.expiresAt,
        spaceKey = packet.spaceKey,
        priority = packet.priority,
        style = "smooth",
        segments = {},
    }
    for index, segment in ipairs(packet.segments) do
        local copied = copyProtocolSegment(segment, beam, index)
        if copied ~= nil then
            beam.segments[#beam.segments + 1] = copied
        end
    end
    if #beam.segments == #packet.segments and #beam.segments > 0 then
        return beam
    end
    return nil
end

function beam_renderer.setResyncHandler(handler)
    state.resyncHandler = type(handler) == "function" and handler or nil
end

function beam_renderer.protocolStatus()
    ---@type table<string, any>
    local status = protocol_state.status(state.protocol)
    for name, value in pairs(state.diagnostics) do
        status[name] = value
    end
    status.rendererAvailable = postprocessingAvailable()
    status.shaderLoaded = state.lanes.core.shader ~= nil
        or state.lanes.electric.shader ~= nil
        or state.lanes.tiled.shader ~= nil
    status.shaderEnabled = shaderEnabled(state.lanes.tiled)
        or shaderEnabled(state.lanes.core)
        or shaderEnabled(state.lanes.electric)
    status.tiledShaderLoaded = state.lanes.tiled.shader ~= nil
    status.tiledShaderEnabled = shaderEnabled(state.lanes.tiled)
    status.coreShaderLoaded = state.lanes.core.shader ~= nil
    status.coreShaderEnabled = shaderEnabled(state.lanes.core)
    status.electricShaderLoaded = state.lanes.electric.shader ~= nil
    status.electricShaderEnabled = shaderEnabled(state.lanes.electric)
    return status
end

function beam_renderer.onSnapshot(payload)
    local result = protocol_state.applySnapshot(state.protocol, payload)
    handleProtocolResult(result)
    if not result.accepted then
        return false, result.error
    end
    local beam = renderBeamFromPacket(result.packet)
    if beam == nil then
        return false, "invalid_render_packet"
    end
    state.beams[result.packet.compositeRenderKey] = beam
    return true
end

-- Segments added to the end of a beam. The segments already held stay as they
-- are (keeping their shader slots and cached coordinates); those the provider
-- evicted are dropped by serial and the new ones are added after them.
function beam_renderer.onAppend(payload)
    local result = protocol_state.applyAppend(state.protocol, payload)
    handleProtocolResult(result)
    if not result.accepted then
        return false, result.error
    end
    local packet = result.packet
    local key = packet.compositeRenderKey
    local beam = state.beams[key]
    if beam == nil then
        -- Everything held here had already expired and the beam was dropped.
        -- The packet carries the beam-level fields, so start it again from
        -- the new segments.
        beam = renderBeamFromPacket(packet)
        if beam == nil then
            return false, "invalid_render_packet"
        end
        state.beams[key] = beam
        return true
    end

    local added = {}
    for index, segment in ipairs(packet.segments) do
        local copied = copyProtocolSegment(segment, beam, index)
        if copied == nil then
            return false, "invalid_render_packet"
        end
        added[index] = copied
    end

    local segments = beam.segments
    local retain_from = packet.retainFromSerial
    local kept = 0
    local held = #segments
    for index = 1, held do
        local segment = segments[index]
        if (segment.serial or 0) >= retain_from then
            kept = kept + 1
            segments[kept] = segment
        end
    end
    for index = held, kept + 1, -1 do
        segments[index] = nil
    end
    for index = 1, #added do
        segments[kept + index] = added[index]
    end
    beam.revision = packet.revision
    return true
end

-- Position-only update for a connected path. The retained segment tables are
-- kept, so their cached palette entries and envelopes stay valid; only the
-- endpoints, path offsets and (for loops) the loop length change.
local function applyGeometryPacket(packet)
    local beam = state.beams[packet.compositeRenderKey]
    if beam == nil then
        -- The beam already expired on this side.
        return true
    end
    local segments = beam.segments
    local count = #segments
    if count ~= packet.segmentCount then
        -- A segment expired locally; the beam is ending and keeps its shape.
        return true
    end
    local points = packet.points
    local offsets = packet.pathOffsets
    for index = 1, count do
        local segment = segments[index]
        local base = (index - 1) * 3
        segment.startPos = util.vector3(
            points[base + 1],
            points[base + 2],
            points[base + 3]
        )
        segment.endPos = util.vector3(
            points[base + 4],
            points[base + 5],
            points[base + 6]
        )
        segment.coordinateCache = nil
        local longitudinal = segment.longitudinal
        if longitudinal ~= nil then
            longitudinal.pathOffset = offsets[index]
            if segment.surface then
                filament.move(segment.surface, offsets[index],
                    points[base + 1], points[base + 2], points[base + 3],
                    points[base + 4], points[base + 5], points[base + 6])
            end
            if packet.loopLength ~= nil and longitudinal.loop == true then
                longitudinal.loopLength = packet.loopLength
            end
        end
    end
    beam.revision = packet.revision
    return true
end

function beam_renderer.onGeometry(payload)
    local result = protocol_state.applyGeometry(state.protocol, payload)
    handleProtocolResult(result)
    if not result.accepted then
        return false, result.error
    end
    return applyGeometryPacket(result.packet)
end

-- Several position-only updates delivered as one event.
function beam_renderer.onGeometryBatch(payload)
    local result = protocol_state.applyGeometryBatch(state.protocol, payload)
    handleProtocolResult(result)
    if not result.accepted then
        return false, result.error
    end
    for _, packet in ipairs(result.packets) do
        applyGeometryPacket(packet)
    end
    return true
end

function beam_renderer.onProtocolRemove(payload)
    local result = protocol_state.applyRemove(state.protocol, payload)
    handleProtocolResult(result)
    if not result.accepted then
        return false, result.error
    end
    state.beams[result.packet.compositeRenderKey] = nil
    disableWhenEmpty()
    return true
end

function beam_renderer.onProviderReset(payload)
    local result = protocol_state.applyProviderReset(state.protocol, payload)
    handleProtocolResult(result)
    if result.accepted and result.clear then
        scheduler.reset(state.scheduler)
        scheduler.reset(state.fallbackScheduler)
    end
    return result.accepted, result.error
end

function beam_renderer.onViewerReconcileReset(payload)
    local result = protocol_state.applyViewerReconcileReset(state.protocol, payload)
    handleProtocolResult(result)
    return result.accepted, result.error
end

function beam_renderer.onFrame()
    local current_time = now()
    local ok_camera, camera_pos = pcall(camera.getPosition)
    if not ok_camera or camera_pos == nil then
        state.diagnostics.eligibleSegments = 0
        state.diagnostics.renderedSegments = 0
        state.diagnostics.culledByCapacity = 0
        state.diagnostics.culledByPalette = 0
        state.diagnostics.backend = "none"
        state.diagnostics.backendReason = "camera_unavailable"
        state.diagnostics.coverageRatio = 0
        state.coverageLegacyPreferred = false
        if laneActive(state.lanes.tiled)
            or laneActive(state.lanes.core)
            or laneActive(state.lanes.electric)
        then
            disableAllShaders()
        end
        return
    end
    local segments, active_count, _, projection, remaining = collectSegments(
        camera_pos,
        current_time,
        currentSpaceKey()
    )
    if #segments == 0 then
        state.diagnostics.culledByPalette = 0
        state.diagnostics.paletteBackfilledSegments = 0
        state.diagnostics.estimatedScreenCoverage = 0
        state.diagnostics.estimatedTileReferences = 0
        state.diagnostics.fullScreenBoundSegments = 0
        state.diagnostics.backendReason = "no_segments"
        state.diagnostics.coverageRatio = 0
        state.diagnostics.uploadedArrays = 0
        state.coverageLegacyPreferred = false
        state.selectionPressure = false
        idleShaders()
        return
    end
    state.idleSince = nil

    local pages, tiled_segments, pack_stats, coverage, full_screen_bounds,
        tile_references =
        prepareTiledPages(segments, remaining)
    local tile_count = nil
    if state.viewportWidth ~= nil and state.viewportHeight ~= nil then
        tile_count = math.max(1, math.ceil(state.viewportWidth / 16))
            * math.max(1, math.ceil(state.viewportHeight / 16))
    end
    -- The ABI 6 pair is a load-failure fallback only. Measured in OpenMW 0.51
    -- the two backends differ by well under a millisecond of GPU time, while
    -- the legacy lanes must re-upload camera-relative positions every frame
    -- the camera moves. The coverage ratio is still reported for diagnostics.
    local _, coverage_ratio = render_backend.preferLegacyForCoverage({
        segmentCount = #segments,
        legacyCapacity = LEGACY_SHADER_SEGMENTS,
        screenCoverage = coverage,
        tileReferences = tile_references,
        tileCount = tile_count,
        currentlyLegacy = false,
    })
    state.coverageLegacyPreferred = false
    state.diagnostics.coverageRatio = coverage_ratio

    local tiled_ok, tiled_palettes, tiled_palette_overflow, tiled_uploaded,
        page_counts, page_palette_counts = serviceTiled(
            state.lanes.tiled,
            pages,
            camera_pos,
            current_time
        )
    local tiled_active = tiled_ok and shaderEnabled(state.lanes.tiled)
    state.diagnostics.tiledBackendAvailable = state.lanes.tiled.shader ~= nil
        and state.lanes.tiled.shaderLoadFailed ~= true

    if tiled_active then
        if laneActive(state.lanes.core) then
            disableShader(state.lanes.core)
        end
        if laneActive(state.lanes.electric) then
            disableShader(state.lanes.electric)
        end
        state.diagnostics.uploadHealthy = true
        state.diagnostics.backend = "tiled_v11"
        state.diagnostics.backendReason = #segments > LEGACY_SHADER_SEGMENTS
                and "capacity"
            or "primary"
        state.diagnostics.tiledBackendActive = true
        state.diagnostics.fallbackActive = false
        state.diagnostics.paletteCount = tiled_palettes
        state.diagnostics.paletteBackfilledSegments =
            pack_stats.backfilledSegments or 0
        state.diagnostics.page0Segments = page_counts[1] or 0
        state.diagnostics.page1Segments = page_counts[2] or 0
        state.diagnostics.page0Palettes = page_palette_counts[1] or 0
        state.diagnostics.page1Palettes = page_palette_counts[2] or 0
        state.diagnostics.estimatedScreenCoverage = coverage
        state.diagnostics.estimatedTileReferences = tile_references
        state.diagnostics.fullScreenBoundSegments = full_screen_bounds
        local backfilled = pack_stats.backfilledSegments or 0
        local primary_packed = math.max(0, #tiled_segments - backfilled)
        local palette_culled = math.max(
            0,
            #segments - primary_packed
        ) + math.max(0, #tiled_segments - tiled_uploaded)
        local capacity_culled = math.max(
            0,
            state.diagnostics.eligibleSegments - #segments - backfilled
        )
        state.diagnostics.paletteOverflow = tiled_palette_overflow
            or palette_culled > 0
        updateCapacityDiagnostics(
            active_count,
            tiled_uploaded,
            capacity_culled,
            palette_culled
        )
    else
        local fallback_segments = fallbackSelection(segments, remaining)
        local core_segments, electric_segments = splitRenderLanes(
            fallback_segments
        )
        local core_ok, core_palettes, core_palette_overflow, core_uploaded =
            serviceLane(
                state.lanes.core,
                core_segments,
                camera_pos,
                current_time,
                false,
                projection
            )
        local electric_ok, electric_palettes, electric_palette_overflow,
            electric_uploaded = serviceLane(
                state.lanes.electric,
                electric_segments,
                camera_pos,
                current_time,
                true,
                projection
            )
        local uploaded_count = core_uploaded + electric_uploaded
        local palette_culled = 0
        if core_ok then
            palette_culled = palette_culled
                + math.max(0, #core_segments - core_uploaded)
        end
        if electric_ok then
            palette_culled = palette_culled
                + math.max(0, #electric_segments - electric_uploaded)
        end
        state.diagnostics.uploadHealthy = core_ok and electric_ok
        state.diagnostics.backend = "legacy_v6"
        state.diagnostics.backendReason = "tiled_unavailable"
        state.diagnostics.uploadedArrays = 0
        state.diagnostics.tiledBackendActive = false
        state.diagnostics.fallbackActive = true
        state.diagnostics.paletteCount = core_palettes + electric_palettes
        state.diagnostics.paletteOverflow = core_palette_overflow
            or electric_palette_overflow
        state.diagnostics.paletteBackfilledSegments = 0
        state.diagnostics.page0Segments = uploaded_count
        state.diagnostics.page1Segments = 0
        state.diagnostics.page0Palettes = core_palettes + electric_palettes
        state.diagnostics.page1Palettes = 0
        state.diagnostics.estimatedScreenCoverage = coverage
        state.diagnostics.estimatedTileReferences = tile_references
        state.diagnostics.fullScreenBoundSegments = full_screen_bounds
        updateCapacityDiagnostics(
            active_count,
            uploaded_count,
            math.max(
                0,
                state.diagnostics.eligibleSegments - #fallback_segments
            ),
            palette_culled
        )
    end

    -- Slot order only matters when something has to be left out. Otherwise a
    -- stable order keeps page and palette assignment unchanged between frames.
    state.selectionPressure = state.diagnostics.paletteOverflow == true
        or (tonumber(state.diagnostics.culledByCapacity) or 0) > 0

    if state.diagnostics.paletteOverflow and not state.paletteOverflowLogged then
        state.paletteOverflowLogged = true
        log.warn(string.format(
            "Beam palette capacity reached renderedPalettes=%d per lane; closest appearances are reused",
            PALETTES_PER_PAGE
        ))
    elseif not state.diagnostics.paletteOverflow then
        state.paletteOverflowLogged = false
    end
end

function beam_renderer.capacity()
    return MAX_SHADER_SEGMENTS
end

return beam_renderer
