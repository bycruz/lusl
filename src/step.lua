--- Runs single instructions on values that are not there yet.

local builtins = require("lusl.builtins")
local bytecode = require("lusl.bytecode")
local constant = require("lusl.constant")
local fault = require("lusl.fault")
local ir = require("lusl.ir")
local member = require("lusl.member")
local ops = require("lusl.ops")
local types = require("lusl.types")
local values = require("lusl.values")

local step = {}

local LITERALS = { [0] = values.NIL, [1] = false, [2] = true }
---@type table<string, "add"|"sub"|"mul"|"div"|"mod">
local ARITHMETIC = { ADD = "add", SUB = "sub", MUL = "mul", DIV = "div", MOD = "mod" }
---@type table<string, "band"|"bor"|"bxor"|"shl"|"shr">
local BITWISE = { BAND = "band", BOR = "bor", BXOR = "bxor", BSHL = "shl", BSHR = "shr", BSAR = "shr" }
local REFUSED = {
	CAT = "a shader has no strings", GSET = "a shader cannot write a global",
	USETV = "a shader cannot write a variable of another function",
	USETS = "a shader cannot write a variable of another function",
	USETN = "a shader cannot write a variable of another function",
	USETP = "a shader cannot write a variable of another function",
	ITERC = "`pairs` and `ipairs` do not work in a shader, use `for index = 1, #list do`",
	ITERN = "`pairs` and `ipairs` do not work in a shader, use `for index = 1, #list do`",
	ISNEXT = "`pairs` and `ipairs` do not work in a shader, use `for index = 1, #list do`",
	VARG = "a shader has no `...`",
	KCDATA = "a shader cannot use a cdata literal",
}

---@param instruction lusl.Instruction
---@return number
local function short(instruction)
	return instruction.d >= 0x8000 and instruction.d - 0x10000 or instruction.d
end

---@param prototype lusl.Prototype
---@param index integer
---@return number
local function number(prototype, index)
	return prototype.numbers[index] or error("lusl: the bytecode has no number " .. index)
end

---@param state lusl.State
---@param register integer
---@return lusl.Operand
local function operand(state, register)
	local held = state[register]
	if ops.isOperand(held) then return held end
	if values.isUnknown(held) then fault.raise("%s", held.reason) end
	fault.raise("%s is not a number, a boolean or a vector", values.describe(held))
end

--- A value as a condition. In Lua only nil and false are false.
---@param state lusl.State
---@param register integer
---@return lusl.ir.Node|boolean
local function truth(state, register)
	local held = state[register]
	if held == nil or held == values.NIL or held == false then return false end
	if values.isUnknown(held) then fault.raise("%s", held.reason) end
	if ir.isNode(held) and held.type == types.bool then return held end
	return true
end

---@param frame lusl.Frame
---@param index integer
---@return unknown
local function upvalue(frame, index)
	local callee, closure = frame.callee, frame.closure
	if callee then
		local name, held = debug.getupvalue(callee, index + 1)
		if held == nil then return values.NIL end
		if (type(held) == "function" or type(held) == "table") and name and name ~= "" then frame.module.names[held] = name end
		return held
	end
	if not closure then return values.NIL end
	local where = closure.prototype.upvalues[index + 1] or 0
	if where < 0x8000 then return upvalue(closure.frame, where % 256) end
	local held = closure.frame.state[where % 256]
	if values.isReference(held) and not ir.isFixed(held.place) then
		fault.raise("a function cannot use this variable of the function around it, pass it as a parameter")
	end
	if ir.isNode(held) and not ops.isConstant(held) then
		-- What only reads an input or a uniform can be read again.
		local place = held.op == "load" and held.place
		if place and place.root.kind ~= "variable" and not place.root.isWritable and ir.isFixed(place) then return held end
		fault.raise("a function cannot use this variable of the function around it, pass it as a parameter")
	end
	return held
end

---@param frame lusl.Frame
---@return table<string, unknown>
local function environment(frame)
	while frame.closure do frame = frame.closure.frame end
	return getfenv(frame.callee)
end

---@param frame lusl.Frame
---@param instruction lusl.Instruction
---@param state lusl.State
---@param block lusl.ir.Block
---@param count integer
---@return unknown[] results
---@return boolean isEnd whether nothing comes after it
local function call(frame, instruction, state, block, count)
	local callee = state[instruction.a]
	---@type unknown[]
	local args = {}
	for index = 1, count do
		local held = state[instruction.a + frame.prototype.argumentBase + index - 1]
		if values.isUnknown(held) and held ~= values.NIL then fault.raise("%s", held.reason) end
		args[index] = held == nil and values.NIL or held
	end
	if types.isType(callee) then
		---@type lusl.Operand[]
		local parts = {}
		for index = 1, count do
			local arg = args[index]
			if not ops.isOperand(arg) then
				fault.raise("argument %d of %s cannot be %s", index, callee.name, values.describe(arg))
			end
			parts[index] = arg
		end
		return { ops.construct(block, callee, parts) }, false
	end
	if values.isClosure(callee) then return frame.module:invoke(callee, callee.prototype, args, block), false end
	if type(callee) ~= "function" then fault.raise("this calls %s", values.describe(callee)) end
	if callee == builtins.discard then
		if frame.module.stage ~= "fragment" then fault.raise("discard only works in a fragment shader") end
		block[#block + 1] = ir.statement("discard")
		frame.func.hasEffect = true
		return {}, true
	end
	local handler = builtins.handler(callee)
	if handler then
		local site = { block = block, stage = frame.module.stage }
		return { handler(site, args) }, false
	end
	if debug.getinfo(callee, "S").what == "C" then fault.raise("this function does not exist in shaders") end
	return frame.module:invoke(callee, bytecode.read(callee), args, block), false
end

--- How many values the last call left behind, for an instruction which takes all of them.
---@param state lusl.State
---@return integer
local function pending(state)
	return state.pending or error("lusl: there is no call before this")
end

---@param state lusl.State
---@param first integer
---@param count integer
---@return unknown[]
local function valuesOf(state, first, count)
	---@type unknown[]
	local list = {}
	for index = 1, count do
		local held = state[first + index - 1]
		if held == nil then held = values.NIL end
		if values.isUnknown(held) and held ~= values.NIL then fault.raise("%s", held.reason) end
		list[index] = held
	end
	return list
end

---@param frame lusl.Frame
---@param list unknown[]
---@param block lusl.ir.Block
---@return nil
local function returns(frame, list, block)
	local statement = ir.statement("return")
	local func = frame.func
	block[#block + 1] = statement
	if #list == 0 or (#list == 1 and list[1] == values.NIL) then
		func.hasBareReturn = true
		return
	end
	block[#block] = nil
	if frame.module.main == func then
		fault.raise("a shader has nothing to return, assign to the outputs: `io.color = ...`")
	end

	local before = func.returnType
	---@type lusl.ir.Type[]
	local known = {}
	if before and before.isResults then
		for index, field in ipairs(before.fields or {}) do known[index] = field.type end
	else
		known[1] = before
	end
	if before and #known ~= #list then fault.raise("this returns %d value%s, and %d elsewhere", #list, #list == 1 and "" or "s", #known) end

	---@type lusl.ir.Type[]
	local wanted = {}
	for index, held in ipairs(list) do
		if not ops.isOperand(held) then
			fault.raise("a function of a shader returns numbers, booleans and vectors, not %s", values.describe(held))
		end
		local earlier = known[index]
		wanted[index] = earlier and ops.join(held, ir.node("name", earlier)) or not earlier and ops.typeOf(held)
			or fault.raise("this returns %s, and %s elsewhere", ops.typeOf(held).name, earlier.name)
	end
	local result = types.results(wanted)
	if result ~= before then
		frame.isStale = before ~= nil
		func.returnType = result
	end
	---@type lusl.ir.Node[]
	local nodes = {}
	for index, held in ipairs(list) do
		nodes[index] = ops.expect(block, held --[[@as lusl.Operand]], wanted[index] or result, "the result")
	end
	statement.value = #nodes == 1 and nodes[1] or ops.add(block, ir.node("construct", result, nodes))
	block[#block + 1] = statement
end

---@param frame lusl.Frame
---@param at integer
---@param state lusl.State
---@param block lusl.ir.Block
---@param start integer the first instruction of the block it is in
---@return boolean isEnd
local function execute(frame, at, state, block, start)
	local prototype = frame.prototype
	local instruction = bytecode.at(prototype, at)
	local op, a, b, c, d = instruction.op, instruction.a, instruction.b, instruction.c, instruction.d
	frame.module.frame, frame.module.at, frame.state = frame, at, state

	local arithmetic, form = ARITHMETIC[op:sub(1, 3)], op:sub(4)
	if arithmetic and #op == 5 then
		local left = operand(state, b)
		if form == "VV" then
			state[a] = ops.arithmetic(block, arithmetic, left, operand(state, c))
		elseif form == "VN" then
			state[a] = ops.arithmetic(block, arithmetic, left, number(prototype, c))
		else
			state[a] = ops.arithmetic(block, arithmetic, number(prototype, c), left)
		end
	elseif op == "POW" then
		state[a] = ops.arithmetic(block, "pow", operand(state, b), operand(state, c))
	elseif BITWISE[op] then
		state[a] = ops.bitwise(block, BITWISE[op], operand(state, b), operand(state, c))
	elseif op == "MOV" then
		state[a] = state[d]
	elseif op == "NOT" then
		state[a] = ops.negate(block, truth(state, d))
	elseif op == "UNM" then
		state[a] = member.minus(block, operand(state, d))
	elseif op == "LEN" then
		state[a] = member.length(state[d])
	elseif op == "KSTR" then
		state[a] = prototype.objects[d]
	elseif op == "KSHORT" then
		state[a] = short(instruction)
	elseif op == "KNUM" then
		state[a] = prototype.numbers[d]
	elseif op == "KPRI" then
		state[a] = LITERALS[d]
	elseif op == "KNIL" then
		for register = a, d do state[register] = values.NIL end
	elseif op == "UGET" then
		local held = upvalue(frame, d)
		-- A value read by the function around this one has to be read here, too.
		if ir.isNode(held) and held.place then held = values.fetch(block, held.place) end
		state[a] = held
	elseif op == "FNEW" then
		state[a] = values.closure(prototype.objects[d] --[[@as lusl.Prototype]], frame,
			bytecode.localName(prototype, a, at + 1) or "helper")
	elseif op == "TNEW" then
		state[a] = values.record({}, state.region)
	elseif op == "TDUP" then
		local fields = {}
		for key, held in pairs(prototype.objects[d] --[[@as lusl.Template]]) do fields[key] = held end
		state[a] = values.record(fields, state.region)
	elseif op == "GGET" then
		local held = environment(frame)[prototype.objects[d] --[[@as string]]]
		state[a] = held == nil and values.NIL or held
	elseif op == "TGETV" or op == "TGETR" then
		state[a] = member.get(frame, block, state[b], state[c], bytecode.localName(prototype, b, at))
	elseif op == "TGETS" then
		state[a] = member.get(frame, block, state[b], prototype.objects[c], nil)
	elseif op == "TGETB" then
		state[a] = member.get(frame, block, state[b], c, nil)
	elseif op == "TSETV" or op == "TSETR" or op == "TSETS" or op == "TSETB" then
		local key = op == "TSETS" and prototype.objects[c] or op == "TSETB" and c or state[c]
		local changed = member.set(frame, block, state, state[b], key, state[a], frame.flow:isLiveAfter(start, at, b))
		if changed then state[b] = changed end
	elseif op == "TSETM" then
		-- The index is the low half of a double.
		for index, held in ipairs(valuesOf(state, a, pending(state))) do
			member.set(frame, block, state, state[a - 1], number(prototype, d) - 4503599627370497 + index, held, true)
		end
	elseif op == "CALL" or op == "CALLM" then
		local results, isEnd = call(frame, instruction, state, block, op == "CALL" and c - 1 or c + pending(state))
		if isEnd then return true end
		state.pending = #results
		for index = 1, math.max(b == 0 and #results or b - 1, 1) do
			local held = results[index]
			state[a + index - 1] = held == nil and values.NIL or held
		end
	elseif op == "CALLT" or op == "CALLMT" then
		local results, isEnd = call(frame, instruction, state, block, op == "CALLT" and d - 1 or d + pending(state))
		if not isEnd then returns(frame, results, block) end
		return true
	elseif op == "RET0" then
		returns(frame, {}, block)
		return true
	elseif op == "RET1" or op == "RET" or op == "RETM" then
		returns(frame, valuesOf(state, a, op == "RETM" and d + pending(state) or d - 1), block)
		return true
	elseif REFUSED[op] then
		fault.raise("%s", REFUSED[op])
	elseif op ~= "JMP" and op ~= "UCLO" and op ~= "LOOP" and op ~= "FORI" and op ~= "FORL" then
		fault.raise("the bytecode instruction %s is not supported", op)
	end

	local held = state[a]
	if ir.isNode(held) and not held.label and prototype.locals[1] then held.label = bytecode.localName(prototype, a, at + 1) end
	return false
end

--- Runs the instructions of a block up to one. Returns whether the path goes on.
---@param frame lusl.Frame
---@param held lusl.Block
---@param last integer
---@param state lusl.State
---@param block lusl.ir.Block
---@return boolean
function step.run(frame, held, last, state, block)
	for at = held.first, last do
		if execute(frame, at, state, block, held.first) then return false end
	end
	return true
end

--- Runs a block that ends in a branch. The result says whether it jumps.
---@param frame lusl.Frame
---@param held lusl.Block
---@param state lusl.State
---@param block lusl.ir.Block
---@return lusl.ir.Node|boolean
function step.condition(frame, held, state, block)
	if not step.run(frame, held, held.last - 2, state, block) then return true end
	local at = held.last - 1
	frame.module.frame, frame.module.at, frame.state = frame, at, state
	local prototype = frame.prototype
	local instruction = bytecode.at(prototype, at)
	local op, a, d = instruction.op, instruction.a, instruction.d

	if op == "ISTC" or op == "IST" then return truth(state, d) end
	if op == "ISFC" or op == "ISF" then return ops.negate(block, truth(state, d)) end
	if op == "ISLT" then return ops.compare(block, "lt", operand(state, a), operand(state, d)) end
	if op == "ISGE" then return ops.negate(block, ops.compare(block, "lt", operand(state, a), operand(state, d))) end
	if op == "ISLE" then return ops.compare(block, "le", operand(state, a), operand(state, d)) end
	if op == "ISGT" then return ops.negate(block, ops.compare(block, "le", operand(state, a), operand(state, d))) end

	local right
	if op == "ISEQV" or op == "ISNEV" then
		right = state[d]
	elseif op == "ISEQS" or op == "ISNES" then
		right = prototype.objects[d]
	elseif op == "ISEQN" or op == "ISNEN" then
		right = prototype.numbers[d]
	else
		right = LITERALS[d]
	end
	local left = state[a]
	---@type lusl.ir.Node|boolean
	local isEqual
	if ops.isOperand(left) and ops.isOperand(right) and not constant.is(left) and not constant.is(right) then
		isEqual = ops.compare(block, "eq", left, right)
	else
		isEqual = left == right or (left == nil and right == values.NIL)
	end
	if op:sub(1, 4) == "ISNE" then return ops.negate(block, isEqual) end
	return isEqual
end

--- `a and b` and `a or b` as values copy their first side when they jump.
---@param frame lusl.Frame
---@param held lusl.Block
---@param state lusl.State
---@return nil
function step.takeJump(frame, held, state)
	local instruction = bytecode.at(frame.prototype, held.last - 1)
	if instruction.op == "ISTC" or instruction.op == "ISFC" then state[instruction.a] = state[instruction.d] end
end

--- The head of a `for`. Its index is an int when it starts and steps by whole numbers.
---@param frame lusl.Frame
---@param held lusl.Block
---@param state lusl.State
---@param inside lusl.State
---@param block lusl.ir.Block
---@return lusl.ir.Statement
function step.counted(frame, held, state, inside, block)
	frame.module.at = held.last
	local a = bytecode.at(frame.prototype, held.last).a
	local from, to, by = operand(state, a), operand(state, a + 1), operand(state, a + 2)
	if type(by) ~= "number" or by == 0 then fault.raise("the step of a loop has to be a constant") end
	if type(to) == "number" and ops.typeOf(from).scalar ~= "float" and by == math.floor(by) then
		to = math.floor(to)
	end
	local wanted = ops.join(from, to)
	if wanted and by ~= math.floor(by) then wanted = types.float end
	if not wanted or wanted.kind ~= "scalar" or wanted == types.bool or (wanted == types.uint and by < 0) then
		fault.raise("a loop cannot count from %s to %s", ops.typeOf(from).name, ops.typeOf(to).name)
	end
	local statement = ir.statement("for")
	statement.from = ops.expect(block, from, wanted, "the start of a loop")
	statement.to = ops.expect(block, to, wanted, "the end of a loop")
	statement.step = by
	-- `for index = 0, count - 1` as everyone else writes it.
	local last = statement.to
	if by > 0 and wanted.scalar == "int" and last.op == "binary" and last.name == "sub" then
		local less = ir.arg(last, 2)
		if less.op == "const" and less.value == 1 then statement.to, statement.isBelow = ir.arg(last, 1), true end
	end
	statement.index = ir.node("name", wanted)
	statement.index.isNatural = by > 0 and ops.isNatural(statement.from) or by < 0 and ops.isNatural(statement.to)
	statement.index.label = bytecode.localName(frame.prototype, a + 3, held.fall) or "index"
	inside[a + 3] = statement.index
	return statement
end

return step
