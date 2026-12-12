---@omw-context none

-- Internal, engine-independent routed-link constraints. A guide is a spatial
-- waypoint inside a material link, not a pinned material particle. Rest lengths
-- and particle masses stay fixed as particles cross a guide and its link index
-- migrates. No world queries or gameplay objects belong here.
local routes = {}
local EPS = 1e-8
-- Internal callers only iterate this shared empty list; they never mutate it.
local EMPTY_GUIDES = {}
local function v(x,y,z) return {x=x,y=y,z=z} end
local function add(a,b) return v(a.x+b.x,a.y+b.y,a.z+b.z) end
local function sub(a,b) return v(a.x-b.x,a.y-b.y,a.z-b.z) end
local function mul(a,s) return v(a.x*s,a.y*s,a.z*s) end
local function dot(a,b) return a.x*b.x+a.y*b.y+a.z*b.z end
local function cross(a,b) return v(a.y*b.z-a.z*b.y,a.z*b.x-a.x*b.z,a.x*b.y-a.y*b.x) end
local function length(a) return math.sqrt(dot(a,a)) end

local function unit(a,fallback)
    local n=length(a)
    return n>EPS and mul(a,1/n) or fallback or v(1,0,0),n
end

local function copy(value)
    if type(value)~="table" then return value end
    local result={}
    for k,x in pairs(value) do result[k]=copy(x) end
    return result
end
routes.copy=copy

local function rotate(value,from,to)
    local c=math.max(-1,math.min(1,dot(from,to)))
    if c>1-1e-10 then return value end
    local axis=cross(from,to)
    if c < -1+1e-8 then
        axis=unit(cross(from,math.abs(from.x)<0.8 and v(1,0,0) or v(0,1,0)))
        return sub(mul(axis,2*dot(axis,value)),value)
    end
    return add(add(value,cross(axis,value)),mul(cross(axis,cross(axis,value)),1/(1+c)))
end

function routes.new()
    return {guides = {}, contacts = {}, legCursors = {}, migrations = 0, frictionApplications = 0, contactClamps = 0,
        totalMaterialTravel = 0, maxMaterialTravel = 0}
end

function routes.onLink(chain, index)
    if #chain._routes.guides == 0 then
        return EMPTY_GUIDES
    end
    local result
    for _, guide in ipairs(chain._routes.guides) do
        if guide.linkIndex == index then
            result = result or {}
            result[#result + 1] = guide
        end
    end
    return result or EMPTY_GUIDES
end

function routes.length(chain, index)
    local p = chain._particles[index].position
    local total = 0
    for _, g in ipairs(routes.onLink(chain, index)) do
        total = total+length(sub(g.position, p))
        p = g.position
    end
    return total+length(sub(chain._particles[index+1].position, p))
end

local function canMove(chain, g, new_index)
    if new_index<1 or new_index>#chain._restLengths then
        return false
    end
    -- Ordered guides may share a link, but never cross each other in material.
    for k, other in ipairs(chain._routes.guides) do
        if other == g then
            local before, after = chain._routes.guides[k-1], chain._routes.guides[k+1]
            if before and new_index<before.linkIndex or after and new_index>after.linkIndex then
                return false
            end
            break
        end
    end
    return true
end

local function movedAcross(chain, g, particle, index, new_index, position, from, to, extra)
    if not canMove(chain, g, new_index) then
        return false
    end
    local displacement = add(sub(particle.position, particle.previous), mul(from, extra or 0))
    particle.position = position
    particle.previous = sub(position, rotate(displacement, from, to))
    particle.renderPrevious = copy(position)
    g.linkIndex = new_index
    chain._collisionContacts[index] = nil
    chain._routes.contacts = {}
    chain._routes.migrations = chain._routes.migrations+1
    return true
end
-- Route inertia through a corner before any world sweep. Rotation preserves
-- speed; gravity and constraint work are still handled by the ordinary step.
function routes.afterIntegrate(chain)
    for _, guide in ipairs(chain._routes.guides) do
        guide.lambda = 0
        local link_index = guide.linkIndex
        local left, right = chain._particles[link_index], chain._particles[link_index+1]
        local left_direction, left_distance = unit(sub(left.previous, guide.position), guide.incoming)
        local right_direction, right_distance = unit(sub(right.previous, guide.position), guide.outgoing)
        local left_displacement = sub(left.position, left.previous)
        local right_displacement = sub(right.position, right.previous)
        local forward = dot(left_displacement, mul(left_direction, -1))
        local backward = dot(right_displacement, mul(right_direction, -1))
        if not left.pinned and left.inverseMass>0 and forward>left_distance+EPS then
            local delta = rotate(sub(left.position, guide.position), mul(left_direction, -1), right_direction)
            movedAcross(chain, guide, left, link_index, link_index-1, add(guide.position, delta), mul(left_direction, -1), right_direction)
        elseif not right.pinned and right.inverseMass>0 and backward>right_distance+EPS then
            local delta = rotate(sub(right.position, guide.position), mul(right_direction, -1), left_direction)
            movedAcross(chain, guide, right, link_index+1, link_index+1, add(guide.position, delta), mul(right_direction, -1), left_direction)
        end
    end
end

function routes.reconcileSides(chain)
    for _, guide in ipairs(chain._routes.guides) do
        for _ = 1, #chain._restLengths do
            local link_index = guide.linkIndex
            local left_particle, right_particle = chain._particles[link_index], chain._particles[link_index+1]
            local left_distance = dot(sub(left_particle.position, guide.position), guide.crossingNormal)
            local right_distance = dot(sub(right_particle.position, guide.position), guide.crossingNormal)
            local target
            if left_distance < -1e-5 and link_index>1 and not left_particle.pinned then
                target = link_index-1
            end
            if right_distance > 1e-5 and link_index<#chain._restLengths and not right_particle.pinned then
                target = link_index+1
            end
            if not target or not canMove(chain, guide, target) then
                break
            end
            guide.linkIndex = target
            chain._collisionContacts[link_index] = nil
            chain._collisionContacts[link_index+1] = nil
            chain._routes.contacts = {}
            chain._routes.migrations = chain._routes.migrations+1
        end
    end
end

function routes.solve(chain, index, constrain, counters)
    local guides = routes.onLink(chain, index)
    if #guides == 0 then
        return false
    end
    local left, right = chain._particles[index], chain._particles[index+1]
    local first, last = guides[1], guides[#guides]
    local left_direction, left_distance = unit(sub(left.position, first.position), first.incoming)
    local right_direction, right_distance = unit(sub(right.position, last.position), last.outgoing)
    local total = left_distance+right_distance
    for k = 2, #guides do
        total = total+length(sub(guides[k].position, guides[k-1].position))
    end
    local length_error = total-chain._restLengths[index]
    if math.abs(length_error)<EPS then
        return true
    end
    local left_weight = left.pinned and 0 or left.inverseMass
    local right_weight = right.pinned and 0 or right.inverseMass
    if left_weight+right_weight <= 0 then
        return true
    end
    local sign = length_error>0 and -1 or 1
    local left_motion, left_response = constrain(chain, left, index, mul(left_direction, sign), math.abs(length_error))
    local right_motion, right_response = constrain(chain, right, index+1, mul(right_direction, sign), math.abs(length_error))
    local effective_weight = left_weight*left_response+right_weight*right_response
    if effective_weight <= EPS then
        return true
    end
    local amount = math.abs(length_error)/effective_weight
    -- For restricted directions use bounded bisection on the actual two-leg
    -- length. Endpoints stop at closest approach; no linear amplification.
    if left_response<1-1e-8 or right_response<1-1e-8 then
        local upper = amount
        if length_error>0 then
            if left_weight>0 then
                upper = math.min(upper, left_distance/math.max(EPS, left_weight))
            end
            if right_weight>0 then
                upper = math.min(upper, right_distance/math.max(EPS, right_weight))
            end
        end
        local fixed = total-left_distance-right_distance
        local lower = 0
        for _ = 1, 24 do
            local midpoint = (lower+upper)*0.5
            local candidate = length(sub(add(left.position, mul(left_motion, midpoint*left_weight)), first.position))
                +length(sub(add(right.position, mul(right_motion, midpoint*right_weight)), last.position))+fixed
            if (candidate-chain._restLengths[index])*length_error>0 then
                lower = midpoint
            else
                upper = midpoint
            end
        end
        amount = (lower+upper)*0.5
    end
    local left_correction, right_correction = amount*left_weight, amount*right_weight
    local migrated = false
    if length_error>0 and left_response>1-1e-8 and left_correction>left_distance+EPS then
        local outgoing = #guides>1 and unit(sub(guides[2].position, first.position)) or right_direction
        local travel = left_correction-left_distance
        if #guides>1 then
            travel = math.min(travel, length(sub(guides[2].position, first.position)))
        end
        migrated = movedAcross(chain, first, left, index, index-1,
            add(first.position, mul(outgoing, travel)), mul(left_direction, -1), outgoing, left_distance+travel)
        if not migrated then
            left_correction = math.min(left_correction, left_distance)
        end
    end
    if not migrated and left_weight>0 then
        left.position = add(left.position, mul(left_motion, left_correction))
    end
    if not migrated and length_error > 0
        and right_response > 1 - 1e-8
        and right_correction > right_distance + EPS
    then
        local incoming = #guides>1 and unit(sub(guides[#guides-1].position, last.position)) or left_direction
        local travel = right_correction-right_distance
        if #guides>1 then
            travel = math.min(travel, length(sub(guides[#guides-1].position, last.position)))
        end
        migrated = movedAcross(chain, last, right, index+1, index+1,
            add(last.position, mul(incoming, travel)), mul(right_direction, -1), incoming, right_distance+travel)
        if not migrated and right_weight>0 then
            right.position = add(right.position, mul(right_motion, math.min(right_correction, right_distance)))
        end
    else
        if right_weight>0 then
            right.position = add(right.position, mul(right_motion, right_correction))
        end
    end
    for _, guide in ipairs(guides) do
        guide.lambda = (guide.lambda or 0)+length_error/effective_weight
    end
    return true
end

function routes.finishStep(chain)
    local step = chain._fixedStep
    for guide_index, guide in ipairs(chain._routes.guides) do
        local link_index = guide.linkIndex
        local left, right = chain._particles[link_index], chain._particles[link_index+1]
        local guides = routes.onLink(chain, link_index)
        local left_direction = unit(sub(left.position, guides[1].position), guides[1].incoming)
        local right_direction = unit(sub(right.position, guides[#guides].position), guides[#guides].outgoing)
        local before, after = chain._routes.guides[guide_index-1], chain._routes.guides[guide_index+1]
        local left_neighbor = before and before.linkIndex == link_index and before.position or left.position
        local right_neighbor = after and after.linkIndex == link_index and after.position or right.position
        local left_normal = unit(sub(left_neighbor, guide.position), guide.incoming)
        local right_normal = unit(sub(right_neighbor, guide.position), guide.outgoing)
        local left_weight = left.pinned and 0 or left.inverseMass
        local right_weight = right.pinned and 0 or right.inverseMass
        -- Verlet stores displacement per fixed step, not velocity. Positive
        -- slip is material moving from the left leg toward the right leg.
        local slip_distance = (
            dot(sub(right.position, right.previous), right_direction)
            - dot(sub(left.position, left.previous), left_direction)
        ) * 0.5
        local reaction = math.max(0, guide.lambda or 0)*length(add(left_normal, right_normal))
        if left_weight + right_weight > 0
            and guide.staticFriction > 0
            and math.abs(slip_distance) > EPS
            and reaction > 0
        then
            -- Position-level friction impulse opposes slip; reaction and
            -- impulse share mass * distance units, so the Coulomb ratio is
            -- independent of step duration. Tension below divides by step^2.
            local impulse = -4*slip_distance/(left_weight+right_weight)
            if math.abs(impulse)>guide.staticFriction*reaction then
                impulse = (impulse<0 and -1 or 1)*guide.dynamicFriction*reaction
            end
            if left_weight>0 then
                left.previous = add(left.previous, mul(left_direction, left_weight*impulse*0.5))
            end
            if right_weight>0 then
                right.previous = sub(right.previous, mul(right_direction, right_weight*impulse*0.5))
            end
            chain._routes.frictionApplications = chain._routes.frictionApplications+1
        end
        local material_coordinate = 0
        for k = 1, link_index-1 do
            material_coordinate = material_coordinate+chain._restLengths[k]
        end
        local path_length = routes.length(chain, link_index)
        local partial_length, previous = 0, left.position
        for _, waypoint in ipairs(guides) do
            partial_length = partial_length+length(sub(waypoint.position, previous))
            previous = waypoint.position
            if waypoint == guide then
                break
            end
        end
        material_coordinate = material_coordinate
            + chain._restLengths[link_index] * partial_length / math.max(EPS, path_length)
        if guide.materialCoordinate then
            local material_travel = math.abs(material_coordinate-guide.materialCoordinate)
            chain._routes.totalMaterialTravel = chain._routes.totalMaterialTravel+material_travel
            chain._routes.maxMaterialTravel = math.max(chain._routes.maxMaterialTravel, material_travel)
            -- Positive speed means material travels toward increasing link
            -- indices past the spatially fixed guide (world units/second).
            guide.slidingSpeed = (guide.materialCoordinate-material_coordinate)/step
        end
        guide.materialCoordinate = material_coordinate
        guide.tension = math.max(0, guide.lambda or 0)/(step*step)
    end
    for link_index, contacts in pairs(chain._routes.contacts) do
        for k = #contacts, 1, -1 do
            contacts[k].age = contacts[k].age-1
            if contacts[k].age <= 0 then
                table.remove(contacts, k)
            end
        end
        if #contacts == 0 then
            chain._routes.contacts[link_index] = nil
        end
    end
end

function routes.add(chain, id, index, position, static_friction, dynamic_friction)
    if #chain._routes.guides >= 4 then
        return nil, "guide_limit"
    end
    for _, g in ipairs(chain._routes.guides) do
        if g.id == id then
            return nil, "duplicate_guide"
        end
    end
    local entry = {id = id, linkIndex = index, position = copy(position),
        staticFriction = static_friction, dynamicFriction = dynamic_friction,
        incoming = unit(sub(chain._particles[index].position, position),
            unit(sub(chain._particles[math.max(1, index-1)].position, position), v(-1, 0, 0))),
        outgoing = unit(sub(chain._particles[index+1].position, position),
            unit(sub(chain._particles[math.min(#chain._particles, index+2)].position, position), v(1, 0, 0)))}
    entry.crossingNormal = unit(sub(entry.incoming, entry.outgoing))
    local at = #chain._routes.guides+1
    for k, g in ipairs(chain._routes.guides) do
        if g.linkIndex > index then
            at = k
            break
        end
        if g.linkIndex == index then
            return nil, "occupied_link"
        end
    end
    table.insert(chain._routes.guides, at, entry)
    chain._routes.contacts = {}
    chain._collisionContacts[index] = nil
    chain._collisionContacts[index+1] = nil
    return true
end

function routes.remove(chain, id)
    for k, g in ipairs(chain._routes.guides) do
        if g.id == id then
            table.remove(chain._routes.guides, k)
            chain._routes.contacts = {}
            return true
        end
    end
    return nil, "unknown_guide"
end

function routes.points(chain, points)
    local result, protected = {}, {}
    for i, p in ipairs(points) do
        result[#result+1] = copy(p)
        if i == 1 or i == #points then
            protected[#result] = true
        end
        for _, g in ipairs(routes.onLink(chain, i)) do
            result[#result+1] = copy(g.position)
            protected[#result] = true
        end
    end
    return result, protected
end
-- One world query per scheduled link. A routed link rotates its physical legs
-- so the intentionally blocked shortcut is never mistaken for penetration.
function routes.queryLeg(chain, index)
    if #chain._routes.guides == 0 then
        chain._routes.legCursors[index] = 1
        return {position = chain._particles[index].position, a = 1, b = 0},
            {position = chain._particles[index + 1].position, a = 0, b = 1}
    end
    local nodes = {{position = chain._particles[index].position, a = 1, b = 0}}
    for _, g in ipairs(routes.onLink(chain, index)) do
        nodes[#nodes+1] = {position = g.position, a = 0, b = 0}
    end
    nodes[#nodes+1] = {position = chain._particles[index+1].position, a = 0, b = 1}
    local cursor = (chain._routes.legCursors[index] or 0)%(#nodes-1)+1
    chain._routes.legCursors[index] = cursor
    return nodes[cursor], nodes[cursor+1]
end

function routes.rememberContact(chain, index, left, right, point, normal, u, radius, cache_steps)
    local a = left.a*(1-u)+right.a*u
    local b = left.b*(1-u)+right.b*u
    local position = add(mul(left.position, 1-u), mul(right.position, u))
    local fixed = sub(sub(position, mul(chain._particles[index].position, a)), mul(chain._particles[index+1].position, b))
    -- Fresh first-hit queries replace the prior contact on this same leg.
    local contacts = chain._routes.contacts[index] or {}
    local entry = {a = a, b = b, fixed = fixed, point = copy(point), normal = copy(normal), age = cache_steps+1,
        origin = copy(position), leftOrigin = copy(chain._particles[index].position),
        rightOrigin = copy(chain._particles[index+1].position),
        locality = math.max(radius*2, chain._restLengths[index]*0.25, 1e-4)}
    local replaced = false
    for k, c in ipairs(contacts) do
        if dot(c.normal, normal) > 0.9 then
            contacts[k] = entry
            replaced = true
            break
        end
    end
    if not replaced then
        if #contacts == 2 then
            table.remove(contacts, 1)
        end
        contacts[#contacts+1] = entry
    end
    chain._routes.contacts[index] = contacts
end
-- Bound each endpoint's cumulative displacement within the cached contact's
-- local region. Tiny barycentric coefficients must not amplify a small gap
-- into an unbounded endpoint correction.
local function limitContactImpulse(impulse, particle, weight, coefficient, origin, contact)
    local response = weight * coefficient
    if response <= EPS then
        return impulse
    end
    local used = dot(sub(particle.position, origin), contact.normal)
    return math.min(impulse, math.max(0, contact.locality - used) / response)
end

local function applyContactCorrection(particle, weight, coefficient, normal, impulse)
    local correction = mul(normal, impulse * weight * coefficient)
    particle.position = add(particle.position, correction)
    particle.previous = add(particle.previous, correction)
end

function routes.projectContacts(chain, counters)
    if next(chain._routes.contacts) == nil then
        return
    end
    -- Keep material-link order deterministic when adjacent contacts interact.
    for index = 1, #chain._restLengths do
        for _, contact in ipairs(chain._routes.contacts[index] or EMPTY_GUIDES) do
            local left, right = chain._particles[index], chain._particles[index + 1]
            local left_weight = left.pinned and 0 or left.inverseMass
            local right_weight = right.pinned and 0 or right.inverseMass
            local effective_weight = left_weight * contact.a * contact.a
                + right_weight * contact.b * contact.b
            local position = add(contact.fixed, add(
                mul(left.position, contact.a), mul(right.position, contact.b)
            ))
            -- Negative gap is penetration; the normal points out of the surface.
            local gap = dot(sub(position, contact.point), contact.normal)
            local drift = sub(position, contact.origin)
            local tangent = sub(drift, mul(contact.normal, dot(drift, contact.normal)))
            if length(tangent) > contact.locality then
                contact.age = 0
            end
            if contact.age > 0 and gap < 0 and effective_weight > EPS then
                local requested = -gap / effective_weight
                local impulse = limitContactImpulse(requested, left, left_weight,
                    contact.a, contact.leftOrigin, contact)
                impulse = limitContactImpulse(impulse, right, right_weight,
                    contact.b, contact.rightOrigin, contact)
                if impulse < requested then
                    chain._routes.contactClamps = chain._routes.contactClamps + 1
                end
                applyContactCorrection(left, left_weight, contact.a, contact.normal, impulse)
                applyContactCorrection(right, right_weight, contact.b, contact.normal, impulse)
                local inward = dot(add(
                    mul(sub(left.position, left.previous), contact.a),
                    mul(sub(right.position, right.previous), contact.b)
                ), contact.normal)
                if inward < 0 then
                    left.previous = add(left.previous,
                        mul(contact.normal, inward * left_weight * contact.a / effective_weight))
                    right.previous = add(right.previous,
                        mul(contact.normal, inward * right_weight * contact.b / effective_weight))
                end
                if counters then
                    counters.cachedProjections = counters.cachedProjections + 1
                    counters.maxCachedProjection = math.max(counters.maxCachedProjection, -gap)
                end
            end
        end
    end
end

return routes
