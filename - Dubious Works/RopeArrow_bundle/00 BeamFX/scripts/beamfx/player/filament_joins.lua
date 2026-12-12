---@omw-context none

-- ABI 8 to 10: filament-only interpretation of the plasma-noise scalar.
-- References are final upload slots, not source order or persistent beam
-- identifiers.
local joins = {}

-- F16 R3.2: the longest phase gap, in image repeats, a textured join accepts.
local SURFACE_PHASE_TOLERANCE = 0.0001

local function samePoint(a, b)
    return a.x == b.x and a.y == b.y and a.z == b.z
end

local function eligible(packed)
    local s = packed.segment
    return s.style == "filament" and s.baseOpacity == 1
        and s.startRadius > 0 and s.startRadius == s.endRadius
        and (s.startFadeLength or 0) == 0 and (s.endFadeLength or 0) == 0
        and (s.longitudinal == nil or s.longitudinal.mode == "solid")
        and packed.compositeKey ~= nil and packed.order ~= nil
end

local function materialCompatible(a, b)
    local x, y = a.segment, b.segment
    -- Palette approximation may alias different source materials. Check both
    -- the canonical material and the assigned palette before sharing coverage.
    return a.paletteIndex == b.paletteIndex
        and x.startRadius == y.startRadius
        and x.minPixelWidth == y.minPixelWidth
        and x.depthSoftness == y.depthSoftness
        and x.fogInfluence == y.fogInfluence
        and x.baseColor[1] == y.baseColor[1]
        and x.baseColor[2] == y.baseColor[2]
        and x.baseColor[3] == y.baseColor[3]
        and math.floor((a.lifecycle or 1) * 255 + 0.5)
            == math.floor((b.lifecycle or 1) * 255 + 0.5)
end

local function activeSurface(segment)
    local surface = segment.surface
    if surface ~= nil and surface.strength > 0 then
        return surface
    end
    return nil
end

-- An absent or zero-strength surface joins like no surface. One active and one
-- inactive never join. Two active ones need the same material, repeat length
-- and strength, and a continuous phase where the first ends and the second
-- starts. The phases come from the protocol's doubles (renderer surfaceState).
local function surfaceRefusal(x, y)
    local left, right = activeSurface(x), activeSurface(y)
    if left == nil and right == nil then
        return nil
    end
    if left == nil or right == nil
        or left.material ~= right.material
        or left.repeatLength ~= right.repeatLength
        or left.strength ~= right.strength
    then
        return "surface"
    end
    local gap = (left.phase + left.span - right.phase) % 1
    if math.min(gap, 1 - gap) > SURFACE_PHASE_TOLERANCE then
        return "surface_phase"
    end
    return nil
end

-- F17 (section 3): two absent shadings join as before; one present never
-- joins an absent one; two present ones need all three values equal.
local function shadingRefusal(x, y)
    local left, right = x.shading, y.shading
    if left == nil and right == nil then
        return nil
    end
    if left == nil or right == nil
        or left.shadingStrength ~= right.shadingStrength
        or left.highlightWidth ~= right.highlightWidth
        or left.sceneLight ~= right.sceneLight
    then
        return "shading"
    end
    return nil
end

-- Why slot a may not join the next slot b, or nil when it may.
local function refusal(a, b)
    if not samePoint(a.segment.endPos, b.segment.startPos) then
        return "geometry"
    end
    if not materialCompatible(a, b) then
        return "material"
    end
    return surfaceRefusal(a.segment, b.segment) or shadingRefusal(a.segment, b.segment)
end

-- refusals, when given, receives the reason each slot did not join its next
-- source-order slot ("geometry", "material", "surface", "surface_phase",
-- "shading").
function joins.encode(segments, count, refusals)
    local slots, codes = {}, {}
    for i = 1, count do
        codes[i] = 0
        local p = segments[i]
        if eligible(p) then
            local beam = slots[p.compositeKey]
            if beam == nil then beam = {}; slots[p.compositeKey] = beam end
            -- Ambiguous source indices must not manufacture a connection.
            if beam[p.order] == nil then beam[p.order] = i else beam[p.order] = false end
        end
    end
    for i = 1, count do
        local p = segments[i]
        local beam = slots[p.compositeKey]
        if beam and beam[p.order] == i then
            local next_slot = beam[p.order + 1]
            if next_slot then
                local reason = refusal(p, segments[next_slot])
                if reason == nil then
                    codes[i] = codes[i] + 128 * next_slot
                    codes[next_slot] = codes[next_slot] + i
                elseif refusals ~= nil then
                    refusals[i] = reason
                end
            end
        end
    end
    return codes
end

return joins
