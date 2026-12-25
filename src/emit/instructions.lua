--- The instructions of a function in SPIR-V.

local builtins = require("lusl.builtins")
local ir = require("lusl.ir")
local ops = require("lusl.ops")
local types = require("lusl.types")

---@class lusl.SpirvWriter
---@field asm lusl.Assembler
---@field module lusl.ir.Module
---@field library integer the id of GLSL.std.450
---@field ids table<lusl.ir.Node, integer>
---@field variables table<lusl.ir.Root|lusl.Binding|lusl.ir.Node, integer>
---@field functions table<lusl.ir.Function, integer>
---@field body integer[] the instructions of the function being written
---@field isOpen boolean whether the current block has no end yet
---@field breakTo integer
---@field continueTo integer
local Writer = {}
Writer.__index = Writer

--- For float, uint and int.
---@type table<string, integer[]>
local BINARY = {
	add = { 129, 128, 128 }, sub = { 131, 130, 130 }, mul = { 133, 132, 132 }, div = { 136, 134, 135 },
	mod = { 141 }, rem = { 0, 137, 138 }, lt = { 184, 176, 177 }, le = { 188, 178, 179 }, eq = { 180, 170, 170 },
	band = { 0, 199, 199 }, bor = { 0, 197, 197 }, bxor = { 0, 198, 198 }, shl = { 0, 196, 196 }, shr = { 0, 194, 195 },
}
---@type table<string, integer>
local BOOLEAN = { ["and"] = 167, ["or"] = 166, eq = 164 }
---@type table<string, integer>
local INSTRUCTIONS = { Dot = 148, DPdx = 207, DPdy = 208, Fwidth = 209, Transpose = 84 }
---@type table<string, integer>
local CONVERSIONS = {
	["float>int"] = 110, ["float>uint"] = 109, ["int>float"] = 111, ["uint>float"] = 112, ["int>uint"] = 124, ["uint>int"] = 124,
}

---@param numbers table<string, integer>
---@param name string
---@return integer
local function numberOf(numbers, name)
	return numbers[name] or error("lusl: SPIR-V has nothing for " .. name)
end

--- Which one of three is for a component type.
---@param numbers integer[]
---@param scalar lusl.ir.ScalarName
---@return integer
local function pick(numbers, scalar)
	return numbers[scalar == "float" and 1 or scalar == "uint" and 2 or 3] or error("lusl: SPIR-V has nothing for " .. scalar)
end

---@param name string
---@param scalar lusl.ir.ScalarName
---@return integer
local function binaryOf(name, scalar)
	return pick(BINARY[name] or error("lusl: SPIR-V has no operator " .. name), scalar)
end

--- An instruction with a result.
---@param opcode integer
---@param held integer the type of the result
---@param ... integer
---@return integer
function Writer:result(opcode, held, ...)
	local made = self.asm:id()
	self.asm:put(self.body, opcode, held, made, ...)
	return made
end

---@param opcode integer
---@param held integer
---@param list integer[]
---@return integer
function Writer:resultOf(opcode, held, list)
	local made = self.asm:id()
	local words = { held, made }
	for _, word in ipairs(list) do words[#words + 1] = word end
	self.asm:putList(self.body, opcode, words)
	return made
end

---@param id integer
---@return nil
function Writer:label(id)
	self.asm:put(self.body, 248, id)
	self.isOpen = true
end

---@param to integer
---@return nil
function Writer:jump(to)
	if self.isOpen then self.asm:put(self.body, 249, to) end
	self.isOpen = false
end

---@param root lusl.ir.Root
---@return lusl.LayoutRule?
local function ruleOf(root)
	return root.kind == "uniform" and "std140" or root.kind == "storage" and "std430" or nil
end

---@type table<lusl.ir.RootKind, lusl.StorageClass>
local CLASSES = {
	variable = "Function", uniform = "Uniform", storage = "Uniform", input = "Input", output = "Output", constant = "Private",
}

---@param held lusl.ir.Root|lusl.Binding|lusl.ir.Node
---@return integer
function Writer:variableOf(held)
	return self.variables[held] or error("lusl: a variable is used before it is declared")
end

---@param place lusl.ir.Place
---@return integer
function Writer:pointer(place)
	local root = place.root
	local variable = self:variableOf(root)
	---@type integer[]
	local steps = {}
	if root.binding and not (types.isOpen(root.type) and root.type.fields) then
		steps[1] = self.asm:integer(0, types.int)
	end
	local held = root.type
	for _, step in ipairs(place.path) do
		if step.field then
			for index, field in ipairs(held.fields or {}) do
				if field == step.field then steps[#steps + 1] = self.asm:integer(index - 1, types.int) end
			end
			held = step.field.type
		elseif step.index then
			steps[#steps + 1] = self:value(step.index)
			held = held.element or held
		end
	end
	if #steps == 0 then return variable end
	local pointee = self.asm:type(place.type, ruleOf(root))
	return self:resultOf(65, self.asm:pointer(CLASSES[root.kind], pointee), { variable, unpack(steps) })
end

---@param node lusl.ir.Node
---@return integer
function Writer:value(node)
	local held = self.ids[node]
	if held then return held end
	if ops.isConstant(node) then return self.asm:constant(node) end
	error("lusl: a value is used before it is computed: " .. node.op)
end

--- A number as wide as the vector it meets.
---@param node lusl.ir.Node
---@param size integer
---@return integer
function Writer:widened(node, size)
	local id = self:value(node)
	if node.type.size == size then return id end
	local parts = {}
	for index = 1, size do parts[index] = id end
	return self:resultOf(80, self.asm:type(types.sized(node.type.scalar, size)), parts)
end

---@param node lusl.ir.Node
---@param held integer
---@return integer
function Writer:binary(node, held)
	local left, right, name = ir.arg(node, 1), ir.arg(node, 2), node.name
	local scalar = left.type.scalar
	if scalar == "bool" then return self:result(numberOf(BOOLEAN, name), held, self:value(left), self:value(right)) end
	if name == "mul" and scalar == "float" then
		if left.type.kind == "scalar" and right.type.kind ~= "scalar" then left, right = right, left end
		local leftId, rightId = self:value(left), self:value(right)
		local isVector = right.type.kind == "vector"
		if left.type.kind == "matrix" then
			return self:result(right.type.kind == "matrix" and 146 or isVector and 145 or 143, held, leftId, rightId)
		end
		if right.type.kind == "matrix" then return self:result(144, held, leftId, rightId) end
		if left.type.kind == "vector" and not isVector then return self:result(142, held, leftId, rightId) end
	end
	local size = math.max(left.type.size, right.type.size)
	return self:result(binaryOf(name, scalar), held, self:widened(left, size), self:widened(right, size))
end

---@param node lusl.ir.Node
---@param held integer
---@return integer
function Writer:builtin(node, held)
	local number = builtins.of(node.name).spirv
	---@type integer[]
	local args = {}
	for index, arg in ipairs(node.args) do args[index] = self:value(arg) end
	if type(number) == "string" then
		-- The product of two numbers has no instruction of its own as a dot product.
		if number == "Dot" and #node.args == 2 and ir.arg(node, 1).type.size == 1 then
			return self:result(133, held, self:value(ir.arg(node, 1)), self:value(ir.arg(node, 2)))
		end
		return self:resultOf(numberOf(INSTRUCTIONS, number), held, args)
	end
	if type(number) == "table" then number = pick(number, node.type.scalar) end
	return self:resultOf(12, held, { self.library, number, unpack(args) })
end

---@param binding lusl.Binding
---@return integer
function Writer:resource(binding)
	return self:result(61, self.asm:type(binding.type), self:variableOf(binding))
end

---@param node lusl.ir.Node
---@param held integer
---@return integer
function Writer:texture(node, held)
	local texture = node.texture or error("lusl: a texture operation without a texture")
	local isArrayed = texture.type.isArrayed
	local image = self:resource(texture)
	if node.name == "size" then
		self:needs(50)
		local whole = self.asm:type(isArrayed and types.ivec3 or types.ivec2)
		if texture.kind == "storageTexture" then return self:result(104, whole, image) end
		local size = self:result(103, whole, image, self.asm:integer(0, types.int))
		return isArrayed and self:result(79, held, size, size, 0, 1) or size
	end

	local args = node.args
	local at = self:value(ir.arg(node, 1))
	if isArrayed then
		local wide = ir.arg(node, 1).type.scalar == "int" and types.ivec3 or types.vec3
		at = self:result(80, self.asm:type(wide), at, self:value(ir.arg(node, 2)))
	end
	if node.name == "fetch" then return self:result(95, held, image, at, 2, self:value(ir.arg(node, #args))) end
	local sampler = self:resource(node.sampler or error("lusl: a texture is read without a sampler"))
	local kind = self.asm:declare(27, {}, { self.asm:type(texture.type) })
	local sampled = self:result(86, kind, image, sampler)
	if node.name == "sample" then return self:result(87, held, sampled, at) end
	return self:result(88, held, sampled, at, 2, self:value(ir.arg(node, #args)))
end

---@param capability integer
---@return nil
function Writer:needs(capability)
	local words = self.asm.sections.capabilities
	for index = 2, #words, 2 do
		if words[index] == capability then return end
	end
	self.asm:put(words, 17, capability)
end

---@param node lusl.ir.Node
---@return integer
function Writer:compute(node)
	local op, args = node.op, node.args
	local held = self.asm:type(node.type)
	if op == "load" and node.place then return self:result(61, held, self:pointer(node.place)) end
	if op == "binary" then return self:binary(node, held) end
	if op == "builtin" then return self:builtin(node, held) end
	if op == "texture" then return self:texture(node, held) end
	if op == "length" and node.place then return self:length(node.place) end
	if op == "unary" then
		local opcode = node.name == "not" and 168 or node.type.scalar == "float" and 127 or 126
		return self:result(opcode, held, self:value(ir.arg(node, 1)))
	elseif op == "convert" then
		return self:convert(ir.arg(node, 1), node.type, held)
	elseif op == "column" or op == "result" then
		return self:result(81, held, self:value(ir.arg(node, 1)), (node.components[1] or 1) - 1)
	elseif op == "swizzle" then
		local from = self:value(ir.arg(node, 1))
		if #node.components == 1 then return self:result(81, held, from, (node.components[1] or 1) - 1) end
		---@type integer[]
		local words = { from, from }
		for _, component in ipairs(node.components) do words[#words + 1] = component - 1 end
		return self:resultOf(79, held, words)
	elseif op == "select" then
		local condition = self:value(ir.arg(node, 1))
		if node.type.size > 1 then
			local parts = {}
			for index = 1, node.type.size do parts[index] = condition end
			condition = self:resultOf(80, self.asm:type(types.sized("bool", node.type.size)), parts)
		end
		return self:result(169, held, condition, self:value(ir.arg(node, 2)), self:value(ir.arg(node, 3)))
	end

	---@type integer[]
	local parts = {}
	for index, arg in ipairs(args) do parts[index] = self:value(arg) end
	if op == "invoke" and node.callee then
		local result = node.callee.returnType and held or self.asm:declare(19, {}, {})
		local callee = self.functions[node.callee] or error("lusl: a function is called before it is written")
		return self:resultOf(57, result, { callee, unpack(parts) })
	end
	if #parts == 1 and node.type.kind == "vector" then
		for index = 2, node.type.size do parts[index] = parts[1] end
	end
	return self:resultOf(80, held, parts)
end

---@param node lusl.ir.Node
---@param wanted lusl.ir.Type
---@param held integer
---@return integer
function Writer:convert(node, wanted, held)
	local from, value = node.type.scalar, self:value(node)
	if from == "bool" then
		return self:result(169, held, value, self.asm:constant(ir.const(1, wanted)), self.asm:constant(ir.const(0, wanted)))
	elseif wanted.scalar == "bool" then
		return self:result(from == "float" and 183 or 171, held, value, self.asm:constant(ir.const(0, node.type)))
	end
	return self:result(numberOf(CONVERSIONS, from .. ">" .. wanted.scalar), held, value)
end

---@param place lusl.ir.Place
---@return integer
function Writer:length(place)
	local fields = place.root.type.fields
	local count = self:result(68, self.asm:type(types.uint), self:variableOf(place.root), fields and #fields - 1 or 0)
	return self:result(124, self.asm:type(types.int), count)
end

---@param block lusl.ir.Block
---@return nil
function Writer:block(block)
	for _, item in ipairs(block) do
		if not self.isOpen then return end
		if not item.isNode then
			self:statement(item)
		elseif not ops.isConstant(item) and (item.uses > 0 or (item.callee and item.callee.hasEffect)) then
			self.ids[item] = self:compute(item)
		end
	end
end

---@param item lusl.ir.Statement
---@return nil
function Writer:branch(item)
	local asm = self.asm
	local yes, no, after = asm:id(), asm:id(), asm:id()
	local hasElse = #item.otherwise > 0
	local condition = self:value(item.condition or error("lusl: an `if` without a condition"))
	asm:put(self.body, 247, after, 0)
	asm:put(self.body, 250, condition, yes, hasElse and no or after)
	self:label(yes)
	self:block(item.body)
	local isReached = self.isOpen or not hasElse
	self:jump(after)
	if hasElse then
		self:label(no)
		self:block(item.otherwise)
		isReached = isReached or self.isOpen
		self:jump(after)
	end
	self:label(after)
	if not isReached then
		asm:put(self.body, 255)
		self.isOpen = false
	end
end

---@param item lusl.ir.Statement
---@return nil
function Writer:loop(item)
	local asm = self.asm
	local header, test, body, continuing, after = asm:id(), asm:id(), asm:id(), asm:id(), asm:id()
	local outerBreak, outerContinue = self.breakTo, self.continueTo
	local index, from, to = item.index, item.from, item.to
	local variable, held, last = 0, 0, 0
	if index and from and to then
		variable, held, last = self:variableOf(index), asm:type(index.type), self:value(to)
		asm:put(self.body, 62, variable, self:value(from))
	end
	self:jump(header)
	self:label(header)
	asm:put(self.body, 246, after, continuing, 0)
	self:jump(test)
	self:label(test)
	if index then
		local now = self:result(61, held, variable)
		self.ids[index] = now
		local opcode = binaryOf(item.isBelow and "lt" or "le", index.type.scalar)
		local isGoing = item.step > 0 and self:result(opcode, asm:type(types.bool), now, last)
			or self:result(opcode, asm:type(types.bool), last, now)
		asm:put(self.body, 250, isGoing, body, after)
		self:label(body)
	end
	self.breakTo, self.continueTo = after, continuing
	self:block(item.body)
	self.breakTo, self.continueTo = outerBreak, outerContinue
	self:jump(continuing)
	self:label(continuing)
	if index then
		local now = self:result(61, held, variable)
		local by = asm:constant(ir.const(item.step, index.type))
		asm:put(self.body, 62, variable, self:result(binaryOf("add", index.type.scalar), held, now, by))
	end
	self:jump(header)
	self:label(after)
end

---@param item lusl.ir.Statement
---@return nil
function Writer:statement(item)
	local asm, op = self.asm, item.statement
	if op == "variable" and item.root then
		if item.value then asm:put(self.body, 62, self:variableOf(item.root), self:value(item.value)) end
	elseif op == "store" and item.place and item.value then
		local value = self:value(item.value)
		asm:put(self.body, 62, self:pointer(item.place), value)
	elseif op == "write" and item.texture and item.at and item.value then
		asm:put(self.body, 99, self:resource(item.texture), self:value(item.at), self:value(item.value))
	elseif op == "if" then
		self:branch(item)
	elseif op == "for" or op == "loop" then
		self:loop(item)
	elseif op == "break" then
		self:jump(self.breakTo)
	elseif op == "continue" then
		self:jump(self.continueTo)
	elseif op == "return" and item.value then
		asm:put(self.body, 254, self:value(item.value))
		self.isOpen = false
	else
		asm:put(self.body, op == "discard" and 252 or 253)
		self.isOpen = false
	end
end

--- Declares the variables of a function, which have to be at its start.
---@param block lusl.ir.Block
---@param words integer[]
---@return nil
function Writer:locals(block, words)
	---@param key lusl.ir.Root|lusl.ir.Node
	---@param held lusl.ir.Type
	---@return nil
	local function declare(key, held)
		local made = self.asm:id()
		self.asm:put(words, 59, self.asm:pointer("Function", self.asm:type(held)), made, 7)
		self.variables[key] = made
	end
	for _, item in ipairs(block) do
		if not item.isNode then
			if item.statement == "variable" and item.root then declare(item.root, item.root.type) end
			if item.index then declare(item.index, item.index.type) end
			self:locals(item.body, words)
			self:locals(item.otherwise, words)
		end
	end
end

---@param func lusl.ir.Function
---@param id integer
---@return nil
function Writer:func(func, id)
	local asm = self.asm
	local words = asm.sections.functions
	local result = func.returnType and asm:type(func.returnType) or asm:declare(19, {}, {})
	---@type integer[]
	local signature = { result }
	for _, parameter in ipairs(func.parameters) do signature[#signature + 1] = asm:type(parameter.type) end
	asm:put(words, 54, result, id, 0, asm:declare(33, {}, signature))
	for _, parameter in ipairs(func.parameters) do
		local made = asm:id()
		asm:put(words, 55, asm:type(parameter.type), made)
		self.ids[parameter] = made
	end
	asm:put(words, 248, asm:id())
	self:locals(func.body, words)
	self.body, self.isOpen = {}, true
	self:block(func.body)
	if self.isOpen then asm:put(self.body, func.returnType and 255 or 253) end
	for _, word in ipairs(self.body) do words[#words + 1] = word end
	asm:put(words, 56)
end

local instructions = { CLASSES = CLASSES }

---@param asm lusl.Assembler
---@param module lusl.ir.Module
---@return lusl.SpirvWriter
function instructions.new(asm, module)
	---@type lusl.SpirvWriter
	local writer = {
		asm = asm, module = module, library = asm:id(), ids = {}, variables = {}, functions = {}, body = {}, isOpen = false,
		breakTo = 0, continueTo = 0,
	}
	return setmetatable(writer, Writer)
end

return instructions
