---@omw-context none

-- PLAYER's ledge search and mantle planning (mantle design 5.3-5.10, 5.12).
-- Queries go through the caller's cast, which returns a plain ray result or
-- nil when the query has no answer. An unanswered query is never clear: it
-- ends the search with no mantle. GLOBAL repeats none of this; it checks the
-- finished plan with shared/mantle.lua.

local constants = require("scripts.RopeArrow.shared.constants")
local climbing = require("scripts.RopeArrow.shared.climbing")
local ClimbClearance = require("scripts.RopeArrow.shared.climbClearance")
local deployment = require("scripts.RopeArrow.shared.ropeDeployment")
local mantle = require("scripts.RopeArrow.shared.mantle")

local search = {}

local CHEST = constants.MOUNT_CHEST_HEIGHT

local function horizontalUnit(x, y)
    local length = math.sqrt(x * x + y * y)
    if length <= 1e-6 then return nil end
    return { x = x / length, y = y / length, z = 0 }
end

local function copy(value)
    return value and { x = value.x, y = value.y, z = value.z } or nil
end

-- A cast that answers at most budget queries for one search pass; past it the
-- query has no answer (MANTLE_QUERY_BUDGET).
function search.budgetedQuery(cast, budget)
    local state = { queries = 0, exhausted = false }
    return function(from, to, radius)
        if state.queries >= budget then
            state.exhausted = true
            return nil
        end
        state.queries = state.queries + 1
        return cast(from, to, radius)
    end, state
end

-- The rope's direction toward the knot over MANTLE_BEND_SPAN from arclength s
-- (arclength decreases toward the knot), from the unsmoothed sample.
local function ropeDirection(points, s)
    local here = climbing.sample(points, s, { smoothWindow = 0 })
    local beyond = climbing.sample(points, s - constants.MANTLE_BEND_SPAN, { smoothWindow = 0 })
    if here == nil or beyond == nil then return nil end
    local dx, dy, dz = beyond.position.x - here.position.x, beyond.position.y - here.position.y,
        beyond.position.z - here.position.z
    local length = math.sqrt(dx * dx + dy * dy + dz * dz)
    if length <= 1e-6 then return nil end
    return { x = dx / length, y = dy / length, z = dz / length }
end

-- 5.3: where situation A looks "over": the rope's bend in the local interval
-- above the grip. Going up from the grip, the first place where the rope's
-- direction over 24 units has turned more than 30 degrees from the rope just
-- climbed: its direction over the 24 units that end 24 below the grip. A turn
-- is measured against that, not between neighbouring tangents: the rope
-- sample's points lie about 30 apart, so an edge's turn spreads over two
-- joints, each under 30 degrees. The reference ends below the grip because
-- the search runs when the corridor ahead first blocks, with the grip already
-- at the bend. A roof of 60 degrees or steeper turns the rope 30 degrees or
-- less from vertical and gives no bend; the camera then aims.
function search.bendDirection(points, grip_arclength)
    local low = math.max(0, grip_arclength - constants.MANTLE_LOCAL_ROPE_ABOVE)
    local reference = ropeDirection(points, grip_arclength + 2 * constants.MANTLE_BEND_SPAN)
    if reference == nil then return nil end
    local s = grip_arclength - constants.MANTLE_BEND_STEP
    while s - constants.MANTLE_BEND_SPAN >= low do
        local direction = ropeDirection(points, s)
        if direction == nil then return nil end
        local dot = reference.x * direction.x + reference.y * direction.y + reference.z * direction.z
        if math.acos(math.max(-1, math.min(1, dot))) > constants.MANTLE_BEND_ANGLE then
            local horizontal = math.sqrt(direction.x ^ 2 + direction.y ^ 2)
            if horizontal < constants.MANTLE_BEND_MIN_HORIZONTAL then return nil end
            return horizontalUnit(direction.x, direction.y)
        end
        s = s - constants.MANTLE_BEND_STEP
    end
    return nil
end

-- The arrow's wall, when the knot is in the local interval and the anchor's
-- surface is wall-like. Never a ceiling's normal.
function search.wallDirection(anchor_normal, grip_arclength)
    if anchor_normal == nil or grip_arclength > constants.MANTLE_LOCAL_ROPE_ABOVE
        or math.abs(anchor_normal.z) > constants.MANTLE_WALL_NORMAL_Z
    then
        return nil
    end
    return horizontalUnit(-anchor_normal.x, -anchor_normal.y)
end

-- The climbing camera's facing (the controller's viewYaw).
function search.cameraDirection(yaw)
    return horizontalUnit(math.sin(yaw), math.cos(yaw))
end

-- 5.4: a height profile of downward rays along u. Heights are above the feet;
-- offsets are along u from the feet.
local function newProfile(query, feet, direction, diagnostics, reach)
    -- The highest reachable edge top, above the feet.
    local reach_top = CHEST + reach
    local function at(offset, height)
        return { x = feet.x + direction.x * offset, y = feet.y + direction.y * offset, z = feet.z + height }
    end
    -- One sample: the first eligible top that could belong to a reachable
    -- edge. A hit whose own plane, followed back one column step, is still
    -- above every reachable edge is passed through with a continuation ray.
    -- nil: the query had no answer. unknown: still above after the
    -- continuations, so the sample could not be classified (H1).
    local function sample(offset)
        local start_height = reach_top + constants.MANTLE_SCAN_ABOVE_REACH
        for attempt = 0, constants.MANTLE_SCAN_CONTINUATIONS do
            local ray = query(at(offset, start_height), at(offset, -constants.MANTLE_SCAN_BELOW_FEET), 0)
            if ray == nil then return nil end
            diagnostics.rays = diagnostics.rays + 1
            if attempt > 0 then diagnostics.continuations = diagnostics.continuations + 1 end
            if ray.hit ~= true then return { offset = offset } end
            local position, normal = ray.hitPos, ray.hitNormal
            if position == nil or normal == nil then return nil end
            local height = position.z - feet.z
            local eligible = normal.z >= constants.MANTLE_TOP_MIN_NORMAL_Z
            local gradient = eligible and -(normal.x * direction.x + normal.y * direction.y) / normal.z or 0
            if height - math.max(0, gradient) * constants.MANTLE_COLUMN_STEP
                <= reach_top + constants.MANTLE_SAME_SURFACE
            then
                -- A wall face records no top.
                if not eligible then return { offset = offset } end
                return { offset = offset, height = height, gradient = gradient, normal = copy(normal) }
            end
            start_height = height - 1
        end
        return { offset = offset, unknown = true }
    end
    return sample, at
end

-- Whether sample lies on reference's surface: within MANTLE_SAME_SURFACE of
-- the height reference's plane predicts at its offset.
local function samePlane(reference, sample)
    return sample ~= nil and sample.height ~= nil
        and math.abs(sample.height - (reference.height + reference.gradient * (sample.offset - reference.offset)))
            <= constants.MANTLE_SAME_SURFACE
end

-- A lower bound on a bracketed edge's reach: the distance from the chest to
-- the far surface's plane over the gap between the two columns.
local function reachLowerBound(near, far)
    local ax, az = near.offset, far.height + far.gradient * (near.offset - far.offset)
    local bx, bz = far.offset, far.height
    local dx, dz = bx - ax, bz - az
    local length = dx * dx + dz * dz
    local t = length > 1e-12 and math.max(0, math.min(1, ((0 - ax) * dx + (CHEST - az) * dz) / length)) or 0
    local px, pz = ax + dx * t, az + dz * t
    return math.sqrt(px * px + (pz - CHEST) ^ 2)
end

-- Finds the edges along one direction: estimated first, at most three refined,
-- nearest first by the reach bound, never replaced (revision 5). Returns the
-- refined candidates, or nil and a refusal when a query had no answer.
local function findEdges(query, input, direction, diagnostics, source)
    local sample, at = newProfile(query, input.feetPosition, direction, diagnostics, input.reach)
    local columns = {}
    -- The columns reach as far out as the reach, rounded up to a whole step.
    local step = constants.MANTLE_COLUMN_STEP
    for offset = constants.MANTLE_COLUMN_FIRST, step * math.ceil(input.reach / step), step do
        local column = sample(offset)
        if column == nil then
            diagnostics.unknownDetail = { leg = "height column", offset = offset }
            return nil, "query_unknown"
        end
        if column.unknown then diagnostics.unknownColumns = diagnostics.unknownColumns + 1 end
        if column.height then diagnostics.tops = diagnostics.tops + 1 end
        columns[#columns + 1] = column
    end
    diagnostics.profiles[#diagnostics.profiles + 1] = { source = source, columns = columns }
    local half_width = input.profile.halfWidth
    local brackets = {}
    for index = 2, #columns do
        local near, far = columns[index - 1], columns[index]
        if far.height and not near.unknown then
            local far_at_near = far.height + far.gradient * (near.offset - far.offset)
            if not near.height
                or (not samePlane(far, near) and far_at_near - near.height >= constants.MANTLE_MIN_EDGE_RISE)
            then
                diagnostics.estimated = diagnostics.estimated + 1
                local highest_top = far.height - math.min(0, far.gradient) * (far.offset - near.offset)
                local reach_low = reachLowerBound(near, far)
                local gap_low = mantle.ropeDistance(input.points, input.ropeLow, input.ropeHigh,
                    at(near.offset, 0), at(far.offset, 0))
                local under_body = highest_top < 0 and far.offset < half_width
                local bound
                if reach_low > input.reach then
                    bound = { reason = "too_far", value = reach_low, limit = input.reach }
                elseif gap_low == nil or gap_low > input.ropeGap then
                    bound = { reason = "gap", value = gap_low, limit = input.ropeGap }
                end
                if bound ~= nil then
                    -- Refused on the estimate, before refinement: the edge lies
                    -- between the two columns.
                    diagnostics.boundRefusal = diagnostics.boundRefusal or bound.reason
                    bound.source, bound.near, bound.far, bound.top = source, near.offset, far.offset, highest_top
                    diagnostics.boundRefusals[#diagnostics.boundRefusals + 1] = bound
                elseif highest_top >= constants.MANTLE_EDGE_MIN_HEIGHT and not under_body then
                    brackets[#brackets + 1] = { near = near, far = far, reachLow = reach_low }
                end
            end
        end
    end
    table.sort(brackets, function(a, b) return a.reachLow < b.reachLow end)
    local candidates = {}
    for index = 1, math.min(constants.MANTLE_MAX_REFINED_EDGES, #brackets) do
        diagnostics.refined = diagnostics.refined + 1
        local far = brackets[index].far
        local outside, inside = brackets[index].near.offset, far.offset
        local unknown_at
        for _ = 1, constants.MANTLE_REFINEMENT_SAMPLES do
            local middle = (outside + inside) / 2
            local value = sample(middle)
            if value == nil then
                diagnostics.unknownDetail = { leg = "height column", offset = middle }
                return nil, "query_unknown"
            end
            -- H1: an unclassified sample is not evidence that the ledge is
            -- absent there. It moves neither end of the bracket; the edge is
            -- dropped, keeps its place in the cap, and is not replaced.
            if value.unknown then
                unknown_at = middle
                break
            end
            if samePlane(far, value) then inside = middle else outside = middle end
        end
        if unknown_at then
            diagnostics.unknownSamples[#diagnostics.unknownSamples + 1] = unknown_at
        else
            -- The final bracket's midpoint, and the far surface's plane there.
            local offset = (outside + inside) / 2
            local top = far.height + far.gradient * (offset - far.offset)
            local edge = at(offset, top)
            candidates[#candidates + 1] = { offset = offset, top = top, edge = edge, normal = far.normal,
                reach = mantle.handReach(input.feetPosition, edge),
                gap = mantle.ropeDistance(input.points, input.ropeLow, input.ropeHigh, edge) }
        end
    end
    return candidates
end

-- The height the edge's own plane (through E' with the far sample's normal)
-- predicts above point.
local function planeHeight(edge, normal, point)
    return edge.z - (normal.x * (point.x - edge.x) + normal.y * (point.y - edge.y)) / normal.z
end

-- The actor's pathfinding bounds as the profile received them; OpenMW's
-- defaults when they could not be read. Not measured physics bounds.
local function boundsOf(profile)
    local extents = profile.bodyHalfExtents
    local x = extents and extents.x or constants.MANTLE_DEFAULT_HALF_EXTENT_X
    local y = extents and extents.y or constants.MANTLE_DEFAULT_HALF_EXTENT_Y
    return math.sqrt(x * x + y * y), math.max(x, y)
end

-- A stand's landing depth: defined with the narrow body's reaches, below.
local standDepth

-- 5.6: three radius-8 sweeps down at L and beside it, along the edge. Every
-- hit must lie on the ledge's own surface. Returns { kind = "stand" or
-- "slope", highest = the highest hit, landing = where a stand lands,
-- gradient = the steepest hit's rise per unit across }, or nil, a refusal and
-- its detail: which sweep, and what it found. The sweeps stay at L, so the
-- same ledges stand, slope or go to the narrow pass; a stand lands nearer the
-- edge, at standDepth, on the surface they found (2026-10-16).
local function classifyLanding(query, candidate, direction, input)
    local tuning = input.tuning
    local half_diagonal, half_width = boundsOf(input.profile)
    local push = half_diagonal + constants.MANTLE_PUSH_MARGIN
    local edge, normal = candidate.edge, candidate.normal
    local landing = { x = edge.x + direction.x * push, y = edge.y + direction.y * push }
    local side = { x = -direction.y, y = direction.x }
    local walkable, highest, farthest, gradient = true, -math.huge, 0, 0
    local names = { [0] = "centre", [-1] = "left", [1] = "right" }
    for _, sign in ipairs({ 0, -1, 1 }) do
        local x = landing.x + side.x * sign * half_width
        local y = landing.y + side.y * sign * half_width
        local ray = query({ x = x, y = y, z = edge.z + constants.MANTLE_SURFACE_PROBE_ABOVE },
            { x = x, y = y, z = edge.z - tuning.landingRange }, constants.MANTLE_LANDING_RADIUS)
        if ray == nil or (ray.hit == true and (ray.hitPos == nil or ray.hitNormal == nil)) then
            return nil, "query_unknown", { leg = names[sign] .. " landing sweep", status = "unknown",
                from = { x = x, y = y, z = edge.z + constants.MANTLE_SURFACE_PROBE_ABOVE },
                to = { x = x, y = y, z = edge.z - tuning.landingRange } }
        end
        if ray.hit ~= true then
            return nil, "no_landing", { sweep = names[sign], push = push, missed = true }
        end
        -- A sweep that grazes the ledge's far corner or another surface's side
        -- reports a steep normal: no top there, so the ledge is narrower than
        -- the body. A walkable hit may sit up to the landing step above
        -- the edge's plane (stepped roof tiles, a kerb): the crossing clears
        -- the highest hit. A stair's riser is higher, and stays refused. Below
        -- the plane a walkable hit is still this ledge's top while it is not
        -- below the edge itself: a steep band that turns into a flatter roof
        -- (Seyda Neen's Nord houses). A drop behind a parapet stays refused.
        local off_plane = ray.hitPos.z - planeHeight(edge, normal, ray.hitPos)
        local hit_walkable = deployment.isWalkable(ray.hitNormal)
        local above = hit_walkable and tuning.landingStep or constants.MANTLE_SAME_SURFACE
        local below = -constants.MANTLE_SAME_SURFACE
        if hit_walkable and ray.hitPos.z >= edge.z - constants.MANTLE_SAME_SURFACE then below = -math.huge end
        if ray.hitNormal.z < constants.MANTLE_TOP_MIN_NORMAL_Z or off_plane < below or off_plane > above then
            return nil, "too_narrow", { sweep = names[sign], push = push, offPlane = off_plane,
                below = below, above = above, normalZ = ray.hitNormal.z, edgeNormalZ = normal.z,
                hitHeight = ray.hitPos.z - edge.z }
        end
        walkable = walkable and hit_walkable
        highest = math.max(highest, ray.hitPos.z)
        gradient = math.max(gradient, (math.abs(ray.hitNormal.x) + math.abs(ray.hitNormal.y)) / ray.hitNormal.z)
        farthest = math.max(farthest, math.abs(ray.hitPos.z - edge.z))
    end
    if not walkable then return { kind = "slope", highest = highest } end
    -- A walkable surface far from the edge's height is not this ledge's top.
    if farthest > tuning.landingRange then
        return nil, "no_landing", { push = push, farthest = farthest, limit = tuning.landingRange }
    end
    local depth = math.min(push, standDepth(input.profile, direction))
    return { kind = "stand", highest = highest, gradient = gradient, nearer = push - depth,
        landing = { x = edge.x + direction.x * depth, y = edge.y + direction.y * depth } }
end

-- A refused leg's detail: the leg, its ends, and the body check's blocker.
local function legDetail(leg, from, to, hit)
    return { leg = leg, from = copy(from), to = copy(to), status = hit and hit.status,
        probe = hit and hit.probe, hitPosition = hit and copy(hit.hitPosition), radius = hit and hit.radius,
        depth = hit and hit.refinementDepth, queries = hit and hit.queries, forward = hit and hit.forward }
end

local function clearanceFailure(hit, refusal, from, to)
    return hit and hit.status == "unknown" and "query_unknown" or refusal, legDetail(refusal, from, to, hit)
end

-- 5.9: out (only when the straight rise is blocked), up to height z, then
-- level to finish. crossing (optional): the check of the level leg, in place
-- of the native corridor's. Returns the outward point (or nil), the rise's
-- top, or nil, a refusal and its detail.
-- The body's outline during a rise facing direction (tracker B17; the rise
-- headroom proposal, revision 3, 4.2), by OpenMW 0.51.0's rules
-- (mwphysics/actor.cpp): the half extents by the scale rule
-- (ClimbClearance.bodyExtents). A rotating box turns with the actor (a
-- rectangle at the facing), an axis-aligned box stays on the world's axes, a
-- cylinder is a circle of the first half extent; a missing shape is a rotating
-- box (the engine's fallback). Height: the box's. The box is taken as centred
-- on the actor and resting on its feet, as both vanilla skeletons' boxes are;
-- the engine's offset for any other skeleton cannot be read from Lua.
local function riseOutline(profile, direction)
    local hx, hy, hz = ClimbClearance.bodyExtents(profile)
    if profile.shapeType == "Cylinder" then return { circle = hx, height = 2 * hz } end
    if profile.shapeType == "Aabb" then
        return { forward = { x = 1, y = 0, z = 0 }, along = hx, side = hy, height = 2 * hz }
    end
    return { forward = direction, along = hy, side = hx, height = 2 * hz, turns = true }
end

-- A box with half extents along (on a facing) and side (across it), turned
-- anywhere within CLIMB_ENGINE_ALIGNMENT_TOLERANCE of that facing, as the
-- traversal holds a rotating box (driveNativeTraversal): its greatest extent
-- along the facing and across it, and its least along it (the per-shape
-- proposal, R2.4). along cos t + side sin t peaks at t = atan(side / along),
-- the half-diagonal when that lies within the tolerance; its least is at an
-- end of the range.
local function turnedExtents(along, side)
    local yaw = constants.CLIMB_ENGINE_ALIGNMENT_TOLERANCE
    local diagonal = math.sqrt(along * along + side * side)
    local turned_along = along * math.cos(yaw) + side * math.sin(yaw)
    local turned_side = side * math.cos(yaw) + along * math.sin(yaw)
    return math.atan2(side, along) <= yaw and diagonal or turned_along,
        math.atan2(along, side) <= yaw and diagonal or turned_side,
        math.min(along, turned_along)
end

-- The extent the headroom ring covers (the rise headroom proposal, revision
-- 4, R4.3). The traversal holds a rotating box anywhere within
-- CLIMB_ENGINE_ALIGNMENT_TOLERANCE of the rise's facing, and at that edge
-- while it moves (driveNativeTraversal), so the ring lies on the box's
-- envelope over that yaw range; every shape gets MANTLE_HEADROOM_MARGIN more
-- for the body's drift off the leg's line.
local function headroomExtent(outline)
    local margin = constants.MANTLE_HEADROOM_MARGIN
    if outline.circle then return { circle = outline.circle + margin } end
    local along, side = outline.along, outline.side
    if outline.turns then along, side = turnedExtents(along, side) end
    return { along = along + margin, side = side + margin }
end

-- The rise's headroom (tracker B17): thin rays straight up on a grid over the
-- outline (inset MANTLE_HEADROOM_INSET), at most MANTLE_HEADROOM_SPACING apart
-- in both directions, edges and corners included, from the top of the head at
-- the rise's start to the top of the head at its end plus the skin. Points
-- past the ledge's face are skipped (their rays would start inside the
-- ledge), except, for a shape that does not turn, the body's own outline (D7,
-- the per-shape proposal, R3.3): an axis-aligned box's or a cylinder's
-- outline is its footprint at the rise's start, so those rays start inside
-- the body and find a thin ledge's underside. That takes the start as clear:
-- at the feet the engine placed the body there; after an outward leg the
-- start is planned, not checked (R4.1). Points inside today's column are
-- skipped when it is at least as tall as the body: its volume check (the
-- world-axis square of the profile's half width, swept over the same rise)
-- has already cleared them. Sampled: a
-- blocker is found when its cross-section inside the outline contains a
-- rectangle of the grid's spacings (at most MANTLE_HEADROOM_SPACING) aligned
-- with the grid; thinner ones between grid lines can be missed. Then a ring
-- of the same rays on the envelope's boundary (headroomExtent), no more than
-- MANTLE_HEADROOM_SPACING apart; a ring ray's hit counts only when a
-- horizontal ray at the head's height reaches the ring point from the body's
-- own outline (open air: something solid there is a wall the turned corner
-- slides along, not an overhang it rises into). Between the outline's outer
-- grid line and the ring, thinner blockers can be missed. Returns true, or
-- false and a blocker (an unanswered ray: status unknown).
local function gridPoints(half_x, half_y)
    local points = {}
    local nx = math.max(1, math.ceil(2 * half_x / constants.MANTLE_HEADROOM_SPACING))
    local ny = math.max(1, math.ceil(2 * half_y / constants.MANTLE_HEADROOM_SPACING))
    for i = 0, nx do
        for j = 0, ny do points[#points + 1] = { -half_x + 2 * half_x * i / nx, -half_y + 2 * half_y * j / ny } end
    end
    return points
end
local function headroomClear(query, from, to, profile, direction, edge)
    local outline = riseOutline(profile, direction)
    local extent = headroomExtent(outline)
    local inset = constants.MANTLE_HEADROOM_INSET
    local points, frame = {}, outline.forward or { x = 1, y = 0, z = 0 }
    -- The body's own outline, inset, as the installed grid; then a ring on the
    -- envelope's boundary, no more than MANTLE_HEADROOM_SPACING apart, each
    -- ring point with the nearest point of the body's own outline (inset) for
    -- the open-air test.
    local spacing = constants.MANTLE_HEADROOM_SPACING
    if extent.circle then
        local body = outline.circle - inset
        for _, point in ipairs(gridPoints(body, body)) do
            if point[1] * point[1] + point[2] * point[2] <= body * body then points[#points + 1] = point end
        end
        local function circle(radius, inner)
            local around = math.max(8, math.ceil(2 * math.pi * radius / spacing))
            for k = 0, around - 1 do
                local angle = 2 * math.pi * k / around
                points[#points + 1] = { radius * math.cos(angle), radius * math.sin(angle),
                    inner and { body * math.cos(angle), body * math.sin(angle) } or nil }
            end
        end
        circle(body, false)
        circle(extent.circle, true)
    else
        local limit_a, limit_b = outline.along - inset, outline.side - inset
        points = gridPoints(limit_a, limit_b)
        local function ring(a, b)
            points[#points + 1] = { a, b,
                { math.max(-limit_a, math.min(limit_a, a)), math.max(-limit_b, math.min(limit_b, b)) } }
        end
        local along, side = extent.along, extent.side
        local na, nb = math.ceil(2 * along / spacing), math.ceil(2 * side / spacing)
        for i = 0, na do
            local a = -along + 2 * along * i / na
            ring(a, -side); ring(a, side)
        end
        for j = 1, nb - 1 do
            local b = -side + 2 * side * j / nb
            ring(-along, b); ring(along, b)
        end
    end
    local face = (edge.x - from.x) * direction.x + (edge.y - from.y) * direction.y - inset
    local column = profile.halfWidth
    local covered = column ~= nil and (profile.height or 0) >= outline.height + constants.BODY_CLEARANCE_SKIN
    local head = from.z + outline.height
    local function world(a, b)
        return { x = from.x + frame.x * a - frame.y * b, y = from.y + frame.y * a + frame.x * b, z = head }
    end
    local rays = 0
    local function answered(ray)
        return not (ray == nil or (ray.hit == true and ray.hitPos == nil))
    end
    for _, point in ipairs(points) do
        local at = world(point[1], point[2])
        local inside = covered and math.abs(at.x - from.x) <= column and math.abs(at.y - from.y) <= column
        local past = (at.x - from.x) * direction.x + (at.y - from.y) * direction.y >= face
        if not inside and (not past or (point[3] == nil and not outline.turns)) then
            rays = rays + 1
            local ray = query(at, { x = at.x, y = at.y, z = to.z + outline.height + constants.BODY_CLEARANCE_SKIN },
                0)
            if not answered(ray) then return false, { status = "unknown", probe = "headroom", queries = rays } end
            if ray.hit == true then
                local blocked = true
                if point[3] then
                    -- Outside the body's own outline: only open air at the
                    -- head's height counts. A wall between the body and the
                    -- point stops the turned corner sideways (the engine slides
                    -- it), not upward.
                    rays = rays + 1
                    local across = query(world(point[3][1], point[3][2]), at, 0)
                    if not answered(across) then
                        return false, { status = "unknown", probe = "headroom", queries = rays }
                    end
                    blocked = across.hit ~= true
                end
                if blocked then
                    return false, { status = "blocked", probe = "headroom", hitPosition = copy(ray.hitPos), radius = 0,
                        queries = rays }
                end
            end
        end
    end
    return true
end

local function planRoute(query, input, candidate, direction, z, finish, crossing)
    local feet, profile = input.feetPosition, input.profile
    local rise_top = { x = feet.x, y = feet.y, z = z }
    local start
    local clear, hit = ClimbClearance.corridorClear(query, feet, rise_top, profile)
    if clear then
        -- The straight rise again with the body's own outline (B17). A hit
        -- refuses the rise; it does not try the outward leg (the owner's
        -- decision 2).
        clear, hit = headroomClear(query, feet, rise_top, profile, direction, candidate.edge)
        if not clear then
            if hit and hit.status == "unknown" then
                return nil, nil, "query_unknown", legDetail("rise", feet, rise_top, hit)
            end
            local detail = legDetail("rise", feet, rise_top, hit)
            detail.body = true
            return nil, nil, "rise", detail
        end
    end
    if not clear then
        if hit and hit.status == "unknown" then
            return nil, nil, "query_unknown", legDetail("rise", feet, rise_top, hit)
        end
        local straight = legDetail("rise", feet, rise_top, hit)
        local distance = mantle.outwardDistance(feet, direction, candidate.edge, profile.halfWidth)
        if distance == nil then return nil, nil, "rise", straight end
        if distance > constants.MANTLE_MAX_OUTWARD then
            straight.leg, straight.outward = "outward", distance
            return nil, nil, "outward_too_long", straight
        end
        start = { x = feet.x - direction.x * distance, y = feet.y - direction.y * distance, z = feet.z }
        local reach = mantle.handReach(start, candidate.edge)
        if reach > input.reach then
            straight.leg, straight.outward, straight.reach = "outward", distance, reach
            return nil, nil, "too_far", straight
        end
        clear, hit = ClimbClearance.corridorClear(query, feet, start, profile)
        if not clear then return nil, nil, clearanceFailure(hit, "outward", feet, start) end
        rise_top = { x = start.x, y = start.y, z = z }
        clear, hit = ClimbClearance.corridorClear(query, start, rise_top, profile)
        if not clear then return nil, nil, clearanceFailure(hit, "rise", start, rise_top) end
        -- The rise after the outward leg with the body's outline (B17).
        clear, hit = headroomClear(query, start, rise_top, profile, direction, candidate.edge)
        if not clear then
            local refusal, detail = clearanceFailure(hit, "rise", start, rise_top)
            detail.body = true
            return nil, nil, refusal, detail
        end
    end
    if crossing then
        clear, hit = crossing(query, rise_top, finish)
    else
        clear, hit = ClimbClearance.corridorClear(query, rise_top, finish, profile)
    end
    if not clear then return nil, nil, clearanceFailure(hit, "crossing", rise_top, finish) end
    return start, rise_top
end

-- 5.8: a climbing pose on the rope beyond the edge whose body hovers clear of
-- the slope and can climb on. nil and "too_steep" when no rope continues past
-- the edge (decision 7), "no_finish" when none of its poses is usable.
local function slopeFinish(query, input, candidate, direction)
    local points, edge = input.points, candidate.edge
    local function past(position)
        return (position.x - edge.x) * direction.x + (position.y - edge.y) * direction.y
    end
    local edge_s
    local s = input.gripArclength
    while s >= input.ropeLow do
        local sample = climbing.sample(points, s)
        if sample and past(sample.position) >= 0 then
            edge_s = s
            break
        end
        s = s - constants.MANTLE_BEND_STEP / 2
    end
    if edge_s == nil then return nil, "too_steep", { ropeBeyond = false } end
    local outward = { x = -direction.x, y = -direction.y, z = 0 }
    local half_width = input.profile.halfWidth
    local minimum_past = half_width + constants.MANTLE_PUSH_MARGIN
    -- Arithmetic before any query: the edge's own plane predicts the surface
    -- under the body. A box whose footprint corner lies under that plane cuts
    -- a planar slope for certain, and its body check could only refuse it, at
    -- the cost of a deep refinement.
    local function clearOfPlane(target)
        local floor = target.z + (input.profile.base or 0)
        for _, corner in ipairs({ { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } }) do
            local point = { x = target.x + corner[1] * half_width, y = target.y + corner[2] * half_width }
            if planeHeight(edge, candidate.normal, point) > floor then return false end
        end
        return true
    end
    local poses = {}
    -- Why each pose tried was not kept, by the first rule it broke: for the
    -- refusal's description only. Counting adds no query.
    local filtered = { tried = 0, noPose = 0, notPast = 0, belowFeet = 0, tooLow = 0, tooHigh = 0,
        underPlane = 0, edgeArclength = edge_s, lowestArclength = edge_s, minimumPast = minimum_past,
        ropePast = 0 }
    local arclength = edge_s
    while arclength >= math.max(0, edge_s - constants.MANTLE_FINISH_SPAN) do
        filtered.lowestArclength = arclength
        local rope_point = climbing.sample(points, arclength)
        if rope_point then filtered.ropePast = math.max(filtered.ropePast, past(rope_point.position)) end
        for radius = constants.MOUNT_BODY_OFFSET, constants.MAX_BODY_OFFSET, constants.BODY_OFFSET_STEP do
            filtered.tried = filtered.tried + 1
            local pose = climbing.orbitTargetAt(points, arclength, outward, { bodyOffset = radius })
            if pose == nil then
                filtered.noPose = filtered.noPose + 1
            else
                local target = pose.targetPosition
                local height = target.z - edge.z
                if past(target) < minimum_past then
                    filtered.notPast = filtered.notPast + 1
                elseif target.z < input.feetPosition.z then
                    filtered.belowFeet = filtered.belowFeet + 1
                elseif height < constants.MANTLE_CROSS_CLEARANCE then
                    filtered.tooLow = filtered.tooLow + 1
                elseif height > constants.MANTLE_SLOPE_MAX_HEIGHT then
                    filtered.tooHigh = filtered.tooHigh + 1
                elseif not clearOfPlane(target) then
                    filtered.underPlane = filtered.underPlane + 1
                else
                    poses[#poses + 1] = pose
                end
            end
        end
        arclength = arclength - constants.MANTLE_FINISH_STEP
    end
    if #poses == 0 then return nil, "no_finish", { poses = 0, filtered = filtered } end
    table.sort(poses, function(a, b)
        if a.targetPosition.z ~= b.targetPosition.z then return a.targetPosition.z < b.targetPosition.z end
        return a.bodyOffset < b.bodyOffset
    end)
    local first_blocker
    local blocked = { body = 0, continuation = 0 }
    for _, pose in ipairs(poses) do
        local clear, hit = ClimbClearance.corridorClear(query, pose.targetPosition, pose.targetPosition, input.profile)
        if hit and hit.status == "unknown" then
            return nil, "query_unknown", legDetail("finish", pose.targetPosition, pose.targetPosition, hit)
        end
        if clear then
            clear, hit = ClimbClearance.mountContinuationClear(points, pose, query, input.profile)
            if hit and hit.status == "unknown" then
                return nil, "query_unknown", legDetail("continuation", pose.targetPosition, pose.targetPosition, hit)
            end
            if clear then return pose end
            blocked.continuation = blocked.continuation + 1
        else
            blocked.body = blocked.body + 1
        end
        first_blocker = first_blocker or legDetail("finish", pose.targetPosition, pose.targetPosition, hit)
    end
    local detail = first_blocker or {}
    detail.poses = #poses
    detail.filtered = filtered
    detail.blocked = blocked
    return nil, "no_finish", detail
end

-- One candidate edge's whole plan, or nil and the refusal that ended it.
local function planCandidate(query, input, candidate, direction, source)
    local landing, landing_refusal, landing_detail = classifyLanding(query, candidate, direction, input)
    if landing == nil then return nil, landing_refusal, landing_detail end
    local feet = input.feetPosition
    -- The legacy tuple (F2 R7.1): the controller finalizes M2 at the start.
    local plan = { situation = input.situation, source = source, direction = copy(direction),
        feetPosition = copy(feet), edgePosition = copy(candidate.edge), normal = copy(candidate.normal),
        reach = candidate.reach, gap = candidate.gap, plannedSpeed = input.plannedSpeed,
        hangTime = 0, finishSpeed = input.plannedSpeed, finishDistance = 0 }
    local z, finish
    if landing.kind == "stand" then
        -- 5.7: cross 24 above the higher of the edge and the landing, plus
        -- what the landing's surface rises across the checked body's
        -- half-width (24 was derived for a flat top: on a 45-degree roof the
        -- body's uphill side is 24 higher); never a descent from the feet.
        -- The completion check allows the same extra drop (local to PLAYER),
        -- and what the surface can fall from the sweeps to the nearer
        -- landing: an upslope is lower there (2026-10-16).
        local spot = assert(landing.landing)
        local rise = math.min(input.tuning.slopeRise, input.profile.halfWidth * landing.gradient)
        z = math.max(math.max(candidate.edge.z, landing.highest) + constants.MANTLE_CROSS_CLEARANCE + rise, feet.z)
        if z - candidate.edge.z > input.tuning.crossingLimit then
            return nil, "too_high", { value = z - candidate.edge.z, limit = input.tuning.crossingLimit,
                finish = "stand" }
        end
        finish = { x = spot.x, y = spot.y, z = z }
        plan.finish = "stand"
        plan.standDrop = constants.MANTLE_COMPLETION_DROP + rise + landing.nearer * landing.gradient
    else
        local pose, refusal, detail = slopeFinish(query, input, candidate, direction)
        if pose == nil then return nil, refusal, detail end
        z = pose.targetPosition.z
        finish = copy(pose.targetPosition)
        plan.finish = "rope"
        plan.pose = { arclength = pose.arclength, outward = copy(pose.outward), bodyOffset = pose.bodyOffset,
            targetPosition = copy(pose.targetPosition), totalLength = pose.totalLength,
            segmentIndex = pose.segmentIndex, segmentT = pose.segmentT }
    end
    local start, rise, refusal, detail = planRoute(query, input, candidate, direction, z, finish)
    if rise == nil then
        detail = detail or {}
        detail.finish = plan.finish
        return nil, refusal, detail
    end
    plan.outwardPosition = start
    plan.risePosition = rise
    plan.finishPosition = finish
    local ok, reason = mantle.checkPlan(plan, { points = input.points, gripArclength = input.gripArclength,
        ropeGap = input.ropeGap, reach = input.reach, climbSpeed = input.climbSpeed,
        crossingLimit = input.tuning.crossingLimit })
    if not ok then
        return nil, reason == "too_slow" and "too_slow" or reason == "too_far" and "too_far" or "route",
            { check = reason, finish = plan.finish }
    end
    plan.routeLength = mantle.routeLength(plan)
    plan.plannedDuration, plan.playerLimit, plan.globalExpiry = mantle.durations(plan.routeLength, plan)
    return plan
end

-- The narrow-ledge landing (tracker B18; proposal revision 4, section 5): a
-- stand on a ledge narrower than the body, tried only after the whole search
-- found no plan. In a candidate's landing frame x is the distance past the
-- edge along u, y the distance along the edge (left of u), and heights are
-- above the edge's own plane.

-- 5.2, for every collision shape (tracker B19; the per-shape proposal, 4.1,
-- 4.2, R2.4): what the body's size gives before the edge is measured, or nil
-- and why the pass does not run, which only an unknown shape stops. The half
-- extents by the scale rule (ClimbClearance.bodyExtents), for the supported
-- bodies: a skeleton box centred on the actor and within 1.1:1, as both
-- vanilla skeletons' are; in an exterior the settings' defaults. lateral
-- places the edge's samples and the side rays (the ledge continuing hx
-- either side, Q7), not the footprint; push bounds the scan and the position;
-- height is the body's own (D6).
local function narrowBody(profile)
    local shape = profile.shapeType
    if shape ~= "RotatingBox" and shape ~= "Aabb" and shape ~= "Cylinder" then
        return nil, string.format("unknown collision shape (%s)", tostring(shape))
    end
    local hx, hy, hz = ClimbClearance.bodyExtents(profile)
    return { shape = shape, halfX = hx, halfY = hy, lateral = hx,
        push = math.sqrt(hx * hx + hy * hy) + constants.MANTLE_PUSH_MARGIN, height = 2 * hz }
end

-- The body's reaches along u, the edge's normal toward the ledge, after its
-- last measurement (the search's direction when it is unmeasured): support,
-- its least extent along u (the footing); reach, its greatest (the wall
-- bound, the rear rays, the crossing volume); side, its greatest across u
-- (the volume and the rear slab). The traversal holds a rotating box within
-- CLIMB_ENGINE_ALIGNMENT_TOLERANCE of u, so it ignores u; an axis-aligned box
-- keeps the world's axes; a cylinder reaches its radius every way. Returns a
-- copy of body with them.
local function narrowReaches(body, direction)
    local hx, hy = body.halfX, body.halfY
    local support, reach, side
    if body.shape == "Cylinder" then
        support, reach, side = hx, hx, hx
    elseif body.shape == "Aabb" then
        support = hx * math.abs(direction.x) + hy * math.abs(direction.y)
        reach = support
        side = hx * math.abs(direction.y) + hy * math.abs(direction.x)
    else
        reach, side, support = turnedExtents(hy, hx)
    end
    return { shape = body.shape, halfX = hx, halfY = hy, lateral = body.lateral, push = body.push,
        height = body.height, support = support, reach = reach, side = side }
end

-- 5.6, revised 2026-10-16 (the owner's "Body's own size + 8"): a stand lands
-- the body's reach along u past the edge, plus the arrival's tolerance and
-- MANTLE_LANDING_MARGIN, so a short arrival still leaves the whole body on
-- the ledge. An unknown shape keeps the bounds' half-diagonal plus 8, which
-- covers every shape at every yaw.
standDepth = function(profile, direction)
    local body = narrowBody(profile)
    if body == nil then return boundsOf(profile) + constants.MANTLE_PUSH_MARGIN end
    return narrowReaches(body, direction).reach + constants.MANTLE_ARRIVAL_HORIZONTAL
        + constants.MANTLE_LANDING_MARGIN
end

local function landingPoint(scan, x, y)
    local u = scan.direction
    return { x = scan.edge.x + u.x * x - u.y * y, y = scan.edge.y + u.y * x + u.x * y }
end

-- 5.3: one support sample at (x, y): a thin ray straight down, classified
-- against the edge's plane. "surface": walkable, from MANTLE_SAME_SURFACE
-- below the plane to the landing step above it; "end": not walkable in that
-- band, or at or above the body's top over the crossing; "obstruction": above
-- the landing step and below that top; "drop": lower, or no hit. Returns the
-- kind and the hit's height, or nil when the query had no answer.
local function supportSample(query, scan, x, y)
    local point = landingPoint(scan, x, y)
    local plane = planeHeight(scan.edge, scan.normal, point)
    local ray = query({ x = point.x, y = point.y, z = plane + scan.top + constants.MANTLE_NARROW_PROBE_MARGIN },
        { x = point.x, y = point.y, z = plane - constants.MANTLE_NARROW_PROBE_BELOW }, 0)
    if ray == nil or (ray.hit == true and (ray.hitPos == nil or ray.hitNormal == nil)) then return nil end
    if ray.hit ~= true then return "drop" end
    local height = ray.hitPos.z - planeHeight(scan.edge, scan.normal, ray.hitPos)
    if height > scan.landingStep then
        return height < scan.top and "obstruction" or "end", height
    end
    if height < -constants.MANTLE_SAME_SURFACE then return "drop", height end
    return deployment.isWalkable(ray.hitNormal) and "surface" or "end", height
end

-- 5.3 and 5.9: the support scan, shared by planning and arrival. Samples at y
-- on the grid aligned to the edge (1, 3, 5 ... past it) within [from, to]; a
-- boundary between a surface sample and another is bisected to
-- MANTLE_NARROW_DEPTH_PRECISION. A run starts at the edge when from is the
-- edge and the first sample is on the surface; otherwise from and to are
-- probed themselves. mode "edge" (planning): the run from the edge, ended by
-- the first sample not on the surface. mode "longest" (arrival): the longest
-- run in the interval. Returns the run { start, finish, length, none,
-- failure }, failure being what ended it { kind, height, at }, or nil when a
-- query had no answer. A gap narrower than the spacing between two samples is
-- not seen.
local function supportScan(query, scan, y, from, to, mode)
    local spacing = constants.MANTLE_NARROW_DEPTH_SPACING
    local function refine(surface_x, fail_x, fail_kind, fail_height)
        while math.abs(fail_x - surface_x) > constants.MANTLE_NARROW_DEPTH_PRECISION do
            local middle = (surface_x + fail_x) / 2
            local kind, height = supportSample(query, scan, middle, y)
            if kind == nil then return nil end
            if kind == "surface" then surface_x = middle else fail_x, fail_kind, fail_height = middle, kind, height end
        end
        return surface_x, fail_kind, fail_height, fail_x
    end
    local first = math.max(spacing / 2, spacing * math.ceil((from - spacing / 2) / spacing) + spacing / 2)
    local runs = {}
    local current, previous_fail, from_kind, from_height, finished
    if from > 0 then
        from_kind, from_height = supportSample(query, scan, from, y)
        if from_kind == nil then return nil end
    end
    local x = first
    while x <= to + 1e-9 do
        local kind, height = supportSample(query, scan, x, y)
        if kind == nil then return nil end
        if kind == "surface" then
            if current == nil then
                local start
                if previous_fail then
                    start = refine(x, previous_fail.x, previous_fail.kind, previous_fail.height)
                elseif from <= 0 then
                    start = 0
                elseif from_kind == "surface" then
                    start = from
                else
                    start = refine(x, from, from_kind, from_height)
                end
                if start == nil then return nil end
                current = { start = start, lastSurface = x }
            else
                current.lastSurface = x
            end
        else
            if current then
                local finish, fail_kind, fail_height, fail_x = refine(current.lastSurface, x, kind, height)
                if finish == nil then return nil end
                current.finish, current.failure = finish, { kind = fail_kind, height = fail_height, at = fail_x }
                runs[#runs + 1] = current
                current = nil
                if mode == "edge" then
                    finished = runs[1]
                    break
                end
            elseif mode == "edge" then
                return { start = 0, finish = 0, length = 0, none = true,
                    failure = { kind = kind, height = height, at = x } }
            end
            previous_fail = { x = x, kind = kind, height = height }
        end
        x = x + spacing
    end
    if current then
        -- The interval ended inside a run.
        local kind, height = supportSample(query, scan, to, y)
        if kind == nil then return nil end
        if kind == "surface" then
            current.finish, current.failure = to, { kind = "interval_end", at = to }
        else
            local finish, fail_kind, fail_height, fail_x = refine(current.lastSurface, to, kind, height)
            if finish == nil then return nil end
            current.finish, current.failure = finish, { kind = fail_kind, height = fail_height, at = fail_x }
        end
        runs[#runs + 1] = current
    end
    if finished == nil then
        if mode == "edge" then
            finished = runs[1]
            if finished == nil or finished.start > 0 then
                return { start = 0, finish = 0, length = 0, none = true, failure = { kind = "drop", at = first } }
            end
        else
            for _, run in ipairs(runs) do
                run.length = run.finish - run.start
                if finished == nil or run.length > finished.length then finished = run end
            end
        end
    end
    if finished == nil then
        return { start = from, finish = from, length = 0, none = true, failure = { kind = "none" } }
    end
    finished.length = finished.finish - finished.start
    return finished
end

-- 5.4: thin horizontal rays along u from just past the edge, at the rear
-- heights above the edge's top, on the centre line and the body's half width
-- either side, out to the envelope at the farthest position. Returns the
-- nearest hit's distance past the edge (nil: no wall found within the scan),
-- or false when a query had no answer.
local function rearWall(query, scan, body)
    local nearest
    local far = body.push + body.reach + constants.BODY_CLEARANCE_SKIN
    local u = scan.direction
    for _, height in ipairs(constants.MANTLE_NARROW_REAR_HEIGHTS) do
        for _, y in ipairs({ -body.lateral, 0, body.lateral }) do
            local near_point, far_point = landingPoint(scan, constants.MANTLE_NARROW_REAR_START, y),
                landingPoint(scan, far, y)
            local z = scan.edge.z + height
            local ray = query({ x = near_point.x, y = near_point.y, z = z },
                { x = far_point.x, y = far_point.y, z = z }, 0)
            if ray == nil or (ray.hit == true and ray.hitPos == nil) then return false end
            if ray.hit == true then
                local past = (ray.hitPos.x - scan.edge.x) * u.x + (ray.hitPos.y - scan.edge.y) * u.y
                nearest = math.min(nearest or math.huge, past)
            end
        end
    end
    return nearest
end

-- The edge's own line (edge-direction proposal revision 2, 4.1), measured
-- where the side rays and the arrival's side samples go: on lines along the
-- probe's direction at the body's half width either side, the boundary
-- between what lies outside the ledge and its surface. Returns { direction
-- (the line's normal, toward the ledge), middle (on the edge's plane) },
-- false and why when a side could not be measured, or nil when a query had
-- no answer.
local function measureEdge(query, probe, lateral)
    local reach = lateral * math.tan(constants.MANTLE_NARROW_EDGE_ANGLE) + constants.MANTLE_NARROW_EDGE_MARGIN
    local points = {}
    for index, y in ipairs({ -lateral, lateral }) do
        local outside_kind = supportSample(query, probe, -reach, y)
        if outside_kind == nil then return nil end
        if outside_kind == "surface" then return false, "surface beyond the reach" end
        local inside_kind = supportSample(query, probe, reach, y)
        if inside_kind == nil then return nil end
        if inside_kind ~= "surface" then return false, "no surface within the reach" end
        local outside, inside = -reach, reach
        while inside - outside > constants.MANTLE_NARROW_EDGE_PRECISION do
            local middle = (outside + inside) / 2
            local kind = supportSample(query, probe, middle, y)
            if kind == nil then return nil end
            if kind == "surface" then inside = middle else outside = middle end
        end
        points[index] = landingPoint(probe, (outside + inside) / 2, y)
    end
    local tangent_x, tangent_y = points[2].x - points[1].x, points[2].y - points[1].y
    local length = math.sqrt(tangent_x * tangent_x + tangent_y * tangent_y)
    local direction = { x = tangent_y / length, y = -tangent_x / length, z = 0 }
    if direction.x * probe.direction.x + direction.y * probe.direction.y < 0 then
        direction.x, direction.y = -direction.x, -direction.y
    end
    local middle = { x = (points[1].x + points[2].x) / 2, y = (points[1].y + points[2].y) / 2 }
    middle.z = planeHeight(probe.edge, probe.normal, middle)
    return { direction = direction, middle = middle }
end

-- The measured line's point square from the feet (E1): a search along the
-- line's normal from the same feet meets the edge there, and the crossing to
-- it is parallel to that normal. Returns the point, on the edge's plane, and
-- its distance along the edge from the line's measured middle.
local function anchorOnLine(line, feet, plane_edge, plane_normal)
    local u = line.direction
    local outward = (feet.x - line.middle.x) * u.x + (feet.y - line.middle.y) * u.y
    local anchor = { x = feet.x - u.x * outward, y = feet.y - u.y * outward }
    anchor.z = planeHeight(plane_edge, plane_normal, anchor)
    return anchor, (anchor.x - line.middle.x) * -u.y + (anchor.y - line.middle.y) * u.x
end

-- The sampled arrival preflight's poses (4.2): the target, then the arrival
-- radius's extremes along u and across it. Sampled poses, not every pose
-- within the radius.
local function arrivalPoses()
    local radius = constants.MANTLE_ARRIVAL_HORIZONTAL
    return { { 0, 0 }, { -radius, 0 }, { radius, 0 }, { 0, -radius }, { 0, radius } }
end

-- 5.6: the footing of a body centred x past the edge on the strip [0, depth].
local function footing(x, depth, support)
    return math.min(x + support, depth) - math.max(x - support, 0)
end

-- The narrow crossing's travel along u from the rise's top to the finish, and
-- whether it goes forward (the per-shape proposal, R2.3): the volume trimmed
-- at its back and the rear slab at the target cover every pose only when the
-- target is the farthest along u. A crossing of zero is forward: the slab
-- then covers the rise's top.
function search.crossingTravel(from, to, direction)
    local travel = (to.x - from.x) * direction.x + (to.y - from.y) * direction.y
    return travel, travel >= 0
end

-- One narrow candidate's plan. Returns the plan and its record, or nil and
-- the record: outcome "accepted", "refused", "unknown" (a query had no
-- answer) or "not run" (the flatness gate), the binding bound, and what was
-- measured, for the start line and the refusal lines.
local function planNarrow(query, input, entry, body)
    local candidate, direction = entry.candidate, entry.direction
    local edge, normal, feet = candidate.edge, candidate.normal, input.feetPosition
    local minimum = input.tuning.minimumFooting
    local queries, stage_start = 0, 0
    local function counted(from, to, radius)
        queries = queries + 1
        return query(from, to, radius)
    end
    local record = { edge = copy(edge), source = entry.source, offset = candidate.offset, top = edge.z - feet.z,
        minimumFooting = minimum, stages = {} }
    local function stage(name, count)
        record.stages[#record.stages + 1] = string.format("%s %d", name, count or queries - stage_start)
        stage_start = queries
    end
    local function ended(outcome, bound, detail)
        record.outcome, record.bound, record.detail, record.queries = outcome, bound, detail, queries
        return nil, record
    end
    if normal.z < constants.MANTLE_NARROW_FLAT_NORMAL_Z then
        return ended("not run", "flatness", { normalZ = normal.z })
    end
    -- D6 (the per-shape proposal, R2.2): the body's own height when it is
    -- above the profile's (a scaled body outdoors, where the profile ignores
    -- the scale; a lower "Height"; "settings_only"), for the crossing's volume
    -- and slab and the tops of the edge and support scans, so that anything
    -- past the edge below the body's top is an obstruction, not a surface.
    local height = math.max(input.profile.height, body.height + constants.BODY_CLEARANCE_SKIN)
    local crossing_profile = { height = height, base = input.profile.base }
    record.height = height
    -- The edge's own line replaces the search direction's assumed one: the
    -- scan, the route and the plan use its normal and its point square from
    -- the feet. Unmeasured, the search's frame is kept.
    local probe = { edge = copy(edge), normal = copy(normal), direction = copy(direction),
        landingStep = input.tuning.landingStep, top = constants.MANTLE_CROSS_CLEARANCE + height }
    local line, unmeasured = measureEdge(counted, probe, body.lateral)
    if line == nil then
        stage("edge")
        return ended("unknown", "edge")
    end
    if line then
        local anchor, along = anchorOnLine(line, feet, probe.edge, probe.normal)
        if math.abs(along) > constants.MANTLE_NARROW_EDGE_REMEASURE then
            -- Measured again where the landing goes: a fitted line is not
            -- assumed to continue.
            local again, why = measureEdge(counted, { edge = anchor, normal = copy(normal),
                direction = copy(line.direction), landingStep = probe.landingStep, top = probe.top }, body.lateral)
            if again == nil then
                stage("edge")
                return ended("unknown", "edge")
            end
            if not again then
                stage("edge")
                return ended("refused", "edge_at_landing", { why = why, shift = along })
            end
            line = again
            anchor = anchorOnLine(line, feet, probe.edge, probe.normal)
            record.edgeShift = along
        end
        local searched = entry.direction
        record.edgeAngle = math.deg(math.acos(math.max(-1, math.min(1,
            line.direction.x * searched.x + line.direction.y * searched.y))))
        direction, edge = line.direction, anchor
        record.edge = copy(edge)
        candidate = { offset = candidate.offset, top = candidate.top, edge = edge, normal = normal,
            reach = mantle.handReach(feet, edge),
            gap = mantle.ropeDistance(input.points, input.ropeLow, input.ropeHigh, edge) }
    else
        record.edgeUnmeasured = unmeasured
    end
    stage("edge")
    body = narrowReaches(body, direction)
    local scan = { edge = copy(edge), normal = copy(normal), direction = copy(direction),
        landingStep = input.tuning.landingStep, top = constants.MANTLE_CROSS_CLEARANCE + height,
        support = body.support, lateral = body.lateral,
        limit = body.push + body.support + constants.MANTLE_ARRIVAL_HORIZONTAL }
    local wall = rearWall(counted, scan, body)
    stage("rear")
    if wall == false then return ended("unknown", "rear") end
    record.wall, record.wallSource = wall, wall and "rear rays" or nil
    local run = supportScan(counted, scan, 0, 0, scan.limit, "edge")
    stage("depth")
    if run == nil then return ended("unknown", "depth") end
    local failure = run.failure
    if run.none then
        return ended("refused", failure.kind == "obstruction" and "obstruction_at_edge" or "no_surface",
            { kind = failure.kind, height = failure.height, at = failure.at })
    end
    local depth = run.finish
    record.depth, record.depthEnd = depth, failure
    if failure.kind == "obstruction" and (wall == nil or depth < wall) then
        wall = depth
        record.wall, record.wallSource = wall, "depth scan"
    end
    if depth < minimum then return ended("refused", "depth") end
    if 2 * body.support < minimum then return ended("refused", "body", { bodyDepth = 2 * body.support }) end
    local radius = constants.MANTLE_ARRIVAL_HORIZONTAL
    -- The minimum footing 6 short of the centre keeps the body standing,
    -- whichever side of the edge the centre is (D3, the per-shape proposal,
    -- 4.3; GLOBAL bounds it at MANTLE_NARROW_MAX_OUTSIDE).
    local lower = minimum - body.support + radius
    local upper = math.min(body.push, depth + body.support - minimum - radius)
    record.lower, record.upper = lower, upper
    if lower > upper then return ended("refused", "interval") end
    -- On a contiguous strip the footing is symmetric about its middle and
    -- falls away from it, so depth / 2 best keeps both arrival extremes.
    local position = math.max(lower, math.min(depth / 2, upper))
    record.rule = position == depth / 2 and "half depth" or position == lower and "lower bound" or "upper bound"
    if wall then
        record.wallBound = wall - body.reach - constants.BODY_CLEARANCE_SKIN - constants.MANTLE_NARROW_WALL_MARGIN
        if record.wallBound < position then
            position = record.wallBound
            record.rule = "held back by the wall"
        end
        if position < lower then
            record.position = position
            return ended("refused", "wall")
        end
    end
    record.position = position
    record.footingShort = footing(position - radius, depth, body.support)
    record.footingLong = footing(position + radius, depth, body.support)
    if record.footingShort < minimum or record.footingLong < minimum then return ended("refused", "footing") end
    -- 5.8: the edge's ends beside the body.
    local middle = (math.max(position - body.support, 0) + math.min(position + body.support, depth)) / 2
    for _, y in ipairs({ -body.lateral, body.lateral }) do
        local kind, height = supportSample(counted, scan, middle, y)
        if kind ~= "surface" then
            stage("side")
            if kind == nil then return ended("unknown", "side") end
            return ended("refused", "side", { at = middle, y = y, kind = kind, height = height })
        end
    end
    stage("side")
    -- The crossing: 24 above the edge, plus what the plane rises across the
    -- checked half-width, as a stand's (5.7 of the mantle design).
    local gradient = math.sqrt(normal.x * normal.x + normal.y * normal.y) / normal.z
    local rise = math.min(input.tuning.slopeRise, input.profile.halfWidth * gradient)
    local z = math.max(edge.z + constants.MANTLE_CROSS_CLEARANCE + rise, feet.z)
    if z - edge.z > input.tuning.crossingLimit then
        return ended("refused", "too_high", { value = z - edge.z, limit = input.tuning.crossingLimit })
    end
    local spot = landingPoint(scan, position, 0)
    local finish = { x = spot.x, y = spot.y, z = z }
    local envelope = { reach = body.reach, side = body.side, trim = constants.MANTLE_NARROW_TRIM,
        lateralSpacing = constants.MANTLE_NARROW_SLAB_LATERAL_SPACING,
        verticalSpacing = constants.MANTLE_NARROW_SLAB_VERTICAL_SPACING }
    local crossing_queries
    local function crossing(route_query, from, to)
        local travel, forward = search.crossingTravel(from, to, direction)
        if not forward then
            crossing_queries = 0
            return false, { status = "blocked", probe = "reverse", forward = travel }
        end
        local before = queries
        local clear, blocker = ClimbClearance.landingCrossingClear(route_query, from, to, direction, envelope,
            crossing_profile)
        crossing_queries = queries - before
        return clear, blocker
    end
    local start, rise_top, refusal, detail = planRoute(counted, input, candidate, direction, z, finish, crossing)
    stage("rise", queries - stage_start - (crossing_queries or 0))
    if crossing_queries then record.stages[#record.stages + 1] = string.format("crossing %d", crossing_queries) end
    if rise_top == nil then
        detail = detail or {}
        detail.finish = "stand"
        return ended(refusal == "query_unknown" and "unknown" or "refused", refusal, detail)
    end
    local plan = { situation = input.situation, source = entry.source, direction = copy(direction),
        feetPosition = copy(feet), edgePosition = copy(edge), normal = copy(normal), reach = candidate.reach,
        gap = candidate.gap, plannedSpeed = input.plannedSpeed, finish = "stand",
        standDrop = constants.MANTLE_COMPLETION_DROP + rise, outwardPosition = start, risePosition = rise_top,
        finishPosition = finish, hangTime = 0, finishSpeed = input.plannedSpeed, finishDistance = 0 }
    local ok, reason = mantle.checkPlan(plan, { points = input.points, gripArclength = input.gripArclength,
        ropeGap = input.ropeGap, reach = input.reach, climbSpeed = input.climbSpeed,
        crossingLimit = input.tuning.crossingLimit })
    if not ok then return ended("refused", "plan_check", { check = reason }) end
    plan.routeLength = mantle.routeLength(plan)
    plan.plannedDuration, plan.playerLimit, plan.globalExpiry = mantle.durations(plan.routeLength, plan)
    if wall then
        record.envelope = wall - (position + body.reach)
        record.envelopeWithSkin = record.envelope - constants.BODY_CLEARANCE_SKIN
    end
    plan.narrow = { shape = body.shape, support = body.support, reach = body.reach, side = body.side,
        height = height, depth = depth, depthEnd = failure, wall = wall, wallSource = record.wallSource,
        position = position, lower = lower, upper = upper, rule = record.rule,
        footingShort = record.footingShort, footingLong = record.footingLong, minimumFooting = minimum,
        envelope = record.envelope, envelopeWithSkin = record.envelopeWithSkin, stages = record.stages, scan = scan,
        edgeAngle = record.edgeAngle, edgeShift = record.edgeShift, edgeUnmeasured = record.edgeUnmeasured }
    -- The sampled arrival preflight (4.2): the arrival's own predicate on the
    -- scene as planned, at the target and the radius's extremes.
    for _, pose in ipairs(arrivalPoses()) do
        local along, across = pose[1], pose[2]
        local report = {}
        local supported = search.narrowArrival(counted, plan, {
            x = finish.x + direction.x * along - direction.y * across,
            y = finish.y + direction.y * along + direction.x * across, z = finish.z }, report)
        if supported ~= true then
            stage("arrival")
            return ended(supported == nil and "unknown" or "refused", "arrival",
                { along = along, across = across, report = report })
        end
    end
    stage("arrival")
    record.outcome, record.queries = "accepted", queries
    plan.narrow.queries = queries
    return plan, record
end

-- 5.1: the narrow pass over this search's refused stands, in order, on the
-- same budget; the first unknown answer ends it. Returns the plan, or nil and
-- "query_unknown", or nil.
local function narrowPass(query, input, diagnostics)
    if #diagnostics.narrowCandidates == 0 then return nil end
    local body, why = narrowBody(input.profile)
    if body == nil then
        diagnostics.narrowSkipped = why
        return nil
    end
    for _, entry in ipairs(diagnostics.narrowCandidates) do
        local plan, record = planNarrow(query, input, entry, body)
        diagnostics.narrow[#diagnostics.narrow + 1] = record
        if plan then
            -- The refusal memory skips edges near a refused one; this edge
            -- now has a plan, which the offer's re-check must find again.
            local kept = {}
            for _, refused in ipairs(diagnostics.refusals) do
                local dx, dy, dz = refused.edge.x - plan.edgePosition.x, refused.edge.y - plan.edgePosition.y,
                    refused.edge.z - plan.edgePosition.z
                if math.sqrt(dx * dx + dy * dy + dz * dz) > constants.MANTLE_REFUSAL_RADIUS then
                    kept[#kept + 1] = refused
                end
            end
            diagnostics.refusals = kept
            return plan
        end
        if record.outcome == "unknown" then return nil, "query_unknown" end
    end
    return nil
end

local function newDiagnostics()
    return { rays = 0, continuations = 0, unknownColumns = 0, unknownSamples = {}, tops = 0,
        estimated = 0, refined = 0, candidates = 0, refusals = {}, boundRefusals = {}, profiles = {},
        directions = {}, narrowCandidates = {}, narrow = {} }
end

-- Plans along one direction. Returns the plan, or nil and a refusal.
local function planDirection(query, input, direction, source, diagnostics)
    diagnostics.directions[#diagnostics.directions + 1] = source
    local candidates, refusal = findEdges(query, input, direction, diagnostics, source)
    if candidates == nil then return nil, refusal end
    local kept = {}
    local function refuse(candidate, reason, detail)
        diagnostics.refusals[#diagnostics.refusals + 1] = { edge = copy(candidate.edge), reason = reason,
            detail = detail, source = source, offset = candidate.offset,
            top = candidate.edge.z - input.feetPosition.z, reach = candidate.reach, gap = candidate.gap }
        refusal = refusal or reason
    end
    for _, candidate in ipairs(candidates) do
        local top = candidate.edge.z - input.feetPosition.z
        local under_body = top < 0 and candidate.offset < input.profile.halfWidth
        if candidate.reach > input.reach + 1e-6 then
            refuse(candidate, "too_far", { limit = input.reach })
        elseif candidate.gap == nil or candidate.gap > input.ropeGap then
            refuse(candidate, "gap", { limit = input.ropeGap })
        elseif top >= constants.MANTLE_EDGE_MIN_HEIGHT and not under_body then
            kept[#kept + 1] = candidate
        end
    end
    table.sort(kept, function(a, b) return a.reach < b.reach end)
    diagnostics.candidates = diagnostics.candidates + #kept
    for _, candidate in ipairs(kept) do
        local skipped = input.skipEdge and input.skipEdge(candidate.edge)
        if skipped then
            refusal = refusal or "refused_recently"
            if skipped == "held" then
                diagnostics.held = (diagnostics.held or 0) + 1
            else
                diagnostics.skipped = (diagnostics.skipped or 0) + 1
            end
        else
            local plan, plan_refusal, detail = planCandidate(query, input, candidate, direction, source)
            if plan then return plan end
            if plan_refusal == "query_unknown" then
                diagnostics.unknownDetail = detail
                return nil, plan_refusal
            end
            refuse(candidate, plan_refusal, detail)
            -- A refused stand landing or stand crossing: a candidate for the
            -- narrow-ledge pass, in this order (proposal 5.1).
            if plan_refusal == "too_narrow" or plan_refusal == "no_landing"
                or (plan_refusal == "crossing" and detail and detail.finish == "stand")
            then
                diagnostics.narrowCandidates[#diagnostics.narrowCandidates + 1] = { candidate = candidate,
                    direction = direction, source = source }
            end
        end
    end
    if refusal == nil then
        refusal = #diagnostics.unknownSamples > 0 and "unknown_sample"
            or diagnostics.boundRefusal
            or diagnostics.tops == 0 and "no_top" or "no_edge"
        diagnostics.directionRefusals = diagnostics.directionRefusals or {}
        diagnostics.directionRefusals[#diagnostics.directionRefusals + 1] = { source = source, reason = refusal,
            tops = diagnostics.tops, estimated = diagnostics.estimated }
    end
    return nil, refusal
end

local function sameDirection(left, right)
    return left.x * right.x + left.y * right.y >= math.cos(math.rad(5))
end

-- The search for one situation. input:
--   cast: the controller's query adapter (nil result: no answer);
--   situation: "A" or "B"; directions: { {source=, direction=} } in order;
--   feetPosition, profile (the attachment's clearance profile), points and
--   gripArclength (the rope sample and the grip on it), ropeGap and
--   climbSpeed (the attachment's limits), plannedSpeed;
--   skipEdge(point): true for an edge refused recently;
--   tuning (optional): landingStep, slopeRise, landingRange, crossingLimit
--   and minimumFooting from the menu, each defaulting to its constant.
-- Returns the plan, or nil, the refusal and diagnostics. Diagnostics name
-- every refused edge (for the refusal memory) and whether every refusal was
-- too_steep (decision 7). A narrow-ledge plan (tracker B18) carries narrow.
function search.find(input)
    assert(type(input.reach) == "number" and input.reach >= constants.MANTLE_REACH_MINIMUM
        and input.reach <= constants.MANTLE_REACH_MAXIMUM, "the mantle search needs the attachment's reach")
    local tuning = input.tuning or {}
    input.tuning = {
        landingStep = tuning.landingStep or constants.MANTLE_LANDING_STEP,
        slopeRise = tuning.slopeRise or constants.MANTLE_SLOPE_RISE_LIMIT,
        landingRange = tuning.landingRange or constants.MANTLE_LANDING_RANGE,
        crossingLimit = tuning.crossingLimit or constants.MANTLE_CROSSING_LIMIT,
        minimumFooting = tuning.minimumFooting or constants.MANTLE_NARROW_MIN_FOOTING,
    }
    local diagnostics = newDiagnostics()
    if not (input.plannedSpeed and input.plannedSpeed >= constants.MANTLE_MIN_SPEED) then
        return nil, "too_slow", diagnostics
    end
    local total = mantle.ropeLength(input.points)
    if total == nil then return nil, "query_unknown", diagnostics end
    input.ropeLow, input.ropeHigh = mantle.localInterval(total, input.gripArclength)
    local query, budget = search.budgetedQuery(input.cast, constants.MANTLE_QUERY_BUDGET)
    local first_refusal
    local tried = {}
    for _, entry in ipairs(input.directions) do
        local duplicate = false
        for _, previous in ipairs(tried) do
            if sameDirection(previous, entry.direction) then duplicate = true end
        end
        if not duplicate then
            tried[#tried + 1] = entry.direction
            local plan, refusal = planDirection(query, input, entry.direction, entry.source, diagnostics)
            diagnostics.queries = budget.queries
            if plan then return plan, nil, diagnostics end
            if refusal == "query_unknown" then
                diagnostics.budgetExhausted = budget.exhausted
                return nil, budget.exhausted and "query_budget" or "query_unknown", diagnostics
            end
            first_refusal = first_refusal or refusal
        end
    end
    local narrow_plan, narrow_refusal = narrowPass(query, input, diagnostics)
    if #diagnostics.narrow > 0 then diagnostics.queries = budget.queries end
    if narrow_plan then return narrow_plan, nil, diagnostics end
    if narrow_refusal == "query_unknown" then
        diagnostics.budgetExhausted = budget.exhausted
        return nil, budget.exhausted and "query_budget" or "query_unknown", diagnostics
    end
    local steep = #diagnostics.refusals > 0
    for _, refused in ipairs(diagnostics.refusals) do
        if refused.reason ~= "too_steep" then steep = false end
    end
    diagnostics.allTooSteep = steep
    return nil, first_refusal or "no_top", diagnostics
end

local function number(value)
    return type(value) == "number" and string.format("%.1f", value) or "-"
end

local function pointText(value)
    return value and string.format("(%.1f, %.1f, %.1f)", value.x, value.y, value.z) or "-"
end

-- The query that met the blocker: a sphere's radius, or a thin ray.
local function queryText(detail)
    if detail.radius == 0 then return "a thin ray" end
    return "sphere " .. number(detail.radius)
end

-- Whether the hold after a blocked rise (the rise headroom proposal, R5.2),
-- anchored at anchor, is released with the feet at position: only a read
-- position MANTLE_BLOCKED_HOLD_DISTANCE or more away releases it.
function search.holdReleased(anchor, position)
    if anchor == nil or position == nil then return false end
    local dx, dy, dz = position.x - anchor.x, position.y - anchor.y, position.z - anchor.z
    return math.sqrt(dx * dx + dy * dy + dz * dz) >= constants.MANTLE_BLOCKED_HOLD_DISTANCE
end

-- The rise's outline for a profile facing direction (default world x):
-- along, side and height, or circle and height (tests and the log).
function search.riseOutline(profile, direction)
    return riseOutline(profile, direction or { x = 1, y = 0, z = 0 })
end

-- The narrow pass's body for a profile with the edge's normal direction: its
-- sizes and reaches, or nil and why the pass does not run (tests).
function search.narrowBody(profile, direction)
    local body, why = narrowBody(profile)
    if body == nil then return nil, why end
    return narrowReaches(body, direction)
end

-- The body the rise's headroom checks, as a log line's text: the bounds read
-- at the grab, the scale and the branch assumed (4.2), and the outline.
function search.describeBody(profile)
    local extents = profile.bodyHalfExtents
    local branch = extents == nil and "bounds missing (OpenMW's defaults)"
        or profile.boundsScaled and "bounds read indoors (already scaled)"
        or "bounds read outdoors (unscaled)"
    local outline = riseOutline(profile, { x = 1, y = 0, z = 0 })
    local shape
    if outline.circle then
        shape = string.format("radius %.1f", outline.circle)
    else
        shape = string.format("%.1f across x %.1f along%s", outline.side, outline.along,
            profile.shapeType == "Aabb" and " on the world's axes" or "")
    end
    local extent = headroomExtent(outline)
    local checked = extent.circle and string.format("radius %.1f", extent.circle)
        or string.format("%.1f across x %.1f along", extent.side, extent.along)
    return string.format("%s, half extents %s, scale %.2f, %s; outline %s, %.1f tall; checked to %s",
        tostring(profile.shapeType or "shape missing (a rotating box)"),
        extents and string.format("%.1f x %.1f x %.1f", extents.x, extents.y, extents.z) or "-",
        profile.actorScale or 1, branch, shape, outline.height, checked)
end

-- One refused edge as a line a person can act on (live reports and tests):
-- where the edge is from the feet, and what refused it.
function search.describeRefusal(refused)
    local where = string.format("edge %s along %s, top %s above the feet (reach %s, rope %s): %s",
        number(refused.offset), tostring(refused.source), number(refused.top), number(refused.reach),
        number(refused.gap), tostring(refused.reason))
    local detail = refused.detail
    if detail == nil then return where end
    local reason = refused.reason
    if reason == "too_narrow" then
        local allowed = detail.below == -math.huge
            and string.format("allowed down to the edge's height, up to %s", number(detail.above))
            or string.format("allowed %s to %s", number(detail.below), number(detail.above))
        local height = type(detail.hitHeight) == "number" and detail.hitHeight < 0
            and number(-detail.hitHeight) .. " below the edge" or number(detail.hitHeight) .. " above the edge"
        return where .. string.format(" (%s landing sweep %s past the edge: hit %s off the edge's plane"
            .. " (normal z %s), %s, %s; normal z %s, at least %s)", tostring(detail.sweep),
            number(detail.push), number(detail.offPlane), number(detail.edgeNormalZ), height,
            allowed, number(detail.normalZ), number(constants.MANTLE_TOP_MIN_NORMAL_Z))
    elseif reason == "no_landing" then
        if detail.missed then
            return where .. string.format(" (%s landing sweep %s past the edge hit nothing)", tostring(detail.sweep),
                number(detail.push))
        end
        return where .. string.format(" (landing %s from the edge's height, limit %s)", number(detail.farthest),
            number(detail.limit))
    elseif reason == "too_far" or reason == "gap" then
        if detail.limit then return where .. string.format(" (limit %s)", number(detail.limit)) end
        return where .. string.format(" (after an outward leg of %s, reach %s)", number(detail.outward),
            number(detail.reach))
    elseif reason == "too_high" then
        return where .. string.format(" (the crossing would be %s above the edge, limit %s)", number(detail.value),
            number(detail.limit))
    elseif reason == "outward_too_long" then
        return where .. string.format(" (the straight rise is blocked; the outward leg would be %s, limit %s)",
            number(detail.outward), number(constants.MANTLE_MAX_OUTWARD))
    elseif reason == "no_finish" or reason == "too_steep" then
        if detail.ropeBeyond == false then return where .. " (no rope past the edge)" end
        local filtered = detail.filtered
        if (detail.poses or 0) == 0 and filtered then
            local dropped = {}
            local function add(count, text)
                if count > 0 then dropped[#dropped + 1] = string.format("%d %s", count, text) end
            end
            add(filtered.noPose, "without a pose")
            add(filtered.notPast, "less than " .. number(filtered.minimumPast) .. " past the edge")
            add(filtered.belowFeet, "below the feet")
            add(filtered.tooLow, "under " .. number(constants.MANTLE_CROSS_CLEARANCE) .. " above the edge")
            add(filtered.tooHigh, "over " .. number(constants.MANTLE_SLOPE_MAX_HEIGHT) .. " above the edge")
            add(filtered.underPlane, "with a corner under the edge's plane")
            return where .. string.format(" (0 hovering poses of %d tried at arclength %s to %s, the rope reaching"
                .. " %s past the edge: %s)", filtered.tried, number(filtered.edgeArclength),
                number(filtered.lowestArclength), number(filtered.ropePast),
                #dropped > 0 and table.concat(dropped, ", ") or "none dropped")
        end
        local blocked = detail.blocked or {}
        return where .. string.format(" (%s hovering poses, %s by the body check and %s by the continuation;"
            .. " the first one's body check: %s %s at %s)", tostring(detail.poses or 0), tostring(blocked.body),
            tostring(blocked.continuation), tostring(detail.status), tostring(detail.probe),
            pointText(detail.hitPosition))
    elseif detail.leg then
        return where .. string.format(" (%s finish: the %s from %s to %s is %s by %s at %s, %s)",
            tostring(detail.finish), tostring(detail.leg), pointText(detail.from), pointText(detail.to),
            tostring(detail.status), tostring(detail.probe), pointText(detail.hitPosition), queryText(detail))
    elseif detail.check then
        return where .. string.format(" (plan check: %s)", tostring(detail.check))
    end
    return where
end

local function depthText(depth, depth_end)
    if depth == nil then return "depth -" end
    local kind = depth_end and depth_end.kind
    local why = kind == "interval_end" and "at the scan's limit: at least that"
        or kind == "obstruction" and string.format("then an obstruction %s above the plane", number(depth_end.height))
        or string.format("then %s", tostring(kind))
    return string.format("depth %s (%s)", number(depth), why)
end

-- The edge measurement's clause: the measured line's angle from the search
-- direction and, when the landing moved along it, how far (measured again
-- there); or why the search's own frame was kept.
local function edgeText(measurement)
    if measurement.edgeAngle then
        return string.format("; edge %.1f degrees off the search direction%s", measurement.edgeAngle,
            measurement.edgeShift and string.format(", landing %s along it, measured again there",
                number(measurement.edgeShift)) or "")
    end
    if measurement.edgeUnmeasured then
        return "; edge not measured (" .. measurement.edgeUnmeasured .. ")"
    end
    return ""
end

-- A support sample's kind, with its hit's height off the edge's plane when
-- it hit something.
local function sampleText(kind, height)
    if type(height) ~= "number" then return tostring(kind) end
    return string.format("%s (%s %s the plane)", tostring(kind), number(math.abs(height)),
        height < 0 and "below" or "above")
end

local function wallText(wall, source)
    if wall == nil then return "no wall found within the scan" end
    return string.format("wall %s past the edge (%s)", number(wall), tostring(source))
end

-- One narrow candidate's record (planNarrow) as a line: what bound it, with
-- its numbers, then what the scan measured and the queries by stage.
function search.describeNarrow(record)
    local detail = record.detail or {}
    local bound = record.bound
    local why
    if record.outcome == "accepted" then
        why = string.format("accepted, the body's centre %.2f past the edge", record.position)
    elseif record.outcome == "not run" then
        why = string.format("not run: the edge's plane is %.1f degrees from level (normal z %.3f, at least %.3f)",
            math.deg(math.acos(math.max(-1, math.min(1, detail.normalZ)))), detail.normalZ,
            constants.MANTLE_NARROW_FLAT_NORMAL_Z)
    elseif record.outcome == "unknown" and (bound == "edge" or bound == "rear" or bound == "depth" or bound == "side")
    then
        why = string.format("unknown: %s %s ray had no answer", bound == "edge" and "an" or "a", bound)
    elseif bound == "edge_at_landing" then
        why = string.format("refused: the edge could not be measured at the landing point, %s along the edge from"
            .. " where the search met it (%s)", number(detail.shift), tostring(detail.why))
    elseif bound == "arrival" then
        why = string.format("%s: its own arrival at %+.0f along, %+.0f across: %s", record.outcome, detail.along,
            detail.across, search.describeNarrowArrival(detail.report))
    elseif bound == "obstruction_at_edge" then
        why = string.format("refused: an obstruction %s above the plane at the first sample, %s past the edge",
            number(detail.height), number(detail.at))
    elseif bound == "no_surface" then
        why = string.format("refused: no surface past the edge (the sample %s past it: %s)", number(detail.at),
            tostring(detail.kind))
    elseif bound == "depth" then
        why = string.format("refused: the ledge is %s deep, less than the minimum footing %s", number(record.depth),
            number(record.minimumFooting))
    elseif bound == "body" then
        why = string.format("refused: the body is %s deep, less than the minimum footing %s",
            number(detail.bodyDepth), number(record.minimumFooting))
    elseif bound == "interval" then
        why = string.format("refused: no position, the least %.2f past the edge is more than the most %.2f",
            record.lower, record.upper)
    elseif bound == "wall" then
        why = string.format("refused: the wall allows the body's centre at most %.2f past the edge, less than"
            .. " the least %.2f", record.position, record.lower)
    elseif bound == "footing" then
        why = string.format("refused: footing %s at 6 short and %s at 6 long of %.2f past the edge, less than %s",
            number(record.footingShort), number(record.footingLong), record.position, number(record.minimumFooting))
    elseif bound == "side" then
        why = string.format("refused: the side sample %s along the edge, %s past it, is %s", number(detail.y),
            number(detail.at), sampleText(detail.kind, detail.height))
    elseif bound == "too_high" then
        why = string.format("refused: the crossing would be %s above the edge, limit %s", number(detail.value),
            number(detail.limit))
    elseif bound == "plan_check" then
        why = string.format("refused: plan check %s", tostring(detail.check))
    elseif detail.probe == "reverse" then
        why = string.format("refused: the crossing would go %.2f back along the edge's normal, from the rise's top at"
            .. " %s to the finish at %s; its check covers a forward crossing only", -detail.forward,
            pointText(detail.from), pointText(detail.to))
    elseif detail.leg then
        why = string.format("%s by the %s (%s): the %s from %s to %s is %s by %s at %s, %s",
            record.outcome, tostring(bound),
            detail.leg == "crossing" and "trimmed volume and rear slab"
                or detail.body and "the body's headroom" or "today's check",
            tostring(detail.leg), pointText(detail.from), pointText(detail.to), tostring(detail.status),
            tostring(detail.probe), pointText(detail.hitPosition), queryText(detail))
    else
        why = string.format("%s: %s", tostring(record.outcome), tostring(bound))
    end
    local measured = edgeText(record)
    if record.depth then
        measured = measured .. string.format("; %s, %s", depthText(record.depth, record.depthEnd),
            wallText(record.wall, record.wallSource))
    end
    return string.format("narrow ledge at edge %s along %s: %s%s; %d queries (%s)", number(record.offset),
        tostring(record.source), why, measured, record.queries or 0, table.concat(record.stages or {}, ", "))
end

-- A narrow plan's start line: the body's shape, its reaches along u and the
-- height checked; what the scan measured, where the body goes and its bounds,
-- the footing at both arrival extremes, and the margins (the rotating box's
-- yaw envelope, the other shapes' body).
function search.describeNarrowPlan(plan)
    local narrow = plan.narrow
    local margins = narrow.envelope == nil and "no wall"
        or string.format("%s %.2f from the wall, %.2f including the skin",
            narrow.shape == "RotatingBox" and "yaw envelope" or "body", narrow.envelope, narrow.envelopeWithSkin)
    return string.format("narrow ledge: %s (support %.2f, reach %.2f, side %.2f; checked %.1f tall); %s, %s; body"
        .. " centre %.2f past the edge in [%.2f, %.2f] (%s); footing %s at 6 short, %s at 6 long (minimum %s); %s%s;"
        .. " %d queries (%s)", tostring(narrow.shape), narrow.support, narrow.reach, narrow.side, narrow.height,
        depthText(narrow.depth, narrow.depthEnd), wallText(narrow.wall, narrow.wallSource), narrow.position,
        narrow.lower, narrow.upper, tostring(narrow.rule), number(narrow.footingShort), number(narrow.footingLong),
        number(narrow.minimumFooting), margins, edgeText(narrow), narrow.queries, table.concat(narrow.stages, ", "))
end

-- A whole search as lines: every refused edge, or what each direction found
-- when no edge was a candidate.
function search.describe(diagnostics)
    local lines = {}
    for _, refused in ipairs(diagnostics.refusals or {}) do
        lines[#lines + 1] = search.describeRefusal(refused)
    end
    for _, record in ipairs(diagnostics.narrow or {}) do
        lines[#lines + 1] = search.describeNarrow(record)
    end
    if diagnostics.narrowSkipped then
        lines[#lines + 1] = string.format("narrow-ledge pass not run for %d refused stands: %s",
            #diagnostics.narrowCandidates, diagnostics.narrowSkipped)
    end
    for _, bound in ipairs(diagnostics.boundRefusals or {}) do
        lines[#lines + 1] = string.format("edge %s to %s along %s, top up to %s above the feet: %s"
            .. " (estimated at least %s, limit %s)", number(bound.near), number(bound.far), tostring(bound.source),
            number(bound.top), tostring(bound.reason), number(bound.value), number(bound.limit))
    end
    for _, direction in ipairs(diagnostics.directionRefusals or {}) do
        lines[#lines + 1] = string.format("along %s: %s (%d of 11 columns found a top, %d edges estimated)",
            tostring(direction.source), tostring(direction.reason), direction.tops or 0, direction.estimated or 0)
    end
    if diagnostics.budgetExhausted then
        lines[#lines + 1] = string.format("the search used all %d of its queries", constants.MANTLE_QUERY_BUDGET)
    end
    if diagnostics.unknownDetail then
        local detail = diagnostics.unknownDetail
        if detail.offset then
            lines[#lines + 1] = string.format("a query had no answer: the %s %s along the direction",
                tostring(detail.leg), number(detail.offset))
        else
            local probe = detail.probe and string.format(" (%s after %s queries)", tostring(detail.probe),
                tostring(detail.queries)) or ""
            lines[#lines + 1] = string.format("a query had no answer: the %s from %s to %s%s",
                tostring(detail.leg), pointText(detail.from), pointText(detail.to), probe)
        end
    end
    if (diagnostics.held or 0) > 0 then
        lines[#lines + 1] = string.format("%d edges held after a blocked rise, until the feet move %d units away",
            diagnostics.held, constants.MANTLE_BLOCKED_HOLD_DISTANCE)
    end
    if (diagnostics.skipped or 0) > 0 then
        lines[#lines + 1] = string.format("%d edges skipped: refused within the last %.1f s",
            diagnostics.skipped, constants.MANTLE_REFUSAL_TIME)
    end
    -- The surface along each direction: every column's top above the feet
    -- and its normal's z ("-" no top, "?" unclassified).
    for _, profile in ipairs(diagnostics.profiles or {}) do
        local parts = {}
        for _, column in ipairs(profile.columns) do
            local value = column.unknown and "?" or column.height
                and string.format("%.0f/%.2f", column.height, column.normal and column.normal.z or 0) or "-"
            parts[#parts + 1] = string.format("%d:%s", column.offset, value)
        end
        lines[#lines + 1] = string.format("columns along %s (offset:top/normal z): %s", tostring(profile.source),
            table.concat(parts, " "))
    end
    return lines
end

-- Whether two plans name the same edge (5.1): within MANTLE_SAME_SURFACE of
-- its position and of its top.
function search.sameEdge(left, right)
    local dx = left.edgePosition.x - right.edgePosition.x
    local dy = left.edgePosition.y - right.edgePosition.y
    return math.sqrt(dx * dx + dy * dy) <= constants.MANTLE_SAME_SURFACE
        and math.abs(left.edgePosition.z - right.edgePosition.z) <= constants.MANTLE_SAME_SURFACE
end

-- 5.12: the stand finish's completion check from the actual position. Three
-- radius-8 sweeps under the footprint, from 8 above the feet to 24 below the
-- allowed drop (drop: the plan's standDrop, default 32: 56 below). true when
-- all hit walkable support and the highest is within the drop below the feet;
-- false otherwise; nil when a query had no answer.
-- report (optional, for openmw.log): filled with each sweep and the verdict.
-- When the check fails before its last sweep, the sweeps it did not reach are
-- cast afterwards for the report only; the answer is already decided.
local SUPPORT_SIDES = { { sign = 0, name = "centre" }, { sign = -1, name = "right" }, { sign = 1, name = "left" } }

function search.standSupport(cast, feet, direction, profile, drop, report)
    drop = drop or constants.MANTLE_COMPLETION_DROP
    local _, half_width = boundsOf(profile)
    local side = { x = -direction.y, y = direction.x }
    local highest = -math.huge
    local function sweep(index, after_decision)
        local sign = SUPPORT_SIDES[index].sign
        local x, y = feet.x + side.x * sign * half_width, feet.y + side.y * sign * half_width
        local from = { x = x, y = y, z = feet.z + constants.MANTLE_COMPLETION_ABOVE }
        local to = { x = x, y = y, z = feet.z - constants.MANTLE_COMPLETION_BELOW
            - (drop - constants.MANTLE_COMPLETION_DROP) }
        local ray = cast(from, to, constants.MANTLE_LANDING_RADIUS)
        if report then
            report.sweeps[index] = { side = SUPPORT_SIDES[index].name, from = from, to = to, ray = ray,
                afterDecision = after_decision }
        end
        return ray
    end
    if report then report.feet, report.drop, report.sweeps = copy(feet), drop, {} end
    local verdict, decided_at
    for index = 1, #SUPPORT_SIDES do
        local ray = sweep(index, false)
        if ray == nil or (ray.hit == true and (ray.hitPos == nil or ray.hitNormal == nil)) then
            verdict, decided_at = "unknown", index
            break
        end
        if ray.hit ~= true or not deployment.isWalkable(ray.hitNormal) then
            verdict, decided_at = "unsupported", index
            break
        end
        highest = math.max(highest, ray.hitPos.z)
    end
    if verdict == nil then verdict = feet.z - highest <= drop and "supported" or "too_far_below" end
    if report then
        report.verdict, report.decidedAt, report.highest = verdict, decided_at, highest
        if decided_at ~= nil then
            for index = decided_at + 1, #SUPPORT_SIDES do sweep(index, true) end
        end
    end
    if verdict == "unknown" then return nil end
    return verdict == "supported"
end

-- standSupport's report as lines for openmw.log: each sweep, then why the
-- check failed, with its limits.
function search.describeSupport(report)
    local lines = {}
    local walkable = deployment.MIN_WALKABLE_NORMAL_Z
    for _, entry in ipairs(report.sweeps or {}) do
        local ray, text = entry.ray, nil
        if ray == nil or (ray.hit == true and (ray.hitPos == nil or ray.hitNormal == nil)) then
            text = "no answer"
        elseif ray.hit ~= true then
            text = "no hit (no support)"
        else
            text = string.format("hit at z %.1f, %.1f below the feet, normal z %.2f%s", ray.hitPos.z,
                report.feet.z - ray.hitPos.z, ray.hitNormal.z,
                deployment.isWalkable(ray.hitNormal) and "" or " (not walkable)")
        end
        lines[#lines + 1] = string.format("completion %s sweep %s to %s: %s%s", entry.side, pointText(entry.from),
            pointText(entry.to), text, entry.afterDecision and " (cast after the check had failed)" or "")
    end
    local decided = report.decidedAt and report.sweeps[report.decidedAt]
    local why
    if report.verdict == "unknown" then
        why = string.format("the %s sweep had no answer", decided and decided.side or "-")
    elseif report.verdict == "unsupported" then
        why = string.format("the %s sweep found no walkable support (walkable: normal z over %.2f)",
            decided and decided.side or "-", walkable)
    elseif report.verdict == "too_far_below" then
        why = string.format("the highest support is %.1f below the feet, more than the %.1f allowed",
            report.feet.z - report.highest, report.drop)
    else
        why = "supported"
    end
    lines[#lines + 1] = "completion failed: " .. why
    return lines
end

-- 5.9: a narrow stand's arrival, from the actual position. The support scan
-- runs over the body's actual overlap with the ledge, at its actual offset
-- along the edge; the longest contiguous run on the surface must reach the
-- plan's minimum footing (a gap under the body splits the support), and side
-- samples at the body's half width either side, at both ends and the middle
-- of that run, must lie on the surface. Returns true, false, or nil when a
-- query had no answer. report (optional, for openmw.log): the signed errors
-- along u and along the edge, the interval, the run and the verdict.
function search.narrowArrival(cast, plan, position, report)
    local narrow = plan.narrow
    local scan = narrow.scan
    local u = scan.direction
    local dx, dy = position.x - scan.edge.x, position.y - scan.edge.y
    local x, y = dx * u.x + dy * u.y, dy * u.x - dx * u.y
    local from, to = math.max(x - scan.support, 0), math.min(x + scan.support, scan.limit)
    report = report or {}
    report.along, report.across, report.from, report.to = x - narrow.position, y, from, to
    report.minimumFooting = narrow.minimumFooting
    local function verdict(value, reason)
        report.verdict = reason
        return value
    end
    if to <= from then return verdict(false, "no_overlap") end
    local run = supportScan(cast, scan, y, from, to, "longest")
    if run == nil then return verdict(nil, "unknown") end
    report.run = { start = run.start, finish = run.finish, length = run.length }
    if run.none or run.length < narrow.minimumFooting then return verdict(false, "footing") end
    for _, sample_x in ipairs({ run.start + 1, (run.start + run.finish) / 2, run.finish - 1 }) do
        for _, side in ipairs({ -scan.lateral, scan.lateral }) do
            local kind, height = supportSample(cast, scan, sample_x, y + side)
            if kind ~= "surface" then
                report.side = { at = sample_x, y = y + side, kind = kind, height = height }
                if kind == nil then return verdict(nil, "unknown") end
                return verdict(false, "side")
            end
        end
    end
    return verdict(true, "supported")
end

-- narrowArrival's report as one line for openmw.log.
function search.describeNarrowArrival(report)
    local run = report.run
    local footing = run and string.format("footing %s (run %s to %s past the edge, of the body's %s to %s)",
        number(run.length), number(run.start), number(run.finish), number(report.from), number(report.to))
        or string.format("the body's interval %s to %s past the edge", number(report.from), number(report.to))
    local why = report.verdict
    if why == "footing" then
        why = string.format("refused: less than the minimum footing %s", number(report.minimumFooting))
    elseif why == "side" then
        why = string.format("refused: the side sample %s along the edge, %s past it, is %s", number(report.side.y),
            number(report.side.at), sampleText(report.side.kind, report.side.height))
    elseif why == "no_overlap" then
        why = "refused: the body is not over the ledge"
    elseif why == "unknown" then
        why = "unknown: a query had no answer"
    end
    return string.format("narrow arrival: %+.1f along u from the target (+ onto the ledge), %+.1f along the edge;"
        .. " %s: %s", report.along, report.across, footing, tostring(why))
end

return search
