--- Reads a function's bytecode out of `string.dump`. The dump format has a version, it is the same
--- on every platform and in every VM made from LuaJIT 2.1, and it works for functions whose source
--- file is not there: a compiled application, a phone, a web page.

local bytecode = {}

local NAMES = "ISLT ISGE ISLE ISGT ISEQV ISNEV ISEQS ISNES ISEQN ISNEN ISEQP ISNEP ISTC ISFC IST ISF "
	.. "ISTYPE ISNUM MOV NOT UNM LEN ADDVN SUBVN MULVN DIVVN MODVN ADDNV SUBNV MULNV DIVNV MODNV "
	.. "ADDVV SUBVV MULVV DIVVV MODVV POW CAT KSTR KCDATA KSHORT KNUM KPRI KNIL UGET USETV USETS USETN "
	.. "USETP UCLO FNEW TNEW TDUP GGET GSET TGETV TGETS TGETB TGETR TSETV TSETS TSETB TSETM TSETR CALLM "
	.. "CALL CALLMT CALLT ITERC ITERN VARG ISNEXT RETM RET RET0 RET1 FORI JFORI FORL IFORL JFORL ITERL "
	.. "IITERL JITERL LOOP ILOOP JLOOP JMP BNOT BAND BOR BXOR BSHL BSHR BSAR"

---@type string[]
local OPCODES = {}
for name in NAMES:gmatch("%S+") do OPCODES[#OPCODES + 1] = name end

local FLAG_BIG_ENDIAN, FLAG_STRIPPED, FLAG_TWO_SLOT_FRAMES = 1, 2, 8

---@class lusl.Instruction
---@field op string
---@field a integer
---@field b integer
---@field c integer
---@field d integer

---@class lusl.Local
---@field name string
---@field slot integer
---@field first integer the first instruction it is live at
---@field last integer the first instruction it is not

--- What a table literal starts as, for TDUP.
---@class lusl.Template
---@field [unknown] unknown

---@class lusl.Prototype
---@field source string
---@field parameterCount integer
---@field frameSize integer
---@field argumentBase integer how far the first argument is from the called function
---@field code lusl.Instruction[]
---@field objects table<integer, unknown> strings, table templates and prototypes, by operand
---@field numbers table<integer, number>
---@field upvalues integer[]
---@field lines integer[]
---@field locals lusl.Local[]
local Prototype = {}
Prototype.__index = Prototype

---@class lusl.Reader
---@field text string
---@field at integer
local Reader = {}
Reader.__index = Reader

---@return integer
function Reader:byte()
	local value = self.text:byte(self.at) or error("lusl: the bytecode ends early")
	self.at = self.at + 1
	return value
end

---@return number
function Reader:varint()
	local value, scale = 0, 1
	while true do
		local byte = self:byte()
		value = value + byte % 128 * scale
		if byte < 128 then return value end
		scale = scale * 128
	end
end

---@param length number
---@return string
function Reader:take(length)
	local text = self.text:sub(self.at, self.at + length - 1)
	self.at = self.at + length --[[@as integer]]
	return text
end

---@param width integer
---@return integer
function Reader:fixed(width)
	local value, scale = 0, 1
	for _ = 1, width do
		value = value + self:byte() * scale
		scale = scale * 256
	end
	return value
end

---@return string
function Reader:cstring()
	local stop = self.text:find("\0", self.at, true) or error("lusl: the bytecode ends early")
	local text = self.text:sub(self.at, stop - 1)
	self.at = stop + 1
	return text
end

---@param low number
---@param high number
---@return number
local function toDouble(low, high)
	local sign = high >= 0x80000000 and -1 or 1
	local exponent = math.floor(high / 0x100000) % 0x800
	local mantissa = (high % 0x100000) * 0x100000000 + low
	if exponent == 0x7ff then return mantissa == 0 and sign * math.huge or 0 / 0 end
	if exponent == 0 then return sign * math.ldexp(mantissa, -1074) end
	return sign * math.ldexp(mantissa + 0x10000000000000, exponent - 1075)
end

---@param value number
---@return number
local function toSigned(value)
	return value >= 0x80000000 and value - 0x100000000 or value
end

---@return unknown
function Reader:tableValue()
	local tag = self:varint()
	if tag == 0 then return nil end
	if tag == 1 then return false end
	if tag == 2 then return true end
	if tag == 3 then return toSigned(self:varint()) end
	if tag == 4 then
		local low = self:varint()
		return toDouble(low, self:varint())
	end
	return self:take(tag - 5)
end

---@return lusl.Template
function Reader:template()
	---@type lusl.Template
	local template = {}
	local arrayCount, hashCount = self:varint(), self:varint()
	for index = 0, arrayCount - 1 do template[index] = self:tableValue() end
	for _ = 1, hashCount do
		local key = self:tableValue()
		template[key] = self:tableValue()
	end
	return template
end

--- Numbers use the lowest bit of the first byte to tell doubles from integers.
---@return number
function Reader:number()
	local first = self:byte()
	local isDouble = first % 2 == 1
	local value = math.floor(first / 2) % 64
	if first >= 128 then value = value + self:varint() * 64 end
	if isDouble then return toDouble(value, self:varint()) end
	return toSigned(value)
end

---@param prototype lusl.Prototype
---@param lineCount number
---@param firstLine number
---@param upvalueCount integer
---@return nil
function Reader:debugInfo(prototype, lineCount, firstLine, upvalueCount)
	local width = lineCount < 256 and 1 or lineCount < 65536 and 2 or 4
	for index = 1, #prototype.code do
		prototype.lines[index] = firstLine + self:fixed(width) --[[@as integer]]
	end
	for _ = 1, upvalueCount do self:cstring() end

	---@type integer
	local at = 0
	while true do
		local tag = self:byte()
		if tag == 0 then break end
		local name = ""
		if tag >= 7 then name = string.char(tag) .. self:cstring() end
		at = at + self:varint() --[[@as integer]]
		local last = at + self:varint() --[[@as integer]]
		local slot = 0
		for index = 1, #prototype.locals do
			if prototype.locals[index].last > at then slot = slot + 1 end
		end
		prototype.locals[#prototype.locals + 1] = { name = name, slot = slot, first = at, last = last }
	end
end

---@param source string
---@param flags integer
---@param children lusl.Prototype[] the prototypes read so far that no other one has taken
---@return lusl.Prototype
function Reader:prototype(source, flags, children)
	self:byte()
	local parameterCount, frameSize, upvalueCount = self:byte(), self:byte(), self:byte()
	local objectCount, numberCount, codeCount = self:varint(), self:varint(), self:varint()
	local debugSize, firstLine, lineCount = 0, 0, 0
	if flags % (2 * FLAG_STRIPPED) < FLAG_STRIPPED then
		debugSize = self:varint()
		if debugSize > 0 then firstLine, lineCount = self:varint(), self:varint() end
	end

	---@type lusl.Prototype
	local prototype = setmetatable({
		source = source,
		parameterCount = parameterCount,
		frameSize = frameSize,
		argumentBase = flags % (2 * FLAG_TWO_SLOT_FRAMES) >= FLAG_TWO_SLOT_FRAMES and 2 or 1,
		code = {},
		objects = {},
		numbers = {},
		upvalues = {},
		lines = {},
		locals = {},
	}, Prototype)
	for index = 1, codeCount do
		local op, a, c, b = self:byte(), self:byte(), self:byte(), self:byte()
		prototype.code[index] = { op = OPCODES[op + 1] or "?", a = a, b = b, c = c, d = b * 256 + c }
	end
	for index = 1, upvalueCount do prototype.upvalues[index] = self:fixed(2) end
	for operand = objectCount - 1, 0, -1 do
		local tag = self:varint()
		if tag == 0 then
			prototype.objects[operand] = table.remove(children)
		elseif tag == 1 then
			prototype.objects[operand] = self:template()
		elseif tag >= 5 then
			prototype.objects[operand] = self:take(tag - 5)
		else
			for _ = 1, tag == 4 and 4 or 2 do self:varint() end
		end
	end
	for operand = 0, numberCount - 1 do prototype.numbers[operand] = self:number() end
	if debugSize > 0 then self:debugInfo(prototype, lineCount, firstLine, upvalueCount) end
	return prototype
end

---@type table<function, lusl.Prototype>
local cache = setmetatable({}, { __mode = "k" })

---@param target function
---@return lusl.Prototype
function bytecode.read(target)
	local held = cache[target]
	if held then return held end

	---@type lusl.Reader
	local reader = setmetatable({ text = string.dump(target), at = 1 }, Reader)
	if reader:take(4) ~= "\27LJ\2" then error("lusl: this Lua VM has another bytecode than LuaJIT 2.1") end
	local flags = reader:varint()
	if flags % 2 == FLAG_BIG_ENDIAN then error("lusl: big-endian bytecode is not supported") end
	local source = "?"
	if flags % (2 * FLAG_STRIPPED) < FLAG_STRIPPED then source = reader:take(reader:varint()) end

	---@type lusl.Prototype[]
	local prototypes = {}
	while reader:varint() > 0 do
		local prototype = reader:prototype(source, flags, prototypes)
		prototypes[#prototypes + 1] = prototype
	end
	held = prototypes[1] or error("lusl: the bytecode has no function")
	cache[target] = held
	return held
end

---@param value unknown
---@return value is lusl.Prototype
function bytecode.isPrototype(value)
	return type(value) == "table" and getmetatable(value) == Prototype
end

---@param prototype lusl.Prototype
---@param at integer
---@return lusl.Instruction
function bytecode.at(prototype, at)
	return prototype.code[at] or error("lusl: there is no instruction " .. at)
end

--- The local variable a register holds just before an instruction, if the bytecode has names.
---@param prototype lusl.Prototype
---@param slot integer
---@param at integer
---@return string?
function bytecode.localName(prototype, slot, at)
	for index = 1, #prototype.locals do
		local held = prototype.locals[index]
		if held.slot == slot and held.first <= at and at < held.last and held.name ~= "" then return held.name end
	end
	return nil
end

return bytecode
