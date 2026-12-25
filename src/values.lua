--- What a register can hold while a function is compiled, besides values of the shader: things
--- that only exist at compile time.

local constant = require("lusl.constant")
local fault = require("lusl.fault")
local ir = require("lusl.ir")
local ops = require("lusl.ops")
local types = require("lusl.types")

---@alias lusl.BindingKind "uniform"|"storage"|"texture"|"sampler"|"storageTexture"

---@class lusl.Binding
---@field name string
---@field group integer
---@field binding integer
---@field kind lusl.BindingKind
---@field type lusl.ir.Type
---@field isWritable boolean
---@field root lusl.ir.Root? of a buffer
local Binding = {}
Binding.__index = Binding

--- The `io` of a stage.
---@class lusl.Io
---@field members table<string, lusl.ir.Root|lusl.Binding>
---@field used table<lusl.ir.Root|lusl.Binding, boolean>
local Io = {}
Io.__index = Io

--- A buffer or an output, or a part of one. A name for it, and not a copy.
---@class lusl.Reference
---@field place lusl.ir.Place
local Reference = {}
Reference.__index = Reference

--- A table made in the shader.
---@class lusl.Record
---@field fields table<unknown, unknown>
---@field region integer the branch it was made in
---@field array lusl.ir.Root? the variable or constant that holds it, once it was indexed by a value
---@field arrayRegion integer?
local Record = {}
Record.__index = Record

---@class lusl.Closure
---@field prototype lusl.Prototype
---@field frame lusl.Frame
---@field name string
local Closure = {}
Closure.__index = Closure

--- A register nothing can read, and why.
---@class lusl.Unknown
---@field reason string
local Unknown = {}
Unknown.__index = Unknown

local values = {}

---@param held unknown
---@return held is lusl.Binding
function values.isBinding(held) return type(held) == "table" and getmetatable(held) == Binding end

---@param held unknown
---@return held is lusl.Io
function values.isIo(held) return type(held) == "table" and getmetatable(held) == Io end

---@param held unknown
---@return held is lusl.Reference
function values.isReference(held) return type(held) == "table" and getmetatable(held) == Reference end

---@param held unknown
---@return held is lusl.Record
function values.isRecord(held) return type(held) == "table" and getmetatable(held) == Record end

---@param held unknown
---@return held is lusl.Closure
function values.isClosure(held) return type(held) == "table" and getmetatable(held) == Closure end

---@param held unknown
---@return held is lusl.Unknown
function values.isUnknown(held) return type(held) == "table" and getmetatable(held) == Unknown end

---@param held lusl.Binding
---@return lusl.Binding
function values.binding(held) return setmetatable(held, Binding) end

---@param members table<string, lusl.ir.Root|lusl.Binding>
---@return lusl.Io
function values.io(members) return setmetatable({ members = members, used = {} }, Io) end

---@param fields table<unknown, unknown>
---@param region integer
---@return lusl.Record
function values.record(fields, region) return setmetatable({ fields = fields, region = region }, Record) end

---@param prototype lusl.Prototype
---@param frame lusl.Frame
---@param name string
---@return lusl.Closure
function values.closure(prototype, frame, name)
	return setmetatable({ prototype = prototype, frame = frame, name = name }, Closure)
end

---@param reason string
---@return lusl.Unknown
function values.unknown(reason) return setmetatable({ reason = reason }, Unknown) end

--- What a register holds after `nil` was written to it.
values.NIL = values.unknown("this may be nil")

---@param held unknown
---@return string
function values.describe(held)
	if ops.isOperand(held) then return ops.typeOf(held).name end
	if values.isBinding(held) then return held.type.name end
	if values.isReference(held) then return held.place.type.name end
	if held == nil or held == values.NIL then return "nil" end
	return "a " .. type(held)
end

--- Reads a place: the value where there is one, a reference to an array or a struct.
---@param block lusl.ir.Block
---@param place lusl.ir.Place
---@return lusl.ir.Node|lusl.Reference
function values.fetch(block, place)
	if not types.isValue(place.type) then return setmetatable({ place = place }, Reference) end
	return ops.add(block, ir.load(place))
end

---@param place lusl.ir.Place
---@param name string
---@return lusl.ir.Place
local function fieldOf(place, name)
	for _, field in ipairs(place.type.fields or {}) do
		if field.name == name then return ir.into(place, { field = field }, field.type) end
	end
	fault.raise("%s has no field `%s`", place.type.name, name)
end

--- The element of an array at a place. The arrays of a buffer start at 0.
---@param block lusl.ir.Block
---@param place lusl.ir.Place
---@param key unknown
---@return lusl.ir.Place
local function elementOf(block, place, key)
	local held = place.type
	if not held.element or held.kind ~= "array" then fault.raise("%s has no elements", held.name) end
	if not ops.isOperand(key) then fault.raise("an index has to be a number") end
	if type(key) == "number" and held.count and (key < 0 or key >= held.count) then
		fault.raise("index %s is outside of %s, which starts at 0", key, held.name)
	end
	local isUnsigned = ops.typeOf(key) == types.uint
	local index = ops.expect(block, key, isUnsigned and types.uint or types.int, "an index")
	return ir.into(place, { index = index }, held.element)
end

---@param block lusl.ir.Block
---@param place lusl.ir.Place
---@param key unknown
---@return lusl.ir.Place
function values.into(block, place, key)
	if type(key) == "string" then return fieldOf(place, key) end
	return elementOf(block, place, key)
end

--- Writes a value to a place, a table field by field.
---@param block lusl.ir.Block
---@param place lusl.ir.Place
---@param held unknown
---@param name string
---@return nil
function values.store(block, place, held, name)
	if ops.isOperand(held) then
		local statement = ir.statement("store")
		statement.value = ops.expect(block, held, place.type, "`" .. name .. "`")
		statement.place = place
		block[#block + 1] = statement
		return
	end
	if place.type.kind ~= "struct" or not (values.isRecord(held) or values.isReference(held)) then
		fault.raise("`%s` has to be %s, not %s", name, place.type.name, values.describe(held))
	end
	for _, field in ipairs(place.type.fields or {}) do
		local part
		if values.isRecord(held) then
			part = held.fields[field.name]
		else
			part = values.fetch(block, fieldOf(held.place, field.name))
		end
		if part == nil then fault.raise("`%s` needs the field `%s`", name, field.name) end
		values.store(block, fieldOf(place, field.name), part, field.name)
	end
end

--- The elements of a list made of values, as one array.
---@param block lusl.ir.Block
---@param list table<unknown, unknown>
---@return lusl.ir.Node
function values.array(block, list)
	---@type lusl.Operand?
	local widest
	local count = 0
	while list[count + 1] ~= nil do
		count = count + 1
		local element = list[count]
		if not ops.isOperand(element) then fault.raise("element %d is not a value", count) end
		local held = widest == nil and ops.typeOf(element) or ops.join(widest --[[@as lusl.Operand]], element)
		if not held then fault.raise("element %d has another type than the ones before it", count) end
		if widest == nil or ops.typeOf(widest) ~= held then widest = element end
	end
	if widest == nil then fault.raise("an empty table cannot be indexed by a value") end

	local held = ops.typeOf(widest)
	---@type lusl.ir.Node[]
	local args = {}
	for index = 1, count do args[index] = ops.expect(block, list[index] --[[@as lusl.Operand]], held, "element " .. index) end
	return ir.node("construct", types.array(held, count), args)
end

values.isConstant = constant.is

return values
