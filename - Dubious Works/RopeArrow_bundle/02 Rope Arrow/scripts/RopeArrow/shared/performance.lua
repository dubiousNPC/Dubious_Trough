---@omw-context none
local Errors = require("scripts.RopeArrow.shared.errors")

-- Opt-in, bounded timing of one handler invocation. Clock is injected so diagnostics
-- never depend on simulation time and tests can exercise clock failures.
local Performance = {}
Performance.__index = Performance
local WINDOW_SIZE = 512
local PHASES = { "build", "solver", "guidesRest", "publication", "send", "sampleEvent",
    "worldQueries", "renderQueries", "supportChecks", "movement", "reactions", "camera", "cameraQueries",
    "animation" }
local PURPOSES = { "build", "solve", "guides", "publication", "rest" }
local function finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end
local function copy(value)
    if type(value) ~= "table" then return value end
    local result = {}
    for key, item in pairs(value) do result[key] = copy(item) end
    return result
end
function Performance.new(clock, scope)
    return setmetatable({ clock = clock, scope = scope or "update", errors = Errors.new(), enabled = false, frames = 0,
        phases = {}, clockFailures = 0, discardedFrames = 0,
        window = {}, windowCursor = 1,
        substeps = 0, droppedSimulationTime = 0, queryCount = 0,
        fallbackFrames = 0 }, Performance)
end
function Performance:now()
    local ok, value = self.errors:attempt("performance.clock", self.clock or function() end)
    if not ok or not finite(value) then
        self.clockFailures = self.clockFailures + 1
        if self.frame then self.frame.invalidClock = true end
        return nil
    end
    return value
end
function Performance:setEnabled(enabled)
    if type(enabled) ~= "boolean" then return nil, "invalid_profiling_state" end
    if enabled then
        if self:now() == nil then return nil, "profiling_clock_unavailable" end
        -- Enabling starts a fresh capture; disabling retains it for inspection.
        self.frames, self.phases, self.clockFailures, self.discardedFrames = 0, {}, 0, 0
        self.substeps, self.droppedSimulationTime, self.queryCount, self.fallbackFrames = 0, 0, 0, 0
        self.last, self.worstUpdate, self.longestFallback = nil, nil, nil
        self.errors = Errors.new()
        self.longestHold = nil
        self.window, self.windowCursor = {}, 1
    end
    self.enabled, self.frame = enabled, nil
    return true
end
function Performance:beginFrame(dt)
    if not self.enabled then return end
    self.frame = { frameDt = dt, phases = {}, queryCount = 0, substeps = 0, droppedSimulationTime = 0 }
    self.frame.started = self:now()
end
function Performance:start()
    if self.frame then return self:now() end
end
function Performance:finish(phase, started)
    if not self.frame then return end
    if phase == "worldQueries" or phase == "cameraQueries" or phase == "renderQueries" then
        self.frame.queryCount = self.frame.queryCount + 1
    end
    if started == nil then return end
    local finished = self:now()
    if finished == nil then return end
    if finished < started then
        self.frame.invalidClock = true
        self.clockFailures = self.clockFailures + 1
        return
    end
    local ms = (finished - started) * 1000
    local entry = self.frame.phases[phase] or { calls = 0, totalMs = 0, maxCallMs = 0 }
    entry.calls, entry.totalMs = entry.calls + 1, entry.totalMs + ms
    entry.maxCallMs = math.max(entry.maxCallMs, ms)
    self.frame.phases[phase] = entry
end
function Performance:solverWork(step)
    if self.frame and step then
        self.frame.substeps = step.substeps or 0
        self.frame.droppedSimulationTime = step.droppedTime or 0
    end
end
function Performance:endFrame(context)
    local frame = self.frame
    if not frame then return end
    self:finish(self.scope, frame.started)
    self.frame = nil
    if frame.invalidClock or not frame.phases[self.scope] then
        self.discardedFrames = self.discardedFrames + 1
        return
    end
    self.frames = self.frames + 1
    self.queryCount = self.queryCount + frame.queryCount
    self.substeps = self.substeps + frame.substeps
    self.droppedSimulationTime = self.droppedSimulationTime + frame.droppedSimulationTime
    if context.fallbackActive then self.fallbackFrames = self.fallbackFrames + 1 end
    for key, value in pairs(context) do frame[key] = value end
    frame.started = nil
    for phase, value in pairs(frame.phases) do
        local total = self.phases[phase] or { calls = 0, totalMs = 0, maxCallMs = 0, maxFrameMs = 0 }
        total.calls, total.totalMs = total.calls + value.calls, total.totalMs + value.totalMs
        total.maxCallMs = math.max(total.maxCallMs, value.maxCallMs)
        total.maxFrameMs = math.max(total.maxFrameMs, value.totalMs)
        self.phases[phase] = total
    end
    self.last = frame
    local contacts = context.renderContacts and context.renderContacts.frame
    local observation = {
        handlerMs = frame.phases[self.scope].totalMs, frameMs = frame.frameDt * 1000,
        queries = frame.queryCount, holdAge = context.holdAge, poseAge = context.poseAge,
        certificationAge = context.certificationAge,
        physicalQueries = contacts and contacts.physical,
        renderQueries = contacts and contacts.render, terrainQueries = contacts and contacts.terrain,
        exhausted = contacts and contacts.exhausted,
        unknown = contacts and contacts.unknown,
        reusedPhysical = contacts and contacts.reusedPhysical,
        reusedRender = contacts and contacts.reusedRender,
        reusedTerrain = contacts and contacts.reusedTerrain,
        renderAfterPhysicalUnknown = contacts and contacts.renderAfterPhysicalUnknown,
        renderAfterPhysicalBlocker = contacts and contacts.renderAfterPhysicalBlocker,
    }
    for _, phase in ipairs(PHASES) do
        local value = frame.phases[phase]
        observation[phase .. "Ms"] = value and value.totalMs or 0
    end
    observation.supportChecks = frame.phases.supportChecks and frame.phases.supportChecks.calls or 0
    if contacts then
        for _, purpose in ipairs(PURPOSES) do
            observation[purpose .. "Queries"] = contacts.purposes[purpose] or 0
            local domains = contacts.purposeDomains and contacts.purposeDomains[purpose]
            for _, domain in ipairs({ "physical", "render", "terrain" }) do
                observation[purpose .. "." .. domain] = domains and domains[domain] or 0
            end
        end
    end
    self.window[self.windowCursor] = observation
    self.windowCursor = self.windowCursor % WINDOW_SIZE + 1
    if not self.worstUpdate or frame.phases[self.scope].totalMs > self.worstUpdate.phases[self.scope].totalMs then
        self.worstUpdate = frame
    end
    if context.fallbackActive and (not self.longestFallback
        or (context.poseAge or 0) > (self.longestFallback.poseAge or 0)) then
        self.longestFallback = frame
    end
    if context.fallbackActive and (not self.longestHold
        or (context.holdAge or 0) > (self.longestHold.holdAge or 0)) then
        self.longestHold = frame
    end
end
function Performance:snapshot()
    local result = { scope = self.scope, enabled = self.enabled, clockAvailable = type(self.clock) == "function",
        frames = self.frames, phases = copy(self.phases), clockFailures = self.clockFailures,
        discardedFrames = self.discardedFrames, substeps = self.substeps,
        droppedSimulationTime = self.droppedSimulationTime, queryCount = self.queryCount,
        fallbackFrames = self.fallbackFrames, last = copy(self.last),
        worstUpdate = copy(self.worstUpdate), longestFallback = copy(self.longestFallback),
        longestHold = copy(self.longestHold), lastClockError = self.errors:snapshot() }
    result.windowCapacity = WINDOW_SIZE
    result.distributions = {}
    local metrics = {"handlerMs", "frameMs", "queries", "holdAge", "poseAge",
        "certificationAge", "physicalQueries", "renderQueries", "terrainQueries", "exhausted",
        "unknown", "supportChecks", "reusedPhysical", "reusedRender", "reusedTerrain",
        "renderAfterPhysicalUnknown", "renderAfterPhysicalBlocker"}
    for _, phase in ipairs(PHASES) do metrics[#metrics + 1] = phase .. "Ms" end
    for _, purpose in ipairs(PURPOSES) do
        metrics[#metrics + 1] = purpose .. "Queries"
        for _, domain in ipairs({ "physical", "render", "terrain" }) do
            metrics[#metrics + 1] = purpose .. "." .. domain
        end
    end
    for _, metric in ipairs(metrics) do
        local values = {}
        for _, frame in ipairs(self.window) do
            if frame[metric] ~= nil then values[#values + 1] = frame[metric] end
        end
        table.sort(values)
        if #values > 0 then
            result.distributions[metric] = { count=#values,
                median=values[math.ceil(#values*0.5)], p95=values[math.ceil(#values*0.95)],
                p99=values[math.ceil(#values*0.99)], maximum=values[#values] }
        end
    end
    for _, phase in pairs(result.phases) do
        phase.meanPerInvocationMs = self.frames > 0 and phase.totalMs / self.frames or 0
        if self.scope == "update" then phase.meanPerUpdateMs = phase.meanPerInvocationMs end
        phase.meanPerCallMs = phase.calls > 0 and phase.totalMs / phase.calls or 0
    end
    return result
end
function Performance:lastError() return self.errors:snapshot() end
return Performance
