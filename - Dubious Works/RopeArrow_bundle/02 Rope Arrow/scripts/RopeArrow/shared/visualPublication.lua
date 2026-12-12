---@omw-context none

-- Rope Arrow's BeamFX appearance. Pure conversion; GLOBAL owns publication and leases.
local physics = require("scripts.RopeArrow.shared.ropePhysics")
local visualPublication = {}

-- F17: the shading GLOBAL publishes for the menu's appearance (Rope Arrow
-- #41, the F17 proposal's section 6). Scene and Fixed send all three values,
-- as BeamFX's fractions; Off sends no field, so its numbers do not matter.
function visualPublication.effectiveShading(appearance)
    if appearance.lighting == "off" then
        return nil
    end
    return {
        shadingStrength = appearance.shadingStrength / 100,
        highlightWidth = appearance.highlightWidth / 100,
        sceneLight = appearance.lighting == "scene" and 1 or 0,
    }
end

-- shading: an effectiveShading result, or nil for an unlit rope. Each segment
-- gets its own copy.
function visualPublication.pointsToSegments(points, expected_count, shading)
    if type(points) ~= "table" or #points ~= expected_count then
        return nil, "invalid_points"
    end
    local copied = {}
    for index = 1, expected_count do
        copied[index] = physics.point(points[index])
        if copied[index] == nil then
            return nil, "invalid_points"
        end
    end
    local segments = {}
    local cumulative = 0
    for index = 1, expected_count - 1 do
        segments[index] = {
            startPos = copied[index],
            endPos = copied[index + 1],
            preset = "fishing_line",
            radius = 1.4,
            minPixelWidth = 0.9,
            outerColor = { 0.60, 0.42, 0.24 },
            coreColor = { 0.92, 0.78, 0.54 },
            baseColor = { 0.38, 0.25, 0.13 },
            coreRatio = 0.35,
            intensity = 0,
            opacity = 1.0,
            baseOpacity = 1.0,
            depthSoftness = 2,
            fogInfluence = 1,
            seed = ((index - 1) % 15) + 1,
            longitudinal = {
                mode = "solid",
                pathOffset = cumulative,
            },
            -- F16: BeamFX's rope image (API 1.11), one repeat per 16 units,
            -- continuing along the rope through the cumulative pathOffset.
            surface = {
                material = "rope",
                repeatLength = 16,
                strength = 1,
            },
            -- F17 (API 1.12): BeamFX's light on the rope's body.
            shading = shading and {
                shadingStrength = shading.shadingStrength,
                highlightWidth = shading.highlightWidth,
                sceneLight = shading.sceneLight,
            } or nil,
        }
        cumulative = cumulative + physics.distance(copied[index], copied[index + 1])
    end
    return segments
end

return visualPublication
