--- The parts of a SPIR-V module that are declared once: types, constants, variables, decorations.

local bit = require("bit")
local ffi = require("ffi")
local formats = require("lusl.formats")
local ir = require("lusl.ir")
local layout = require("lusl.layout")
local types = require("lusl.types")

ffi.cdef [[
	typedef union { float value; uint32_t word; } lusl_float_word;
]]
local floatWord = ffi.new("lusl_float_word")

local DECORATE, MEMBER_DECORATE = 71, 72
local BUFFER_BLOCK, COLUMN_MAJOR, ARRAY_STRIDE, MATRIX_STRIDE, OFFSET, BLOCK = 3, 5, 6, 7, 35, 2

---@alias lusl.StorageClass "UniformConstant"|"Input"|"Uniform"|"Output"|"Private"|"Function"
---@type table<lusl.StorageClass, integer>
local STORAGE_CLASSES = { UniformConstant = 0, Input = 1, Uniform = 2, Output = 3, Private = 6, Function = 7 }

---@alias lusl.Section "capabilities"|"modes"|"decorations"|"globals"|"functions"

---@class lusl.Assembler
---@field sections table<lusl.Section, integer[]>
---@field lastId integer
---@field known table<string, integer> ids of types and constants, by what they are
---@field structs table<lusl.LayoutRule, table<lusl.ir.Type, integer>>
local Assembler = {}
Assembler.__index = Assembler

---@return integer
function Assembler:id()
	self.lastId = self.lastId + 1
	return self.lastId
end

---@param words integer[]
---@param opcode integer
---@param ... integer
---@return nil
function Assembler:put(words, opcode, ...)
	local count = select("#", ...)
	words[#words + 1] = (count + 1) * 65536 + opcode
	for index = 1, count do words[#words + 1] = (select(index, ...)) end
end

---@param words integer[]
---@param opcode integer
---@param list integer[]
---@return nil
function Assembler:putList(words, opcode, list)
	words[#words + 1] = (#list + 1) * 65536 + opcode
	for index = 1, #list do words[#words + 1] = list[index] end
end

--- The words of a string, which ends in a zero byte.
---@param text string
---@return integer[]
function Assembler:text(text)
	text = text .. ("\0"):rep(4 - #text % 4)
	---@type integer[]
	local words = {}
	for at = 1, #text, 4 do
		local a, b, c, d = text:byte(at, at + 3)
		words[#words + 1] = a + b * 256 + c * 65536 + d * 16777216
	end
	return words
end

---@param target integer
---@param ... integer
---@return nil
function Assembler:decorate(target, ...)
	self:put(self.sections.decorations, DECORATE, target, ...)
end

--- Declares something in the global section once.
---@param opcode integer
---@param before integer[] operands before the result
---@param after integer[] operands after it
---@return integer
function Assembler:declare(opcode, before, after)
	local key = opcode .. ":" .. table.concat(before, ",") .. ":" .. table.concat(after, ",")
	local held = self.known[key]
	if held then return held end
	held = self:id()
	self.known[key] = held
	---@type integer[]
	local words = {}
	for _, word in ipairs(before) do words[#words + 1] = word end
	words[#words + 1] = held
	for _, word in ipairs(after) do words[#words + 1] = word end
	self:putList(self.sections.globals, opcode, words)
	return held
end

--- The id of a type. In a buffer the same type has another id for each layout.
---@param held lusl.ir.Type
---@param rule lusl.LayoutRule?
---@return integer
function Assembler:type(held, rule)
	if held.kind == "scalar" then
		if held.scalar == "bool" then return self:declare(20, {}, {}) end
		if held.scalar == "float" then return self:declare(22, {}, { 32 }) end
		return self:declare(21, {}, { 32, held.scalar == "int" and 1 or 0 })
	end
	if held.kind == "vector" then return self:declare(23, {}, { self:type(types.sized(held.scalar, 1)), held.size }) end
	if held.kind == "matrix" then return self:declare(24, {}, { self:type(types.sized("float", held.size)), held.size }) end
	if held.kind == "sampler" then return self:declare(26, {}, {}) end
	if held.kind == "texture" or held.kind == "storageTexture" then
		local isStorage = held.kind == "storageTexture"
		local format = isStorage and formats.of(held.format).spirv or 0
		return self:declare(25, {}, { self:type(types.float), 1, 0, held.isArrayed and 1 or 0, 0, isStorage and 2 or 1, format })
	end
	if held.isResults then
		---@type integer[]
		local members = {}
		for index, field in ipairs(held.fields or {}) do members[index] = self:type(field.type) end
		return self:declare(30, {}, members)
	end
	if held.fields then return self:struct(held, rule or "std430") end

	local element = self:type(held.element or types.float, rule)
	if not rule then return self:declare(28, {}, { element, self:integer(held.count or 1, types.uint) }) end
	-- An array with a stride is not the same type as one without, so the stride is part of the key.
	local stride = layout.of(held, rule).stride
	local key = "array:" .. element .. ":" .. (held.count or 0) .. ":" .. stride
	local made = self.known[key]
	if made then return made end
	local length = held.count and self:integer(held.count, types.uint)
	made = self:id()
	self.known[key] = made
	if length then
		self:put(self.sections.globals, 28, made, element, length)
	else
		self:put(self.sections.globals, 29, made, element)
	end
	self:decorate(made, ARRAY_STRIDE, stride)
	return made
end

---@param made integer
---@param index integer
---@param held lusl.ir.Type
---@param offset integer
---@return nil
function Assembler:member(made, index, held, offset)
	local words = self.sections.decorations
	self:put(words, MEMBER_DECORATE, made, index, OFFSET, offset)
	while held.element and held.kind == "array" do held = held.element end
	if held.kind == "matrix" then
		self:put(words, MEMBER_DECORATE, made, index, COLUMN_MAJOR)
		self:put(words, MEMBER_DECORATE, made, index, MATRIX_STRIDE, 16)
	end
end

---@param held lusl.ir.Type
---@param rule lusl.LayoutRule
---@return integer
function Assembler:struct(held, rule)
	local made = self.structs[rule][held]
	if made then return made end
	---@type integer[]
	local words = { 0 }
	local fields = layout.of(held, rule).fields
	for index, field in ipairs(fields) do words[index + 1] = self:type(field.type, rule) end
	made = self:id()
	words[1] = made
	self.structs[rule][held] = made
	self:putList(self.sections.globals, 30, words)
	for index, field in ipairs(fields) do self:member(made, index - 1, field.type, field.offset) end
	return made
end

--- The struct a buffer's variable has. A struct which ends in an open array has to be it itself.
---@param held lusl.ir.Type
---@param rule lusl.LayoutRule
---@return integer
function Assembler:block(held, rule)
	local decoration = rule == "std140" and BLOCK or BUFFER_BLOCK
	if types.isOpen(held) and held.fields then
		local made = self:struct(held, rule)
		self:decorate(made, decoration)
		return made
	end
	local inner = self:type(held, rule)
	local made = self:id()
	self:put(self.sections.globals, 30, made, inner)
	self:member(made, 0, held, 0)
	self:decorate(made, decoration)
	return made
end

---@param class lusl.StorageClass
---@param pointee integer
---@return integer
function Assembler:pointer(class, pointee)
	return self:declare(32, {}, { STORAGE_CLASSES[class], pointee })
end

---@param class lusl.StorageClass
---@param pointee integer
---@param value integer?
---@return integer
function Assembler:variable(class, pointee, value)
	local pointer, made = self:pointer(class, pointee), self:id()
	if value then
		self:put(self.sections.globals, 59, pointer, made, STORAGE_CLASSES[class], value)
	else
		self:put(self.sections.globals, 59, pointer, made, STORAGE_CLASSES[class])
	end
	return made
end

---@param value number
---@param held lusl.ir.Type
---@return integer
function Assembler:integer(value, held)
	return self:declare(43, { self:type(held) }, { value % 4294967296 --[[@as integer]] })
end

--- A node made of constants, as a constant.
---@param node lusl.ir.Node
---@return integer
function Assembler:constant(node)
	local held, value = node.type, node.value
	if node.op == "const" then
		if type(value) == "boolean" then return self:declare(value and 41 or 42, { self:type(held) }, {}) end
		if held.scalar ~= "float" then return self:integer(value, held) end
		if value ~= value or value == math.huge or value == -math.huge then
			error("lusl: a shader cannot have the constant " .. tostring(value), 0)
		end
		floatWord.value = value
		return self:declare(43, { self:type(held) }, { tonumber(floatWord.word) --[[@as integer]] })
	end
	---@type integer[]
	local parts = {}
	for index, arg in ipairs(node.args) do parts[index] = self:constant(arg) end
	if held.kind == "vector" then
		for index = #parts + 1, #node.args == 1 and held.size or 0 do parts[index] = parts[1] end
	end
	if held.kind == "vector" and #parts ~= held.size then return self:flattened(node) end
	return self:declare(44, { self:type(held) }, parts)
end

--- `vec4(vec3(0), 1)`: the parts of a constant vector are its components.
---@param node lusl.ir.Node
---@return integer
function Assembler:flattened(node)
	---@type integer[]
	local parts = {}
	for _, arg in ipairs(node.args) do
		local count = arg.type.size
		for index = 1, count do
			local component = arg
			if arg.op == "construct" then component = ir.arg(arg, #arg.args == 1 and 1 or index) end
			parts[#parts + 1] = self:constant(component)
		end
	end
	return self:declare(44, { self:type(node.type) }, parts)
end

--- The finished module.
---@return string
function Assembler:binary()
	local parts = {}
	---@param word integer
	---@return nil
	local function add(word)
		parts[#parts + 1] = string.char(bit.band(word, 255), bit.band(bit.rshift(word, 8), 255),
			bit.band(bit.rshift(word, 16), 255), bit.rshift(word, 24))
	end
	for _, word in ipairs({ 0x07230203, 0x00010000, 0, self.lastId + 1, 0 }) do add(word) end
	for _, name in ipairs({ "capabilities", "modes", "decorations", "globals", "functions" }) do
		local section = self.sections[name]
		for index = 1, #section do add(section[index]) end
	end
	return table.concat(parts)
end

local assembler = {}

---@return lusl.Assembler
function assembler.new()
	---@type lusl.Assembler
	local made = {
		sections = { capabilities = {}, modes = {}, decorations = {}, globals = {}, functions = {} },
		lastId = 0, known = {}, structs = { std140 = {}, std430 = {} },
	}
	return setmetatable(made, Assembler)
end


return assembler
