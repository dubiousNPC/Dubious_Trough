---@omw-context none

-- One thin visual ray supplements each physical sweep. This is a crossing
-- approximation, not a visual sphere sweep or a general inside/outside test.
local physics = require("scripts.RopeArrow.shared.ropePhysics")
local Contacts = {}
Contacts.__index = Contacts
-- rest: F15's admission (the route and up to 32 witnesses in two domains,
-- about 207 queries) and the sleeping audit (at most 8 a frame).
Contacts.LIMITS = { build = 384, solve = 1152, guides = 240, publication = 512, rest = 256 }
Contacts.MAX_SUPPORTS = 128
Contacts.MAX_CERTIFICATION_AGE = 0.1
-- Deadline for recertifying a frozen mounted route. PLAYER checks it before the
-- mounted controller runs in the same frame, so observed ages stay below it.
Contacts.MOUNTED_RECERTIFICATION_INTERVAL = 1 / 30
assert(Contacts.MOUNTED_RECERTIFICATION_INTERVAL < Contacts.MAX_CERTIFICATION_AGE,
    "mounted recertification must fit inside the certification age")
Contacts.MAX_FRAME_QUERIES = 512
-- The terrain witness is a small sphere, not a ray. Bullet's heightfield ray
-- splits each quad along the other diagonal from its sweeps and from OpenMW's
-- drawn terrain (btHeightfieldTerrainShape.cpp 429 and 673, Bullet 3.24); at
-- rope 23's last link they met the ground 1.85 apart (#20, live check 7).
-- OpenMW casts a sphere for any radius above 0.
Contacts.TERRAIN_WITNESS_RADIUS = 0.1
local EPSILON = 1e-6
local function add(a, b, amount)
    return { x = a.x + b.x * amount, y = a.y + b.y * amount, z = a.z + b.z * amount }
end
local function sub(a, b) return { x = a.x-b.x, y = a.y-b.y, z = a.z-b.z } end
local function dot(a, b) return a.x*b.x + a.y*b.y + a.z*b.z end
local function normal(value)
    local p = physics.point(value)
    if not p then return nil end
    local size = math.sqrt(dot(p, p))
    if size <= EPSILON then return nil end
    return { x=p.x/size, y=p.y/size, z=p.z/size }
end
local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = copy(item) end
    return result
end

function Contacts.new(dependencies)
    return setmetatable({ dependencies=dependencies, epoch=0, supports={},
        totals={physical=0, render=0, terrain=0, hits=0, misses=0, unknown=0, exhausted=0,
            reusedPhysical=0, reusedRender=0, reusedTerrain=0,
            renderAfterPhysicalUnknown=0, renderAfterPhysicalBlocker=0, unresolved=0, kept=0},
        frame=nil, purpose="build" }, Contacts)
end
function Contacts:reset()
    self.epoch = self.epoch + 1
    self.supports = {}
    self.frameQueries = self.frame and {} or nil
    self.frameQueryCount = 0
    self.invalidated = nil
end
function Contacts:beginFrame()
    assert(self.frame == nil, "render contact frame already open")
    self.frame = { physical=0, render=0, terrain=0, hits=0, misses=0, unknown=0,
        exhausted=0, reusedPhysical=0, reusedRender=0, reusedTerrain=0,
        renderAfterPhysicalUnknown=0, renderAfterPhysicalBlocker=0, unresolved=0, kept=0,
        purposes={}, purposeDomains={} }
    self.frameQueries, self.frameQueryCount = {}, 0
end
function Contacts:endFrame()
    self.lastFrame, self.frame = self.frame, nil
    self.frameQueries, self.frameQueryCount = nil, 0
end
function Contacts:setPurpose(purpose)
    assert(Contacts.LIMITS[purpose], "unknown render contact purpose")
    self.purpose = purpose
end
function Contacts:count(key)
    self.frame[key] = self.frame[key] + 1
    self.totals[key] = self.totals[key] + 1
end
-- Every refused answer counts once as unknown, keeps its reason as the last
-- one (a diagnostic only), and returns a record of its cause: its kind,
-- "unknown" (a retry may answer), "blocked" (a definite refusal) or "fault",
-- with the query domain, object and position when there are any. Policy reads
-- the record, never lastReason (B28, revision 3's R3.3).
function Contacts:refuse(reason, kind, detail)
    self:count("unknown")
    self.lastReason = reason
    detail = detail or {}
    detail.kind = kind
    return nil, reason, detail
end
function Contacts:unknown(reason, detail) return self:refuse(reason, "unknown", detail) end
function Contacts:fault(reason, detail) return self:refuse(reason, "fault", detail) end
function Contacts:query(kind, from, to, radius)
    assert(self.frame, "combined contact query outside PLAYER onFrame")
    -- The owner's active-area check and failure latch come before the budget
    -- and before a cached result (persistence design 10.2, T2 and U1).
    if self.dependencies.admit then
        local admitted, refusal = self.dependencies.admit(kind, from, to, radius)
        if not admitted then return self:unknown(refusal, { domain=kind }) end
    end
    local used = self.frame.purposes[self.purpose] or 0
    if used >= Contacts.LIMITS[self.purpose] then
        self:count("exhausted")
        return self:unknown("query_budget_" .. self.purpose, { domain=kind })
    end
    -- OpenMW applies queued world mutations after this synchronous onFrame
    -- phase. Reuse only an identical domain, endpoints and radius in that phase.
    -- Reset also drops entries if chain/ignore identity changes mid-handler.
    local key = string.format("%s:%.17g:%.17g:%.17g:%.17g:%.17g:%.17g:%.17g", kind,
        from.x, from.y, from.z, to.x, to.y, to.z, radius or 0)
    if radius == nil then key = key .. ":default" end
    local previous = self.frameQueries[key]
    if previous then
        self:count(kind == "physical" and "reusedPhysical" or kind == "render" and "reusedRender" or "reusedTerrain")
        return previous
    end
    self.frame.purposes[self.purpose] = used + 1
    local domains = self.frame.purposeDomains[self.purpose]
    if not domains then
        domains = { physical=0, render=0, terrain=0 }
        self.frame.purposeDomains[self.purpose] = domains
    end
    domains[kind] = domains[kind] + 1
    self:count(kind)
    -- A dependency that cannot answer says why (query_failed): a fault, never
    -- an ordinary unknown.
    local result, failure = self.dependencies[kind](from, to, radius)
    if not result or type(result.hit) ~= "boolean" then
        return self:fault(failure or "missing_query", { domain=kind })
    end
    self:count(result.hit and "hits" or "misses")
    -- This retains raw engine responses, not clearance decisions. Contact
    -- classification, side, support identity and corrections still run per use.
    -- Absence/malformed geometry is never cached as an explicit miss.
    if self.frameQueryCount < Contacts.MAX_FRAME_QUERIES
        and (not result.hit or physics.point(result.hitPos) and normal(result.hitNormal)) then
        self.frameQueries[key] = result
        self.frameQueryCount = self.frameQueryCount + 1
    end
    return result
end
function Contacts:validSupports()
    for _, support in pairs(self.supports) do
        if self.dependencies.stamp(support.object) ~= support.stamp then
            self.invalidated = "support_changed"
            return false
        end
    end
    return true
end
function Contacts:remember(object)
    if not object then return true end
    local stamp = self.dependencies.stamp(object)
    if not stamp then return nil, "invalid_support" end
    -- Native queries can return distinct Lua userdata wrappers for one object.
    -- Table keys must use its runtime id, not wrapper address or record id.
    local identity = object.id
    if type(identity) ~= "string" then return nil, "invalid_support_identity" end
    local previous = self.supports[identity]
    if previous and previous.stamp ~= stamp then
        self.invalidated = "support_changed"
        return nil, self.invalidated
    end
    if not previous then
        local count = 0
        for _ in pairs(self.supports) do count = count + 1 end
        if count >= Contacts.MAX_SUPPORTS then return nil, "support_limit" end
        self.supports[identity] = { object=object, stamp=stamp }
    end
    return true
end

function Contacts:contact(result, provenance, from, to, radius, reference)
    if not result.hit then return false end
    local position, direction = physics.point(result.hitPos), normal(result.hitNormal)
    if not position or not direction then return self:fault("invalid_contact", { domain=provenance }) end
    local travel = sub(to, from)
    local squared = dot(travel, travel)
    if squared <= physics.MIN_SWEEP_LENGTH_SQUARED then return self:fault("zero_length_query") end
    local progress = dot(sub(position, from), travel) / squared
    local closest = add(from, travel, math.max(0, math.min(1, progress)))
    -- Bullet supplies an obstacle point, possibly off the center segment by
    -- the sphere radius. OSG supplies a point on the thin finite segment.
    local tolerance = provenance == "physical" and radius + 0.01 or 0.01
    if physics.distance(position, closest) > tolerance then
        return self:fault("off_segment_contact", { domain=provenance })
    end
    -- A Container or Activator does not walk away, so an optional build gate
    -- may count it as definite (B28, L1); harvesting and animation change it
    -- in place, so it is never a support. Its geometry decides below.
    local nonStatic = result.hitObject ~= nil and not self.dependencies.static(result.hitObject)
    local fixed = nonStatic and self.dependencies.fixed and self.dependencies.fixed(result.hitObject) or nil
    if nonStatic and not fixed then
        return self:unknown("transient_obstruction", { domain=provenance, object=result.hitObject,
            position=position })
    end
    if result.hitObject and not fixed then
        local accepted, reason = self:remember(result.hitObject)
        if not accepted then
            local detail = { domain=provenance, object=result.hitObject, position=position }
            if reason == "support_limit" then return self:unknown(reason, detail) end
            return self:fault(reason, detail)
        end
    elseif not result.hitObject and provenance == "render" then
        local witness, witnessReason, witnessDetail = self:query("terrain", from, to,
            Contacts.TERRAIN_WITNESS_RADIUS)
        -- A witness that could not answer keeps its own cause.
        if not witness then return nil, witnessReason, witnessDetail end
        local witnessPosition = witness.hit and physics.point(witness.hitPos)
        local witnessNormal = witness.hit and normal(witness.hitNormal)
        if not witnessPosition or not witnessNormal or physics.distance(position, witnessPosition) > 1
            or math.abs(dot(direction, witnessNormal)) < 0.99 then
            return self:refuse("unverified_objectless_render_hit", "blocked", { domain="render",
                position=position })
        end
        provenance = "render_terrain"
    end
    local side = dot(sub(reference or from, position), direction)
    if math.abs(side) <= EPSILON then
        return self:unknown("ambiguous_contact_side", { domain=provenance, position=position,
            object=fixed and result.hitObject or nil, fixed=fixed })
    end
    -- The normalized normal as reported, before it is turned to the start:
    -- its sign against the line is the face's winding (B28, L5b).
    local wound = direction
    if side < 0 then direction = add({x=0,y=0,z=0}, direction, -1) end
    local startDistance = dot(sub(from, position), direction)
    local velocity = dot(travel, direction)
    if fixed then
        -- A harmless leaving contact is no obstacle, as with a Static; any
        -- other is an unknown that the gates count as definite.
        if startDistance >= radius - EPSILON and velocity >= -EPSILON then return false end
        return self:unknown("transient_obstruction", { domain=provenance, object=result.hitObject,
            position=position, fixed=true })
    end
    local clearance = radius
    local centerProgress = velocity < -EPSILON and (clearance-startDistance)/velocity or progress
    return { position=position, normal=direction, object=result.hitObject,
        identity=result.hitObject and result.hitObject.id or nil,
        provenance=provenance, epoch=self.epoch, centerProgress=centerProgress,
        clearance=clearance, startDistance=startDistance, velocity=velocity, side=side, wound=wound }
end

local function leaving(contact, radius)
    return contact.startDistance >= radius-EPSILON and contact.velocity >= -EPSILON
end

-- blockingOnly declares that the caller reduces the result to blocked or clear.
function Contacts:cast(from, to, radius, reference, blockingOnly)
    assert(self.frame, "combined contact query outside PLAYER onFrame")
    if self.invalidated then return self:fault(self.invalidated) end
    if not physics.point(from) or not physics.point(to) then return self:fault("invalid_segment") end
    radius = radius or physics.COLLISION_RADIUS
    if physics.distance(from, to) <= 1e-4 then return self:fault("zero_length_query") end
    local physical, physicalReason, physicalDetail = self:query("physical", from, to, radius)
    if not physical then return nil, physicalReason, physicalDetail end
    local renderCalls = self.frame.render
    local visual, visualReason, visualDetail = self:query("render", from, to, 0)
    if not visual then return nil, visualReason, visualDetail end
    -- Measurement only; query order is unchanged. An engine render ray cannot
    -- change the answer after an unknown physical result, nor a blocked/clear
    -- answer after a non-leaving physical blocker (non-static hits are unknown).
    local renderIssued = self.frame.render > renderCalls
    local constraints = {}
    for _, item in ipairs({ {physical,"physical"}, {visual,"render"} }) do
        local contact, reason, detail = self:contact(item[1], item[2], from, to, radius, reference)
        if contact == nil then
            if item[2] == "physical" and renderIssued then self:count("renderAfterPhysicalUnknown") end
            return nil, reason, detail
        end
        if contact then
            if item[2] == "physical" and renderIssued and blockingOnly and not leaving(contact, radius) then
                self:count("renderAfterPhysicalBlocker")
            end
            constraints[#constraints+1] = contact
        end
    end
    -- A harmless origin contact in one domain must not hide a blocker in the
    -- other. Order center-plane entry, never raw sphere/ray hit distances.
    local selected
    for _, contact in ipairs(constraints) do
        if not leaving(contact, radius) and (not selected or contact.centerProgress < selected.centerProgress) then
            selected = contact
        end
    end
    -- Result contract for the geometry helpers. Physical plainRay results set
    -- neither property and carry no evidence.
    -- normalOriented: hitNormal already faces the reference side; do not flip it.
    -- blockingResolved: both domains' leaving contacts are excluded, so hit alone
    -- answers a blocked-or-clear chord question.
    -- evidence: the selected contact's identity, provenance and epoch.
    if not selected then
        return { hit=false, constraints=constraints, normalOriented=true, blockingResolved=true }
    end
    return { hit=true, hitPos=selected.position, hitNormal=selected.normal,
        hitObject=selected.object, evidence=selected, constraints=constraints,
        normalOriented=true, blockingResolved=true }
end

-- B28's L5b (revision 6, R6.2 to R6.4): the feet stand 1 above the floor, so
-- they can start inside a rug that collides with the camera only. On a seed
-- line from the feet, a rendering hit on a valid Static that the line meets
-- from behind by its winding, within NEAR_FEET_REACH of the feet, is passed,
-- at most NEAR_FEET_PASSES times. A bounded exception: winding does not say
-- which side is drawn (review 07, R5-1). The physical sweep runs once over the
-- whole line; only the rendering query goes on, NEAR_FEET_STEP along the line
-- past each passed hit. Each pass is recorded on the result or the refusal.
-- Every hit is classified at the caller's radius, as cast does, so a line
-- with nothing to pass answers exactly as cast (review 08, C4-1).
Contacts.NEAR_FEET_REACH = 2
Contacts.NEAR_FEET_STEP = 0.01
Contacts.NEAR_FEET_PASSES = 2

function Contacts:castFromFeet(from, to, radius, feet)
    assert(self.frame, "combined contact query outside PLAYER onFrame")
    if self.invalidated then return self:fault(self.invalidated) end
    if not physics.point(from) or not physics.point(to) or not physics.point(feet) then
        return self:fault("invalid_segment")
    end
    radius = radius or physics.COLLISION_RADIUS
    local span = physics.distance(from, to)
    if span <= 1e-4 then return self:fault("zero_length_query") end
    local physical, physicalReason, physicalDetail = self:query("physical", from, to, radius)
    if not physical then return nil, physicalReason, physicalDetail end
    local renderCalls = self.frame.render
    local visual, visualReason, visualDetail = self:query("render", from, to, 0)
    if not visual then return nil, visualReason, visualDetail end
    local blocker, blockerReason, blockerDetail = self:contact(physical, "physical", from, to, radius)
    if blocker == nil then
        if self.frame.render > renderCalls then self:count("renderAfterPhysicalUnknown") end
        return nil, blockerReason, blockerDetail
    end
    if blocker and leaving(blocker, radius) then blocker = false end
    local direction = { x=(to.x-from.x)/span, y=(to.y-from.y)/span, z=(to.z-from.z)/span }
    local passes, start, previous = {}, from, -math.huge
    local function refusal(reason, kind, detail)
        detail = detail or {}
        detail.passes = passes
        if kind then return self:refuse(reason, kind, detail) end
        return nil, reason, detail
    end
    local render
    while true do
        local contact, reason, detail = self:contact(visual, "render", start, to, radius)
        if contact == nil then return refusal(reason, nil, detail) end
        if not contact then render = false; break end
        local along = dot(sub(contact.position, from), direction)
        local where = { domain="render", object=contact.object, position=contact.position }
        -- A continuation's hit short of its start is no progress, even one
        -- the contact model would call leaving (R6.3).
        if along < previous + Contacts.NEAR_FEET_STEP then return refusal("near_feet_no_progress", "blocked", where) end
        if leaving(contact, radius) then render = false; break end
        if not (contact.object ~= nil and self.dependencies.static(contact.object) and contact.side < 0
            and physics.distance(contact.position, feet) <= Contacts.NEAR_FEET_REACH) then
            render = contact
            break
        end
        if #passes >= Contacts.NEAR_FEET_PASSES then return refusal("near_feet_pass_limit", "blocked", where) end
        passes[#passes+1] = { object=contact.object, identity=contact.identity, name=tostring(contact.object),
            position=contact.position, normal=contact.wound, distance=physics.distance(contact.position, feet) }
        previous = along
        -- Never past the target: the rest of the line holds nothing to see.
        if along + Contacts.NEAR_FEET_STEP >= span then render = false; break end
        start = add(from, direction, along + Contacts.NEAR_FEET_STEP)
        visual, visualReason, visualDetail = self:query("render", start, to, 0)
        if not visual then return refusal(visualReason, nil, visualDetail) end
    end
    local constraints, selected = {}, nil
    if blocker then
        constraints[#constraints+1] = blocker
        selected = blocker
    end
    if render then
        -- Its entry as a fraction of the whole line, from its fraction of the
        -- continued segment, comparable with the physical one.
        local offset = dot(sub(start, from), direction)
        render.centerProgress = (offset + render.centerProgress * (span - offset)) / span
        constraints[#constraints+1] = render
        if not selected or render.centerProgress < selected.centerProgress then selected = render end
    end
    if not selected then
        return { hit=false, constraints=constraints, normalOriented=true, blockingResolved=true, passes=passes }
    end
    return { hit=true, hitPos=selected.position, hitNormal=selected.normal,
        hitObject=selected.object, evidence=selected, constraints=constraints,
        normalOriented=true, blockingResolved=true, passes=passes }
end

-- Every correction is queried again from certified history, so projecting
-- away from a trunk cannot silently put the point through a different wall.
function Contacts:motion(exterior, target, radius)
    if not exterior then return self:fault("missing_exterior_history") end
    if physics.distance(exterior, target) <= 1e-4 then return target end
    -- The last correcting contact, and the first physical one: a physical
    -- face that corrected the motion blocks it in either mode (B28, RR2).
    local candidate, lastContact, physicalContact = target, nil, nil
    for _ = 1, 3 do
        local ray, reason, detail = self:cast(exterior, candidate, radius + physics.COLLISION_SKIN, exterior)
        if not ray then return nil, reason, detail end
        if not ray.hit then return candidate, lastContact, physicalContact end
        for _, contact in ipairs(ray.constraints) do
            local deficit = radius + physics.COLLISION_SKIN
                - dot(sub(candidate, contact.position), contact.normal)
            if deficit > 0 then
                candidate = add(candidate, contact.normal, deficit + 0.001)
                lastContact = contact
                if contact.provenance == "physical" then physicalContact = physicalContact or contact end
            end
        end
        if physics.distance(target, candidate) > physics.MAX_COLLISION_CORRECTION then
            return self:fault("suspicious_correction")
        end
    end
    -- F15 revision 10 (A1): a crease's faces can push the candidate into each
    -- other past three passes. A union that corrected keeps its last candidate,
    -- a partial iterate the next step's planes and query act on, rather than
    -- leaving the point where the solver put it; one that corrected nothing
    -- stays a refusal.
    self:count("unresolved")
    if not lastContact then return self:fault("unresolved_contact_union") end
    self:count("kept")
    return candidate, lastContact, physicalContact
end
-- A corrected motion is not clear: its record names the correcting contact,
-- a physical one if any corrected it, so a physical blocker is told from a
-- rendering one (B28, review C5 and RR2).
function Contacts:clearMotion(exterior, target, radius)
    local corrected, contactOrReason, physicalOrDetail = self:motion(exterior, target, radius)
    if not corrected then return nil, contactOrReason, physicalOrDetail end
    if physics.distance(corrected, target) <= 1e-4 then return true end
    local contact = physicalOrDetail or contactOrReason
    return false, nil, { kind="blocked", domain=contact and contact.provenance,
        object=contact and contact.object, position=contact and contact.position }
end

-- How far the ray origin may lie off the shot line: the distance Arrow
-- Stick's renderImpact lets an impact lie off its ray.
Contacts.RAY_ORIGIN_TOLERANCE = 1

local function supportKeys(supports)
    local keys = {}
    for identity in pairs(supports) do keys[identity] = true end
    return keys
end
-- A candidate that proves nothing must not leave supports whose later change
-- would reset the rope.
function Contacts:dropSupportsSince(keys)
    for identity in pairs(self.supports) do
        if not keys[identity] then self.supports[identity] = nil end
    end
end

-- One line of the proof: clear, blocked (by what, where), unknown (why) or a
-- fault. A Container or Activator blocks the line (B28, L1).
-- feet, on the seed's two lines that start at the feet, allows L5b's passes
-- (castFromFeet); the record keeps them, whatever the answer.
function Contacts:proofLine(from, to, radius, feet)
    local ray, reason, detail
    if feet then
        ray, reason, detail = self:castFromFeet(from, to, radius, feet)
    else
        ray, reason, detail = self:cast(from, to, radius)
    end
    local passes = ray and ray.passes or detail and detail.passes or nil
    if ray and not ray.hit then return { from=from, to=to, result="clear", passes=passes } end
    if ray then
        local evidence = ray.evidence
        return { from=from, to=to, result="blocked", object=ray.hitObject, position=ray.hitPos,
            domain=evidence and evidence.provenance, passes=passes }
    end
    detail = assert(detail, "a refusal carries its record")
    local result = (detail.kind == "blocked" or detail.fixed) and "blocked" or detail.kind
    return { from=from, to=to, result=result, reason=reason, detail=detail, object=detail.object,
        position=detail.position, domain=detail.domain, passes=passes }
end

-- The camera Arrow Stick's rays left from, when the knot lies ahead of it on
-- the shot line.
local function rayOrigin(descriptor, attachment)
    local origin = physics.point(descriptor.rayOrigin)
    if not origin then return nil, "no_ray_origin" end
    local direction = assert(normal(descriptor.shotDirection))
    local offset = sub(attachment, origin)
    local along = dot(offset, direction)
    local lateral = add(offset, direction, -along)
    if along <= EPSILON or math.sqrt(dot(lateral, lateral)) > Contacts.RAY_ORIGIN_TOLERANCE + EPSILON then
        return nil, "ray_origin_off_line", origin
    end
    return origin
end

-- The arrow's route: from the feet up to the camera, then along the arrow to
-- the knot. The camera counts only through that first line (B28, F1): a
-- camera inside a mesh with the knot sees nothing between them. Both lines
-- are as thin as the arrow's rays, which found the second clear (B28, L2);
-- the rope's own room at the knot is checked at its radius after the seed.
function Contacts:arrowRoute(descriptor, firing, attachment)
    local origin, skipped, offLine = rayOrigin(descriptor, attachment)
    if not origin then return { result="skipped", reason=skipped, origin=offLine } end
    -- Checked before any query: a refused query would fail the whole build.
    local inside = self.dependencies.inside
    if inside and not (inside(firing, origin, 0) and inside(origin, attachment, 0)) then
        return { result="skipped", reason="arrow_route_outside_area", origin=origin }
    end
    local transfer = self:proofLine(firing, origin, 0, firing)
    if transfer.result ~= "clear" then
        return { result=transfer.result, reason=transfer.reason, detail=transfer.detail, origin=origin,
            transfer=transfer }
    end
    local approach = self:proofLine(origin, attachment, 0)
    return { result=approach.result, reason=approach.reason, detail=approach.detail, origin=origin,
        transfer=transfer, approach=approach }
end

-- The seed's own record: the gate's stage, kept with the line's cause.
local function seedRefusal(line)
    local detail = {}
    for key, value in pairs(line.detail or {}) do detail[key] = value end
    detail.kind = line.result == "fault" and "fault" or line.result == "blocked" and "blocked" or "unknown"
    detail.stage, detail.gate = "seed", true
    return nil, line.reason, detail
end

-- The firing position is the initial exterior assumption. Verify the approach
-- to the shaft, from it or along the arrow's route, and a matching impact
-- witness before admitting a new chain. There is no engine visual containment
-- oracle for a shooter inside a mesh. lastSeed keeps each line's answer for
-- the log. A refusal returns its record (refuse): its stage is "seed" or
-- "witness", both optional rendering gates (B28, revision 4's R4.5).
function Contacts:seed(descriptor, attachment)
    self.lastSeed = nil
    local firing = physics.point(descriptor.firingPosition)
    -- No proof is possible, which a retry does not change.
    if not firing then return self:refuse("missing_exterior_seed", "blocked", { stage="seed", gate=true }) end
    local before = supportKeys(self.supports)
    local feet = self:proofLine(firing, attachment, physics.COLLISION_RADIUS, firing)
    self.lastSeed = { feet=feet, proved=feet.result == "clear" and "feet" or nil }
    -- A fault wins: a clear arrow's route must not hide it.
    if feet.result == "fault" then return seedRefusal(feet) end
    if not self.lastSeed.proved then
        self:dropSupportsSince(before)
        local arrow = self:arrowRoute(descriptor, firing, attachment)
        self.lastSeed.arrow = arrow
        if arrow.result == "fault" then
            self:dropSupportsSince(before)
            return seedRefusal(arrow)
        end
        if arrow.result ~= "clear" then
            self:dropSupportsSince(before)
            -- An unknown answer may pass on a retry; a blocked one will not,
            -- and a skipped route is no answer at all.
            if feet.result == "unknown" then return seedRefusal(feet) end
            if arrow.result == "unknown" then return seedRefusal(arrow) end
            return self:refuse("blocked_exterior_seed", "blocked", { stage="seed", gate=true,
                domain=feet.domain, object=feet.object, position=feet.position })
        end
        self.lastSeed.proved = "arrow"
    end
    local inward = normal(descriptor.shotDirection)
    local impact = descriptor.anchorPosition
    local probe, probeReason, probeDetail = self:cast(attachment, add(impact, inward, 2), 0, attachment)
    -- An unreadable witness has already counted its own reason; do not replace
    -- it. A Container or Activator is a refusal, never the anchor's surface.
    if not probe then
        probeDetail = assert(probeDetail, "a refusal carries its record")
        if probeDetail.fixed then probeDetail.kind = "blocked" end
        probeDetail.stage, probeDetail.gate = "witness", true
        return nil, probeReason, probeDetail
    end
    if not probe.hit or physics.distance(probe.hitPos, impact) > 2
        or dot(probe.hitNormal, assert(normal(descriptor.anchorNormal))) < 0.8 then
        return self:refuse("changed_anchor_surface", "blocked", { stage="witness", gate=true,
            object=probe.hitObject, position=probe.hitPos })
    end
    return true
end
function Contacts:snapshot()
    return { epoch=self.epoch, lastReason=self.lastReason, limits=copy(Contacts.LIMITS),
        totals=copy(self.totals), frame=copy(self.frame or self.lastFrame),
        invalidated=self.invalidated, maximumSupports=Contacts.MAX_SUPPORTS,
        maximumFrameQueries=Contacts.MAX_FRAME_QUERIES }
end
return Contacts
