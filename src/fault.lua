--- A mistake in a shader. The compiler adds which shader and which line it was at.

---@class lusl.Fault
---@field message string
local Fault = {}
Fault.__index = Fault

local fault = {}

---@param message string
---@param ... string|number
---@return never
function fault.raise(message, ...)
	error(setmetatable({ message = string.format(message, ...) }, Fault), 0)
end

---@param value unknown
---@return value is lusl.Fault
function fault.is(value)
	return type(value) == "table" and getmetatable(value) == Fault
end

return fault
