---@omw-context none

-- One bounded diagnostic per owner. Protected operations must have a recovery
-- obligation at the call site; this helper does not decide whether to continue.
local Errors = {}
Errors.__index = Errors

function Errors.message(value)
    if type(value) == "string" then return value:sub(1, 1024) end
    if type(value) == "number" or type(value) == "boolean" then return tostring(value) end
    return "<" .. type(value) .. " error>" -- Never invoke a thrown object's __tostring.
end

function Errors.new()
    return setmetatable({ count = 0 }, Errors)
end

-- Current boundaries return at most three values. Successful calls allocate no
-- diagnostic tables, format no strings and read no clocks.
function Errors:attempt(operation, callback, ...)
    local ok, first, second, third = pcall(callback, ...)
    if not ok then
        self.count = math.min(9007199254740991, self.count + 1)
        self.last = { operation = operation, message = Errors.message(first), count = self.count }
    end
    return ok, first, second, third
end

function Errors:snapshot()
    local last = self.last
    if last then return {operation=last.operation, message=last.message, count=last.count} end
end

return Errors
