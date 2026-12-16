---@omw-context none

local backend = {}

local function finite(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function clamp(value, minimum, maximum)
    return math.max(minimum, math.min(maximum, value))
end

local function fullScreen(uncertain)
    return {
        status = "visible",
        minimumX = 0,
        minimumY = 0,
        maximumX = 1,
        maximumY = 1,
        uncertain = uncertain ~= false,
        coverage = 1,
    }
end

-- viewportToWorldVector and the real camera projection are maintained by
-- different OpenMW paths. A few calibration samples let the renderer prove
-- that its cheap per-segment reconstruction still matches the actual screen.
function backend.projectionCalibrationUncertain(input)
    input = input or {}
    local tolerance_x = math.max(0, tonumber(input.toleranceX) or 0)
    local tolerance_y = math.max(0, tonumber(input.toleranceY) or 0)
    local center_x = tonumber(input.centerX)
    local center_y = tonumber(input.centerY)
    local right_x = tonumber(input.rightX)
    local right_y = tonumber(input.rightY)
    local top_x = tonumber(input.topX)
    local top_y = tonumber(input.topY)
    if not finite(center_x)
        or not finite(center_y)
        or not finite(right_x)
        or not finite(right_y)
        or not finite(top_x)
        or not finite(top_y)
    then
        return true
    end
    center_x = tonumber(center_x) or 0
    center_y = tonumber(center_y) or 0
    right_x = tonumber(right_x) or 0
    right_y = tonumber(right_y) or 0
    top_x = tonumber(top_x) or 0
    top_y = tonumber(top_y) or 0
    return math.abs(center_x - 0.5) > tolerance_x
        or math.abs(center_y - 0.5) > tolerance_y
        or math.abs(right_x - 1.0) > tolerance_x
        or math.abs(right_y - 0.5) > tolerance_y
        or math.abs(top_x - 0.5) > tolerance_x
        or math.abs(top_y - 1.0) > tolerance_y
end

-- Pure conservative screen classification used by the OpenMW-facing
-- renderer and deterministic tests. The projected endpoints are only trusted
-- when the complete visual envelope remains in front of the near guard.
function backend.classifyBounds(input)
    input = input or {}
    -- OpenMW's viewportToWorldVector omits camera projection offsets. Unless
    -- the caller can prove that projection is unshifted, hard viewport culling
    -- would be able to reject geometry which the real projection still shows.
    if input.projectionUncertain == true then
        return fullScreen(true)
    end
    local start_x = tonumber(input.startX)
    local start_y = tonumber(input.startY)
    local end_x = tonumber(input.endX)
    local end_y = tonumber(input.endY)
    local start_depth = tonumber(input.startDepth)
    local end_depth = tonumber(input.endDepth)
    local horizontal_scale = tonumber(input.horizontalScale)
    local vertical_scale = tonumber(input.verticalScale)
    local world_margin = math.max(0, tonumber(input.worldMargin) or 0)
    local near_guard = math.max(0, tonumber(input.nearGuard) or 0)
    if not finite(start_x) or not finite(start_y)
        or not finite(end_x) or not finite(end_y)
        or not finite(start_depth) or not finite(end_depth)
        or not finite(horizontal_scale) or horizontal_scale <= 0
        or not finite(vertical_scale) or vertical_scale <= 0
    then
        return fullScreen(true)
    end
    -- The guard above establishes these values at runtime. Re-normalizing
    -- them also gives LuaLS concrete numeric types after the custom finite
    -- predicate, which it cannot use for control-flow narrowing.
    start_x = start_x or 0
    start_y = start_y or 0
    end_x = end_x or 0
    end_y = end_y or 0
    start_depth = start_depth or 0
    end_depth = end_depth or 0
    horizontal_scale = horizontal_scale or 1
    vertical_scale = vertical_scale or 1

    if math.max(start_depth, end_depth) + world_margin <= 0 then
        return { status = "behind" }
    end
    if start_depth <= near_guard + world_margin
        or end_depth <= near_guard + world_margin
    then
        return fullScreen(true)
    end
    local pixel_width = math.max(0, tonumber(input.minPixelWidth) or 0)
    local viewport_width = tonumber(input.viewportWidth)
    local viewport_height = tonumber(input.viewportHeight)
    if pixel_width > 0
        and (
            not finite(viewport_width) or viewport_width <= 0
            or not finite(viewport_height) or viewport_height <= 0
        )
    then
        return fullScreen(true)
    end
    viewport_width = finite(viewport_width) and viewport_width or 1
    viewport_height = finite(viewport_height) and viewport_height or 1

    local effective_depth = math.min(start_depth, end_depth) - world_margin
    if effective_depth <= near_guard then
        return fullScreen(true)
    end
    local base_margin = math.max(0, tonumber(input.baseMargin) or 0)
    local pixel_guard = pixel_width * 0.5
        + math.max(0, tonumber(input.antialiasPixels) or 0)
    local pixel_margin_x = finite(viewport_width) and viewport_width > 0
        and pixel_guard / viewport_width
        or base_margin
    local pixel_margin_y = finite(viewport_height) and viewport_height > 0
        and pixel_guard / viewport_height
        or base_margin
    -- A depth-facing offset changes an off-axis point's projected coordinate
    -- as well as its depth. The (1 + |slope|) factor is a triangle-inequality
    -- bound for both effects; omitting it can underbound volumes whose
    -- centerlines are already outside the viewport.
    local horizontal_slope = math.max(
        math.abs((start_x - 0.5) * 2 * horizontal_scale),
        math.abs((end_x - 0.5) * 2 * horizontal_scale)
    )
    local vertical_slope = math.max(
        math.abs((start_y - 0.5) * 2 * vertical_scale),
        math.abs((end_y - 0.5) * 2 * vertical_scale)
    )
    local margin_x = 0.5 * world_margin * (1 + horizontal_slope)
        / (effective_depth * horizontal_scale)
        + math.max(base_margin, pixel_margin_x)
    local margin_y = 0.5 * world_margin * (1 + vertical_slope)
        / (effective_depth * vertical_scale)
        + math.max(base_margin, pixel_margin_y)
    local minimum_x = math.min(start_x, end_x) - margin_x
    local minimum_y = math.min(start_y, end_y) - margin_y
    local maximum_x = math.max(start_x, end_x) + margin_x
    local maximum_y = math.max(start_y, end_y) + margin_y
    if maximum_x < 0 or minimum_x > 1 or maximum_y < 0 or minimum_y > 1 then
        return { status = "offscreen" }
    end
    minimum_x = clamp(minimum_x, 0, 1)
    minimum_y = clamp(minimum_y, 0, 1)
    maximum_x = clamp(maximum_x, 0, 1)
    maximum_y = clamp(maximum_y, 0, 1)
    return {
        status = "visible",
        minimumX = minimum_x,
        minimumY = minimum_y,
        maximumX = maximum_x,
        maximumY = maximum_y,
        uncertain = false,
        coverage = math.max(0, maximum_x - minimum_x)
            * math.max(0, maximum_y - minimum_y),
    }
end

-- Stable linear compaction. This replaces repeated table.remove calls, whose
-- shifting cost becomes quadratic when many retained records expire together.
function backend.compactExpired(segments, current_time)
    local values = type(segments) == "table" and segments or {}
    local time = tonumber(current_time) or 0
    local original_count = #values
    local write_index = 1
    for read_index = 1, original_count do
        local segment = values[read_index]
        local expires_at = segment and tonumber(segment.expiresAt) or nil
        if expires_at == nil or time < expires_at then
            values[write_index] = segment
            write_index = write_index + 1
        end
    end
    for index = original_count, write_index, -1 do
        values[index] = nil
    end
    return original_count - #values
end

-- A dense small selection can be cheaper in the single-pass ABI 6 renderer
-- than in the four-pass tiled backend. Hysteresis avoids toggling shaders when
-- an effect hovers near the decision boundary. Selections above legacy
-- capacity always use ABI 7 so this optimization never lowers the new maximum.
function backend.preferLegacyForCoverage(input)
    input = input or {}
    local count = math.max(0, math.floor(tonumber(input.segmentCount) or 0))
    local legacy_capacity = math.max(
        0,
        math.floor(tonumber(input.legacyCapacity) or 64)
    )
    if count == 0 or count > legacy_capacity then
        return false, 0
    end

    local ratio
    local tile_references = tonumber(input.tileReferences)
    local tile_count = tonumber(input.tileCount)
    if finite(tile_references) and tile_references >= 0
        and finite(tile_count) and tile_count > 0
    then
        ratio = tile_references / (tile_count * count)
    else
        ratio = (tonumber(input.screenCoverage) or count) / count
    end
    ratio = clamp(ratio, 0, 1)
    local threshold = input.currentlyLegacy == true and 0.60 or 0.80
    return ratio >= threshold, ratio
end

return backend
