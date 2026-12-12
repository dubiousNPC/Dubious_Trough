---@omw-context none
local errors = require("scripts.RopeArrow.shared.errors").new()

-- Pure geometry shared by the PLAYER collision adapter and GLOBAL BeamFX
-- publisher. OpenMW queries and gameplay objects remain in their own contexts.

local constants = require("scripts.RopeArrow.shared.constants")

local physics = {
    COLLISION_RADIUS = 1.5,
    COLLISION_SKIN = 0.35,
    -- F15 revision 10 (D): how far inside the radius a resting point may lie.
    -- The solver rests points at the radius plus the skin and leaves residuals
    -- (live check 6: points 0.05 to 0.29 inside); the route proof, the sleeping
    -- audit's chords and the sample check sweep at ROUTE_PROOF_RADIUS below.
    ROUTE_PROOF_SLOP = 0.35,
    COLLISION_CONTACT_CACHE_STEPS = 2,
    -- Sliding guides have their own load-limited friction. Legacy node and
    -- contact/free-link dashpots would resist the material flow they solve.
    COLLISION_CONTACT_TANGENTIAL_DAMPING_RATE = 0,
    COLLISION_CONTACT_LINK_DAMPING_RATE = 0,
    -- Verified spatial corners route material links; they never pin particles
    -- or change rest lengths. The BEND_* names predate that design; status()
    -- still reports several of them.
    MAX_BEND_PINS = 4,
    BEND_PROBE_OFFSET = 4,
    BEND_PROBE_OUTSET = 1.5 + 0.35 + 0.5,
    BEND_PROBE_DEPTH = (1.5 + 0.35 + 0.5) * 2,
    BEND_SUPPORT_NORMAL_DOT = 0.8,
    BEND_RELEASE_INTERVAL = 0.2,
    BEND_RELEASE_CLEAR_CHECKS = 4,
    BEND_RELEASE_PLANE_SLOP = 0.35,
    BEND_REINSERT_COOLDOWN = 0.75,
    BEND_DUPLICATE_DISTANCE = (1.5 + 0.35) * 2,
    BEND_STATIC_FRICTION = 0.2,
    BEND_DYNAMIC_FRICTION = 0.15,
    BEND_EDGE_REFINEMENT_STEPS = 5,
    MAX_BEND_QUERIES_PER_UPDATE = 20,
    MAX_BEND_DISCOVERY_QUERIES = 18,
    MAX_SAMPLE_SIMPLIFICATION_QUERIES = 8,
    ROPE_REST_SECONDS = 2,
    ROPE_REST_MAX_LINK_ERROR_RATIO = 0.04,
    ROPE_REST_QUERY_BUDGET = 8,
    MAX_REST_CERTIFICATION_QUERIES = 37,
    -- F15's rule C (PROPOSAL R2.2, R3.4): for ROPE_REST_SECONDS of the solver's
    -- simulated time every point stays within ROPE_REST_ENVELOPE of a fixed
    -- reference, and each point's mean over a whole ROPE_REST_MEAN_SPAN lies
    -- within ROPE_REST_MEAN_SPEED a second of its mean over the span before.
    ROPE_REST_ENVELOPE = 3,
    ROPE_REST_MEAN_SPEED = 0.5,
    ROPE_REST_MEAN_SPAN = 1,
    -- Reliable sleep's trend test (PROPOSAL R7.1, R8.6), the other way a rope
    -- qualifies: steps summed in blocks of ROPE_REST_TREND_BLOCK; at each
    -- block's end, once the history holds ROPE_REST_TREND_SPAN plus
    -- ROPE_REST_TREND_SEPARATION of blocks, each point's mean over the last
    -- span moved at most ROPE_REST_TREND_SPEED a second from its mean over
    -- the span that ended ROPE_REST_TREND_SEPARATION earlier, and no point of
    -- the span's poses lies more than ROPE_REST_TREND_JITTER from its mean.
    -- Qualified once ROPE_REST_TREND_HOLD consecutive evaluations pass.
    ROPE_REST_TREND_BLOCK = 0.25,
    ROPE_REST_TREND_SPAN = 2,
    ROPE_REST_TREND_SEPARATION = 4,
    ROPE_REST_TREND_SPEED = 0.5,
    ROPE_REST_TREND_JITTER = 12,
    ROPE_REST_TREND_HOLD = 4,
    -- The supports witnessed at admission are the contact planes of the
    -- frames that cover this much of the latest completed steps (R7.3).
    ROPE_REST_SUPPORT_SPAN = 0.5,
    -- At most this many merged support witnesses; more refuses sleep (R3.1).
    ROPE_REST_MAX_WITNESSES = 32,
    -- Asleep, each audit task is visited once per this much simulated time, at
    -- most ROPE_REST_QUERY_BUDGET engine queries a frame (R2.5, R3.4, O3).
    ROPE_SLEEP_AUDIT_PERIOD = 1,
    -- Asleep, the unchanged sample is sent this often (R2.5, O4).
    ROPE_SLEEP_HEARTBEAT = 0.25,
    CONSTRAINT_ITERATIONS = 20,
    FIXED_STEP = 1 / 60,
    MAX_SUBSTEPS = 4,
    -- Match OpenMW's default downward acceleration instead of the original
    -- half-gravity visual preset inherited from the BeamFX examples.
    -- OpenMW 0.51 applies 8.96 m/s^2 at 69.99125109 world units/m.
    GRAVITY_ACCELERATION = -(8.96 * 69.99125109),
    DRAG_RATE = 1.5,
    MAX_COLLISION_CORRECTION = 1024,
    MIN_SWEEP_LENGTH_SQUARED = 1e-8,
    HIT_POSITION_ADDS_RADIUS = true,
    INITIAL_EXPULSION_SPEED = 240,
    INITIAL_EXPULSION_FREE_POINTS = 4,
    INITIAL_EXPULSION_DECAY = 0.55,
    INITIAL_EXPULSION_MIN_NORMAL_COMPONENT = 0.35,
    -- W_Iron_arrow.NIF spans about 61.4 units along its shaft. Its rear is
    -- about 58.8 units behind the placed-object origin, so 38 units puts the
    -- knot roughly one third of the mesh length forward from the fletching.
    ARROW_SHAFT_ATTACHMENT_OFFSET = 38,
}
physics.ROUTE_PROOF_RADIUS = physics.COLLISION_RADIUS - physics.ROUTE_PROOF_SLOP

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function guardedField(value, key)
    if value == nil then
        return nil, false
    end
    if type(value) == "table" then
        return rawget(value, key), true
    end
    local ok, result = errors:attempt("ropePhysics.guardedField", function() return value[key] end)
    if not ok then
        return nil, false
    end
    return result, true
end

local function point(value)
    local x, ok_x = guardedField(value, "x")
    local y, ok_y = guardedField(value, "y")
    local z, ok_z = guardedField(value, "z")
    if not ok_x or not ok_y or not ok_z
        or not finiteNumber(x)
        or not finiteNumber(y)
        or not finiteNumber(z)
    then
        return nil
    end
    return { x = x, y = y, z = z }
end

local function add(left, right)
    return {
        x = left.x + right.x,
        y = left.y + right.y,
        z = left.z + right.z,
    }
end

local function subtract(left, right)
    return {
        x = left.x - right.x,
        y = left.y - right.y,
        z = left.z - right.z,
    }
end

local function scale(value, factor)
    return {
        x = value.x * factor,
        y = value.y * factor,
        z = value.z * factor,
    }
end

local function dot(left, right)
    return left.x * right.x + left.y * right.y + left.z * right.z
end

local function length(value)
    return math.sqrt(dot(value, value))
end

local function distance(left, right)
    return length(subtract(left, right))
end

local function normalized(value)
    value = point(value)
    if value == nil then
        return nil
    end
    local magnitude = length(value)
    if not finiteNumber(magnitude) or magnitude <= 1e-12 then
        return nil
    end
    return scale(value, 1 / magnitude)
end

local function tangentToPlane(value, normal)
    value = point(value)
    if value == nil then
        return nil
    end
    return normalized(subtract(value, scale(normal, dot(value, normal))))
end

local function deterministicTangent(normal)
    local axis
    if math.abs(normal.x) <= math.abs(normal.y)
        and math.abs(normal.x) <= math.abs(normal.z)
    then
        axis = { x = 1, y = 0, z = 0 }
    elseif math.abs(normal.y) <= math.abs(normal.z) then
        axis = { x = 0, y = 1, z = 0 }
    else
        axis = { x = 0, y = 0, z = 1 }
    end
    return tangentToPlane(axis, normal)
end

local function lerp(left, right, amount)
    return add(left, scale(subtract(right, left), amount))
end

function physics.initialSweep(anchor, normal, rope_length)
    anchor = point(anchor)
    normal = normalized(normal)
    if anchor == nil or normal == nil
        or not finiteNumber(rope_length)
        or rope_length <= 0
    then
        return nil, "invalid_initialization"
    end
    local clearance = physics.COLLISION_RADIUS + physics.COLLISION_SKIN
    local origin = add(anchor, scale(normal, clearance))
    local target = {
        x = origin.x,
        y = origin.y,
        z = origin.z - rope_length,
    }
    local delta = subtract(target, anchor)
    local span = length(delta)
    if span > rope_length then
        target = add(anchor, scale(delta, rope_length / span))
    end
    return origin, target
end

local function contactFromResult(result, start_position, end_position,
                                 radius, skin)
    local hit, hit_ok = guardedField(result, "hit")
    if not hit_ok or type(hit) ~= "boolean" then
        return nil, "invalid_result"
    end
    if not hit then
        return nil, "no_hit"
    end
    local hit_position = point(guardedField(result, "hitPos"))
    local normal = normalized(guardedField(result, "hitNormal"))
    start_position = point(start_position)
    end_position = point(end_position)
    if hit_position == nil or normal == nil
        or start_position == nil or end_position == nil
    then
        return nil, "invalid_hit"
    end

    local origin_offset = subtract(start_position, hit_position)
    local travel = subtract(end_position, start_position)
    local origin_side = dot(normal, origin_offset)
    if not (type(result) == "table" and result.normalOriented) and (origin_side < -1e-9
        or (math.abs(origin_side) <= 1e-9 and dot(normal, travel) > 0)
    ) then
        normal = scale(normal, -1)
    end
    local offset = skin
        + (physics.HIT_POSITION_ADDS_RADIUS and radius or 0)
    return {
        corrected = add(hit_position, scale(normal, offset)),
        normal = normal,
        hitPosition = hit_position,
        evidence = type(result) == "table" and result.evidence or nil,
    }
end

function physics.limitInitialSweep(origin, target, result, maximum)
    origin = point(origin)
    target = point(target)
    if origin == nil or target == nil
        or not finiteNumber(maximum) or maximum <= 0
    then
        return nil, "invalid_initialization"
    end
    local contact, err = contactFromResult(
        result,
        origin,
        target,
        physics.COLLISION_RADIUS,
        physics.COLLISION_SKIN
    )
    if contact == nil then
        if err == "no_hit" then
            return target
        end
        return nil, err
    end
    if distance(target, contact.corrected) > maximum then
        return nil, "suspicious_correction"
    end
    return contact.corrected
end

function physics.downwardHitDistance(anchor, result)
    anchor = point(anchor)
    local hit, hit_ok = guardedField(result, "hit")
    if anchor == nil or not hit_ok or hit ~= true then
        return nil
    end
    local hit_position = point(guardedField(result, "hitPos"))
    if hit_position == nil or hit_position.z > anchor.z then
        return nil
    end
    return anchor.z - hit_position.z
end

function physics.safeInitialPoints(anchor, origin, endpoint, point_count)
    anchor = point(anchor)
    origin = point(origin)
    endpoint = point(endpoint)
    if anchor == nil or origin == nil or endpoint == nil
        or type(point_count) ~= "number"
        or point_count < 3
        or point_count ~= math.floor(point_count)
    then
        return nil, "invalid_initialization"
    end
    local result = { anchor }
    for index = 2, point_count do
        result[index] = lerp(
            origin,
            endpoint,
            (index - 2) / (point_count - 2)
        )
    end
    return result
end

function physics.ropeAttachmentPosition(impact_position, shot_direction)
    impact_position = point(impact_position)
    shot_direction = normalized(shot_direction)
    if impact_position == nil or shot_direction == nil then
        return nil, "invalid_attachment"
    end
    return add(
        impact_position,
        scale(shot_direction, -physics.ARROW_SHAFT_ATTACHMENT_OFFSET)
    )
end

function physics.initialExpulsion(shot_direction, anchor_normal, point_count)
    shot_direction = normalized(shot_direction)
    anchor_normal = normalized(anchor_normal)
    if shot_direction == nil or anchor_normal == nil
        or type(point_count) ~= "number"
        or point_count < 2
        or point_count ~= math.floor(point_count)
    then
        return nil, "invalid_expulsion"
    end

    local back_toward_shooter = scale(shot_direction, -1)
    local normal_component = dot(back_toward_shooter, anchor_normal)
    ---@type table|nil
    local direction = back_toward_shooter
    local minimum = physics.INITIAL_EXPULSION_MIN_NORMAL_COMPONENT
    if normal_component < minimum then
        ---@type table|nil
        local tangent = subtract(
            back_toward_shooter,
            scale(anchor_normal, normal_component)
        )
        tangent = normalized(tangent)
        if tangent == nil then
            direction = anchor_normal
        else
            direction = add(
                scale(anchor_normal, minimum),
                scale(tangent, math.sqrt(1 - minimum * minimum))
            )
        end
    end
    direction = normalized(direction)
    if direction == nil then
        return nil, "invalid_expulsion"
    end

    local influenced = math.min(
        physics.INITIAL_EXPULSION_FREE_POINTS,
        point_count - 1
    )
    local velocities = {}
    for index = 1, point_count do
        local free_offset = index - 2
        local speed = 0
        if free_offset >= 0 and free_offset < influenced then
            speed = physics.INITIAL_EXPULSION_SPEED
                * physics.INITIAL_EXPULSION_DECAY ^ free_offset
        end
        velocities[index] = scale(direction, speed)
    end
    return {
        direction = direction,
        velocities = velocities,
        influencedPointCount = influenced,
    }
end

function physics.layoutForLength(span, maximum_length, maximum_links, minimum_links)
    minimum_links = minimum_links or 2
    if not finiteNumber(span) or span <= 1e-6
        or not finiteNumber(maximum_length) or maximum_length <= 0
        or type(maximum_links) ~= "number" or maximum_links < 1
        or maximum_links ~= math.floor(maximum_links)
        or type(minimum_links) ~= "number" or minimum_links < 1
        or minimum_links ~= math.floor(minimum_links)
        or minimum_links > maximum_links
    then
        return nil, "invalid_layout"
    end
    local rope_length = math.min(maximum_length, span)
    local nominal_link_length = maximum_length / maximum_links
    local link_count = math.ceil(rope_length / nominal_link_length)
    link_count = math.max(minimum_links, math.min(maximum_links, link_count))
    return {
        ropeLength = rope_length,
        linkCount = link_count,
        pointCount = link_count + 1,
        nominalLinkLength = nominal_link_length,
        actualLinkLength = rope_length / link_count,
        shortened = rope_length < maximum_length - 1e-6,
    }
end

function physics.resolveCollision(previous, predicted, result, radius)
    previous = point(previous)
    predicted = point(predicted)
    radius = finiteNumber(radius) and radius or physics.COLLISION_RADIUS
    if previous == nil or predicted == nil or radius < 0 then
        return nil, "invalid_sweep"
    end
    local delta = subtract(predicted, previous)
    local sweep_squared = dot(delta, delta)
    if sweep_squared <= physics.MIN_SWEEP_LENGTH_SQUARED then
        return nil, "no_sweep"
    end
    local contact, err = contactFromResult(
        result,
        previous,
        predicted,
        radius,
        physics.COLLISION_SKIN
    )
    if contact == nil then
        return nil, err
    end
    local sweep_distance = math.sqrt(sweep_squared)
    local correction_distance = distance(predicted, contact.corrected)
    local maximum = math.min(
        physics.MAX_COLLISION_CORRECTION,
        sweep_distance + radius + physics.COLLISION_SKIN + 1e-6
    )
    if correction_distance > maximum then
        return nil, "suspicious_correction"
    end
    return contact.corrected, { normal = contact.normal }
end

-- Contact on the actual swept link, distributed by the solver to its two
-- endpoints. No tangent-advanced whole-node position is manufactured here.
function physics.resolveLinkContact(start_position, end_position, result, radius,
                                    preferred_direction)
    start_position, end_position = point(start_position), point(end_position)
    radius = radius or physics.COLLISION_RADIUS
    if not start_position or not end_position then return nil, "invalid_link_sweep" end
    local travel = subtract(end_position, start_position)
    local squared = dot(travel, travel)
    if squared <= physics.MIN_SWEEP_LENGTH_SQUARED then return nil, "no_sweep" end
    local contact, err = contactFromResult(result, start_position, end_position,
        radius, physics.COLLISION_SKIN)
    if not contact then return nil, err end
    local center = contact.corrected
    local fraction = dot(subtract(center, start_position), travel) / squared
    if fraction <= 1e-6 and dot(travel, contact.normal) >= -1e-9 then return nil, "no_hit" end
    if fraction < -0.05 or fraction > 1.05 then return nil, "invalid_hit" end
    return {
        point = contact.corrected, normal = contact.normal,
        -- A sphere sweep reports the entry point, which is already exactly
        -- on the clearance plane. Constraining that point alone applies zero
        -- correction even when the rest of the segment is inside the solid.
        -- Use the material point nearest the reported surface feature. Its
        -- clearance deficit is nonzero; mass sharing stays local to the hit.
        fraction = math.max(0,math.min(1,
            dot(subtract(contact.hitPosition,start_position),travel)/squared)),
        surfacePosition = contact.corrected, hitPosition = contact.hitPosition,
        tangent = tangentToPlane(travel, contact.normal)
            or tangentToPlane(preferred_direction, contact.normal)
            or deterministicTangent(contact.normal),
        hitProgress = fraction,
        evidence = contact.evidence,
    }
end

-- The injected query is supplied by PLAYER (or an analytic test world).
-- At most 18 queries: one obstruction check, two bracket probes, two face-normal recovery probes, four
-- expansions, five refinements, two side probes and two incident sphere sweeps.
function physics.findClearBend(candidate, before, after, query)
    if type(candidate) ~= "table" or type(query) ~= "function" then return nil, "invalid_bend_candidate" end
    local hit, normal, tangent = point(candidate.hitPosition), normalized(candidate.normal), normalized(candidate.tangent)
    before, after = point(before), point(after)
    if not hit or not normal or not tangent or not before or not after then return nil, "invalid_bend_geometry" end
    local obstruction=query(before,after,physics.COLLISION_RADIUS)
    if not obstruction then return nil,"bend_chord_query_failed" end
    if physics.bendChordBlocked(before,after,obstruction,physics.COLLISION_RADIUS)~=true then
        return nil,"bend_not_obstructed"
    end
    local function support(offset)
        local p = add(hit, scale(tangent, offset))
        local ray = {startPosition=add(p, scale(normal, physics.BEND_PROBE_OUTSET)),
            endPosition=add(p, scale(normal, -physics.BEND_PROBE_DEPTH))}
        local result = query(ray.startPosition, ray.endPosition, 0)
        if result == nil then return nil end
        local contact, err = contactFromResult(result, ray.startPosition, ray.endPosition, 0, 0)
        if contact == nil then
            if err == "no_hit" then return false, ray end
            return nil
        end
        return dot(contact.normal, normal) >= 0.95
            and math.abs(dot(subtract(contact.hitPosition, hit), normal)) < 0.75, ray, contact
    end
    local lo, hi = -physics.BEND_PROBE_OFFSET, physics.BEND_PROBE_OFFSET
    local supported, support_ray, support_contact = support(lo)
    if supported == false and not support_contact and support_ray then
        local toward_solid=add(hit,scale(normal,-physics.BEND_PROBE_DEPTH))
        local result=query(support_ray.startPosition,toward_solid,0)
        if result then support_contact=contactFromResult(result,support_ray.startPosition,toward_solid,0,0) end
    end
    -- Sphere sweeps at a rounded edge can return a radial normal between the
    -- two face normals. Recover the real supported face before bracketing it.
    if supported == false and support_contact
        and dot(support_contact.normal,normal)>0.05 then
        normal=support_contact.normal
        tangent=tangentToPlane(subtract(after,before),normal)
            or tangentToPlane(tangent,normal)
        if not tangent then return nil,"no_surface_tangent" end
        supported,support_ray,support_contact=support(lo)
    end
    local free = support(hi)
    if supported ~= true then return nil, "no_supported_side_surface" end
    while free == true and hi < physics.BEND_PROBE_OFFSET * 16 do
        lo=hi; hi=hi*2; free=support(hi)
    end
    if free ~= false then return nil, "surface_continues_or_query_failed" end
    for _=1,physics.BEND_EDGE_REFINEMENT_STEPS do
        local mid = (lo+hi)*0.5
        local exists = support(mid)
        if exists == nil then return nil, "bend_probe_query_failed" end
        if exists then lo=mid else hi=mid end
    end
    local edge = add(hit, scale(tangent, (lo+hi)*0.5))
    local clearance = physics.COLLISION_RADIUS + physics.COLLISION_SKIN
    local face, outer_probe
    for _,depth in ipairs({0.5, clearance+1}) do
        local p = add(edge, scale(normal, -depth))
        local from = add(p, scale(tangent, physics.BEND_PROBE_OFFSET+clearance))
        local to = add(p, scale(tangent, -physics.BEND_PROBE_OFFSET-clearance))
        local result = query(from,to,0)
        if result == nil then return nil, "bend_probe_query_failed" end
        local contact = contactFromResult(result,from,to,0,0)
        if contact and dot(contact.normal,tangent)>0.05
            and math.abs(dot(contact.normal,normal))<0.95 then
            face=contact; outer_probe={startPosition=from,endPosition=to}; break
        end
    end
    if not face then return nil, "no_adjacent_face" end
    local cosine = dot(normal, face.normal)
    local a = dot(subtract(hit,edge),normal)+clearance
    local b = dot(subtract(face.hitPosition,edge),face.normal)+clearance
    local denominator = 1-cosine*cosine
    local position = add(edge,add(scale(normal,(a-cosine*b)/denominator),
        scale(face.normal,(b-cosine*a)/denominator)))
    if distance(position,hit)>physics.BEND_PROBE_OFFSET*16+clearance*4 then return nil,"bend_clearance_too_far" end
    for _,chord in ipairs({{before,position},{position,after}}) do
        local result=query(chord[1],chord[2],physics.COLLISION_RADIUS)
        if not result then return nil,"bend_chord_query_failed" end
        if physics.bendChordBlocked(chord[1],chord[2],result,physics.COLLISION_RADIUS)~=false then
            return nil,"bend_incident_chord_blocked"
        end
    end
    return {position=position,normal=normal,outerNormal=face.normal,tangent=tangent,
        supportedProbe=support_ray,outerProbe=outer_probe,edgePosition=edge,
        supportedSurfacePosition=support_contact and support_contact.hitPosition,
        outerSurfacePosition=face.hitPosition,
        supportedEvidence=support_contact and support_contact.evidence,
        outerEvidence=face.evidence}
end

function physics.simplifyRoutedPath(points, protected, maximum_points, query)
    local result, fixed = {}, {}
    for i,p in ipairs(points) do result[i]=point(p); fixed[i]=not not protected[i] end
    local queries = 0
    while #result > maximum_points do
        local candidates={}
        for i=2,#result-1 do
            if not fixed[i] and distance(result[i-1],result[i+1])<=constants.MAX_LINK_LENGTH then
                local delta=subtract(result[i+1],result[i-1])
                local squared=dot(delta,delta)
                local u=squared>1e-12 and math.max(0,math.min(1,dot(subtract(result[i],result[i-1]),delta)/squared)) or 0
                local error=distance(result[i],add(result[i-1],scale(delta,u)))
                candidates[#candidates+1]={index=i,error=error}
            end
        end
        table.sort(candidates,function(a,b) if a.error==b.error then return a.index<b.index end return a.error<b.error end)
        local removed=false
        -- Whether physical geometry refused every shortcut, which a physics-ray
        -- sample meets too (B28, review C5): a definite block, or a Container
        -- or Activator. Any other refusal, or the budget, leaves an unknown.
        local physicalOnly,anyFixed,tried=true,false,0
        for _,candidate in ipairs(candidates) do
            if queries>=physics.MAX_SAMPLE_SIMPLIFICATION_QUERIES then physicalOnly=false; break end
            queries=queries+1
            tried=tried+1
            local i=candidate.index
            local ray,reason,detail=query(result[i-1],result[i+1],physics.COLLISION_RADIUS)
            -- A failed query is a fault: no other shortcut may hide it (B28,
            -- R4.5). A physics-ray query reports its failure by reason only.
            if ray==nil and (detail and detail.kind=="fault" or reason=="query_failed" or reason=="malformed_query") then
                return nil,reason,queries,{kind="fault",domain=detail and detail.domain}
            end
            local blocked=ray and physics.bendChordBlocked(result[i-1],result[i+1],ray,physics.COLLISION_RADIUS)
            if blocked==false then
                table.remove(result,i); table.remove(fixed,i); removed=true; break
            end
            if blocked==true then
                -- A physics-ray query's answer carries no evidence: it is physical.
                local evidence=ray.evidence
                if evidence and evidence.provenance~="physical" then physicalOnly=false end
            elseif ray==nil and detail and detail.domain=="physical" and detail.fixed then
                anyFixed=true
            else
                physicalOnly=false
            end
        end
        if not removed then
            local record={kind="unknown"}
            if physicalOnly and tried>0 then
                record={kind=anyFixed and "unknown" or "blocked",domain="physical",fixed=anyFixed or nil}
            end
            return nil,"sample_clearance_pending",queries,record
        end
    end
    return result,nil,queries
end

function physics.validateBendSupport(candidate, supported_probe,
                                     supported_result)
    if type(candidate) ~= "table" or type(supported_probe) ~= "table" then
        return false, "invalid_bend_support_probe"
    end
    local candidate_normal = normalized(candidate.normal)
    local supported_contact = contactFromResult(
        supported_result,
        supported_probe.startPosition,
        supported_probe.endPosition,
        0,
        0
    )
    if candidate_normal == nil or supported_contact == nil then
        return false, "bend_support_missing"
    end
    if candidate.evidence then
        local evidence = supported_contact.evidence
        if not evidence or evidence.identity ~= candidate.evidence.identity
            or evidence.provenance ~= candidate.evidence.provenance
            or evidence.epoch ~= candidate.evidence.epoch then
            return false, "bend_support_identity_changed"
        end
    end
    if dot(supported_contact.normal, candidate_normal)
        < physics.BEND_SUPPORT_NORMAL_DOT
    then
        return false, "bend_support_normal_changed"
    end
    if candidate.surfacePosition and distance(candidate.surfacePosition,
        supported_contact.hitPosition)>0.75 then
        return false,"bend_support_moved"
    end
    return true
end

function physics.bendReleasePlaneDistance(pin_position, normal,
                                          downstream_position)
    pin_position = point(pin_position)
    normal = normalized(normal)
    downstream_position = point(downstream_position)
    if pin_position == nil or normal == nil or downstream_position == nil then
        return nil
    end
    return dot(subtract(downstream_position, pin_position), normal)
end

function physics.bendPlaneSide(plane_distance)
    if not finiteNumber(plane_distance) then
        return nil
    end
    if plane_distance > physics.BEND_RELEASE_PLANE_SLOP then
        return 1
    end
    if plane_distance < -physics.BEND_RELEASE_PLANE_SLOP then
        return -1
    end
    return nil
end

function physics.bendReleaseCrossedPlane(wrapped_side, plane_distance)
    if wrapped_side ~= -1 and wrapped_side ~= 1 then
        return false
    end
    if not finiteNumber(plane_distance) then
        return false
    end
    return wrapped_side * plane_distance
        < -physics.BEND_RELEASE_PLANE_SLOP
end

function physics.bendChordBlocked(start_position, end_position, result,
                                  radius)
    -- A resolved result has already checked both domains, including harmless
    -- origin contacts. Reapplying the legacy selected-hit exception can hide
    -- an obstruction from the other domain.
    if type(result) == "table" and result.blockingResolved then return result.hit end
    start_position = point(start_position)
    end_position = point(end_position)
    radius = finiteNumber(radius) and radius or physics.COLLISION_RADIUS
    if start_position == nil or end_position == nil or radius < 0 then
        return nil, "invalid_release_chord"
    end

    local travel = subtract(end_position, start_position)
    local sweep_squared = dot(travel, travel)
    if sweep_squared <= physics.MIN_SWEEP_LENGTH_SQUARED then
        return true
    end
    local contact, err = contactFromResult(
        result,
        start_position,
        end_position,
        radius,
        physics.COLLISION_SKIN
    )
    if contact == nil then
        if err == "no_hit" then
            return false
        end
        return nil, err
    end

    -- A sweep can begin on the supported face next to the bend. Treat an
    -- origin contact as clear only when the chord leaves or follows that
    -- face; a chord travelling into the face still blocks release.
    local hit_progress = dot(
        subtract(contact.hitPosition, start_position),
        travel
    ) / sweep_squared
    if hit_progress <= 1e-6 and dot(travel, contact.normal) >= -1e-9 then
        return false
    end
    return true
end


physics.point = point
physics.distance = function(left, right)
    left = point(left)
    right = point(right)
    return left ~= nil and right ~= nil and distance(left, right) or nil
end

physics.lastError = function() return errors:snapshot() end
return physics
