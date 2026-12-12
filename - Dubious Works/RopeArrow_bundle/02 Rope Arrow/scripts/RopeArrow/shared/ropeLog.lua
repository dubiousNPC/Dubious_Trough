---@omw-context none

-- The rope-creation log (B28, #49). Each step from an accepted shot to a drawn
-- rope logs what it did once per rope. A failure that repeats, such as a build
-- retried every 0.25 s, is logged again only when its reason changes, or once
-- the step has succeeded since. GLOBAL and PLAYER each keep one, for the rope
-- they work on; nothing here is saved.
local RopeLog = {}
RopeLog.__index = RopeLog

function RopeLog.new()
    return setmetatable({ ropeId = nil, startedAt = nil, reasons = {}, failures = {}, seen = {} }, RopeLog)
end

function RopeLog.line(text, ...)
    print("Rope Arrow: " .. string.format(text, ...))
end

-- A plain point or an engine vector as "(x, y, z)", in whole units.
function RopeLog.point(value)
    local kind = type(value)
    if kind ~= "table" and kind ~= "userdata" then return "(no position)" end
    local x, y, z = value.x, value.y, value.z
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then return "(no position)" end
    return string.format("(%.0f, %.0f, %.0f)", x, y, z)
end

-- A new rope, or none: what was logged about the previous one is forgotten.
function RopeLog:begin(ropeId, now)
    self.ropeId = ropeId
    self.startedAt = now
    self.reasons = {}
    self.failures = {}
    self.seen = {}
end

-- One failure of step. Logs text when reason differs from the last one logged
-- for step; counts every failure. A missing reason counts as "nil", so it is
-- still logged once.
function RopeLog:failed(step, reason, text, ...)
    local key = tostring(reason)
    self.failures[step] = (self.failures[step] or 0) + 1
    if self.reasons[step] == key then return false end
    self.reasons[step] = key
    RopeLog.line(text, ...)
    return true
end

-- step succeeded: returns its failures since its last success, and forgets
-- its reason, so its next failure is logged.
function RopeLog:succeeded(step)
    local failures = self.failures[step] or 0
    self.reasons[step] = nil
    self.failures[step] = nil
    return failures
end

-- True the first time event happens for this rope.
function RopeLog:first(event)
    if self.seen[event] then return false end
    self.seen[event] = true
    return true
end

function RopeLog:happened(event)
    return self.seen[event] == true
end

-- Seconds since begin, or nil.
function RopeLog:age(now)
    if type(self.startedAt) ~= "number" or type(now) ~= "number" then return nil end
    return math.max(0, now - self.startedAt)
end

return RopeLog
