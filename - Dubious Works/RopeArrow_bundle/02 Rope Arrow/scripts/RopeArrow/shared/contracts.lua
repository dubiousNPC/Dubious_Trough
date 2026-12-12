---@omw-context none
local errors = require("scripts.RopeArrow.shared.errors").new()

-- Engine-independent, fail-closed contracts. GLOBAL adapters must additionally
-- validate OpenMW object validity and type before mutating authoritative state.

local anchorProvider = require("scripts.ArrowStick.anchorProvider")
local constants = require("scripts.RopeArrow.shared.constants")

local contracts = {}

local SETTINGS_KEYS = {
    schemaVersion = true,
    recordId = true,
    ropeLength = true,
    linkCount = true,
    activeRopeLimit = true,
    deployedRopeLimit = true,
    grabRadius = true,
    climbSpeed = true,
    descentSpeed = true,
    mantleRopeGap = true,
    mantleReach = true,
    sampleRate = true,
    allowUnderwater = true,
    debug = true,
}

local DESCRIPTOR_KEYS = {
    firingPosition = true,
    rayOrigin = true,
    schemaVersion = true,
    ropeId = true,
    generation = true,
    owner = true,
    anchor = true,
    recordId = true,
    spaceKey = true,
    anchorPosition = true,
    anchorNormal = true,
    shotDirection = true,
    hitCategory = true,
    createdAt = true,
    ropeLength = true,
}

local SAMPLE_KEYS = {
    schemaVersion = true,
    source = true,
    ropeId = true,
    solverGeneration = true,
    sequence = true,
    proposedSpaceKey = true,
    sampledAt = true,
    points = true,
}

local CORRECTION_KEYS = {
    bodyOffset = true,
    schemaVersion = true,
    source = true,
    ropeId = true,
    climbGeneration = true,
    sequence = true,
    sampleGeneration = true,
    sampleSequence = true,
    proposedSpaceKey = true,
    requestedAt = true,
    targetPosition = true,
    reason = true,
}

local MOUNT_RESULT_KEYS = {
    schemaVersion = true,
    ropeId = true,
    climbGeneration = true,
    sequence = true,
    accepted = true,
    targetPosition = true,
    limits = true,
}

local CLIMB_PROGRESS_RESULT_KEYS = {
    schemaVersion = true,
    ropeId = true,
    climbGeneration = true,
    sequence = true,
    accepted = true,
    targetPosition = true,
}

-- The values GLOBAL enforces for one attachment, carried by every mount result
-- (schema 4: the reach setting, 2026-10-08). Later steps add the maximum
-- distance and grip height here, with a schema bump.
local CLIMB_LIMIT_KEYS = {
    climbSpeed = true,
    descentSpeed = true,
    mantleRopeGap = true,
    mantleReach = true,
}

-- A saved attachment's limits keep the two speeds (mantle design section 6):
-- they bound only the pose search after a load, and the re-attached climb
-- takes the current settings from the re-attach result. Sharing the mount
-- result's key set would make every schema 6 save made while attached fail
-- validation and drift down instead of re-attaching.
local SAVED_LIMIT_KEYS = {
    climbSpeed = true,
    descentSpeed = true,
}

-- RopeArrow_Mantle_v1 (mantle design section 6): every request carries the
-- common keys and its kind's keys, exactly.
local MANTLE_COMMON_KEYS = {
    schemaVersion = true,
    source = true,
    ropeId = true,
    climbGeneration = true,
    sequence = true,
    sampleGeneration = true,
    sampleSequence = true,
    proposedSpaceKey = true,
    requestedAt = true,
    kind = true,
}

local MANTLE_KIND_KEYS = {
    start = { feetPosition = true, direction = true, edgePosition = true, outwardPosition = true,
        risePosition = true, plannedSpeed = true, finish = true, crossPosition = true,
        arclength = true, outward = true, bodyOffset = true,
        hangTime = true, finishSpeed = true, finishDistance = true },
    cancel = { cancelsSequence = true },
    finish = { arclength = true, outward = true, bodyOffset = true, targetPosition = true },
    abort = { arclength = true, outward = true, bodyOffset = true, targetPosition = true },
    released = { reason = true },
}

local MANTLE_HEADER_KEYS = {}
for key in pairs(MANTLE_COMMON_KEYS) do MANTLE_HEADER_KEYS[key] = true end
for _, keys in pairs(MANTLE_KIND_KEYS) do
    for key in pairs(keys) do MANTLE_HEADER_KEYS[key] = true end
end

-- Why PLAYER let go during or after a mantle; diagnostic only.
local MANTLE_RELEASE_REASONS = { stood = true, activate = true, jump = true, failed = true }

local MANTLE_RESULT_KEYS = {
    schemaVersion = true,
    ropeId = true,
    climbGeneration = true,
    sequence = true,
    outcome = true,
}

-- RopeArrow_Reattach_v1 (persistence design 8.4): the pose PLAYER proposes
-- after a load. GLOBAL checks it forward and commits exactly this pose.
local REATTACH_KEYS = {
    schemaVersion = true,
    source = true,
    ropeId = true,
    climbGeneration = true,
    sequence = true,
    sampleGeneration = true,
    sampleSequence = true,
    proposedSpaceKey = true,
    requestedAt = true,
    arclength = true,
    outward = true,
    bodyOffset = true,
    targetPosition = true,
}

-- PLAYER save schema 6: the attachment held when saving (design 5.3).
local SAVED_ATTACHMENT_KEYS = {
    ropeId = true,
    generation = true,
    arclength = true,
    outward = true,
    bodyOffset = true,
    limits = true,
    route = true,
    chain = true,
    resume = true,
    stanceToRestore = true,
    restoreStanceOption = true,
}

local SAVED_CHAIN_KEYS = { ropeLength = true, points = true }

local MOVEMENT_REJECTION_KEYS = {
    schemaVersion = true,
    ropeId = true,
    climbGeneration = true,
    sequence = true,
    request = true,
    reason = true,
    detail = true,
}

-- A correction's reason names its request. A progress report always carries
-- "climb" and is the request "progress".
local CORRECTION_REQUESTS = { mount = true, climb = true, clearance = true, dismount = true }

-- Every reason GLOBAL can reject a movement request with, and how PLAYER treats
-- it. Several codes cover more than one cause, so a class is policy, not proof
-- that a rejection is recoverable (implementation plan review R2).
-- `wrong_position` depends on the request; see contracts.rejectionClass.
local REJECTION_CLASSES = {
    stale_sample = "transient",
    stale = "transient",
    future = "transient",
    speed = "disagreement",
    orbit_speed = "disagreement",
    clearance_speed = "disagreement",
    out_of_envelope = "disagreement",
    wrong_target = "disagreement",
    too_far = "disagreement",
    -- A mantle planned slower than the menu's lowest climbing speed (step 7).
    too_slow = "disagreement",
    invalid_target = "disagreement",
    degenerate_rope = "disagreement",
    malformed_points = "disagreement",
    malformed_player_position = "disagreement",
    malformed_policy = "disagreement",
    malformed_target = "disagreement",
    malformed_outward = "disagreement",
    malformed_arclength = "disagreement",
    wrong_authority = "broken",
    stale_generation = "broken",
    stale_sequence = "broken",
    unknown_rope = "broken",
    wrong_source = "broken",
    wrong_space = "broken",
    malformed = "broken",
    teleport_failed = "broken",
}

-- The causes GLOBAL reports as `stale_sample`, named for diagnostics only.
local STALE_SAMPLE_DETAILS = {
    no_player = true,
    no_descriptor = true,
    -- The rope is outside the active range of the player (persistence design 10.2).
    not_live = true,
    no_sample = true,
    unpublished = true,
    invalid_anchor = true,
    descriptor_space = true,
    sample_rope = true,
    sample_space = true,
    sample_expired = true,
    sample_identity = true,
}

local POINT_KEYS = { x = true, y = true, z = true }

local function finiteNumber(value)
    return type(value) == "number"
        and value == value
        and value ~= math.huge
        and value ~= -math.huge
end

local function boundedNumber(value)
    return finiteNumber(value)
        and math.abs(value) <= constants.MAX_ABS_COORDINATE
end

local function safeInteger(value)
    return finiteNumber(value)
        and value >= 1
        and value <= constants.MAX_SAFE_INTEGER
        and value == math.floor(value)
end

local function plainTable(value)
    return type(value) == "table" and getmetatable(value) == nil
end

local function exactKeys(value, allowed)
    if not plainTable(value) then
        return false
    end
    for key in next, value do
        if type(key) ~= "string" or not allowed[key] then
            return false
        end
    end
    return true
end

local function objectCandidate(value)
    local kind = type(value)
    return kind == "table" or kind == "userdata"
end

local function ropeId(value)
    return type(value) == "string"
        and value ~= ""
        and #value <= constants.MAX_ROPE_ID_BYTES
        and value:match("^[%w%._:%-]+$") ~= nil
end

local function point(value)
    if not exactKeys(value, POINT_KEYS)
        or not boundedNumber(rawget(value, "x"))
        or not boundedNumber(rawget(value, "y"))
        or not boundedNumber(rawget(value, "z"))
    then
        return nil
    end
    return {
        x = rawget(value, "x"),
        y = rawget(value, "y"),
        z = rawget(value, "z"),
    }
end

local function normalizedVector(value)
    local result = point(value)
    if result == nil then
        return nil
    end
    local magnitude = math.sqrt(
        result.x * result.x
            + result.y * result.y
            + result.z * result.z
    )
    if not finiteNumber(magnitude)
        or magnitude <= 1e-12
        or math.abs(magnitude - 1) > 0.05
    then
        return nil
    end
    result.x = result.x / magnitude
    result.y = result.y / magnitude
    result.z = result.z / magnitude
    return result
end

local function distance(left, right)
    local dx = right.x - left.x
    local dy = right.y - left.y
    local dz = right.z - left.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function validTimestamp(value, policy, ttl)
    if not finiteNumber(value) or value < 0 then
        return nil, "malformed"
    end
    local now = policy.now
    if finiteNumber(now) then
        if value < now - ttl then
            return nil, "stale"
        end
        if value > now + constants.MAX_FUTURE_SKEW then
            return nil, "future"
        end
    end
    return true
end

local function validateSequence(generation, sequence, last_generation,
                                last_sequence)
    if not safeInteger(generation) or not safeInteger(sequence) then
        return nil, "malformed"
    end
    if last_generation ~= nil then
        if generation < last_generation then
            return nil, "stale_generation"
        end
        if generation == last_generation
            and sequence <= (last_sequence or 0)
        then
            return nil, "stale_sequence"
        end
    end
    return true
end

local function validateSourceAndSpace(payload, policy)
    local source = rawget(payload, "source")
    if not objectCandidate(source) then
        return nil, "malformed"
    end
    if policy.expectedSource ~= nil and source ~= policy.expectedSource then
        return nil, "wrong_source"
    end
    local proposed_space = rawget(payload, "proposedSpaceKey")
    if not anchorProvider.isValidSpaceKey(proposed_space) then
        return nil, "malformed"
    end
    if policy.currentSpaceKey ~= nil
        and proposed_space ~= policy.currentSpaceKey
    then
        return nil, "wrong_space"
    end
    return source, proposed_space
end

function contracts.validateSettings(value)
    if not exactKeys(value, SETTINGS_KEYS)
        or rawget(value, "schemaVersion")
            ~= constants.SETTINGS_SCHEMA_VERSION
        or anchorProvider.normalizedRecordId(rawget(value, "recordId"))
            ~= constants.ROPE_ARROW_RECORD_ID
        or not finiteNumber(rawget(value, "ropeLength"))
        or rawget(value, "ropeLength") < constants.MIN_ROPE_LENGTH
        or rawget(value, "ropeLength") > constants.MAX_ROPE_LENGTH
        or not safeInteger(rawget(value, "linkCount"))
        or rawget(value, "linkCount") < constants.MIN_LINK_COUNT
        or rawget(value, "linkCount") > constants.MAX_LINK_COUNT
        or not safeInteger(rawget(value, "activeRopeLimit"))
        or rawget(value, "activeRopeLimit") > constants.MAX_ACTIVE_ROPES
        or not safeInteger(rawget(value, "deployedRopeLimit"))
        or rawget(value, "deployedRopeLimit")
            > constants.MAX_DEPLOYED_ROPES
        or rawget(value, "deployedRopeLimit")
            < rawget(value, "activeRopeLimit")
        or not finiteNumber(rawget(value, "grabRadius"))
        or rawget(value, "grabRadius") < 32
        or rawget(value, "grabRadius") > 256
        or not finiteNumber(rawget(value, "climbSpeed"))
        or rawget(value, "climbSpeed") < 16
        or rawget(value, "climbSpeed") > 512
        or not finiteNumber(rawget(value, "descentSpeed"))
        or rawget(value, "descentSpeed") < 16
        or rawget(value, "descentSpeed") > 512
        or not finiteNumber(rawget(value, "mantleRopeGap"))
        or rawget(value, "mantleRopeGap") < constants.MANTLE_ROPE_GAP_MINIMUM
        or rawget(value, "mantleRopeGap") > constants.MANTLE_ROPE_GAP_MAXIMUM
        or not finiteNumber(rawget(value, "mantleReach"))
        or rawget(value, "mantleReach") < constants.MANTLE_REACH_MINIMUM
        or rawget(value, "mantleReach") > constants.MANTLE_REACH_MAXIMUM
        or not finiteNumber(rawget(value, "sampleRate"))
        or rawget(value, "sampleRate") < 10
        or rawget(value, "sampleRate") > 30
        or rawget(value, "allowUnderwater") ~= false
        or type(rawget(value, "debug")) ~= "boolean"
    then
        return nil, "malformed_settings"
    end
    return {
        schemaVersion = constants.SETTINGS_SCHEMA_VERSION,
        recordId = constants.ROPE_ARROW_RECORD_ID,
        ropeLength = rawget(value, "ropeLength"),
        linkCount = rawget(value, "linkCount"),
        activeRopeLimit = rawget(value, "activeRopeLimit"),
        deployedRopeLimit = rawget(value, "deployedRopeLimit"),
        grabRadius = rawget(value, "grabRadius"),
        climbSpeed = rawget(value, "climbSpeed"),
        descentSpeed = rawget(value, "descentSpeed"),
        mantleRopeGap = rawget(value, "mantleRopeGap"),
        mantleReach = rawget(value, "mantleReach"),
        sampleRate = rawget(value, "sampleRate"),
        allowUnderwater = false,
        debug = rawget(value, "debug"),
    }
end

local APPEARANCE_KEYS = {
    lighting = true,
    shadingStrength = true,
    highlightWidth = true,
}

local LIGHTING_MODES = {
    scene = true,
    fixed = true,
    off = true,
}

local function percentage(value)
    return finiteNumber(value) and value >= 0 and value <= 100 and value == math.floor(value)
end

-- F17: the rope's appearance as GLOBAL publishes it (the F17 proposal's
-- section 6). A copy: GLOBAL updates its own table in place.
function contracts.validateAppearance(value)
    if not exactKeys(value, APPEARANCE_KEYS)
        or not LIGHTING_MODES[rawget(value, "lighting")]
        or not percentage(rawget(value, "shadingStrength"))
        or not percentage(rawget(value, "highlightWidth"))
    then
        return nil, "malformed_appearance"
    end
    return {
        lighting = rawget(value, "lighting"),
        shadingStrength = rawget(value, "shadingStrength"),
        highlightWidth = rawget(value, "highlightWidth"),
    }
end

function contracts.validateAnchorPlacement(payload, policy)
    return anchorProvider.validateAnchorPlacement(payload, policy)
end

function contracts.validateDescriptor(value, policy)
    policy = policy or {}
    if not exactKeys(value, DESCRIPTOR_KEYS)
        or rawget(value, "schemaVersion")
            ~= constants.DESCRIPTOR_SCHEMA_VERSION
        or not ropeId(rawget(value, "ropeId"))
        or not safeInteger(rawget(value, "generation"))
    then
        return nil, "malformed"
    end
    local owner = rawget(value, "owner")
    if not objectCandidate(owner) then
        return nil, "malformed"
    end
    if policy.expectedOwner ~= nil and owner ~= policy.expectedOwner then
        return nil, "wrong_source"
    end
    local anchor = rawget(value, "anchor")
    if not objectCandidate(anchor) or anchor == owner then
        return nil, "invalid_item"
    end
    if type(policy.validateAnchor) == "function" then
        local ok, accepted = errors:attempt("contracts.contracts.validateDescriptor", policy.validateAnchor, anchor)
        if not ok or accepted ~= true then
            return nil, "invalid_item"
        end
    end
    local record_id = anchorProvider.normalizedRecordId(
        rawget(value, "recordId")
    )
    if record_id ~= constants.ROPE_ARROW_RECORD_ID then
        return nil, "wrong_record"
    end
    local space_key = rawget(value, "spaceKey")
    if not anchorProvider.isValidSpaceKey(space_key) then
        return nil, "malformed"
    end
    if policy.currentSpaceKey ~= nil and space_key ~= policy.currentSpaceKey then
        return nil, "wrong_space"
    end
    local position_value = rawget(value, "anchorPosition")
    local normal_value = rawget(value, "anchorNormal")
    local direction_value = rawget(value, "shotDirection")
    if position_value == normal_value
        or position_value == direction_value
        or normal_value == direction_value
    then
        return nil, "malformed"
    end
    local position = point(position_value)
    local normal = normalizedVector(normal_value)
    local direction = normalizedVector(direction_value)
    local firing_value = rawget(value, "firingPosition")
    local firing_position = point(firing_value)
    -- Where Arrow Stick's impact rays started (the camera); absent from
    -- ropes shot or saved before it was sent.
    local ray_origin_value = rawget(value, "rayOrigin")
    local ray_origin = point(ray_origin_value)
    if position == nil or normal == nil or direction == nil
        or (firing_value ~= nil and firing_position == nil)
        or (ray_origin_value ~= nil and ray_origin == nil) then
        return nil, "malformed"
    end
    local category = rawget(value, "hitCategory")
    if category ~= "terrain" and category ~= "static" then
        return nil, "unsupported_surface"
    end
    local created_at = rawget(value, "createdAt")
    if not finiteNumber(created_at) or created_at < 0 then
        return nil, "malformed"
    end
    -- The rope menu's range; fixed when GLOBAL accepted the anchor.
    local rope_length = rawget(value, "ropeLength")
    if not finiteNumber(rope_length) or rope_length < constants.MIN_ROPE_LENGTH
        or rope_length > constants.MAX_ROPE_LENGTH
    then
        return nil, "malformed"
    end
    return {
        schemaVersion = constants.DESCRIPTOR_SCHEMA_VERSION,
        ropeId = rawget(value, "ropeId"),
        generation = rawget(value, "generation"),
        owner = owner,
        anchor = anchor,
        recordId = record_id,
        spaceKey = space_key,
        anchorPosition = position,
        anchorNormal = normal,
        shotDirection = direction,
        firingPosition = firing_position,
        rayOrigin = ray_origin,
        hitCategory = category,
        createdAt = created_at,
        ropeLength = rope_length,
    }
end

-- A saved rope (GLOBAL save schema 1) is a descriptor without owner and
-- schemaVersion. Shape only: the anchor is not touched here; GLOBAL audits it
-- once the world is restored.
local SAVED_ROPE_OWNER = {}

function contracts.validateSavedRope(value)
    if not plainTable(value) or rawget(value, "owner") ~= nil
        or rawget(value, "schemaVersion") ~= nil
    then
        return nil, "malformed"
    end
    local copy = {}
    for key, item in next, value do
        copy[key] = item
    end
    copy.schemaVersion = constants.DESCRIPTOR_SCHEMA_VERSION
    copy.owner = SAVED_ROPE_OWNER
    local descriptor, err = contracts.validateDescriptor(copy)
    if descriptor == nil then
        return nil, err
    end
    descriptor.owner = nil
    return descriptor
end

-- The saved form of a descriptor: plain copies, the anchor as the object.
function contracts.savedRope(descriptor)
    local saved = {}
    for key in pairs(DESCRIPTOR_KEYS) do
        if key ~= "owner" and key ~= "schemaVersion" then
            local value = descriptor[key]
            saved[key] = type(value) == "table" and key ~= "anchor" and point(value) or value
        end
    end
    return saved
end

-- policy.ropeLength is the rope length in force when GLOBAL accepts the anchor.
function contracts.descriptorFromAnchor(payload, generation, policy)
    local anchor, err = contracts.validateAnchorPlacement(payload, policy)
    if anchor == nil then
        return nil, err
    end
    return contracts.validateDescriptor({
        schemaVersion = constants.DESCRIPTOR_SCHEMA_VERSION,
        ropeId = anchor.shotToken,
        generation = generation,
        owner = anchor.source,
        anchor = anchor.item,
        recordId = anchor.recordId,
        spaceKey = anchor.proposedSpaceKey,
        anchorPosition = anchor.position,
        anchorNormal = anchor.normal,
        shotDirection = anchor.direction,
        firingPosition = anchor.firingPosition,
        rayOrigin = anchor.rayOrigin,
        hitCategory = anchor.hitCategory,
        createdAt = anchor.placedAt,
        ropeLength = policy.ropeLength,
    }, {
        expectedOwner = anchor.source,
        currentSpaceKey = anchor.proposedSpaceKey,
    })
end

local function densePointSequence(value)
    if not plainTable(value) then
        return nil
    end
    local count = 0
    local highest = 0
    for key in next, value do
        if type(key) ~= "number"
            or not finiteNumber(key)
            or key < 1
            or key ~= math.floor(key)
            or key > constants.MAX_POINT_COUNT
        then
            return nil
        end
        count = count + 1
        highest = math.max(highest, key)
    end
    if count ~= highest
        or count < constants.MIN_POINT_COUNT
        or count > constants.MAX_POINT_COUNT
    then
        return nil
    end
    local result = {}
    local seen = {}
    for index = 1, count do
        local input = rawget(value, index)
        if seen[input] then
            return nil
        end
        seen[input] = true
        result[index] = point(input)
        if result[index] == nil then
            return nil
        end
    end
    return result
end

local function validateSampleEnvelope(points, anchor_position)
    anchor_position = point(anchor_position)
    if anchor_position == nil then
        return nil, "malformed"
    end
    if distance(points[1], anchor_position)
        > constants.MAX_SAMPLE_ANCHOR_ERROR
    then
        return nil, "out_of_envelope", "anchor"
    end
    local path_length = 0
    for index, value in ipairs(points) do
        if distance(value, anchor_position)
            > constants.MAX_POINT_ANCHOR_DISTANCE
        then
            return nil, "out_of_envelope", "anchor_distance"
        end
        if index > 1 then
            local link_length = distance(points[index - 1], value)
            if link_length > constants.MAX_LINK_LENGTH then
                return nil, "out_of_envelope", "link_length"
            end
            path_length = path_length + link_length
            if not finiteNumber(path_length)
                or path_length > constants.MAX_SAMPLE_PATH_LENGTH
            then
                return nil, "out_of_envelope", "path_length"
            end
        end
    end
    return true
end

function contracts.validateSample(payload, policy)
    policy = policy or {}
    if not exactKeys(payload, SAMPLE_KEYS)
        or rawget(payload, "schemaVersion")
            ~= constants.SAMPLE_SCHEMA_VERSION
        or not ropeId(rawget(payload, "ropeId"))
    then
        return nil, "malformed"
    end
    if policy.expectedRopeId ~= nil
        and rawget(payload, "ropeId") ~= policy.expectedRopeId
    then
        return nil, "unknown_rope"
    end
    local source, space_or_err = validateSourceAndSpace(payload, policy)
    if source == nil then
        return nil, space_or_err
    end
    local sequence_ok, sequence_err = validateSequence(
        rawget(payload, "solverGeneration"),
        rawget(payload, "sequence"),
        policy.lastGeneration,
        policy.lastSequence
    )
    if not sequence_ok then
        return nil, sequence_err
    end
    local timestamp_ok, timestamp_err = validTimestamp(
        rawget(payload, "sampledAt"),
        policy,
        constants.SAMPLE_TTL
    )
    if not timestamp_ok then
        return nil, timestamp_err
    end
    local points = densePointSequence(rawget(payload, "points"))
    if points == nil then
        return nil, "malformed"
    end
    local envelope_ok, envelope_err, envelope_reason =
        validateSampleEnvelope(points, policy.anchorPosition)
    if not envelope_ok then
        return nil, envelope_err, envelope_reason
    end
    return {
        schemaVersion = constants.SAMPLE_SCHEMA_VERSION,
        source = source,
        ropeId = rawget(payload, "ropeId"),
        solverGeneration = rawget(payload, "solverGeneration"),
        sequence = rawget(payload, "sequence"),
        proposedSpaceKey = space_or_err,
        sampledAt = rawget(payload, "sampledAt"),
        points = points,
    }
end

function contracts.validateCorrection(payload, policy)
    policy = policy or {}
    if not exactKeys(payload, CORRECTION_KEYS)
        or rawget(payload, "schemaVersion")
            ~= constants.CORRECTION_SCHEMA_VERSION
        or not ropeId(rawget(payload, "ropeId"))
    then
        return nil, "malformed"
    end
    if policy.expectedRopeId ~= nil
        and rawget(payload, "ropeId") ~= policy.expectedRopeId
    then
        return nil, "unknown_rope"
    end
    local source, space_or_err = validateSourceAndSpace(payload, policy)
    if source == nil then
        return nil, space_or_err
    end
    local sequence_ok, sequence_err = validateSequence(
        rawget(payload, "climbGeneration"),
        rawget(payload, "sequence"),
        policy.lastGeneration,
        policy.lastSequence
    )
    if not sequence_ok then
        return nil, sequence_err
    end
    local sample_generation = rawget(payload, "sampleGeneration")
    local sample_sequence = rawget(payload, "sampleSequence")
    if not safeInteger(sample_generation) or not safeInteger(sample_sequence) then
        return nil, "malformed"
    end
    if policy.sampleGeneration ~= nil
        and (sample_generation ~= policy.sampleGeneration
            or sample_sequence ~= policy.sampleSequence)
    then
        return nil, "stale_sample"
    end
    local timestamp_ok, timestamp_err = validTimestamp(
        rawget(payload, "requestedAt"),
        policy,
        constants.CORRECTION_TTL
    )
    if not timestamp_ok then
        return nil, timestamp_err
    end
    local target = point(rawget(payload, "targetPosition"))
    if target == nil then
        return nil, "malformed"
    end
    local player_position = point(policy.playerPosition)
    if player_position == nil then
        return nil, "malformed"
    end
    if distance(player_position, target) > constants.MAX_CORRECTION_DISTANCE then
        return nil, "out_of_envelope"
    end
    local reason = rawget(payload, "reason")
    if reason ~= "mount" and reason ~= "climb" and reason ~= "dismount"
        and reason ~= "clearance" then
        return nil, "malformed"
    end
    local body_offset = rawget(payload, "bodyOffset")
    if body_offset ~= nil and (not finiteNumber(body_offset)
        or body_offset < constants.MOUNT_BODY_OFFSET
        or body_offset > constants.MAX_BODY_OFFSET) then
        return nil, "malformed"
    end
    return {
        schemaVersion = constants.CORRECTION_SCHEMA_VERSION,
        source = source,
        ropeId = rawget(payload, "ropeId"),
        climbGeneration = rawget(payload, "climbGeneration"),
        sequence = rawget(payload, "sequence"),
        sampleGeneration = sample_generation,
        sampleSequence = sample_sequence,
        proposedSpaceKey = space_or_err,
        requestedAt = rawget(payload, "requestedAt"),
        targetPosition = target,
        reason = reason,
        bodyOffset = body_offset,
    }
end

local function climbSpeeds(value, keys)
    if not exactKeys(value, keys) then
        return nil
    end
    for _, key in ipairs({ "climbSpeed", "descentSpeed" }) do
        local speed = rawget(value, key)
        if not finiteNumber(speed) or speed < 16 or speed > 512 then
            return nil
        end
    end
    return {
        climbSpeed = rawget(value, "climbSpeed"),
        descentSpeed = rawget(value, "descentSpeed"),
    }
end

-- The limits GLOBAL recorded when it accepted a grab, in the ranges
-- validateSettings accepts: the climbing speeds, the rope-to-edge distance
-- and the hand reach.
function contracts.validateClimbLimits(value)
    local limits = climbSpeeds(value, CLIMB_LIMIT_KEYS)
    local gap = limits and rawget(value, "mantleRopeGap")
    local reach = limits and rawget(value, "mantleReach")
    if limits == nil or not finiteNumber(gap) or gap < constants.MANTLE_ROPE_GAP_MINIMUM
        or gap > constants.MANTLE_ROPE_GAP_MAXIMUM
        or not finiteNumber(reach) or reach < constants.MANTLE_REACH_MINIMUM or reach > constants.MANTLE_REACH_MAXIMUM
    then
        return nil, "malformed"
    end
    limits.mantleRopeGap, limits.mantleReach = gap, reach
    return limits
end

-- A saved attachment's limits: the two climbing speeds only.
function contracts.validateSavedLimits(value)
    local limits = climbSpeeds(value, SAVED_LIMIT_KEYS)
    if limits == nil then
        return nil, "malformed"
    end
    return limits
end

local function validateResult(payload, policy, keys)
    policy = policy or {}
    if not exactKeys(payload, keys)
        or rawget(payload, "schemaVersion")
            ~= constants.MOUNT_RESULT_SCHEMA_VERSION
        or not ropeId(rawget(payload, "ropeId"))
        or not safeInteger(rawget(payload, "climbGeneration"))
        or not safeInteger(rawget(payload, "sequence"))
        or rawget(payload, "accepted") ~= true
    then
        return nil, "malformed"
    end
    if policy.expectedRopeId ~= nil
        and rawget(payload, "ropeId") ~= policy.expectedRopeId
    then
        return nil, "unknown_rope"
    end
    if policy.climbGeneration ~= nil
        and (rawget(payload, "climbGeneration")
                ~= policy.climbGeneration
            or rawget(payload, "sequence") ~= policy.sequence)
    then
        return nil, "stale_sequence"
    end
    local target = point(rawget(payload, "targetPosition"))
    if target == nil then
        return nil, "malformed"
    end
    if policy.targetPosition ~= nil then
        local expected = point(policy.targetPosition)
        if expected == nil
            or distance(target, expected)
                > constants.MOUNT_TARGET_TOLERANCE
        then
            return nil, "wrong_target"
        end
    end
    return {
        schemaVersion = constants.MOUNT_RESULT_SCHEMA_VERSION,
        ropeId = rawget(payload, "ropeId"),
        climbGeneration = rawget(payload, "climbGeneration"),
        sequence = rawget(payload, "sequence"),
        accepted = true,
        targetPosition = target,
    }
end

-- A mount result also carries the attachment's climb limits (step 4): PLAYER
-- uses GLOBAL's values for the whole attachment, so a menu change that lands
-- between the request and its acceptance cannot split the two sides.
function contracts.validateMountResult(payload, policy)
    local result, err = validateResult(payload, policy, MOUNT_RESULT_KEYS)
    if result == nil then
        return nil, err
    end
    local limits = contracts.validateClimbLimits(rawget(payload, "limits"))
    if limits == nil then
        return nil, "malformed"
    end
    result.limits = limits
    return result
end

function contracts.validateClimbProgressResult(payload, policy)
    return validateResult(payload, policy, CLIMB_PROGRESS_RESULT_KEYS)
end

-- The identity a rejection reply echoes. GLOBAL checks it before judging current
-- state, so a request rejected for an old sample or an unpublished rope is still
-- answered. It accepts nothing: validateCorrection still runs in full.
function contracts.validateMovementHeader(payload, policy)
    policy = policy or {}
    assert(policy.event == "correction" or policy.event == "progress" or policy.event == "reattach"
        or policy.event == "mantle", "movement header needs the request's event")
    local reattach = policy.event == "reattach"
    local mantle = policy.event == "mantle"
    local keys = mantle and MANTLE_HEADER_KEYS or reattach and REATTACH_KEYS or CORRECTION_KEYS
    local schema = mantle and constants.MANTLE_SCHEMA_VERSION
        or reattach and constants.REATTACH_SCHEMA_VERSION or constants.CORRECTION_SCHEMA_VERSION
    if not exactKeys(payload, keys)
        or rawget(payload, "schemaVersion") ~= schema
        or not ropeId(rawget(payload, "ropeId"))
        or not safeInteger(rawget(payload, "climbGeneration"))
        or not safeInteger(rawget(payload, "sequence"))
    then
        return nil, "malformed"
    end
    local reason = rawget(payload, "reason")
    local request
    if mantle then
        -- Every kind is the request "mantle"; PLAYER knows the kind from its
        -- pending request with that sequence.
        request = MANTLE_KIND_KEYS[rawget(payload, "kind")] ~= nil and "mantle" or nil
    elseif reattach then
        request = "reattach"
    elseif policy.event == "progress" then
        request = reason == "climb" and "progress" or nil
    elseif CORRECTION_REQUESTS[reason] then
        request = reason
    end
    if request == nil then
        return nil, "malformed"
    end
    if policy.expectedSource == nil
        or rawget(payload, "source") ~= policy.expectedSource
    then
        return nil, "wrong_source"
    end
    return {
        ropeId = rawget(payload, "ropeId"),
        climbGeneration = rawget(payload, "climbGeneration"),
        sequence = rawget(payload, "sequence"),
        request = request,
    }
end

-- The identity of any GLOBAL reply, read before the rest of it. A reply to an
-- older request is then ignored rather than treated as a failure.
function contracts.movementReplyIdentity(payload)
    if not plainTable(payload) then
        return nil
    end
    local rope_id = rawget(payload, "ropeId")
    local generation = rawget(payload, "climbGeneration")
    local sequence = rawget(payload, "sequence")
    if not ropeId(rope_id) or not safeInteger(generation)
        or not safeInteger(sequence)
    then
        return nil
    end
    return { ropeId = rope_id, climbGeneration = generation, sequence = sequence }
end

function contracts.rejectionClass(request, reason)
    if not CORRECTION_REQUESTS[request] and request ~= "progress" and request ~= "reattach"
        and request ~= "mantle"
    then
        return nil
    end
    if reason == "wrong_position" then
        -- Progress: the player is outside the reported pose's reachable set,
        -- usually timing. A correction: beyond GLOBAL's 48-unit authority rule,
        -- which valid native movement can also cause (review R11).
        return request == "progress" and "disagreement" or "broken"
    end
    return REJECTION_CLASSES[reason]
end

function contracts.validateMovementRejection(payload, policy)
    policy = policy or {}
    if not exactKeys(payload, MOVEMENT_REJECTION_KEYS)
        or rawget(payload, "schemaVersion")
            ~= constants.MOVEMENT_REJECTION_SCHEMA_VERSION
        or not ropeId(rawget(payload, "ropeId"))
        or not safeInteger(rawget(payload, "climbGeneration"))
        or not safeInteger(rawget(payload, "sequence"))
    then
        return nil, "malformed"
    end
    local request = rawget(payload, "request")
    local reason = rawget(payload, "reason")
    local detail = rawget(payload, "detail")
    if contracts.rejectionClass(request, reason) == nil
        or (detail ~= nil
            and (reason ~= "stale_sample" or not STALE_SAMPLE_DETAILS[detail]))
    then
        return nil, "malformed"
    end
    if policy.expectedRopeId ~= nil
        and rawget(payload, "ropeId") ~= policy.expectedRopeId
    then
        return nil, "unknown_rope"
    end
    if policy.climbGeneration ~= nil
        and (rawget(payload, "climbGeneration")
                ~= policy.climbGeneration
            or rawget(payload, "sequence") ~= policy.sequence)
    then
        return nil, "stale_sequence"
    end
    if policy.request ~= nil and request ~= policy.request then
        return nil, "wrong_request"
    end
    return {
        schemaVersion = constants.MOVEMENT_REJECTION_SCHEMA_VERSION,
        ropeId = rawget(payload, "ropeId"),
        climbGeneration = rawget(payload, "climbGeneration"),
        sequence = rawget(payload, "sequence"),
        request = request,
        reason = reason,
        detail = detail,
    }
end

local function horizontalUnit(value)
    local result = point(value)
    if result == nil or math.abs(result.z) > 1e-6 then
        return nil
    end
    local length = math.sqrt(result.x * result.x + result.y * result.y)
    if not finiteNumber(length) or math.abs(length - 1) > 1e-3 then
        return nil
    end
    return result
end

local function bodyOffset(value)
    return finiteNumber(value) and value >= constants.MOUNT_BODY_OFFSET
        and value <= constants.MAX_BODY_OFFSET
end

-- Shape only (design 5.3): the anchor, the knot and the restored route are
-- checked when the descriptor arrives. Chains and routes keep the sample's
-- 3 to 33 points; a short rope can have 2 links.
function contracts.validateSavedAttachment(value)
    if not exactKeys(value, SAVED_ATTACHMENT_KEYS)
        or not ropeId(rawget(value, "ropeId"))
        or not safeInteger(rawget(value, "generation"))
    then
        return nil, "malformed"
    end
    local arclength = rawget(value, "arclength")
    local outward = horizontalUnit(rawget(value, "outward"))
    local limits = rawget(value, "limits") ~= nil and contracts.validateSavedLimits(rawget(value, "limits"))
    local route = densePointSequence(rawget(value, "route"))
    local chain = rawget(value, "chain")
    if not finiteNumber(arclength) or arclength < 0 or arclength > constants.MAX_SAMPLE_PATH_LENGTH
        or outward == nil or not bodyOffset(rawget(value, "bodyOffset")) or not limits
        or route == nil or not exactKeys(chain, SAVED_CHAIN_KEYS)
    then
        return nil, "malformed"
    end
    local rope_length = rawget(chain, "ropeLength")
    local points = densePointSequence(rawget(chain, "points"))
    if not finiteNumber(rope_length) or rope_length <= 0 or rope_length > constants.MAX_ROPE_LENGTH
        or points == nil
    then
        return nil, "malformed"
    end
    local resume = rawget(value, "resume")
    local stance = rawget(value, "stanceToRestore")
    local option = rawget(value, "restoreStanceOption")
    if (resume ~= "particles" and resume ~= "rebuild")
        or (stance ~= nil and stance ~= "Weapon" and stance ~= "Spell")
        or (option ~= nil and option ~= "on" and option ~= "off")
    then
        return nil, "malformed"
    end
    return {
        ropeId = rawget(value, "ropeId"),
        generation = rawget(value, "generation"),
        arclength = arclength,
        outward = outward,
        bodyOffset = rawget(value, "bodyOffset"),
        limits = limits,
        route = route,
        chain = { ropeLength = rope_length, points = points },
        resume = resume,
        stanceToRestore = stance,
        restoreStanceOption = option,
    }
end

-- GLOBAL's check of a re-attach request's identity and shape; the pose itself
-- is checked forward against the published route (design 8.4).
function contracts.validateReattachRequest(payload, policy)
    policy = policy or {}
    if not exactKeys(payload, REATTACH_KEYS)
        or rawget(payload, "schemaVersion") ~= constants.REATTACH_SCHEMA_VERSION
        or not ropeId(rawget(payload, "ropeId"))
    then
        return nil, "malformed"
    end
    if policy.expectedRopeId ~= nil and rawget(payload, "ropeId") ~= policy.expectedRopeId then
        return nil, "unknown_rope"
    end
    local source, space_or_err = validateSourceAndSpace(payload, policy)
    if source == nil then
        return nil, space_or_err
    end
    local sequence_ok, sequence_err = validateSequence(rawget(payload, "climbGeneration"),
        rawget(payload, "sequence"), policy.lastGeneration, policy.lastSequence)
    if not sequence_ok then
        return nil, sequence_err
    end
    local sample_generation = rawget(payload, "sampleGeneration")
    local sample_sequence = rawget(payload, "sampleSequence")
    if not safeInteger(sample_generation) or not safeInteger(sample_sequence) then
        return nil, "malformed"
    end
    if policy.sampleGeneration ~= nil
        and (sample_generation ~= policy.sampleGeneration or sample_sequence ~= policy.sampleSequence)
    then
        return nil, "stale_sample"
    end
    local timestamp_ok, timestamp_err = validTimestamp(rawget(payload, "requestedAt"), policy,
        constants.CORRECTION_TTL)
    if not timestamp_ok then
        return nil, timestamp_err
    end
    local arclength = rawget(payload, "arclength")
    if not finiteNumber(arclength) or arclength < 0 or arclength > constants.MAX_SAMPLE_PATH_LENGTH then
        return nil, "malformed_arclength"
    end
    local outward = horizontalUnit(rawget(payload, "outward"))
    if outward == nil then
        return nil, "malformed_outward"
    end
    if not bodyOffset(rawget(payload, "bodyOffset")) then
        return nil, "malformed"
    end
    local target = point(rawget(payload, "targetPosition"))
    if target == nil then
        return nil, "malformed_target"
    end
    return {
        source = source,
        ropeId = rawget(payload, "ropeId"),
        climbGeneration = rawget(payload, "climbGeneration"),
        sequence = rawget(payload, "sequence"),
        sampleGeneration = sample_generation,
        sampleSequence = sample_sequence,
        proposedSpaceKey = space_or_err,
        requestedAt = rawget(payload, "requestedAt"),
        arclength = arclength,
        outward = outward,
        bodyOffset = rawget(payload, "bodyOffset"),
        targetPosition = target,
    }
end

-- RopeArrow_Mantle_v1 (mantle design section 6). Identity, freshness and shape
-- by kind; the plan's geometry is checked by shared/mantle.lua against the
-- published rope. policy.sampleGeneration applies to a start, a finish and an
-- abort: a cancel and a release must still be accepted after the sample moved
-- on. Returns the request, with a start's plan in the shape mantle.checkPlan
-- reads.
function contracts.validateMantleRequest(payload, policy)
    policy = policy or {}
    local kind = plainTable(payload) and rawget(payload, "kind")
    local kind_keys = type(kind) == "string" and MANTLE_KIND_KEYS[kind] or nil
    if kind_keys == nil or not plainTable(payload)
        or rawget(payload, "schemaVersion") ~= constants.MANTLE_SCHEMA_VERSION
        or not ropeId(rawget(payload, "ropeId"))
    then
        return nil, "malformed"
    end
    for key in next, payload do
        if type(key) ~= "string" or not (MANTLE_COMMON_KEYS[key] or kind_keys[key]) then
            return nil, "malformed"
        end
    end
    if policy.expectedRopeId ~= nil and rawget(payload, "ropeId") ~= policy.expectedRopeId then
        return nil, "unknown_rope"
    end
    local source, space_or_err = validateSourceAndSpace(payload, policy)
    if source == nil then
        return nil, space_or_err
    end
    local sequence_ok, sequence_err = validateSequence(rawget(payload, "climbGeneration"),
        rawget(payload, "sequence"), policy.lastGeneration, policy.lastSequence)
    if not sequence_ok then
        return nil, sequence_err
    end
    local sample_generation = rawget(payload, "sampleGeneration")
    local sample_sequence = rawget(payload, "sampleSequence")
    if not safeInteger(sample_generation) or not safeInteger(sample_sequence) then
        return nil, "malformed"
    end
    if policy.sampleGeneration ~= nil and kind ~= "cancel" and kind ~= "released"
        and (sample_generation ~= policy.sampleGeneration or sample_sequence ~= policy.sampleSequence)
    then
        return nil, "stale_sample"
    end
    local timestamp_ok, timestamp_err = validTimestamp(rawget(payload, "requestedAt"), policy,
        constants.CORRECTION_TTL)
    if not timestamp_ok then
        return nil, timestamp_err
    end
    local request = {
        kind = kind,
        source = source,
        ropeId = rawget(payload, "ropeId"),
        climbGeneration = rawget(payload, "climbGeneration"),
        sequence = rawget(payload, "sequence"),
        sampleGeneration = sample_generation,
        sampleSequence = sample_sequence,
        proposedSpaceKey = space_or_err,
        requestedAt = rawget(payload, "requestedAt"),
    }
    local function pose()
        local arclength = rawget(payload, "arclength")
        if not finiteNumber(arclength) or arclength < 0 or arclength > constants.MAX_SAMPLE_PATH_LENGTH then
            return nil, "malformed_arclength"
        end
        local outward = horizontalUnit(rawget(payload, "outward"))
        if outward == nil then
            return nil, "malformed_outward"
        end
        if not bodyOffset(rawget(payload, "bodyOffset")) then
            return nil, "malformed"
        end
        request.arclength, request.outward = arclength, outward
        request.bodyOffset = rawget(payload, "bodyOffset")
        return true
    end
    if kind == "start" then
        local finish = rawget(payload, "finish")
        local direction = horizontalUnit(rawget(payload, "direction"))
        local feet = point(rawget(payload, "feetPosition"))
        local edge = point(rawget(payload, "edgePosition"))
        local rise = point(rawget(payload, "risePosition"))
        local outward_value = rawget(payload, "outwardPosition")
        local outward_position = outward_value ~= nil and point(outward_value) or nil
        local speed = rawget(payload, "plannedSpeed")
        -- F2 R7.1, R7.6: every start carries the plan's shape, the legacy
        -- tuple or M2's; a start without it (an older shape) is malformed.
        local hang = rawget(payload, "hangTime")
        local finish_speed = rawget(payload, "finishSpeed")
        local finish_distance = rawget(payload, "finishDistance")
        if direction == nil or feet == nil or edge == nil or rise == nil
            or (outward_value ~= nil and outward_position == nil) or not finiteNumber(speed)
            or not finiteNumber(hang) or not finiteNumber(finish_speed) or not finiteNumber(finish_distance)
        then
            return nil, "malformed"
        end
        request.plan = { feetPosition = feet, direction = direction, edgePosition = edge,
            outwardPosition = outward_position, risePosition = rise, plannedSpeed = speed, finish = finish,
            hangTime = hang, finishSpeed = finish_speed, finishDistance = finish_distance }
        if finish == "stand" then
            local cross = point(rawget(payload, "crossPosition"))
            if cross == nil or rawget(payload, "arclength") ~= nil or rawget(payload, "outward") ~= nil
                or rawget(payload, "bodyOffset") ~= nil
            then
                return nil, "malformed"
            end
            request.plan.finishPosition = cross
        elseif finish == "rope" then
            if rawget(payload, "crossPosition") ~= nil then
                return nil, "malformed"
            end
            local ok, err = pose()
            if not ok then
                return nil, err
            end
        else
            return nil, "malformed"
        end
    elseif kind == "cancel" then
        local cancels = rawget(payload, "cancelsSequence")
        if not safeInteger(cancels) or cancels >= request.sequence then
            return nil, "malformed"
        end
        request.cancelsSequence = cancels
    elseif kind == "finish" or kind == "abort" then
        local ok, err = pose()
        if not ok then
            return nil, err
        end
        local target = point(rawget(payload, "targetPosition"))
        if target == nil then
            return nil, "malformed_target"
        end
        request.targetPosition = target
    else
        local reason = rawget(payload, "reason")
        if not MANTLE_RELEASE_REASONS[reason] then
            return nil, "malformed"
        end
        request.reason = reason
    end
    return request
end

-- RopeArrow_MantleResult_v1: GLOBAL's answer to a start or a cancel.
function contracts.validateMantleResult(payload, policy)
    policy = policy or {}
    local outcome = plainTable(payload) and rawget(payload, "outcome")
    if not exactKeys(payload, MANTLE_RESULT_KEYS)
        or rawget(payload, "schemaVersion") ~= constants.MANTLE_RESULT_SCHEMA_VERSION
        or not ropeId(rawget(payload, "ropeId"))
        or not safeInteger(rawget(payload, "climbGeneration"))
        or not safeInteger(rawget(payload, "sequence"))
        or (outcome ~= "accepted" and outcome ~= "cancelled")
    then
        return nil, "malformed"
    end
    if policy.expectedRopeId ~= nil and rawget(payload, "ropeId") ~= policy.expectedRopeId then
        return nil, "unknown_rope"
    end
    if policy.climbGeneration ~= nil
        and (rawget(payload, "climbGeneration") ~= policy.climbGeneration
            or rawget(payload, "sequence") ~= policy.sequence)
    then
        return nil, "stale_sequence"
    end
    if policy.outcome ~= nil and outcome ~= policy.outcome then
        return nil, "wrong_outcome"
    end
    return {
        schemaVersion = constants.MANTLE_RESULT_SCHEMA_VERSION,
        ropeId = rawget(payload, "ropeId"),
        climbGeneration = rawget(payload, "climbGeneration"),
        sequence = rawget(payload, "sequence"),
        outcome = outcome,
    }
end

-- Both arrow-choice events (ARROW_CHOICE_EVENT, ARROW_PICK_UP_EVENT) name the
-- rope by its descriptor identity and nothing else.
local ARROW_CHOICE_KEYS = { ropeId = true, generation = true }

function contracts.validateArrowChoice(payload)
    if not exactKeys(payload, ARROW_CHOICE_KEYS)
        or not ropeId(rawget(payload, "ropeId"))
        or not safeInteger(rawget(payload, "generation"))
    then
        return nil, "malformed"
    end
    return { ropeId = rawget(payload, "ropeId"), generation = rawget(payload, "generation") }
end

-- F15 (#28, PROPOSAL R2.7, R3.4, R3.7): a sleeping rope's identity, which
-- PLAYER's sleep notice and cancel and GLOBAL's wake carry, and every
-- receiver matches exactly: the source (the player), the rope, its solver
-- generation, its space, the sleep's counter, and PLAYER's session, set when
-- its script starts or loads, so nothing from before a load can match.
local SLEEP_IDENTITY_KEYS = { "schemaVersion", "source", "ropeId", "solverGeneration", "proposedSpaceKey",
    "sleepCounter", "session" }
local MAX_SLEEP_SESSION_BYTES = 64
local MAX_WAKE_OBJECT_BYTES = 256
local WAKE_REASONS = { object_entered = true, object_used = true }
local function keySet(extra)
    local keys = {}
    for _, key in ipairs(SLEEP_IDENTITY_KEYS) do keys[key] = true end
    for _, key in ipairs(extra) do keys[key] = true end
    return keys
end
local SLEEP_NOTICE_KEYS = keySet({ "box" })
local SLEEP_CANCEL_KEYS = keySet({})
local SLEEP_WAKE_KEYS = keySet({ "reason", "object" })
local BOX_KEYS = { min = true, max = true }

local function countValue(value)
    return finiteNumber(value) and value >= 0 and value <= constants.MAX_SAFE_INTEGER and value == math.floor(value)
end

local function sleepIdentity(payload, keys, policy)
    if not exactKeys(payload, keys)
        or rawget(payload, "schemaVersion") ~= constants.SLEEP_SCHEMA_VERSION
        or not ropeId(rawget(payload, "ropeId"))
        or not safeInteger(rawget(payload, "solverGeneration"))
        or not countValue(rawget(payload, "sleepCounter"))
        or type(rawget(payload, "session")) ~= "string" or rawget(payload, "session") == ""
        or #rawget(payload, "session") > MAX_SLEEP_SESSION_BYTES
    then
        return nil, "malformed"
    end
    local source, space = validateSourceAndSpace(payload, policy)
    if source == nil then return nil, space end
    return { source = source, ropeId = rawget(payload, "ropeId"), solverGeneration = rawget(payload, "solverGeneration"),
        proposedSpaceKey = space, sleepCounter = rawget(payload, "sleepCounter"), session = rawget(payload, "session") }
end

-- Whether two sleep identities name the same sleep.
function contracts.sameSleep(left, right)
    for _, key in ipairs(SLEEP_IDENTITY_KEYS) do
        if key ~= "schemaVersion" and left[key] ~= right[key] then return false end
    end
    return true
end

-- The sleep notice: the identity and the wake box, {min, max} in world
-- coordinates.
function contracts.validateSleepNotice(payload, policy)
    local notice, err = sleepIdentity(payload, SLEEP_NOTICE_KEYS, policy)
    if notice == nil then return nil, err end
    local box = rawget(payload, "box")
    if not exactKeys(box, BOX_KEYS) then return nil, "malformed" end
    local minimum, maximum = point(rawget(box, "min")), point(rawget(box, "max"))
    if minimum == nil or maximum == nil
        or minimum.x > maximum.x or minimum.y > maximum.y or minimum.z > maximum.z
    then
        return nil, "malformed"
    end
    notice.box = { min = minimum, max = maximum }
    return notice
end

function contracts.validateSleepCancel(payload, policy)
    return sleepIdentity(payload, SLEEP_CANCEL_KEYS, policy)
end

-- GLOBAL's wake: the identity, its reason and, for the log, the object's
-- record id.
function contracts.validateSleepWake(payload, policy)
    local wake, err = sleepIdentity(payload, SLEEP_WAKE_KEYS, policy)
    if wake == nil then return nil, err end
    local reason, object = rawget(payload, "reason"), rawget(payload, "object")
    if not WAKE_REASONS[reason] or object ~= nil and (type(object) ~= "string" or #object > MAX_WAKE_OBJECT_BYTES) then
        return nil, "malformed"
    end
    wake.reason, wake.object = reason, object
    return wake
end

contracts.constants = constants

contracts.lastError = function() return errors:snapshot() end
return contracts
