--- The types of the IR. Every type is one table, so two types are the same exactly when they are
--- equal. Calling a type outside a shader makes a constant; inside a shader it is a constructor.

local constant = require("lush.constant")

---@alias lush.ir.ScalarName "float"|"int"|"uint"|"bool"
---@alias lush.ir.Kind "scalar"|"vector"|"matrix"|"array"|"struct"|"texture"|"sampler"|"storageTexture"

---@class lush.ir.Field
---@field name string
---@field type lush.ir.Type

---@class lush.ir.Type
---@field kind lush.ir.Kind
---@field name string
---@field scalar lush.ir.ScalarName the component type, "float" for what has none
---@field size integer components of a vector, columns of a matrix, else 1
---@field element lush.ir.Type? what an array holds
---@field count integer? the length of an array, nil when the buffer decides it
---@field fields lush.ir.Field[]?
---@field isArrayed boolean? a texture with layers
---@field isFixed boolean? a struct whose offsets are those of its declaration
---@field format string? the texel format of a storage texture
local Type = {}
Type.__index = Type

---@param ... number|lush.Constant
---@return lush.Constant|number
function Type:__call(...)
	return constant.new(self, ...)
end

---@return string
function Type:__tostring()
	return self.name
end

---@class lush.ir.TypeOptions
---@field scalar lush.ir.ScalarName?
---@field size integer?
---@field element lush.ir.Type?
---@field count integer?
---@field fields lush.ir.Field[]?
---@field isArrayed boolean?
---@field format string?

local types = {}

---@param kind lush.ir.Kind
---@param name string
---@param options lush.ir.TypeOptions?
---@return lush.ir.Type
local function new(kind, name, options)
	options = options or {}
	---@type lush.ir.Type
	local made = {
		kind = kind,
		name = name,
		scalar = options.scalar or "float",
		size = options.size or 1,
		element = options.element,
		count = options.count,
		fields = options.fields,
		isArrayed = options.isArrayed,
		format = options.format,
	}
	return setmetatable(made, Type)
end

---@type table<lush.ir.ScalarName, lush.ir.Type[]>
local bySize = {
	float = {
		new("scalar", "float"), new("vector", "vec2", { size = 2 }),
		new("vector", "vec3", { size = 3 }), new("vector", "vec4", { size = 4 }),
	},
	int = {
		new("scalar", "int", { scalar = "int" }), new("vector", "ivec2", { scalar = "int", size = 2 }),
		new("vector", "ivec3", { scalar = "int", size = 3 }), new("vector", "ivec4", { scalar = "int", size = 4 }),
	},
	uint = {
		new("scalar", "uint", { scalar = "uint" }), new("vector", "uvec2", { scalar = "uint", size = 2 }),
		new("vector", "uvec3", { scalar = "uint", size = 3 }), new("vector", "uvec4", { scalar = "uint", size = 4 }),
	},
	bool = {
		new("scalar", "bool", { scalar = "bool" }), new("vector", "bvec2", { scalar = "bool", size = 2 }),
		new("vector", "bvec3", { scalar = "bool", size = 3 }), new("vector", "bvec4", { scalar = "bool", size = 4 }),
	},
}

types.float, types.vec2, types.vec3, types.vec4 = bySize.float[1], bySize.float[2], bySize.float[3], bySize.float[4]
types.int, types.ivec2, types.ivec3, types.ivec4 = bySize.int[1], bySize.int[2], bySize.int[3], bySize.int[4]
types.uint, types.uvec2, types.uvec3, types.uvec4 = bySize.uint[1], bySize.uint[2], bySize.uint[3], bySize.uint[4]
types.bool = bySize.bool[1]
types.mat3 = new("matrix", "mat3", { size = 3, element = types.vec3 })
types.mat4 = new("matrix", "mat4", { size = 4, element = types.vec4 })
types.texture2D = new("texture", "texture2D")
types.texture2DArray = new("texture", "texture2DArray", { isArrayed = true })
types.sampler = new("sampler", "sampler")

--- The scalar or vector with that many components.
---@param scalar lush.ir.ScalarName
---@param size integer
---@return lush.ir.Type
function types.sized(scalar, size)
	return bySize[scalar][size] or error("lush: there is no vector of " .. size)
end

---@type table<lush.ir.Type, table<integer, lush.ir.Type>>
local arrays = setmetatable({}, { __mode = "k" })

---@param element lush.ir.Type
---@param count integer?
---@return lush.ir.Type
function types.array(element, count)
	local ofElement = arrays[element]
	if not ofElement then
		ofElement = {}
		arrays[element] = ofElement
	end
	local made = ofElement[count or 0]
	if not made then
		made = new("array", string.format("%s[%s]", element.name, count or ""), { element = element, count = count })
		ofElement[count or 0] = made
	end
	return made
end

---@param name string
---@param fields lush.ir.Field[]
---@return lush.ir.Type
function types.struct(name, fields)
	return new("struct", name, { fields = fields })
end

---@type table<string, lush.ir.Type>
local storageTextures = {}

---@param format string
---@return lush.ir.Type
function types.storageTexture2D(format)
	local made = storageTextures[format]
	if not made then
		made = new("storageTexture", "storageTexture2D<" .. format .. ">", { format = format })
		storageTextures[format] = made
	end
	return made
end

---@param value unknown
---@return value is lush.ir.Type
function types.isType(value)
	return type(value) == "table" and getmetatable(value) == Type
end

--- Whether the buffer decides how long it is.
---@param held lush.ir.Type
---@return boolean
function types.isOpen(held)
	local last = held.fields and held.fields[#held.fields]
	if last then return types.isOpen(last.type) end
	return held.kind == "array" and not held.count
end

--- Whether a register can hold it: a value and not a place or a resource.
---@param held lush.ir.Type
---@return boolean
function types.isValue(held)
	return held.kind == "scalar" or held.kind == "vector" or held.kind == "matrix"
end

return types
