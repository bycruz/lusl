--- Vectors and matrices outside a shader: `local UP = S.vec3(0, 1, 0)`. A shader that uses one
--- gets it as a constant.

---@class lush.Constant
---@field type lush.ir.Type
---@field [integer] number the components, column by column for a matrix
---@operator mul(number|lush.Constant): lush.Constant

local metatable = {}

---@type table<string, integer>
local COMPONENTS = { x = 1, y = 2, z = 3, w = 4, r = 1, g = 2, b = 3, a = 4 }

local constant = { COMPONENTS = COMPONENTS }

---@param value unknown
---@return value is lush.Constant
function constant.is(value)
	return type(value) == "table" and getmetatable(value) == metatable
end

---@param held lush.ir.Type
---@param value number
---@return number
local function toScalar(held, value)
	if held.scalar == "float" then return value end
	return value < 0 and math.ceil(value) or math.floor(value)
end

---@param held lush.ir.Type
---@param ... number|lush.Constant
---@return lush.Constant|number
function constant.new(held, ...)
	if held.kind ~= "scalar" and held.kind ~= "vector" and held.kind ~= "matrix" then
		error("lush: " .. held.name .. " has no constants", 3)
	end
	---@type number[]
	local parts = {}
	for index = 1, select("#", ...) do
		local part = select(index, ...)
		if constant.is(part) then
			for component = 1, #part do parts[#parts + 1] = part[component] end
		elseif type(part) == "number" then
			parts[#parts + 1] = part
		else
			error(string.format("lush: %s cannot be made from a %s", held.name, type(part)), 3)
		end
	end

	local count = held.kind == "matrix" and held.size * held.size or held.size
	if #parts == 1 and held.kind == "vector" then
		for index = 2, count do parts[index] = parts[1] end
	end
	if #parts ~= count then
		error(string.format("lush: %s needs %d components, got %d", held.name, count, #parts), 3)
	end
	if held.kind == "scalar" then return toScalar(held, parts[1]) end

	for index = 1, count do parts[index] = toScalar(held, parts[index] or 0) end
	return setmetatable({ type = held, unpack(parts) }, metatable)
end

---@param self lush.Constant
---@param name string
---@return lush.Constant|number
function metatable.__index(self, name)
	local held = rawget(self, "type")
	local picked = {}
	for letter in tostring(name):gmatch(".") do
		local component = COMPONENTS[letter]
		if held.kind ~= "vector" or not component or component > held.size then
			error(string.format("lush: %s has no field `%s`", held.name, tostring(name)), 2)
		end
		picked[#picked + 1] = self[component]
	end
	if #picked == 1 then return picked[1] end
	return constant.new(require("lush.types").sized(held.scalar, #picked), unpack(picked))
end

---@param symbol string
---@param apply fun(left: number, right: number): number
---@return fun(left: lush.Constant|number, right: lush.Constant|number): lush.Constant|number
local function componentwise(symbol, apply)
	return function(left, right)
		local held = constant.is(left) and left.type or constant.is(right) and right.type
		if not held then error("lush: `" .. symbol .. "` needs a vector", 2) end
		if held.kind ~= "vector" or (constant.is(left) and constant.is(right) and left.type ~= right.type) then
			error("lush: `" .. symbol .. "` does not take these constants", 2)
		end
		local parts = {}
		for index = 1, held.size do
			parts[index] = apply(constant.is(left) and left[index] or left --[[@as number]],
				constant.is(right) and right[index] or right --[[@as number]])
		end
		return constant.new(held, unpack(parts))
	end
end

metatable.__add = componentwise("+", function(left, right) return left + right end)
metatable.__sub = componentwise("-", function(left, right) return left - right end)
metatable.__mul = componentwise("*", function(left, right) return left * right end)
metatable.__div = componentwise("/", function(left, right) return left / right end)

---@param self lush.Constant
---@return lush.Constant|number
function metatable.__unm(self)
	return self * -1
end

return constant
