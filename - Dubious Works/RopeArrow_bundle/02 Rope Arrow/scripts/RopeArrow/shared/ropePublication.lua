---@omw-context none

-- Publication only: combine matching material nodes from today's solver and
-- a freshly revalidated visible pose. Never write this path back to physics.
local physics = require("scripts.RopeArrow.shared.ropePhysics")
local constants = require("scripts.RopeArrow.shared.constants")
local publication = {}

-- There are at most four possible chords per material link: current/current,
-- old/old and two transitions. The caller already checked old/old and part of
-- current/current in this attempt. No clearance result survives the attempt.
function publication.advance(current, previous, currentClear, query, anchor)
    if #current ~= #previous or #current < constants.MIN_POINT_COUNT
        or #current > constants.MAX_POINT_COUNT
        or physics.distance(current[1], previous[1]) > 1e-6
        or physics.distance(current[1], anchor) > constants.MAX_SAMPLE_ANCHOR_ERROR then return nil end
    local limits, currentLength, previousLength = {}, 0, 0
    for i = 1, #current - 1 do
        local a = assert(physics.distance(current[i], current[i + 1]))
        local b = assert(physics.distance(previous[i], previous[i + 1]))
        limits[i] = math.min(constants.MAX_LINK_LENGTH, math.max(a, b) + 1e-6)
        currentLength, previousLength = currentLength + a, previousLength + b
    end
    local lengthLimit = math.min(constants.MAX_SAMPLE_PATH_LENGTH,
        math.max(currentLength, previousLength) + 1e-6)
    -- Keep one best prefix per endpoint. This bounded search may conservatively
    -- miss a shorter, lower-scoring prefix; the caller keeps the rechecked old
    -- pose if no complete advancing path fits. Never stretch a transition past
    -- the longer input link or increase total length beyond either input path.
    local poses = { current, previous }
    local layers = { { { score = 0, length = 0 } } }
    for i = 2, #current do
        local layer = {}
        for target = 1, 2 do
            local to = poses[target][i]
            if physics.distance(to, anchor) <= constants.MAX_POINT_ANCHOR_DISTANCE then
                for source = 1, 2 do
                    local parent = layers[i - 1][source]
                    if parent then
                        local from = poses[source][i - 1]
                        local length = physics.distance(from, to)
                        if length > 1e-4 and length <= limits[i - 1]
                            and parent.length + length <= lengthLimit then
                            local clear
                            if source == 2 and target == 2 then
                                clear = true -- Caller revalidated this entire pose now.
                            elseif source == 1 and target == 1 then
                                clear = currentClear[i - 1]
                                if clear == nil then
                                    clear = query(from, to) == true
                                    currentClear[i - 1] = clear
                                end
                            else
                                clear = query(from, to) == true
                            end
                            if clear then
                                local score = parent.score + (target == 1 and 1 or 0)
                                local total = parent.length + length
                                local best = layer[target]
                                if not best or score > best.score
                                    or (score == best.score and total < best.length) then
                                    layer[target] = { score = score, length = total, parent = source }
                                end
                            end
                        end
                    end
                end
            end
        end
        layers[i] = layer
    end
    local last = layers[#current]
    local selected = last[1] and 1 or 2
    if not last[selected] then return nil end
    if last[2] and (last[2].score > last[selected].score
        or (last[2].score == last[selected].score and last[2].length < last[selected].length)) then
        selected = 2
    end
    local result, moved = {}, 0
    for i = #current, 1, -1 do
        local p = poses[selected][i]
        result[i] = { x = p.x, y = p.y, z = p.z }
        if physics.distance(p, previous[i]) > 1e-4 then moved = moved + 1 end
        selected = layers[i][selected].parent
    end
    if moved == 0 then return nil end
    return result, moved
end

return publication
