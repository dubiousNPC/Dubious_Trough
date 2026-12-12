---@omw-context none
local errors = require("scripts.RopeArrow.shared.errors").new()

-- One bounded search at construction. This selects material length, never a
-- solver pin or a player destination. Every route chord is swept independently
-- of the later initial-particle sweep.
local physics = require("scripts.RopeArrow.shared.ropePhysics")
local provider = require("scripts.ArrowStick.anchorProvider")
local deployment = {
    MAX_COLUMNS = 16,
    MAX_QUERIES = 96,
    -- OpenMW 0.51 components/misc/constants.hpp and isWalkableSlope in
    -- apps/openmw/mwphysics/movementsolver.hpp (strictly less than 46 degrees).
    MIN_WALKABLE_NORMAL_Z = math.cos(math.rad(46)),
    SUPPORT_RADIUS = 16,
    ROUTE_OUTSET = 4,
    END_SLACK = 24,
}

local function field(value, key)
    if type(value) == "table" then return rawget(value, key) end
    if type(value) == "userdata" then return value[key] end
end
local function point(value) return provider.plainVector(value) end
local function distance(a, b)
    return math.sqrt((a.x-b.x)^2 + (a.y-b.y)^2 + (a.z-b.z)^2)
end
local function normal(value)
    local p = point(value)
    if not p then return nil end
    local size = math.sqrt(p.x*p.x + p.y*p.y + p.z*p.z)
    if size < 1e-12 then return nil end
    return { x=p.x/size, y=p.y/size, z=p.z/size }
end
function deployment.isWalkable(value)
    local n = normal(value)
    return n ~= nil and n.z > deployment.MIN_WALKABLE_NORMAL_Z
end

function deployment.select(params)
    local anchor, origin = params.anchor, params.origin
    local maximum = params.maximumLength
    local diagnostics = { policy="terrain_below", queries=0, columns=0 }
    local function finish(endpoint, rope_length, reason)
        diagnostics.reason = reason
        diagnostics.endpoint = endpoint and point(endpoint) or nil
        diagnostics.ropeLength = rope_length
        return diagnostics
    end
    local function fallback(reason)
        diagnostics.policy = "full_length_fallback"
        return finish(nil, maximum, reason)
    end
    local hit = params.initialHit
    local function dry(p)
        return type(params.waterLevel) ~= "number" or p.z > params.waterLevel
    end
    local initial_ground = point(field(hit, "hitPos"))
    if params.hitCategory ~= "terrain" or field(hit, "hit") ~= true
        or (initial_ground and dry(initial_ground)
            and deployment.isWalkable(field(hit, "hitNormal"))) then
        return finish(params.initialEndpoint,
            math.min(maximum, distance(anchor, params.initialEndpoint)), "terrain_below")
    end

    local firing = point(params.firingPosition)
    if not firing then return fallback("missing_firing_position") end
    local dx, dy = firing.x-origin.x, firing.y-origin.y
    local horizontal = math.sqrt(dx*dx + dy*dy)
    if horizontal < 1 then return fallback("no_horizontal_search") end
    local reach = math.min(horizontal, maximum)
    dx, dy = dx/horizontal, dy/horizontal
    local columns = math.min(deployment.MAX_COLUMNS, math.max(1, math.ceil(reach/32)))
    local exhausted = false
    local function query(callback, a, b, radius)
        if diagnostics.queries >= deployment.MAX_QUERIES then
            exhausted = true
            return nil
        end
        diagnostics.queries = diagnostics.queries + 1
        local ok, result = errors:attempt("ropeDeployment.query", callback, a, b, radius)
        return ok and result or nil
    end
    local function clear(a, b, radius)
        if distance(a, b) < 1e-6 then return true end
        local ray = query(params.castStatic, a, b, radius)
        -- An explicit miss is the only acceptance. Bad hits/exceptions must
        -- never turn into a claimed clear route.
        return field(ray, "hit") == false
    end
    local function terrain(x, y)
        local top = { x=x, y=y, z=math.max(anchor.z, origin.z)+64 }
        local bottom = { x=x, y=y, z=anchor.z-maximum }
        local ray = query(params.castTerrain, top, bottom, 0)
        if field(ray, "hit") ~= true then return nil end
        local p, n = point(field(ray, "hitPos")), normal(field(ray, "hitNormal"))
        if not p or not n or n.z <= 0 or p.z > top.z or p.z < bottom.z
            or math.abs(p.x-x) > 0.01 or math.abs(p.y-y) > 0.01 then return nil end
        return p, n
    end
    local function standingArea(p)
        if not dry(p) then return false end
        local r = deployment.SUPPORT_RADIUS
        for _, offset in ipairs({{r,0},{-r,0},{0,r},{0,-r}}) do
            local support, n = terrain(p.x+offset[1], p.y+offset[2])
            if not support or not dry(support) or not deployment.isWalkable(n)
                or math.abs(support.z-p.z) > r*math.tan(math.rad(46)) then return false end
        end
        local foot = {x=p.x,y=p.y,z=p.z+r/deployment.MIN_WALKABLE_NORMAL_Z+1}
        return clear(foot, {x=p.x,y=p.y,z=p.z+112}, r)
    end

    local previous = origin
    local route_length = distance(anchor, origin)
    -- The ordinary origin check still runs in PLAYER before construction.
    -- Preserve intermediate stations even when their slope is not walkable.
    for index = 1, columns do
        diagnostics.columns = index
        local along = reach*index/columns
        local p, n = terrain(origin.x+dx*along, origin.y+dy*along)
        if p then
            assert(n) -- terrain returns a point only with a valid normal.
            local target = {x=p.x+n.x*deployment.ROUTE_OUTSET,
                y=p.y+n.y*deployment.ROUTE_OUTSET, z=p.z+n.z*deployment.ROUTE_OUTSET}
            local span = distance(previous, target)
            if not clear(previous, target, physics.COLLISION_RADIUS) then
                -- A descending shelf can cut the direct chord. Try one
                -- conservative elbow above its lower station, checking both legs.
                local elbow = {x=target.x,y=target.y,z=previous.z}
                if target.z > previous.z
                    or not clear(previous, elbow, physics.COLLISION_RADIUS)
                    or not clear(elbow, target, physics.COLLISION_RADIUS) then
                    return fallback(exhausted and "query_budget" or "route_blocked")
                end
                span = distance(previous, elbow) + distance(elbow, target)
            end
            route_length = route_length + span
            if route_length + deployment.END_SLACK > maximum then
                return fallback("route_too_long")
            end
            previous = target
            if p.z < anchor.z and deployment.isWalkable(n) and standingArea(p) then
                diagnostics.policy = "walkable_terrain"
                return finish(target, route_length+deployment.END_SLACK, "walkable_area")
            end
        end
        if exhausted then return fallback("query_budget") end
    end
    return fallback("no_walkable_area")
end

deployment.lastError = function() return errors:snapshot() end
return deployment
