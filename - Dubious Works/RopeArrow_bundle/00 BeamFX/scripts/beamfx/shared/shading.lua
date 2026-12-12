---@omw-context none

-- F17's segment shading as the core lane's per-slot planes (Rope Arrow #41,
-- the F17 proposal's section 3). Pure arithmetic: the renderer calls planes()
-- when it copies a segment from an accepted snapshot, never per frame.
local shading = {}

-- Lanczos (g = 7, nine coefficients). Lua has no gamma function; this one
-- matches double precision to a few parts in 1e15 over the arguments K needs,
-- 1.125 to 3.5.
local LANCZOS = {
    0.99999999999980993,
    676.5203681218851,
    -1259.1392167224028,
    771.32342877765313,
    -176.61502916214059,
    12.507343278686905,
    -0.13857109526572012,
    9.9843695780195716e-6,
    1.5056327351493116e-7,
}

local function gamma(value)
    local shifted = value - 1
    local sum = LANCZOS[1]
    for index = 2, #LANCZOS do
        sum = sum + LANCZOS[index] / (shifted + index - 1)
    end
    local t = shifted + 7.5
    return math.sqrt(2 * math.pi) * t ^ (shifted + 0.5) * math.exp(-t) * sum
end

-- K(p): the orthographic width-average of cos(theta)^p over the visible half,
-- (sqrt(pi) / 2) * Gamma((p + 2) / 2) / Gamma((p + 3) / 2). K(1) = pi / 4 and
-- K(4) = 8 / 15.
function shading.profileAverage(exponent)
    return math.sqrt(math.pi) / 2 * gamma((exponent + 2) / 2) / gamma((exponent + 3) / 2)
end

-- The fixed light's falloff exponent: 4 (narrow) at highlight width 0, 1 at
-- 0.5, 0.25 (wide) at 1.
function shading.exponent(highlightWidth)
    return 4 ^ (1 - 2 * highlightWidth)
end

-- One present shading's planes: a, bGain, p and sceneLight, with
-- a + bGain * K(p) = 1, so the fixed light averages 1 orthographically. The
-- normalizer (1 - e) + e * K(p) is positive for every e in [0, 1].
function shading.planes(value)
    local strength = value.shadingStrength
    local exponent = shading.exponent(value.highlightWidth)
    local normalizer = (1 - strength) + strength * shading.profileAverage(exponent)
    return (1 - strength) / normalizer, strength / normalizer, exponent, value.sceneLight
end

return shading
