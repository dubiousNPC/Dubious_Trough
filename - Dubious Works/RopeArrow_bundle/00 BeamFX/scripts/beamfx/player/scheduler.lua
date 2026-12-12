---@omw-context none

local constants = require("scripts.beamfx.shared.constants")

local scheduler = {}

local PRIORITY_RANK = {
    low = 0,
    normal = 1,
    high = 2,
}

function scheduler.new()
    return {
        cursorKey = nil,
        cycleActive = false,
        cycleNumber = 0,
        cycleMembers = {},
        unserved = {},
    }
end

function scheduler.reset(state)
    state.cursorKey = nil
    state.cycleActive = false
    state.cycleNumber = 0
    state.cycleMembers = {}
    state.unserved = {}
end

local function candidateLess(left, right)
    local left_priority = PRIORITY_RANK[left.priority] or PRIORITY_RANK.normal
    local right_priority = PRIORITY_RANK[right.priority] or PRIORITY_RANK.normal
    if left_priority ~= right_priority then
        return left_priority > right_priority
    end
    if left.viewportPriority ~= right.viewportPriority then
        return left.viewportPriority < right.viewportPriority
    end
    if left.distanceSquared ~= right.distanceSquared then
        return left.distanceSquared < right.distanceSquared
    end
    local left_freshness = tonumber(left.freshness) or 0
    local right_freshness = tonumber(right.freshness) or 0
    if left_freshness ~= right_freshness then
        return left_freshness > right_freshness
    end
    if left.compositeKey ~= right.compositeKey then
        return left.compositeKey < right.compositeKey
    end
    return left.order < right.order
end

local function siftWorstDown(candidates, index)
    local candidate = candidates[index]
    local count = #candidates
    while index * 2 <= count do
        local child = index * 2
        if child < count and candidateLess(candidates[child], candidates[child + 1]) then
            child = child + 1
        end
        if not candidateLess(candidate, candidates[child]) then
            break
        end
        candidates[index] = candidates[child]
        index = child
    end
    candidates[index] = candidate
end

-- Admission owns its records until selectAdmission consumes it, within one
-- frame only. No geometry/rank cache or scheduling state lives here.
function scheduler.newAdmission()
    return { groups = {}, keys = {}, eligibleSegments = 0 }
end

-- Transfers candidate ownership; returns only a rejected/displaced record,
-- which the caller may overwrite. A retained record must not be mutated.
function scheduler.offer(admission, candidate)
    admission.eligibleSegments = admission.eligibleSegments + 1
    local producer_key = tostring(candidate.producerKey or "")
    if producer_key == "" then
        return candidate
    end
    local group = admission.groups[producer_key]
    if group == nil then
        group = { candidates = {}, nextIndex = 1 }
        admission.groups[producer_key] = group
        admission.keys[#admission.keys + 1] = producer_key
    end
    local candidates = group.candidates
    if #candidates < constants.SEGMENT_CAPACITY then
        candidates[#candidates + 1] = candidate
        return nil
    end

    -- No producer can consume more than the whole frame's display capacity.
    -- Delay heap construction so small groups retain the append/sort path.
    if not group.heap then
        for index = math.floor(#candidates / 2), 1, -1 do
            siftWorstDown(candidates, index)
        end
        group.heap = true
    end
    if not candidateLess(candidate, candidates[1]) then
        return candidate
    end
    local displaced = candidates[1]
    candidates[1] = candidate
    siftWorstDown(candidates, 1)
    return displaced
end

local function firstIndex(keys, cursor_key)
    if #keys == 0 or cursor_key == nil then
        return 1
    end
    for index, key in ipairs(keys) do
        if key >= cursor_key then
            return index
        end
    end
    return 1
end

local function nextMatching(keys, start_index, predicate)
    for offset = 0, #keys - 1 do
        local index = ((start_index + offset - 1) % #keys) + 1
        local key = keys[index]
        if predicate(key) then
            return key, index
        end
    end
    return nil
end

local function successor(keys, index)
    if #keys == 0 then
        return nil
    end
    return keys[(index % #keys) + 1]
end

local function reconcileCycle(state, groups, keys)
    local eligible = {}
    for _, key in ipairs(keys) do
        eligible[key] = true
    end
    for key in pairs(state.cycleMembers) do
        if not eligible[key] then
            state.cycleMembers[key] = nil
            state.unserved[key] = nil
        end
    end

    if not state.cycleActive then
        state.cycleNumber = state.cycleNumber + 1
        state.cycleActive = true
        state.cycleMembers = {}
        state.unserved = {}
    end
    for _, key in ipairs(keys) do
        if groups[key] ~= nil and not state.cycleMembers[key] then
            state.cycleMembers[key] = true
            state.unserved[key] = true
        end
    end
end

local function hasUnserved(state)
    return next(state.unserved) ~= nil
end

local function selectGroups(groups, keys, eligible_count, requested_capacity, state)
    local schedule_state = state or scheduler.new()
    local capacity = math.max(
        0,
        math.min(
            constants.SEGMENT_CAPACITY,
            math.floor(tonumber(requested_capacity) or constants.SEGMENT_CAPACITY)
        )
    )
    if capacity == 0 then
        return {}, {
            eligibleProducers = 0,
            eligibleSegments = eligible_count,
            selectedSegments = 0,
            cycleNumber = schedule_state.cycleNumber,
        }
    end

    table.sort(keys)
    for _, key in ipairs(keys) do
        table.sort(groups[key].candidates, candidateLess)
    end
    if #keys == 0 then
        schedule_state.cycleActive = false
        schedule_state.cycleMembers = {}
        schedule_state.unserved = {}
        return {}, {
            eligibleProducers = 0,
            eligibleSegments = 0,
            selectedSegments = 0,
            cycleNumber = schedule_state.cycleNumber,
        }
    end

    reconcileCycle(schedule_state, groups, keys)
    local selected = {}
    local cursor_index = firstIndex(keys, schedule_state.cursorKey)

    -- Mandatory one-segment selection quantum. This phase persists across
    -- frames and gives the ceil(P / 64) admission bound. Later palette
    -- rejection can prevent visible service indefinitely.
    while #selected < capacity and hasUnserved(schedule_state) do
        local key, index = nextMatching(keys, cursor_index, function(candidate_key)
            local group = groups[candidate_key]
            return schedule_state.unserved[candidate_key] == true
                and group ~= nil
                and group.nextIndex <= #group.candidates
        end)
        if key == nil then
            break
        end
        local group = groups[key]
        selected[#selected + 1] = group.candidates[group.nextIndex]
        group.nextIndex = group.nextIndex + 1
        schedule_state.unserved[key] = nil
        schedule_state.cursorKey = successor(keys, index)
        cursor_index = firstIndex(keys, schedule_state.cursorKey)
    end

    local completed_cycle = not hasUnserved(schedule_state)
    if completed_cycle then
        schedule_state.cycleActive = false
    end

    -- Only after every eligible producer has received its mandatory quantum
    -- may unused slots be redistributed for continuity and utilization.
    if completed_cycle then
        local redistribution_index = firstIndex(keys, schedule_state.cursorKey)
        while #selected < capacity do
            local key, index = nextMatching(keys, redistribution_index, function(candidate_key)
                local group = groups[candidate_key]
                return group ~= nil and group.nextIndex <= #group.candidates
            end)
            if key == nil then
                break
            end
            local group = groups[key]
            selected[#selected + 1] = group.candidates[group.nextIndex]
            group.nextIndex = group.nextIndex + 1
            redistribution_index = (index % #keys) + 1
        end
    end

    return selected, {
        eligibleProducers = #keys,
        eligibleSegments = eligible_count,
        selectedSegments = #selected,
        cycleNumber = schedule_state.cycleNumber,
        cycleComplete = completed_cycle,
        unservedProducers = (function()
            local count = 0
            for _ in pairs(schedule_state.unserved) do
                count = count + 1
            end
            return count
        end)(),
    }
end

function scheduler.selectAdmission(admission, requested_capacity, state)
    return selectGroups(admission.groups, admission.keys, admission.eligibleSegments, requested_capacity, state)
end

function scheduler.select(candidates, requested_capacity, state)
    -- Preserve simple grouping below the display cap; no heap or admission
    -- record is needed when every candidate can be retained.
    if #(candidates or {}) <= constants.SEGMENT_CAPACITY then
        local groups, keys = {}, {}
        for _, candidate in ipairs(candidates or {}) do
            local producer_key = tostring(candidate.producerKey or "")
            if producer_key ~= "" then
                local group = groups[producer_key]
                if group == nil then
                    group = { candidates = {}, nextIndex = 1 }
                    groups[producer_key] = group
                    keys[#keys + 1] = producer_key
                end
                group.candidates[#group.candidates + 1] = candidate
            end
        end
        return selectGroups(groups, keys, #(candidates or {}), requested_capacity, state)
    end
    local admission = scheduler.newAdmission()
    for _, candidate in ipairs(candidates or {}) do
        scheduler.offer(admission, candidate)
    end
    return scheduler.selectAdmission(admission, requested_capacity, state)
end

function scheduler.serviceWindowFrames(producer_count)
    local count = math.max(0, math.floor(tonumber(producer_count) or 0))
    if count == 0 then
        return 0
    end
    return math.ceil(count / constants.SEGMENT_CAPACITY)
end

return scheduler
