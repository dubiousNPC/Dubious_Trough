---@omw-context player

local camera = require("openmw.camera")
local core = require("openmw.core")
local self = require("openmw.self")
local util = require("openmw.util")
local vfs = require("openmw.vfs")

local constants = require("scripts.beamfx.shared.constants")
local beam_styles = require("scripts.beamfx.shared.styles")
local log = require("scripts.beamfx.shared.log").new("player.renderer")
local protocol = require("scripts.beamfx.shared.protocol")
local rope_image = require("scripts.beamfx.shared.rope_image")
local space = require("scripts.beamfx.shared.space")
local protocol_state = require("scripts.beamfx.player.protocol_state")
local scheduler = require("scripts.beamfx.player.scheduler")
local filament_joins = require("scripts.beamfx.player.filament_joins")
local shading_planes = require("scripts.beamfx.shared.shading")

local beam_renderer = {}

local SHADER_NAME = constants.SHADER_RESOURCE
local ELECTRIC_SHADER_NAME = constants.ELECTRIC_SHADER_RESOURCE
local TEXTURE_INSET_NAME = constants.TEXTURE_INSET_RESOURCE
local MAX_SHADER_SEGMENTS = beam_styles.SEGMENT_CAPACITY
local MAX_SHADER_PALETTES = beam_styles.PALETTE_CAPACITY
-- F16's three 16-vector planes (phase, span, strength) in the core lane.
local SURFACE_VECTORS = 48
local SURFACE_SCALARS = SURFACE_VECTORS * 4
-- F17's four 16-vector planes (a, bGain, p, sceneLight) in the core lane.
local SHADING_VECTORS = 64
local SHADING_SCALARS = SHADING_VECTORS * 4
local SHADER_RETRY_SECONDS = 5
local VIEWPORT_MARGIN = 0.20
local UINT8_MAX = 255
local UINT10_MAX = 1023
local UINT12_MAX = 4095
local UINT16_MAX = 65535
local FEATURE_DISTANCE_MIN = 0.01
local FEATURE_DISTANCE_MAX = 1000000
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
local VIEWPORT_CENTER = util.vector2(0.5, 0.5)
local VIEWPORT_RIGHT = util.vector2(1, 0.5)
local VIEWPORT_TOP = util.vector2(0.5, 0)

local ok_postprocessing, loaded_postprocessing = pcall(require, "openmw.postprocessing")
---@type openmw.postprocessing?
local postprocessing = ok_postprocessing and loaded_postprocessing or nil

local state = {
    beams = {},
    protocol = protocol_state.new({
        tombstoneLimit = constants.MAX_RENDERER_TOMBSTONES,
    }),
    scheduler = scheduler.new(),
    resyncHandler = nil,
    projection = {},
    lanes = {
        core = {
            name = SHADER_NAME,
            requiresSurfaceTexture = true,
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
            -- A cache keyed by this lane's current shader: the 192 surface
            -- scalars (writeSurfaceState's planes) of the last upload that
            -- completed on it, or nil when none is known; OpenMW's technique
            -- keeps an array's value until it is set again. Cleared with
            -- paletteSignature on a load and a disable, and after a failed
            -- upload or a fresh activation, so the next upload sends
            -- bfxSegmentSurface again.
            uploadedSurface = nil,
            -- F17's bfxSegmentShading, under the same rules: its 256 scalars
            -- (writeShadingState's planes), a record independent of
            -- uploadedSurface, cleared and written with it.
            uploadedShading = nil,
        },
        electric = {
            name = ELECTRIC_SHADER_NAME,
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
    -- Transient and player-owned: F16's image inset, a technique of its own
    -- that loads on first use and is off on load. It renders nothing from
    -- the beams, so only the shader fields of a lane are used.
    textureInset = {
        name = TEXTURE_INSET_NAME,
        requiresSurfaceTexture = true,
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
    diagnostics = {
        retainedBeams = 0,
        retainedSegments = 0,
        eligibleSegments = 0,
        renderedSegments = 0,
        uploadedSegments = 0,
        culledBySpace = 0,
        culledByCapacity = 0,
        culledByPalette = 0,
        paletteCount = 0,
        corePaletteCount = 0,
        electricPaletteCount = 0,
        paletteOverflow = false,
        uploadHealthy = true,
        staleShaderDisables = 0,
        staleShaderDisableFailures = 0,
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
        electricRadii = {},
        -- The core lane's surface upload: surfaceZero while no selected segment
        -- has an active surface, otherwise surfaceVectors rebuilt per upload.
        surface = nil,
        surfaceZero = {},
        surfaceVectors = {},
        surfaceScalars = {},
        -- The core lane's shading upload, built the same way.
        shading = nil,
        shadingZero = {},
        shadingVectors = {},
        shadingScalars = {},
    },
}

for index = 1, MAX_SHADER_SEGMENTS do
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
for index = 1, SURFACE_VECTORS do
    state.uniforms.surfaceZero[index] = ZERO_VECTOR4
end
state.uniforms.surface = state.uniforms.surfaceZero
for index = 1, SHADING_VECTORS do
    state.uniforms.shadingZero[index] = ZERO_VECTOR4
end
state.uniforms.shading = state.uniforms.shadingZero

local function now()
    local ok, value = pcall(core.getSimulationTime)
    local current_time = ok and tonumber(value) or nil
    if current_time ~= nil
        and current_time == current_time
        and current_time ~= math.huge
        and current_time ~= -math.huge
    then
        return current_time
    end
    -- Lifecycle state is simulation-time based. If the engine clock is
    -- temporarily unavailable, fail closed instead of advancing on wall time.
    return nil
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
    if x == nil or y == nil or z == nil
        or not finiteNumber(x) or not finiteNumber(y) or not finiteNumber(z)
        or math.abs(x) > constants.MAX_ABS_COORDINATE
        or math.abs(y) > constants.MAX_ABS_COORDINATE
        or math.abs(z) > constants.MAX_ABS_COORDINATE
    then
        return nil
    end
    return util.vector3(x, y, z)
end

-- F16 R3.2: the span comes from the protocol's double-precision endpoints,
-- before util.vector3 rounds them to floats, so phases stay continuous across
-- joins far from the origin. Rebuilt with every accepted snapshot; never saved.
local function surfaceState(segment)
    local surface = segment.surface
    if surface == nil then
        return nil
    end
    local dx = segment.endPos.x - segment.startPos.x
    local dy = segment.endPos.y - segment.startPos.y
    local dz = segment.endPos.z - segment.startPos.z
    local length = math.sqrt(dx * dx + dy * dy + dz * dz)
    return {
        material = surface.material,
        repeatLength = surface.repeatLength,
        strength = surface.strength,
        phase = positiveModulo(segment.longitudinal.pathOffset / surface.repeatLength, 1),
        span = length / surface.repeatLength,
    }
end

-- F17: the public values, for joins, and the core lane's planes, computed once
-- per accepted snapshot (K(p) needs a gamma function). Never saved.
local function shadingState(segment)
    local value = segment.shading
    if value == nil then
        return nil
    end
    local base, gain, exponent, scene_light = shading_planes.planes(value)
    return {
        shadingStrength = value.shadingStrength,
        highlightWidth = value.highlightWidth,
        sceneLight = scene_light,
        base = base,
        gain = gain,
        exponent = exponent,
    }
end

local function copyProtocolSegment(segment, beam, index)
    local start_pos = vector3(segment and segment.startPos)
    local end_pos = vector3(segment and segment.endPos)
    if start_pos == nil or end_pos == nil then
        return nil
    end
    return {
        id = tostring(index),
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
        surface = surfaceState(segment),
        shading = shadingState(segment),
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

-- The reason the packaged image is not BeamFX's rope image, or nil. OpenMW's
-- file handle reports open and seek failures as nil plus a message and throws
-- only on a closed handle (apps/openmw/mwlua/vfsbindings.cpp), so the handle
-- opened here is always closed.
local function surfaceTextureProblem()
    local handle, open_error = vfs.open(constants.SURFACE_TEXTURE)
    if handle == nil then
        return tostring(open_error)
    end
    local header = handle:read(rope_image.HEADER_BYTES)
    local size, seek_error = handle:seek("end")
    handle:close()
    if size == nil then
        return tostring(seek_error)
    end
    local valid, reason = rope_image.validate(header, size)
    if valid then
        return nil
    end
    return reason
end

local function ensureShader(lane, current_time)
    if lane.shader ~= nil then
        return lane.shader
    end
    if postprocessing == nil or type(postprocessing.load) ~= "function" then
        if not lane.shaderFailureLogged then
            lane.shaderFailureLogged = true
            log.warn("Beam shader unavailable: openmw.postprocessing is not available")
        end
        return nil
    end
    if current_time < lane.nextShaderRetryAt then
        return nil
    end

    -- The core lane's and the inset's samplers need BeamFX's image. A missing
    -- or corrupt file would bind OpenMW's warning image and draw the rope
    -- untextured, so a broken package stops the lane loudly instead. This runs
    -- only on a load attempt: once per lane load, then once per retry.
    if lane.requiresSurfaceTexture then
        local problem = nil
        if not vfs.fileExists(constants.SURFACE_TEXTURE) then
            problem = string.format("the BeamFX package lacks %s", constants.SURFACE_TEXTURE)
        else
            local reason = surfaceTextureProblem()
            if reason ~= nil then
                problem = string.format("%s is not BeamFX's rope image (%s)",
                    constants.SURFACE_TEXTURE, reason)
            end
        end
        if problem ~= nil then
            lane.shaderLoadFailed = true
            lane.nextShaderRetryAt = current_time + SHADER_RETRY_SECONDS
            if not lane.shaderFailureLogged then
                lane.shaderFailureLogged = true
                log.error(string.format("Beam shader not loaded name=%s: %s", lane.name, problem))
            end
            return nil
        end
    end

    local ok, shader_or_err = pcall(postprocessing.load, lane.name)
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
    lane.uploadedSurface = nil
    lane.uploadedShading = nil
    if lane == state.textureInset then
        log.info(string.format("Beam shader loaded name=%s", lane.name))
        return lane.shader
    end
    log.info(string.format(
        "Beam shader loaded name=%s capacity=%d palettes=%d",
        lane.name,
        MAX_SHADER_SEGMENTS,
        MAX_SHADER_PALETTES
    ))
    return lane.shader
end

local function requestShaderEnable(lane, current_time)
    local shader = lane.shader
    if shaderEnabled(lane) then
        lane.shaderRequested = true
        lane.shaderFailureLogged = false
        return true
    end
    local requested_this_frame = false
    if lane.lastShaderEnableAttemptAt == nil
        or current_time - lane.lastShaderEnableAttemptAt
            >= SHADER_RETRY_SECONDS
    then
        local ok, err = pcall(function() shader:enable() end)
        if ok and lane.shaderRequestedAt == nil then
            lane.shaderRequestedAt = current_time
        end
        lane.shaderRequested = ok
        requested_this_frame = ok
        lane.lastShaderEnableAttemptAt = current_time
        if ok then
            lane.shaderFailureLogged = false
            -- A fresh activation can follow a post-processing off/on cycle:
            -- OpenMW drops setters while it is off (PostProcessor::setUniform)
            -- and drops Lua-enabled techniques when it comes back (loadChain).
            lane.uploadedSurface = nil
            lane.uploadedShading = nil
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
    -- Stage uniforms once per request for OpenMW's deferred activation.
    -- Until isEnabled confirms compilation, avoid rebuilding/uploading the
    -- same unavailable lane every frame. Confirmation is still polled so a
    -- delayed activation resumes immediately, without waiting for the retry.
    return requested_this_frame
end

local function disableShader(lane, preserve_upload_failure)
    if lane.shader == nil then
        return
    end
    pcall(function()
        lane.shader:setInt("bfxSegmentCount", 0)
    end)
    -- A failed zero-count upload must not prevent the independent disable
    -- attempt; either operation can fail on a broken postprocessor.
    pcall(function()
        lane.shader:disable()
    end)
    lane.shaderRequested = false
    lane.shaderRequestedAt = nil
    lane.lastShaderEnableAttemptAt = nil
    lane.lastUploadedCount = 0
    lane.paletteSignature = nil
    lane.uploadedSurface = nil
    lane.uploadedShading = nil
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
    disableShader(state.lanes.core, preserve_upload_failure)
    disableShader(state.lanes.electric, preserve_upload_failure)
    state.diagnostics.renderedSegments = 0
    state.diagnostics.uploadedSegments = 0
    state.diagnostics.corePaletteCount = 0
    state.diagnostics.electricPaletteCount = 0
    state.diagnostics.culledByPalette = 0
    state.diagnostics.paletteCount = 0
    state.diagnostics.paletteOverflow = false
end

local FRAMEWORK_SHADER_NAMES = {
    [SHADER_NAME] = true,
    [ELECTRIC_SHADER_NAME] = true,
    -- ABI 6 instances can survive reloadlua during an in-place upgrade.
    beamfx_core_v6 = true,
    beamfx_electric_v6 = true,
    beamfx_core_v7 = true,
    beamfx_electric_v7 = true,
    beamfx_core_v8 = true,
    beamfx_electric_v8 = true,
    beamfx_core_v9 = true,
    beamfx_electric_v9 = true,
    beamfx_texture_inset_v9 = true,
    -- The inset declares no bfxSegmentCount; OpenMW ignores a scalar setter
    -- for an undeclared uniform (PostProcessor::setUniform).
    [TEXTURE_INSET_NAME] = true,
}

local function disableStaleFrameworkShaders()
    if postprocessing == nil
        or type(postprocessing.getChain) ~= "function"
    then
        return true
    end
    local chain_ok, chain = pcall(postprocessing.getChain)
    if not chain_ok or chain == nil then
        state.diagnostics.staleShaderDisableFailures =
            state.diagnostics.staleShaderDisableFailures + 1
        return false
    end
    local iterated = pcall(function()
        for _, shader in ipairs(chain) do
            local name_ok, name = pcall(function()
                return shader.name
            end)
            if name_ok and FRAMEWORK_SHADER_NAMES[name] then
                pcall(function()
                    shader:setInt("bfxSegmentCount", 0)
                end)
                local disabled = pcall(function()
                    shader:disable()
                end)
                if disabled then
                    state.diagnostics.staleShaderDisables =
                        state.diagnostics.staleShaderDisables + 1
                else
                    state.diagnostics.staleShaderDisableFailures =
                        state.diagnostics.staleShaderDisableFailures + 1
                end
            end
        end
    end)
    if not iterated then
        state.diagnostics.staleShaderDisableFailures =
            state.diagnostics.staleShaderDisableFailures + 1
        return false
    end
    return true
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

local function insideViewport(x, y)
    return x >= -VIEWPORT_MARGIN
        and x <= 1 + VIEWPORT_MARGIN
        and y >= -VIEWPORT_MARGIN
        and y <= 1 + VIEWPORT_MARGIN
end

local function segmentViewportPriority(segment, projection)
    if projection == nil then
        return 1
    end
    local start_x, start_y, start_depth = projectPosition(segment.startPos, projection)
    local end_x, end_y, end_depth = projectPosition(segment.endPos, projection)
    if start_depth ~= nil
        and end_depth ~= nil
        and start_depth <= 0
        and end_depth <= 0
    then
        return 1
    end
    if start_depth ~= nil
        and end_depth ~= nil
        and (
            start_depth <= SCREEN_BOUNDS_NEAR_DISTANCE
            or end_depth <= SCREEN_BOUNDS_NEAR_DISTANCE
        )
    then
        return 0
    end
    if start_x == nil or end_x == nil then
        return 1
    end

    if insideViewport(start_x, start_y)
        or insideViewport(end_x, end_y)
    then
        return 0
    end

    local minimum = -VIEWPORT_MARGIN
    local maximum = 1 + VIEWPORT_MARGIN
    if (start_x < minimum and end_x < minimum)
        or (start_x > maximum and end_x > maximum)
        or (start_y < minimum and end_y < minimum)
        or (start_y > maximum and end_y > maximum)
    then
        return 1
    end
    return 0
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

local function collectSegments(camera_pos, current_time, current_space_key)
    local packed = {}
    local admission, projection, spare
    local eligible_count = 0
    local expired_beams = {}
    local active_count = 0
    local culled_by_space = 0
    if current_space_key == nil then
        local retained_beams, retained_segments = retainedStateCounts()
        culled_by_space = retained_segments
        state.diagnostics.retainedBeams = retained_beams
        state.diagnostics.retainedSegments = retained_segments
        state.diagnostics.eligibleSegments = 0
        state.diagnostics.renderedSegments = 0
        state.diagnostics.culledBySpace = culled_by_space
        state.diagnostics.culledByCapacity = 0
        state.diagnostics.culledByPalette = 0
        return packed, active_count
    end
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
            local index = 1
            while index <= #segments do
                local segment = segments[index]
                if segment.expiresAt ~= nil and current_time >= segment.expiresAt then
                    table.remove(segments, index)
                else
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
                        eligible_count = eligible_count + 1
                        if eligible_count == MAX_SHADER_SEGMENTS + 1 then
                            projection = cameraProjectionContext(camera_pos)
                            admission = scheduler.newAdmission()
                            for _, candidate in ipairs(packed) do
                                candidate.viewportPriority = segmentViewportPriority(
                                    candidate.segment, projection
                                )
                                scheduler.offer(admission, candidate)
                            end
                        end
                        -- Only rejected/displaced records are overwritten. All
                        -- records and groups die with this frame; selected records
                        -- remain owned through palette admission and upload.
                        local candidate = spare or {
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
                        }
                        if spare ~= nil then
                            candidate.segment = segment
                            candidate.opacity = opacity
                            candidate.lifecycle = lifecycle
                            candidate.distanceSquared = distanceSquaredToSegment(
                                camera_pos, segment.startPos, segment.endPos
                            )
                            candidate.beamId = beam.sortKey or tostring(id)
                            candidate.producerKey = beam.producerKey
                            candidate.priority = beam.priority or "normal"
                            candidate.freshness = tonumber(segment.createdAt)
                                or tonumber(beam.createdAt) or 0
                            candidate.compositeKey = beam.compositeRenderKey
                                or beam.sortKey or tostring(id)
                            candidate.order = index
                        end
                        if admission ~= nil then
                            candidate.viewportPriority = segmentViewportPriority(segment, projection)
                            spare = scheduler.offer(admission, candidate)
                        else
                            packed[#packed + 1] = candidate
                        end
                    end
                    index = index + 1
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

    local selected, schedule_stats
    if admission ~= nil then
        selected, schedule_stats = scheduler.selectAdmission(
            admission, MAX_SHADER_SEGMENTS, state.scheduler
        )
    else
        selected, schedule_stats = scheduler.select(packed, MAX_SHADER_SEGMENTS, state.scheduler)
    end
    table.sort(selected, function(left, right)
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
    local retained_beams, retained_segments = retainedStateCounts()
    state.diagnostics.retainedBeams = retained_beams
    state.diagnostics.retainedSegments = retained_segments
    state.diagnostics.eligibleSegments = eligible_count
    state.diagnostics.renderedSegments = #selected
    state.diagnostics.culledBySpace = culled_by_space
    state.diagnostics.culledByCapacity =
        math.max(0, eligible_count - #selected)
    return selected, active_count, schedule_stats, projection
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

local function buildPalettes(segments, count)
    local palettes = {}
    local by_key = {}
    local by_class = {}
    local overflow = false

    local function add(entry)
        local existing = by_key[entry.key]
        if existing ~= nil then
            return existing
        end
        if #palettes >= MAX_SHADER_PALETTES then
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

local function writeSegmentState(segments, count, current_time, electric_lane, join_codes)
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
        elseif electric_lane ~= true and packed.segment.style == "filament" then
            plasma_flow_speeds[index] = 0
            -- ABI 8 shares this scalar by style; plasma retains its full data.
            plasma_noise_state[index] = join_codes[index]
        elseif electric_lane ~= true then
            plasma_flow_speeds[index] = 0
            plasma_noise_state[index] = PLASMA_NOISE_DISABLED
        end
    end
    for index = count + 1, MAX_SHADER_SEGMENTS do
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

-- R2.3's planes for zero-based final slot s: vector plane * 16 + floor(s / 4),
-- component s % 4; plane 0 start phase, 1 span, 2 strength. Inactive surfaces
-- and unused slots are zero, and an all-zero upload reuses one table. Returns
-- whether the scalars differ from uploaded, a lane's record (nil: unknown);
-- only then is state.uniforms.surface rebuilt for the upload.
local function writeSurfaceState(segments, count, uploaded)
    local scalars = state.uniforms.surfaceScalars
    local active = false
    for index = 1, MAX_SHADER_SEGMENTS do
        local surface = index <= count and segments[index].segment.surface or nil
        if surface ~= nil and surface.strength > 0 then
            scalars[index] = surface.phase
            scalars[MAX_SHADER_SEGMENTS + index] = surface.span
            scalars[2 * MAX_SHADER_SEGMENTS + index] = surface.strength
            active = true
        else
            scalars[index] = 0
            scalars[MAX_SHADER_SEGMENTS + index] = 0
            scalars[2 * MAX_SHADER_SEGMENTS + index] = 0
        end
    end
    if uploaded ~= nil then
        local changed = false
        for index = 1, SURFACE_SCALARS do
            if scalars[index] ~= uploaded[index] then
                changed = true
                break
            end
        end
        if not changed then
            return false
        end
    end
    if not active then
        state.uniforms.surface = state.uniforms.surfaceZero
        return true
    end
    local vectors = state.uniforms.surfaceVectors
    for vector = 1, SURFACE_VECTORS do
        local offset = (vector - 1) * 4
        vectors[vector] = util.vector4(
            scalars[offset + 1],
            scalars[offset + 2],
            scalars[offset + 3],
            scalars[offset + 4]
        )
    end
    state.uniforms.surface = vectors
    return true
end

-- F17's four planes for zero-based final slot s, laid out as the surface's:
-- vector plane * 16 + floor(s / 4), component s % 4; plane 0 a, 1 bGain, 2 p,
-- 3 sceneLight. Unshaded and unused slots are zero (p = 0 marks absence), and
-- an all-zero upload reuses one table. Returns whether the scalars differ from
-- uploaded, a lane's record (nil: unknown); only then is
-- state.uniforms.shading rebuilt for the upload.
local function writeShadingState(segments, count, uploaded)
    local scalars = state.uniforms.shadingScalars
    local active = false
    for index = 1, MAX_SHADER_SEGMENTS do
        local value = index <= count and segments[index].segment.shading or nil
        if value ~= nil then
            scalars[index] = value.base
            scalars[MAX_SHADER_SEGMENTS + index] = value.gain
            scalars[2 * MAX_SHADER_SEGMENTS + index] = value.exponent
            scalars[3 * MAX_SHADER_SEGMENTS + index] = value.sceneLight
            active = true
        else
            scalars[index] = 0
            scalars[MAX_SHADER_SEGMENTS + index] = 0
            scalars[2 * MAX_SHADER_SEGMENTS + index] = 0
            scalars[3 * MAX_SHADER_SEGMENTS + index] = 0
        end
    end
    if uploaded ~= nil then
        local changed = false
        for index = 1, SHADING_SCALARS do
            if scalars[index] ~= uploaded[index] then
                changed = true
                break
            end
        end
        if not changed then
            return false
        end
    end
    if not active then
        state.uniforms.shading = state.uniforms.shadingZero
        return true
    end
    local vectors = state.uniforms.shadingVectors
    for vector = 1, SHADING_VECTORS do
        local offset = (vector - 1) * 4
        vectors[vector] = util.vector4(
            scalars[offset + 1],
            scalars[offset + 2],
            scalars[offset + 3],
            scalars[offset + 4]
        )
    end
    state.uniforms.shading = vectors
    return true
end

local function writeElectricBounds(segments, count, camera_pos)
    local minimum_x, minimum_y, minimum_z = math.huge, math.huge, math.huge
    local maximum_x, maximum_y, maximum_z = -math.huge, -math.huge, -math.huge
    for index = 1, count do
        local segment = segments[index].segment
        -- Enclose the straight broad path used by the electric shader, with
        -- a small numerical pad. This bound is independent of the camera view.
        local margin = math.max(segment.startRadius, segment.endRadius)
            + math.max(0, segment.styleScale or 0) * 1.25 + 1
        state.uniforms.electricRadii[index] = margin
        local a, b = segment.startPos - camera_pos, segment.endPos - camera_pos
        minimum_x = math.min(minimum_x, a.x - margin, b.x - margin)
        minimum_y = math.min(minimum_y, a.y - margin, b.y - margin)
        minimum_z = math.min(minimum_z, a.z - margin, b.z - margin)
        maximum_x = math.max(maximum_x, a.x + margin, b.x + margin)
        maximum_y = math.max(maximum_y, a.y + margin, b.y + margin)
        maximum_z = math.max(maximum_z, a.z + margin, b.z + margin)
    end
    for index = count + 1, MAX_SHADER_SEGMENTS do
        state.uniforms.electricRadii[index] = 0
    end
    -- The electric lane reuses the compact scalar scratch array; its own
    -- shader uniform names the broad radius rather than plasma flow speed.
    for block = 1, MAX_SHADER_PALETTES do
        local offset = (block - 1) * 4
        local radii = state.uniforms.electricRadii
        state.uniforms.plasmaFlowSpeed[block] = util.vector4(
            radii[offset + 1], radii[offset + 2], radii[offset + 3], radii[offset + 4]
        )
    end
    if count <= 0 then return ZERO_VECTOR4, ZERO_VECTOR4 end
    return util.vector4(minimum_x, minimum_y, minimum_z, 0),
        util.vector4(maximum_x, maximum_y, maximum_z, 0)
end

local function uploadLane(
    lane,
    camera_pos,
    segments,
    current_time,
    electric_lane
)
    local shader = lane.shader
    local candidate_count = math.min(#segments, MAX_SHADER_SEGMENTS)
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
    local join_codes = electric_lane ~= true and filament_joins.encode(segments, count) or nil
    writeSegmentState(segments, count, current_time, electric_lane, join_codes)
    local surface_changed = false
    local shading_changed = false
    if electric_lane ~= true then
        surface_changed = writeSurfaceState(segments, count, lane.uploadedSurface)
        shading_changed = writeShadingState(segments, count, lane.uploadedShading)
    end
    local electric_bounds_min, electric_bounds_max
    if electric_lane == true then
        electric_bounds_min, electric_bounds_max = writeElectricBounds(segments, count, camera_pos)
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

    local ok, err = xpcall(function()
        -- Lua onFrame precedes the engine camera update. Keep the origin
        -- paired with every upload so shaders can rebase to the render eye.
        shader:setVector4("bfxUploadOrigin", util.vector4(
            camera_pos.x, camera_pos.y, camera_pos.z, 0
        ))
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
        shader:setVector4Array("bfxSegmentStartRadius", starts)
        shader:setVector4Array("bfxSegmentEndMetadata", ends)
        shader:setVector4Array(
            "bfxSegmentFeatureState",
            state.uniforms.featureState
        )
        if electric_lane ~= true then
            shader:setVector4Array("bfxSegmentPlasmaFlowSpeed", state.uniforms.plasmaFlowSpeed)
            shader:setVector4Array(
                "bfxSegmentPlasmaNoise",
                state.uniforms.plasmaNoise
            )
            if surface_changed then
                shader:setVector4Array("bfxSegmentSurface", state.uniforms.surface)
            end
            if shading_changed then
                shader:setVector4Array("bfxSegmentShading", state.uniforms.shading)
            end
        end
        if electric_lane == true then
            shader:setVector4Array("bfxElectricBroadRadius", state.uniforms.plasmaFlowSpeed)
            shader:setVector4("bfxElectricBoundsMin", electric_bounds_min)
            shader:setVector4("bfxElectricBoundsMax", electric_bounds_max)
        end
        shader:setInt("bfxSegmentCount", count)
    end, log.traceback)
    if not ok then
        -- Wherever the sequence failed, neither record holds what the shader has.
        lane.uploadedSurface = nil
        lane.uploadedShading = nil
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
    if surface_changed then
        local uploaded = lane.uploadedSurface or {}
        local scalars = state.uniforms.surfaceScalars
        for index = 1, SURFACE_SCALARS do
            uploaded[index] = scalars[index]
        end
        lane.uploadedSurface = uploaded
    end
    if shading_changed then
        local uploaded = lane.uploadedShading or {}
        local scalars = state.uniforms.shadingScalars
        for index = 1, SHADING_SCALARS do
            uploaded[index] = scalars[index]
        end
        lane.uploadedShading = uploaded
    end
    return true, #palettes, palette_overflow, count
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

local function serviceLane(
    lane,
    segments,
    camera_pos,
    current_time,
    electric_lane
)
    lane.paletteCulled = 0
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
        electric_lane
    )
    if not ok then
        disableShader(lane, true)
        lane.nextUploadRetryAt = current_time + SHADER_RETRY_SECONDS
        return false, 0, false, 0
    end
    lane.paletteCulled = math.max(0, #segments - uploaded_count)
    return shaderEnabled(lane), palette_count, palette_overflow, uploaded_count
end

local function updateCapacityDiagnostics(
    active_count,
    selected_count,
    rendered_count,
    palette_culled_count
)
    local eligible_count = tonumber(state.diagnostics.eligibleSegments) or 0
    state.diagnostics.renderedSegments = rendered_count
    state.diagnostics.culledByCapacity = math.max(0, eligible_count - selected_count)
    state.diagnostics.culledByPalette = math.max(0, palette_culled_count)
    if eligible_count > selected_count and not state.overflowLogged then
        state.overflowLogged = true
        log.warn(string.format(
            "Beam visual capacity reached eligible=%d rendered=%d active=%d; gameplay remains active",
            eligible_count,
            selected_count,
            active_count
        ))
    elseif eligible_count <= selected_count then
        state.overflowLogged = false
    end
end

local function hasAnyBeams()
    return next(state.beams) ~= nil
end

local function disableWhenEmpty()
    if not hasAnyBeams()
        and (
            laneActive(state.lanes.core)
            or laneActive(state.lanes.electric)
        )
    then
        disableAllShaders()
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
    disableStaleFrameworkShaders()
    disableShader(state.textureInset)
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

-- F16's engine check: the core lane's image and its mip levels at the
-- screen's top left, drawn by the inset technique, which loads on first use.
-- Returns false, after logging once, when the inset cannot be switched on.
function beam_renderer.setTextureDiagnostic(enabled)
    assert(type(enabled) == "boolean", "setTextureDiagnostic expects a boolean")
    local inset = state.textureInset
    if not enabled then
        disableShader(inset)
        return true
    end
    local current_time = now() or 0
    if ensureShader(inset, current_time) == nil then
        return false
    end
    -- A request still awaiting OpenMW's deferred activation counts as on.
    if requestShaderEnable(inset, current_time) or inset.shaderRequested then
        return true
    end
    disableShader(inset)
    return false
end

function beam_renderer.setResyncHandler(handler)
    state.resyncHandler = type(handler) == "function" and handler or nil
end

function beam_renderer.protocolStatus()
    ---@type table<string, boolean|number|string>
    local status = protocol_state.status(state.protocol)
    for name, value in pairs(state.diagnostics) do
        status[name] = value
    end
    status.rendererAvailable = postprocessingAvailable()
    status.shaderLoaded = state.lanes.core.shader ~= nil
        or state.lanes.electric.shader ~= nil
    status.shaderEnabled = shaderEnabled(state.lanes.core)
        or shaderEnabled(state.lanes.electric)
    status.coreShaderLoaded = state.lanes.core.shader ~= nil
    status.coreShaderEnabled = shaderEnabled(state.lanes.core)
    status.electricShaderLoaded = state.lanes.electric.shader ~= nil
    status.electricShaderEnabled = shaderEnabled(state.lanes.electric)
    for name, lane in pairs(state.lanes) do
        local enabled = shaderEnabled(lane)
        status[name .. "ShaderActivation"] = enabled and "active"
            or (lane.shaderFailureLogged and "unavailable")
            or (lane.shaderRequested and "pending") or "idle"
    end
    status.paletteCapacityPerLane = MAX_SHADER_PALETTES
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
    state.diagnostics.uploadedSegments = 0
    state.diagnostics.corePaletteCount = 0
    state.diagnostics.electricPaletteCount = 0
    state.diagnostics.paletteCount = 0
    state.diagnostics.paletteOverflow = false
    state.diagnostics.uploadHealthy = true
    local ok_camera, camera_pos = pcall(camera.getPosition)
    if current_time == nil or not ok_camera or camera_pos == nil then
        state.diagnostics.uploadHealthy = false
        state.diagnostics.eligibleSegments = 0
        state.diagnostics.renderedSegments = 0
        state.diagnostics.culledByCapacity = 0
        state.diagnostics.culledByPalette = 0
        if laneActive(state.lanes.core)
            or laneActive(state.lanes.electric)
        then
            disableAllShaders()
        end
        return
    end
    local segments, active_count = collectSegments(
        camera_pos,
        current_time,
        currentSpaceKey()
    )
    if #segments == 0 then
        state.diagnostics.culledByPalette = 0
        if laneActive(state.lanes.core)
            or laneActive(state.lanes.electric)
        then
            disableAllShaders()
        end
        return
    end

    local core_segments, electric_segments = splitRenderLanes(segments)
    local core_ok, core_palettes, core_palette_overflow, core_uploaded = serviceLane(
        state.lanes.core,
        core_segments,
        camera_pos,
        current_time,
        false
    )
    local electric_ok, electric_palettes, electric_palette_overflow,
        electric_uploaded = serviceLane(
        state.lanes.electric,
        electric_segments,
        camera_pos,
        current_time,
        true
    )
    state.diagnostics.uploadHealthy = core_ok and electric_ok
    state.diagnostics.paletteCount = core_palettes + electric_palettes
    state.diagnostics.corePaletteCount = core_palettes
    state.diagnostics.electricPaletteCount = electric_palettes
    state.diagnostics.paletteOverflow = core_palette_overflow
        or electric_palette_overflow
    state.diagnostics.uploadedSegments = core_uploaded + electric_uploaded
    local rendered_count = (core_ok and core_uploaded or 0)
        + (electric_ok and electric_uploaded or 0)
    local palette_culled = state.lanes.core.paletteCulled
        + state.lanes.electric.paletteCulled
    updateCapacityDiagnostics(
        active_count,
        #segments,
        rendered_count,
        palette_culled
    )

    if state.diagnostics.paletteOverflow and not state.paletteOverflowLogged then
        state.paletteOverflowLogged = true
        log.warn(string.format(
            "Beam palette capacity reached palettes=%d per lane; compatible appearances are approximated, incompatible feature classes are dropped",
            MAX_SHADER_PALETTES
        ))
    elseif not state.diagnostics.paletteOverflow then
        state.paletteOverflowLogged = false
    end
end

function beam_renderer.capacity()
    return MAX_SHADER_SEGMENTS
end

return beam_renderer
