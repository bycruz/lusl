--- The types of the IR. Every type is one table, so two types are the same exactly when they are
--- equal. Calling a type outside a shader makes a constant; inside a shader it is a constructor.

local constant = require("lusl.constant")

---@alias lusl.ir.ScalarName "float"|"int"|"uint"|"bool"
---@alias lusl.ir.Kind "scalar"|"vector"|"matrix"|"array"|"struct"|"texture"|"sampler"|"storageTexture"

---@class lusl.ir.Field
---@field name string
---@field type lusl.ir.Type

---@class lusl.ir.Type
---@field kind lusl.ir.Kind
---@field name string
---@field scalar lusl.ir.ScalarName the component type, "float" for what has none
---@field size integer components of a vector, columns of a matrix, else 1
---@field element lusl.ir.Type? what an array holds
---@field count integer? the length of an array, nil when the buffer decides it
---@field fields lusl.ir.Field[]?
---@field isArrayed boolean? a texture with layers
---@field isFixed boolean? a struct whose offsets are those of its declaration
---@field isResults boolean? the results of a function which returns more than one
---@field format string? the texel format of a storage texture
local Type = {}
Type.__index = Type

---@param ... number|lusl.Constant
---@return lusl.Constant|number
function Type:__call(...)
	return constant.new(self, ...)
end

---@return string
function Type:__tostring()
	return self.name
end

---@class lusl.ir.TypeOptions
---@field scalar lusl.ir.ScalarName?
---@field size integer?
---@field element lusl.ir.Type?
---@field count integer?
---@field fields lusl.ir.Field[]?
---@field isArrayed boolean?
---@field format string?

local types = {}

---@param kind lusl.ir.Kind
---@param name string
---@param options lusl.ir.TypeOptions?
---@return lusl.ir.Type
local function new(kind, name, options)
	options = options or {}
	---@type lusl.ir.Type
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

---@type table<lusl.ir.ScalarName, lusl.ir.Type[]>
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
---@param scalar lusl.ir.ScalarName
---@param size integer
---@return lusl.ir.Type
function types.sized(scalar, size)
	return bySize[scalar][size] or error("lusl: there is no vector of " .. size)
end

---@type table<lusl.ir.Type, table<integer, lusl.ir.Type>>
local arrays = setmetatable({}, { __mode = "k" })

---@param element lusl.ir.Type
---@param count integer?
---@return lusl.ir.Type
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
---@param fields lusl.ir.Field[]
---@return lusl.ir.Type
function types.struct(name, fields)
	return new("struct", name, { fields = fields })
end

---@type table<string, lusl.ir.Type>
local results = {}

--- What a function returns, as one type. No buffer ever holds it, so it has no layout.
---@param list lusl.ir.Type[]
---@return lusl.ir.Type
function types.results(list)
	if #list == 1 and list[1] then return list[1] end
	---@type string[], lusl.ir.Field[]
	local parts, fields = {}, {}
	for index, held in ipairs(list) do parts[index], fields[index] = held.name, { name = "r" .. index, type = held } end
	local key = table.concat(parts, ", ")
	local made = results[key]
	if not made then
		made = new("struct", "Results", { fields = fields })
		made.isResults = true
		results[key] = made
	end
	return made
end

---@type table<string, lusl.ir.Type>
local storageTextures = {}

---@param format string
---@return lusl.ir.Type
function types.storageTexture2D(format)
	local made = storageTextures[format]
	if not made then
		made = new("storageTexture", "storageTexture2D<" .. format .. ">", { format = format })
		storageTextures[format] = made
	end
	return made
end

---@param value unknown
---@return value is lusl.ir.Type
function types.isType(value)
	return type(value) == "table" and getmetatable(value) == Type
end

--- Whether the buffer decides how long it is.
---@param held lusl.ir.Type
---@return boolean
function types.isOpen(held)
	local last = held.fields and held.fields[#held.fields]
	if last then return types.isOpen(last.type) end
	return held.kind == "array" and not held.count
end

--- Whether a register can hold it: a value and not a place or a resource.
---@param held lusl.ir.Type
---@return boolean
function types.isValue(held)
	return held.kind == "scalar" or held.kind == "vector" or held.kind == "matrix"
end

return types
