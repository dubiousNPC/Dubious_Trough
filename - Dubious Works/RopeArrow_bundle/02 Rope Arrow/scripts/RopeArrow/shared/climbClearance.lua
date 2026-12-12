---@omw-context none
local errors = require("scripts.RopeArrow.shared.errors").new()

local constants = require("scripts.RopeArrow.shared.constants")
local discovery = require("scripts.RopeArrow.shared.discovery")
local climbing = require("scripts.RopeArrow.shared.climbing")
local clearance = {}

local BODY_SHAPES = { Aabb = true, Cylinder = true, RotatingBox = true }

-- Pathfinding bounds are not measured player physics bounds. Apply the chosen
-- native horizontal clearance reduction after resolving both sources of
-- dimensions: halfWidth is the native corridor used by corridorClear.
-- teleportClear keeps the full guard because native collision cannot stop
-- placement inside an obstacle.
-- sizes are the menu's obstacle-check values (constants.defaultClearanceSettings
-- when nil). With bodyFloor "collision_box", the actor's bounds still raise
-- them, as before the menu existed; "settings_only" uses them exactly.
-- actor (optional) holds what the grab read with the bounds: shapeType (a
-- nearby.COLLISION_SHAPE_TYPE name), actorScale and boundsScaled, kept on the
-- profile for bodyExtents. The floor sizes the body by that scale rule (tracker
-- B20, W8). With a known shape and bounds the profile carries body, for the
-- placement check (W6, W7). With clearanceMoveWidthMode "collision_shape" it is
-- then in bodyMode "collision_shape" (the owner's rule of 2026-10-11; W11,
-- W13): teleports check the body's own shape plus the skin in the pose's frame
-- (teleportClear), refined; teleportHalfWidth is the body's larger half extent
-- plus the skin, for the top landing's rise and the logs; the height is the
-- body's own plus the skin, for every check that uses it. Fixed, an unknown
-- shape, or no bounds keep the menu's width, height and precision.
function clearance.profile(half_extents, scale, sizes, actor)
    sizes = sizes or constants.defaultClearanceSettings()
    actor = actor or {}
    scale = type(scale)=="number" and scale==scale and scale>0 and scale<100 and scale or 1
    local width = sizes.clearanceMoveWidth * math.max(1,scale)
    local native = sizes.clearanceClimbWidth * math.max(1,scale)
    local height = sizes.clearanceHeight * math.max(1,scale)
    local p = discovery.copyPoint(half_extents)
    local result = {base=sizes.clearanceFootAllowance,retractMargin=sizes.clearanceRetractMargin,
        lookahead=sizes.clearanceLookahead,teleportRefine=sizes.clearanceMovePrecision=="precise",
        bodyHalfExtents=p,shapeType=actor.shapeType,actorScale=actor.actorScale,boundsScaled=actor.boundsScaled}
    if p and p.x>0 and p.y>0 and p.z>0 then
        local hx,hy,hz=clearance.bodyExtents(result)
        if sizes.clearanceBodyFloor=="collision_box" then
            local body=math.sqrt(hx*hx+hy*hy)+constants.BODY_CLEARANCE_SKIN
            width=math.max(width,body)
            native=math.max(native,body*constants.BODY_CLEARANCE_HORIZONTAL_SCALE)
            height=math.max(height,2*hz+constants.BODY_CLEARANCE_SKIN)
        end
        local shape=result.shapeType
        if BODY_SHAPES[shape] then
            if shape=="Cylinder" then hy=hx end
            result.body={shape=shape,hx=hx,hy=hy,base=sizes.clearanceFootAllowance,height=2*hz}
            if sizes.clearanceMoveWidthMode=="collision_shape" then
                result.bodyMode="collision_shape"
                width=math.max(hx,hy)+constants.BODY_CLEARANCE_SKIN
                height=2*hz+constants.BODY_CLEARANCE_SKIN
                result.teleportRefine=true
            end
        end
    end
    result.halfWidth,result.teleportHalfWidth,result.height=native,width,height
    return result
end

-- The scale rule (the per-shape proposals; OpenMW 0.51.0's
-- World::getPathfindingAgentBounds): the body's half extents x, y and z from
-- the bounds the grab read into profile. Outdoors the bounds are the
-- settings' defaults, unscaled, so the actor's scale applies; indoors they are
-- the physics actor's, already scaled (profile.boundsScaled), and stay as they
-- are. OpenMW's defaults times the scale when the bounds are missing.
-- bodyHalfExtents itself stays the bounds as read.
function clearance.bodyExtents(profile)
    local extents = profile.bodyHalfExtents
    local scale = (extents == nil or not profile.boundsScaled) and (profile.actorScale or 1) or 1
    return (extents and extents.x or constants.MANTLE_DEFAULT_HALF_EXTENT_X) * scale,
        (extents and extents.y or constants.MANTLE_DEFAULT_HALF_EXTENT_Y) * scale,
        (extents and extents.z or constants.MANTLE_DEFAULT_HALF_EXTENT_Z) * scale
end

-- Callers choose the width; refine selects octree/face refinement only. The
-- checked body spans base to height above the target's feet. width is its
-- half size along x and side_width (default width) along y; forward (default
-- world x), a horizontal unit vector, turns x onto itself and y onto its left.
local function volumeClear(cast, from, target, width, height, refine, base, side_width, forward)
    base=base or 0
    side_width=side_width or width
    local half_step=(height-base)/10
    local radius=math.sqrt(width*width/4+side_width*side_width/4+half_step*half_step)+constants.BODY_CLEARANCE_SKIN
    local rejection
    local queries=0
    local function at(p,x,y,z)
        if forward then return {x=p.x+forward.x*x-forward.y*y,y=p.y+forward.y*x+forward.x*y,z=p.z+z} end
        return {x=p.x+x,y=p.y+y,z=p.z+z}
    end
    local function clear(a,b,r,probe)
        if discovery.distance(a,b)<1e-6 then return true end
        if queries>=1024 then
            rejection={status="unknown",probe="query_budget",queries=queries}
            return false
        end
        queries=queries+1
        local ok,ray=errors:attempt("climbClearance.clear", cast,a,b,r or radius)
        local readable = ok and type(ray) == "table"
        local hit = readable and rawget(ray, "hit")
        if readable and hit==false then return true end
        rejection={status=readable and hit==true and "blocked" or "unknown",
            probe=probe,from=discovery.copyPoint(a),to=discovery.copyPoint(b),radius=r or radius}
        if rejection.status=="blocked" then
            rejection.hitPosition=discovery.copyPoint(rawget(ray,"hitPos"))
            rejection.hitNormal=discovery.copyPoint(rawget(ray,"hitNormal"))
        end
        return false
    end
    -- A hit on an enclosing sphere can be entirely outside its body cell.
    -- Subdivide only that rejected cell; all eight children must clear. Every
    -- child still encloses its full rectangular volume, including corners.
    -- Unknown queries never enter refinement or become permission to move.
    local function cellClear(x,y,z,hx,hy,hz,depth,endpoint)
        local r=math.sqrt(hx*hx+hy*hy+hz*hz)+constants.BODY_CLEARANCE_SKIN
        local a=endpoint and at(target,x,y,z+hz) or at(from,x,y,z)
        local b=endpoint and at(target,x,y,z-hz) or at(target,x,y,z)
        local clear_cell=clear(a,b,r,endpoint and "endpoint" or "travel")
        if clear_cell and endpoint then clear_cell=clear(b,a,r,"endpoint") end
        if clear_cell then return true end
        rejection.refinementDepth=depth
        if rejection.status=="unknown" or depth>=3 then return false end
        hx,hy,hz=hx/2,hy/2,hz/2
        for _,dx in ipairs({-hx,hx}) do
            for _,dy in ipairs({-hy,hy}) do
                for _,dz in ipairs({-hz,hz}) do
                    if not cellClear(x+dx,y+dy,z+dz,hx,hy,hz,depth+1,endpoint) then return false end
                end
            end
        end
        return true
    end
    -- Sweeps starting overlapped are not an overlap API. Cross the proposed
    -- body's interior in both directions as well, so a parallel vertical
    -- sweep cannot silently approve a body straddling a tall wall.
    local middle=(base+height)/2
    for _,ends in ipairs({
        {at(target,-width,0,middle),at(target,width,0,middle)},
        {at(target,0,-side_width,middle),at(target,0,side_width,middle)},
        {at(target,0,0,base),at(target,0,0,height)},
    }) do
        if not clear(ends[1],ends[2],0,"interior") or not clear(ends[2],ends[1],0,"interior") then
            return false,rejection
        end
    end
    for _,x in ipairs({-width/2,width/2}) do
        for _,y in ipairs({-side_width/2,side_width/2}) do
            -- Downward endpoint sweep catches lower-body slope penetration
            -- even when the proposed movement itself is uphill/away from it.
            if not clear(at(target,x,y,height-half_step),at(target,x,y,base+half_step),nil,"endpoint") then
                if not refine or rejection.status=="unknown" then return false,rejection end
                for i=0,4 do
                    if not cellClear(x,y,base+half_step*(1+2*i),width/2,side_width/2,half_step,0,true) then
                        return false,rejection
                    end
                end
            end
            for i=0,4 do
                local z=base+half_step*(1+2*i)
                if refine then
                    if not cellClear(x,y,z,width/2,side_width/2,half_step,0,false) then return false,rejection end
                elseif not clear(at(from,x,y,z),at(target,x,y,z),nil,"travel") then return false,rejection end
            end
        end
    end
    if refine then
        -- Starting-overlapped sphere sweeps can miss a shallow corner entry.
        -- Cross both diagonals of the flat foot/head faces in both directions.
        for _,z in ipairs({base,height}) do
            for _,y in ipairs({-side_width,side_width}) do
                local a,b=at(target,-width,y,z),at(target,width,-y,z)
                if not clear(a,b,0,"face") or not clear(b,a,0,"face") then return false,rejection end
            end
        end
    end
    return true
end

local function cross(a, b)
    return { x = a.y * b.z - a.z * b.y, y = a.z * b.x - a.x * b.z, z = a.x * b.y - a.y * b.x }
end
local function dot(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
local function scaled(a, factor) return { x = a.x * factor, y = a.y * factor, z = a.z * factor } end
local function added(a, b) return { x = a.x + b.x, y = a.y + b.y, z = a.z + b.z } end

-- Evenly spaced values from low to high, at most gap apart (one value when
-- the span is shorter).
local function evenlySpaced(low, high, gap)
    if high <= low then return { (low + high) / 2 } end
    local count = math.ceil((high - low) / gap - 1e-9) + 1
    local values = {}
    for index = 0, count - 1 do values[#values + 1] = low + (high - low) * index / (count - 1) end
    return values
end

-- The interval of t for which point + t direction lies inside the body inset
-- by PLACEMENT_INSET (relative to the feet), or nil. A box has hy along
-- forward and hx across it.
local function insetChord(body, forward, point, direction)
    local inset = constants.PLACEMENT_INSET
    local low, high = -math.huge, math.huge
    local function slab(origin, step, minimum, maximum)
        if math.abs(step) < 1e-12 then
            if origin < minimum or origin > maximum then low, high = 1, 0 end
            return
        end
        local first, second = (minimum - origin) / step, (maximum - origin) / step
        if first > second then first, second = second, first end
        low, high = math.max(low, first), math.min(high, second)
    end
    slab(point.z, direction.z, body.base + inset, body.height - inset)
    if body.shape == "Cylinder" then
        local radius = body.hx - inset
        local a = direction.x * direction.x + direction.y * direction.y
        local b = 2 * (point.x * direction.x + point.y * direction.y)
        local c = point.x * point.x + point.y * point.y - radius * radius
        if a < 1e-12 then
            if c > 0 then return nil end
        else
            local discriminant = b * b - 4 * a * c
            if discriminant < 0 then return nil end
            local root = math.sqrt(discriminant)
            low, high = math.max(low, (-b - root) / (2 * a)), math.min(high, (-b + root) / (2 * a))
        end
    else
        slab(point.x * forward.x + point.y * forward.y, direction.x * forward.x + direction.y * forward.y,
            -(body.hy - inset), body.hy - inset)
        slab(-point.x * forward.y + point.y * forward.x, -direction.x * forward.y + direction.y * forward.x,
            -(body.hx - inset), body.hx - inset)
    end
    if low > high then return nil end
    return low, high
end

-- The placement rays' starts, relative to the feet: lines parallel to the
-- move on a lattice at most PLACEMENT_RAY_SPACING apart, over the body's
-- outline seen along the move (its corners; a cylinder's rims sampled every
-- 1/128 of a turn), each at the leading end of its segment in the inset body.
local function placementLeads(body, forward, move)
    local direction = scaled(move, 1 / math.sqrt(dot(move, move)))
    -- Two axes across the move: the first horizontal unless the move is
    -- vertical.
    local first_axis = math.abs(direction.z) > 0.999 and { x = 1, y = 0, z = 0 }
        or cross(direction, { x = 0, y = 0, z = 1 })
    first_axis = scaled(first_axis, 1 / math.sqrt(dot(first_axis, first_axis)))
    local second_axis = cross(direction, first_axis)
    local middle = { x = 0, y = 0, z = (body.base + body.height) / 2 }
    local outline = {}
    if body.shape == "Cylinder" then
        for step = 0, 127 do
            local angle = 2 * math.pi * step / 128
            for _, z in ipairs({ body.base, body.height }) do
                outline[#outline + 1] = { x = body.hx * math.cos(angle), y = body.hx * math.sin(angle), z = z }
            end
        end
    else
        for _, along in ipairs({ -1, 1 }) do
            for _, side in ipairs({ -1, 1 }) do
                for _, z in ipairs({ body.base, body.height }) do
                    outline[#outline + 1] = { x = along * body.hy * forward.x - side * body.hx * forward.y,
                        y = along * body.hy * forward.y + side * body.hx * forward.x, z = z }
                end
            end
        end
    end
    local first_low, first_high, second_low, second_high = math.huge, -math.huge, math.huge, -math.huge
    for _, corner in ipairs(outline) do
        local relative = { x = corner.x - middle.x, y = corner.y - middle.y, z = corner.z - middle.z }
        local first, second = dot(relative, first_axis), dot(relative, second_axis)
        first_low, first_high = math.min(first_low, first), math.max(first_high, first)
        second_low, second_high = math.min(second_low, second), math.max(second_high, second)
    end
    local inset, spacing = constants.PLACEMENT_INSET, constants.PLACEMENT_RAY_SPACING
    local leads = {}
    for _, first in ipairs(evenlySpaced(first_low + inset, first_high - inset, spacing)) do
        for _, second in ipairs(evenlySpaced(second_low + inset, second_high - inset, spacing)) do
            local point = added(middle, added(scaled(first_axis, first), scaled(second_axis, second)))
            local _, high = insetChord(body, forward, point, direction)
            if high then leads[#leads + 1] = added(point, scaled(direction, high)) end
        end
    end
    return leads
end

-- The placement check of a teleport (tracker B20; the clearance-widths
-- proposal, R2.2 and R3.2): a thin ray along each lattice line from the
-- leading end of its segment in the inset start body to the same point at
-- the target. If the body overlaps nothing where it stands, a blocker inside
-- the inset target body and outside the start body lies on those lines' new
-- part, so the rays find one whose part there, projected across the move,
-- contains a lattice point (any 8 by 8 rectangle aligned with the lattice, any
-- disc of radius 5.66). Outside that: blockers thinner than the spacing
-- between the lines or reaching under the inset into the body, a body already
-- overlapping where it stands (nothing maintains that premise: W9), and the
-- space a later turn needs (W10). Every ray lies in the body's swept region.
-- body: profile.body (shape, hx, hy, base and height above the feet; the
-- rotating box has hy along its facing, the axis-aligned box hx along x and hy
-- along y, the cylinder the radius hx). facing: the rotating box's horizontal
-- direction where the check runs. Returns true, or false and the blocker
-- (status "unknown" for an unanswered or malformed ray, a spent cap of budget
-- rays, PLACEMENT_QUERY_BUDGET by default, or a rotating box without a
-- facing), with the rays it cast and check "placement", which names this
-- check in the logs. A zero move casts none.
function clearance.placementClear(cast, from, target, body, facing, budget)
    budget = budget or constants.PLACEMENT_QUERY_BUDGET
    local move = { x = target.x - from.x, y = target.y - from.y, z = target.z - from.z }
    if dot(move, move) < 1e-12 then return true end
    local forward = { x = 0, y = 1 }
    if body.shape == "RotatingBox" then
        if facing == nil then return false, { status = "unknown", probe = "facing", check = "placement", queries = 0 } end
        forward = facing
    end
    local queries = 0
    for _, lead in ipairs(placementLeads(body, forward, move)) do
        if queries >= budget then
            return false, { status = "unknown", probe = "query_budget", check = "placement", queries = queries }
        end
        queries = queries + 1
        local a, b = added(from, lead), added(target, lead)
        local ray = cast(a, b, 0)
        local readable = type(ray) == "table"
        local hit = readable and rawget(ray, "hit")
        if not (readable and hit == false) then
            local rejection = { status = readable and hit == true and "blocked" or "unknown", probe = "leading",
                check = "placement", from = a, to = b, radius = 0, queries = queries }
            if rejection.status == "blocked" then
                rejection.hitPosition = discovery.copyPoint(rawget(ray, "hitPos"))
                rejection.hitNormal = discovery.copyPoint(rawget(ray, "hitNormal"))
            end
            return false, rejection
        end
    end
    return true
end

-- W11 (tracker B20, the owner's rule of 2026-10-11): in bodyMode
-- "collision_shape" a teleport checks the body's own footprint plus the skin,
-- with no room kept for a turn, in the frame of the pose being checked: the
-- rotating box at frame.facing (hy along it; without a facing, its
-- circumradius on the world's axes, and the placement check is unknown then
-- anyway), the axis-aligned box on the world's axes, and the cylinder's
-- enclosing square turned to frame.outward, the radial direction the pose was
-- laid out with, which every caller passes. Returns the half sizes along and
-- across and the direction along (nil: the world's x), or nil for the
-- profile's own width on the world's axes.
local function bodyFootprint(profile, frame)
    local body = profile.bodyMode == "collision_shape" and profile.body
    if not body then return nil end
    local skin = constants.BODY_CLEARANCE_SKIN
    if body.shape == "Aabb" then return body.hx + skin, body.hy + skin end
    if body.shape == "RotatingBox" then
        local facing = frame and frame.facing
        if facing then return body.hy + skin, body.hx + skin, facing end
        local reach = math.sqrt(body.hx * body.hx + body.hy * body.hy) + skin
        return reach, reach
    end
    local outward = frame and frame.outward
    assert(outward, "climbClearance: a cylinder's check needs the pose's outward direction")
    local length = math.sqrt(outward.x * outward.x + outward.y * outward.y)
    assert(length > 1e-6, "climbClearance: a cylinder's outward direction must be horizontal and nonzero")
    return body.hx + skin, body.hx + skin, { x = outward.x / length, y = outward.y / length }
end

-- Mount/dismount teleports and proposed radial legs: the full teleport guard,
-- plus any retract margin. Unrefined by default: a column sphere that sweeps
-- into geometry outside the box, such as a floor below the feet, still rejects
-- it (a sphere that starts overlapped reports nothing; the interior rays cover
-- that). The menu's precise option, or the collision shape, refines rejected
-- cells as the corridor does. frame: the pose's facing and outward
-- ({ facing, outward }; bodyFootprint). placement adds the placement check, at
-- frame.facing, after the volume check passes: every actual teleport's own
-- check; route runs it for planned legs.
function clearance.teleportClear(cast,from,target,profile,margin,placement,frame)
    profile=profile or clearance.profile()
    local width,side,forward=bodyFootprint(profile,frame)
    width=(width or profile.teleportHalfWidth or profile.halfWidth)+(margin or 0)
    side=side and side+(margin or 0)
    local clear,hit=volumeClear(cast,from,target,width,profile.height,profile.teleportRefine==true,profile.base,
        side,forward)
    if not clear or not placement or not profile.body then return clear,hit end
    return clearance.placementClear(cast,from,target,profile.body,frame and frame.facing)
end

-- W14's half step (tracker B20, R6.3 and R7): its whole check runs on a cast
-- that answers nothing past MOVE_HALF_STEP_QUERY_BUDGET queries, as the grab's
-- shared MOUNT_QUERY_BUDGET does, so an undecided nearer radius costs at most
-- that many and is not taken.
local function halfStepCast(cast)
    local budget, queries = constants.MOVE_HALF_STEP_QUERY_BUDGET, 0
    return function(from, target, radius)
        if queries >= budget then return nil end
        queries = queries + 1
        return cast(from, target, radius)
    end
end

-- Actual and planned native continuations: the native corridor, refined.
function clearance.corridorClear(cast,from,target,profile)
    profile=profile or clearance.profile()
    return volumeClear(cast,from,target,profile.halfWidth or profile.teleportHalfWidth,profile.height,true,
        profile.base)
end

-- The narrow-ledge crossing (tracker B18; proposal 5.7), in the landing
-- frame: x along forward (u, onto the ledge), y along the edge. envelope:
-- reach and side, the body's half sizes along x and y over the traversal's
-- yaw range; trim; lateralSpacing and verticalSpacing. The refined volume
-- check sweeps the envelope trimmed at the back (along x from -reach to
-- reach - trim) from from to target. At the target, thin horizontal rays
-- along forward from the trimmed face to reach plus the skin cover the rest,
-- every lateralSpacing along the edge and verticalSpacing in height: sampled
-- coverage, which can miss an object thinner than the spacing. Returns true,
-- or false and the blocker; a blocker whose status is "unknown" had no answer
-- (the volume's own query cap included).
function clearance.landingCrossingClear(cast, from, target, forward, envelope, profile)
    local shift = envelope.trim / 2
    local function moved(point)
        return { x = point.x - forward.x * shift, y = point.y - forward.y * shift, z = point.z }
    end
    local clear, blocker = volumeClear(cast, moved(from), moved(target), envelope.reach - shift, profile.height, true,
        profile.base, envelope.side, forward)
    if not clear then return false, blocker end
    local face = envelope.reach - envelope.trim
    local back = envelope.reach + constants.BODY_CLEARANCE_SKIN
    local columns = math.ceil(2 * envelope.side / envelope.lateralSpacing)
    local rays = 0
    for column = 0, columns do
        local y = -envelope.side + 2 * envelope.side * column / columns
        for z = profile.base or 0, profile.height, envelope.verticalSpacing do
            local a = { x = target.x + forward.x * face - forward.y * y,
                y = target.y + forward.y * face + forward.x * y, z = target.z + z }
            local b = { x = target.x + forward.x * back - forward.y * y,
                y = target.y + forward.y * back + forward.x * y, z = target.z + z }
            rays = rays + 1
            local ray = cast(a, b, 0)
            local readable = type(ray) == "table"
            local hit = readable and rawget(ray, "hit")
            if not (readable and hit == false) then
                local rejection = { status = readable and hit == true and "blocked" or "unknown", probe = "rear slab",
                    from = a, to = b, radius = 0, queries = rays }
                if rejection.status == "blocked" then
                    rejection.hitPosition = discovery.copyPoint(rawget(ray, "hitPos"))
                    rejection.hitNormal = discovery.copyPoint(rawget(ray, "hitNormal"))
                end
                return false, rejection
            end
        end
    end
    return true
end

-- Evidence is allocated by one controller invocation and discarded on return.
-- Query identity includes the adapter (mask), endpoints and effective dimensions;
-- this entry point fixes margin=nil, refinement=true and the normal query budget.
function clearance.actualCorridor(cast, from, target, profile, evidence)
    if not evidence then return clearance.corridorClear(cast, from, target, profile) end
    profile = profile or clearance.profile()
    if evidence.cast == cast and evidence.fromX == from.x and evidence.fromY == from.y
        and evidence.fromZ == from.z and evidence.toX == target.x and evidence.toY == target.y
        and evidence.toZ == target.z and evidence.halfWidth == profile.halfWidth
        and evidence.height == profile.height and evidence.base == profile.base then
        return evidence.clear, evidence.blocker
    end
    local clear, blocker = clearance.corridorClear(cast, from, target, profile)
    evidence.cast = cast
    evidence.fromX, evidence.fromY, evidence.fromZ = from.x, from.y, from.z
    evidence.toX, evidence.toY, evidence.toZ = target.x, target.y, target.z
    evidence.halfWidth, evidence.height, evidence.base = profile.halfWidth, profile.height, profile.base
    evidence.clear, evidence.blocker = clear, blocker
    return clear, blocker
end

-- A usable mount must join the traversal path and have a checked continuation
-- in at least one direction. At an endpoint the other direction still works.
function clearance.mountContinuationClear(points,candidate,cast,profile)
    local here=climbing.orbitTargetAt(points,candidate.arclength,candidate.outward,
        {bodyOffset=candidate.bodyOffset})
    if not here then return false,{status="unknown",probe="geometry"} end
    local clear,hit=clearance.corridorClear(cast,candidate.targetPosition,here.targetPosition,profile)
    if not clear then return false,hit end
    local last_hit
    local lookahead=profile and profile.lookahead or constants.CLIMB_ENGINE_LOOKAHEAD
    for _,direction in ipairs({-1,1}) do
        local s=math.max(0,math.min(candidate.totalLength,
            candidate.arclength+direction*lookahead))
        if math.abs(s-candidate.arclength)>constants.CLIMB_TARGET_TOLERANCE then
            local ahead=climbing.orbitTargetAt(points,s,candidate.outward,{bodyOffset=candidate.bodyOffset})
            if not ahead then return false,{status="unknown",probe="geometry"} end
            clear,hit=clearance.corridorClear(cast,here.targetPosition,ahead.targetPosition,profile)
            if clear then return true end
            if hit and hit.status=="unknown" then return false,hit end
            last_hit=hit
        end
    end
    return false,last_hit or {status="blocked",probe="no_continuation"}
end

-- policy.facing: the body's facing for the volume and placement checks (B20).
-- W14: after the first certified radius, in bodyMode "collision_shape" only,
-- the radius MOVE_RADIUS_HALF_STEP nearer the rope, built and admitted as every
-- candidate is, on the half step's budgeted cast; short of certified, the
-- first radius and its target stand.
-- The third value reports what refused the grab (tracker B24): the heights
-- tried, the candidates out of sight, each visible candidate's refusal at the
-- nearest radius (stage "reach", "volume", "continuation" or "placement", and
-- the hit), the half step's refusal, and the widest radius reached.
function clearance.findMount(points, position, policy, cast, profile)
    local first,err=discovery.findMount(points,position,policy)
    if not first then return nil,err end
    local candidates={first}
    for _,lift in ipairs({0,32,64}) do
        local alternative_policy={}
        for key,value in pairs(policy or {}) do alternative_policy[key]=value end
        alternative_policy.minimumRopeHeight=position.z+constants.MOUNT_CHEST_HEIGHT+lift
        local alternative=discovery.findMount(points,position,alternative_policy)
        if alternative and discovery.distance(alternative.position,first.position)>0.01 then
            candidates[#candidates+1]=alternative
        end
    end
    local visible={}
    local report={heights=#candidates,hidden={},nearest={}}
    local queries=0
    local function query(a,b,r)
        if queries>=constants.MOUNT_QUERY_BUDGET then return nil end
        queries=queries+1
        local ok,result=errors:attempt("climbClearance.query", cast,a,b,r)
        return ok and result or nil
    end
    for _,candidate in ipairs(candidates) do
        local sight=query(candidate.chestPosition,candidate.position,0)
        if type(sight)~="table" or type(sight.hit)~="boolean" then return nil,"query_unknown",report end
        if discovery.lineOfSightClear(sight,candidate.position) then visible[#visible+1]=candidate
        else
            report.hidden[#report.hidden+1]={ropeZ=candidate.position.z,
                hitPosition=sight.hitPos and discovery.copyPoint(sight.hitPos)}
        end
    end
    report.visible=#visible
    local facing=policy and policy.facing
    -- The candidate's target at radius, then every acceptance condition:
    -- GLOBAL's correction distance first, then the checks on checked_cast.
    local function certified(candidate,radius,checked_cast)
        candidate.bodyOffset=radius
        candidate.targetPosition={x=candidate.position.x+candidate.outward.x*radius,
            y=candidate.position.y+candidate.outward.y*radius,
            z=candidate.position.z-constants.MOUNT_CHEST_HEIGHT+constants.bodyLift(radius)}
        if discovery.distance(position,candidate.targetPosition)>constants.MAX_CORRECTION_DISTANCE then
            return false,{status="blocked",probe="correction_distance"},"reach"
        end
        local clear,hit=clearance.teleportClear(checked_cast,position,candidate.targetPosition,profile,nil,nil,
            {facing=facing,outward=candidate.outward})
        if not clear then return false,hit,"volume" end
        clear,hit=clearance.mountContinuationClear(points,candidate,checked_cast,profile)
        if not clear then return false,hit,"continuation" end
        if profile and profile.body then
            clear,hit=clearance.placementClear(checked_cast,position,candidate.targetPosition,profile.body,facing)
            if not clear then return false,hit,"placement" end
        end
        return true
    end
    -- Compare all reachable heights before allowing a wider radius. In
    -- particular, floor clearance must not hide a close, slightly higher grab.
    for radius=constants.MOUNT_BODY_OFFSET,constants.MAX_BODY_OFFSET,constants.BODY_OFFSET_STEP do
        report.widest=radius
        for _,candidate in ipairs(visible) do
            local clear,hit,stage=certified(candidate,radius,query)
            if clear then
                local nearer=radius-constants.MOVE_RADIUS_HALF_STEP
                if profile and profile.bodyMode=="collision_shape" and nearer>=constants.MOUNT_BODY_OFFSET then
                    local target=candidate.targetPosition
                    local closer,closer_hit,closer_stage=certified(candidate,nearer,halfStepCast(query))
                    if closer then return candidate,nil,report end
                    report.halfStep={radius=nearer,ropeZ=candidate.position.z,stage=closer_stage,hit=closer_hit}
                    candidate.bodyOffset,candidate.targetPosition=radius,target
                end
                return candidate,nil,report
            end
            if radius==constants.MOUNT_BODY_OFFSET then
                report.nearest[#report.nearest+1]={radius=radius,ropeZ=candidate.position.z,stage=stage,hit=hit}
            end
            -- An unknown closer candidate is not permission to widen.
            if hit and hit.status=="unknown" then return nil,"query_unknown",report end
        end
    end
    return nil,#visible>0 and "clearance_blocked" or "line_of_sight",report
end

-- A complete route includes every radial leg and a useful continuation.
-- Crossing the lift corner is checked as two legs, exactly as it is executed.
-- A refused route also returns which check refused it, for diagnostics:
-- "leg", "wide_continuation", "narrow_continuation", "landing", "placement"
-- or "geometry". Each leg and the continuation are checked in the pose's frame
-- (policy.facing, outward; W11), so the continuation by the body's own volume
-- with the collision shape (W12). policy.landing(position, cast) gets the
-- route's cast, so a half step's landing checks share its budget (R7). Each
-- leg's placement check (B20) runs last, from the leg's own start, at
-- policy.facing.
function clearance.route(points,s,ahead_s,outward,position,cast,policy,radius,margin)
    local current=policy.bodyOffset or constants.MOUNT_BODY_OFFSET
    local corner=constants.BODY_LIFT_START_OFFSET
    local frame={facing=policy.facing,outward=outward}
    local waypoints={}
    if climbing.crossesBodyLiftCorner(current,radius)
        or climbing.crossesBodyLiftCorner(policy.confirmedBodyOffset or current,radius) then
        waypoints[#waypoints+1]=corner
    end
    waypoints[#waypoints+1]=radius
    local from=position
    local legs={}
    for _,offset in ipairs(waypoints) do
        local here=climbing.orbitTargetAt(points,s,outward,{bodyOffset=offset})
        if not here then return nil,{status="unknown",probe="geometry"},"geometry" end
        local clear,hit=clearance.teleportClear(cast,from,here.targetPosition,policy.profile,margin,nil,frame)
        if not clear then return nil,hit,"leg" end
        legs[#legs+1]={from=from,to=here.targetPosition}
        from=here.targetPosition
    end
    local ahead=climbing.orbitTargetAt(points,ahead_s,outward,{bodyOffset=radius})
    if not ahead then return nil,{status="unknown",probe="geometry"},"geometry" end
    local clear,hit=clearance.teleportClear(cast,from,ahead.targetPosition,policy.profile,margin,nil,frame)
    if not clear then return nil,hit,"wide_continuation" end
    -- A candidate must pass the same continuation guard as ordinary movement.
    -- A large sphere that starts overlapping a ceiling can miss it; that miss
    -- must not override the smaller probes which would stop the next step.
    clear,hit=clearance.corridorClear(cast,from,ahead.targetPosition,policy.profile)
    if not clear then return nil,hit,"narrow_continuation" end
    if policy.landing then
        clear,hit=policy.landing(ahead.targetPosition,cast)
        if not clear then return nil,hit or {status="blocked",probe="landing"},"landing" end
    end
    local body=policy.profile and policy.profile.body
    if body then
        for _,leg in ipairs(legs) do
            clear,hit=clearance.placementClear(cast,leg.from,leg.to,body,policy.facing)
            if not clear then return nil,hit,"placement" end
        end
    end
    return {goal=radius,waypoints=waypoints,aheadArclength=ahead_s}
end

-- Prefer the actual movement corridor. An obstructed rejoin to the ideal
-- circle is not, by itself, a reason to push a clear player farther out.
-- Besides the decision, the plan reports for diagnostics what refused the
-- current route (currentBlocker, toward currentEndpoint), what refused the
-- first route tried (routeFailure: blocker and stage), and the first route
-- the placement check refused (placementFailure: blocker, stage and radius;
-- B20's live check 4), kept apart. plan.refusals lists every route refused on
-- the way to the answer, in the order tried: its radius, the stage and hit,
-- and kind "rejoin" or "half_step" (B20's live check 2a). The current route's
-- landing check passes no cast: the callback's own.
function clearance.chooseOffset(points,s,ahead_s,outward,position,cast,policy)
    policy=policy or {}
    local current=policy.bodyOffset or constants.MOUNT_BODY_OFFSET
    local first_failure,unknown
    local current_blocker,current_endpoint,route_failure,placement_failure
    local refusals={}
    local function failed(hit)
        first_failure=first_failure or hit
        if hit and hit.status=="unknown" then unknown=hit end
    end
    local function result(radius,reason,plan)
        plan=plan or {}
        plan.reason=reason
        plan.blocker=unknown or first_failure
        plan.status=radius and "clear" or unknown and "unknown" or "blocked"
        plan.currentBlocker,plan.currentEndpoint,plan.routeFailure=current_blocker,current_endpoint,route_failure
        plan.placementFailure=placement_failure
        plan.refusals=refusals
        return radius,reason,plan
    end
    local function valid(radius,margin,kind)
        if policy.rejectRadius and math.abs(radius-policy.rejectRadius)<constants.BODY_OFFSET_STEP then
            refusals[#refusals+1]={radius=radius,kind=kind,stage="recently_refused"}
            return nil
        end
        local plan,hit,stage=clearance.route(points,s,ahead_s,outward,position,cast,policy,radius,margin)
        if not plan then
            failed(hit)
            route_failure=route_failure or {blocker=hit,stage=stage}
            refusals[#refusals+1]={radius=radius,kind=kind,stage=stage,hit=hit}
            if hit and hit.check=="placement" then
                placement_failure=placement_failure or {blocker=hit,stage=stage,radius=radius}
            end
        end
        return plan
    end
    -- W14: the radius MOVE_RADIUS_HALF_STEP nearer the rope than the first
    -- 12-unit success, in bodyMode "collision_shape" only, when it is still a
    -- move (outward: beyond the current radius) and outside a refused radius's
    -- window; nil otherwise. Its route runs on the half step's budgeted cast,
    -- and its refusal is not recorded: the 12-unit result stands, with its own
    -- diagnostics.
    local function halfStep(radius)
        if not (policy.profile and policy.profile.bodyMode=="collision_shape") then return nil end
        local nearer=radius-constants.MOVE_RADIUS_HALF_STEP
        if nearer<constants.MOUNT_BODY_OFFSET
            or math.abs(nearer-current)<=constants.BODY_OFFSET_REACHED_TOLERANCE
            or not policy.retract and nearer<current
            or policy.rejectRadius and math.abs(nearer-policy.rejectRadius)<constants.BODY_OFFSET_STEP then
            return nil
        end
        return nearer
    end
    if policy.landingFailure then
        failed(policy.landingFailure)
        return result(nil,unknown and "query_unknown" or "no_landing")
    end
    if not policy.retract then
        local here=climbing.orbitTargetAt(points,s,outward,{bodyOffset=current})
        local ahead=climbing.orbitTargetAt(points,ahead_s,outward,{bodyOffset=current})
        if not here or not ahead then
            failed({status="unknown",probe="geometry"})
            return result(nil,"invalid_geometry")
        end
        local endpoint=policy.actualEndpoint or {
            x=position.x+ahead.position.x-here.position.x,
            y=position.y+ahead.position.y-here.position.y,
            z=position.z+ahead.position.z-here.position.z}
        local clear,hit=clearance.actualCorridor(cast,position,endpoint,policy.profile,policy.actualCorridor)
        if not clear then current_blocker,current_endpoint=hit,endpoint end
        if clear and policy.landing then clear,hit=policy.landing(endpoint) end
        if clear then return result(current,"current_route") end
        failed(hit)
        if unknown then return result(nil,"query_unknown") end
        local rejoin=valid(current,nil,"rejoin")
        if rejoin then return result(current,"rejoin",rejoin) end
        if unknown then return result(nil,"query_unknown") end
        if policy.holdOffset then return result(nil,"clearance_blocked") end
    end
    local first=policy.retract and constants.MOUNT_BODY_OFFSET
        or (math.floor(current/constants.BODY_OFFSET_STEP)+1)*constants.BODY_OFFSET_STEP
    local last=policy.retract and current or constants.MAX_BODY_OFFSET
    -- The margin only when moving back in (tracker B11, W3), as its menu text
    -- says; outward and top-exit plans check the width alone, as their jumps do.
    local margin=policy.retract and (policy.profile and policy.profile.retractMargin
        or constants.BODY_CLEARANCE_RETRACT_MARGIN) or nil
    -- From a half-step radius the search goes on at the next multiple of 12.
    for radius=first,last,constants.BODY_OFFSET_STEP do
        if math.abs(radius-current)>constants.BODY_OFFSET_REACHED_TOLERANCE then
            local plan=valid(radius,margin)
            if plan then
                local reason=policy.retract and "retract" or policy.landing and "top_exit" or "outset"
                local nearer=halfStep(radius)
                if nearer then
                    local closer,closer_hit,closer_stage=clearance.route(points,s,ahead_s,outward,position,
                        halfStepCast(cast),policy,nearer,margin)
                    if closer then return result(nearer,reason,closer) end
                    refusals[#refusals+1]={radius=nearer,kind="half_step",stage=closer_stage,hit=closer_hit}
                end
                return result(radius,reason,plan)
            end
            -- An unknown nearer radius is no permission to widen. Moving back
            -- in, it is skipped, never taken, and the search goes on toward
            -- the current radius (the owner, 2026-10-12): the volume check can
            -- spend its cap near a clear wall.
            if unknown and not policy.retract then return result(nil,"query_unknown") end
        end
    end
    return result(nil,unknown and "query_unknown" or "clearance_blocked")
end

function clearance.observe(points,adjustment,position)
    local center=climbing.sample(points,adjustment.arclength)
    if not center then return nil end
    local outward=adjustment.outward
    local radius=(position.x-center.position.x)*outward.x+(position.y-center.position.y)*outward.y
    radius=math.max(constants.MOUNT_BODY_OFFSET,math.min(constants.MAX_BODY_OFFSET,radius))
    return climbing.orbitTargetAt(points,adjustment.arclength,outward,{bodyOffset=radius})
end

clearance.lastError = function() return errors:snapshot() end
return clearance
