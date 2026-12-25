--- Compiles the control flow of one function. Registers become values; where two paths meet with
--- different values in a register, or a loop changes one, the register becomes a variable.

local bytecode = require("lusl.bytecode")
local fault = require("lusl.fault")
local flow = require("lusl.flow")
local ir = require("lusl.ir")
local ops = require("lusl.ops")
local step = require("lusl.step")
local types = require("lusl.types")
local values = require("lusl.values")

--- The registers on one path.
---@class lusl.State
---@field region integer
---@field pending integer? how many values the last call returned
---@field [integer] unknown

---@class lusl.LoopVariable
---@field register integer
---@field root lusl.ir.Root?
---@field loaded unknown what the register held at the start of the body

---@class lusl.LoopFrame
---@field loop lusl.Loop
---@field variables lusl.LoopVariable[]
---@field types table<integer, lusl.ir.Type> what the variables turned out to be
---@field isStale boolean whether a variable got a type the body was not compiled with
---@field hasBreak boolean

---@class lusl.Frame
---@field module lusl.ModuleBuilder
---@field prototype lusl.Prototype
---@field flow lusl.Flow
---@field func lusl.ir.Function
---@field callee function? the Lua function, for its upvalues
---@field closure lusl.Closure? or the closure
---@field state lusl.State the registers right now
---@field loop lusl.LoopFrame?
---@field isStale boolean whether the return type changed on the way
local Frame = {}
Frame.__index = Frame

--- A branch with no more to compute than this has both sides computed, without a jump.
local CHEAP = 4

---@param state lusl.State
---@param region integer
---@return lusl.State
local function copy(state, region)
	local made = { region = region } --[[@as lusl.State]]
	for register, held in pairs(state) do
		if type(register) == "number" then made[register] = held end
	end
	return made
end

---@param state lusl.State
---@param from lusl.State
---@return nil
local function adopt(state, from)
	for register in pairs(copy(state, 0)) do
		if type(register) == "number" then state[register] = nil end
	end
	for register, held in pairs(from) do
		if type(register) == "number" then state[register] = held end
	end
end

---@param block lusl.ir.Block
---@param from lusl.ir.Block
---@return nil
local function append(block, from)
	for index = 1, #from do block[#block + 1] = from[index] end
end

---@param block lusl.ir.Block
---@return boolean
local function isPure(block)
	for _, item in ipairs(block) do
		if not item.isNode or not ir.isPure(item) then return false end
	end
	return true
end

---@param register integer
---@param at integer
---@return string
function Frame:nameOf(register, at)
	return bytecode.localName(self.prototype, register, at) or "value"
end

---@param block lusl.ir.Block
---@param name string
---@param held lusl.ir.Type
---@param value lusl.ir.Node?
---@return lusl.ir.Root
function Frame:variable(block, name, held, value)
	---@type lusl.ir.Root
	local root = { kind = "variable", name = name, type = held, isWritable = true }
	local statement = ir.statement("variable")
	statement.root, statement.value = root, value
	block[#block + 1] = statement
	return root
end

---@param block lusl.ir.Block
---@param root lusl.ir.Root
---@param value lusl.ir.Node
---@return nil
local function store(block, root, value)
	local statement = ir.statement("store")
	statement.place, statement.value = ir.place(root), value
	block[#block + 1] = statement
end

--- Saves what the body changed for the next round, or for what comes after the loop.
---@param loopFrame lusl.LoopFrame
---@param state lusl.State
---@param block lusl.ir.Block
---@return nil
local function saveVariables(loopFrame, state, block)
	for _, variable in ipairs(loopFrame.variables) do
		local held, root = state[variable.register], variable.root
		if held ~= variable.loaded and ops.isOperand(held) then
			local value = root and ops.coerce(block, held, root.type)
			if root and value then
				store(block, root, value)
			else
				local wanted = root and ops.join(held, ir.node("name", root.type)) or not root and ops.typeOf(held)
				if wanted then
					loopFrame.types[variable.register] = wanted
					loopFrame.isStale = true
				else
					variable.root = nil
				end
			end
		elseif held ~= variable.loaded then
			variable.root = nil
		end
	end
end

--- Whether going to a block leaves this path: with a `break`, a `continue` or because the path is done.
---@param to integer
---@param state lusl.State
---@param block lusl.ir.Block
---@return boolean
function Frame:leaves(to, state, block)
	local loopFrame = self.loop
	if not loopFrame then return false end
	local loop = loopFrame.loop
	if to == loop.latch then
		saveVariables(loopFrame, state, block)
		block[#block + 1] = ir.statement("continue")
		return true
	end
	if to < loop.header or to >= loop.exit then
		if self.flow:resolve(to) ~= self.flow:resolve(loop.exit) then
			fault.raise("this jumps out of more than one loop")
		end
		saveVariables(loopFrame, state, block)
		block[#block + 1] = ir.statement("break")
		loopFrame.hasBreak = true
		return true
	end
	return false
end

--- Compiles from a block until another one. Returns whether the path gets there.
---@param from integer
---@param stop integer?
---@param state lusl.State
---@param block lusl.ir.Block
---@param isEntry boolean? whether `from` is the header of the loop this is the body of
---@return boolean
function Frame:run(from, stop, state, block, isEntry)
	---@type integer?
	local at = from
	while at do
		if at == stop then return true end
		if not isEntry and self:leaves(at, state, block) then return false end
		local loop = self.flow.loops[at]
		if loop and not isEntry then
			at = self:repeats(loop, nil, state, block)
		else
			isEntry = false
			local held = self.flow:block(at)
			if held.kind == "branch" then
				at = self:branch(at, stop, state, block)
			else
				if not step.run(self, held, held.last, state, block) then return false end
				if held.kind == "for" then
					local counted = self.flow.counted[held.jump] or error("lusl: a `for` without an end")
					at = self:repeats(counted, held, state, block)
				else
					at = held.kind == "goto" and held.jump or held.fall
				end
			end
		end
	end
	return false
end

--- Evaluates a chain of conditions. The second one runs up front when that has no effect, and only
--- after the first one when it has.
---@param chain lusl.Chain
---@param state lusl.State
---@param block lusl.ir.Block
---@return lusl.ir.Node|boolean
function Frame:test(chain, state, block)
	local left, right = chain.left, chain.right
	if not left or not right then return step.condition(self, self.flow:block(chain.block), state, block) end

	local first = self:test(left, state, block)
	if chain.isNegated then first = ops.negate(block, first) end
	if type(first) == "boolean" then
		if first ~= (chain.op == "and") then return first end
		return self:test(right, state, block)
	end

	local region = self.module:region()
	local after = copy(state, region)
	---@type lusl.ir.Block
	local inner = {}
	local second = self:test(right, after, inner)
	if isPure(inner) then
		append(block, inner)
		adopt(state, after)
		return ops.logic(block, chain.op, first, second)
	end

	local root = self:variable(block, "condition", types.bool, first)
	store(inner, root, ops.lift(second))
	local isAnd = chain.op == "and"
	local skipped = { state = copy(state, region), block = {} }
	-- Past the second condition there is one way on, and what only the other way reads is not there.
	local isRead = self.flow:liveIn({ isAnd and chain.no or chain.yes })
	for register in pairs(self.flow:liveIn({ chain.yes, chain.no })) do
		if not isRead[register] then skipped.state[register] = nil end
	end
	self:join(isAnd and first or ops.lift(ops.negate(block, first)), { state = after, block = inner }, skipped,
		{ chain.yes, chain.no }, state, block)
	return ops.add(block, ir.settled(root))
end

---@param start integer
---@param stop integer?
---@param state lusl.State
---@param block lusl.ir.Block
---@return integer? next
function Frame:branch(start, stop, state, block)
	local chain = self.flow:chain(start)
	local condition = self:test(chain, state, block)
	if type(condition) == "boolean" then
		if condition then step.takeJump(self, self.flow:block(start), state) end
		return condition and chain.yes or chain.no
	end

	local merge = self.flow:merge(chain.yes, chain.no, self.loop and self.loop.loop) or stop
	local yes = { state = copy(state, self.module:region()), block = {} }
	local no = { state = copy(state, self.module:region()), block = {} }
	step.takeJump(self, self.flow:block(start), yes.state)
	local isYesThere = self:run(chain.yes, merge, yes.state, yes.block)
	local isNoThere = self:run(chain.no, merge, no.state, no.block)
	self.state = state

	if isYesThere and isNoThere and merge then
		self:join(condition, yes, no, { merge }, state, block)
		return merge
	end
	-- One side ends here, so the other one needs no `else`.
	local ending, going = yes, no
	if isYesThere or (not isNoThere and #no.block < #yes.block) then
		ending, going = no, yes
		condition = ops.lift(ops.negate(block, condition))
	end
	local statement = ir.statement("if")
	statement.condition, statement.body = condition, ending.block
	block[#block + 1] = statement
	append(block, going.block)
	adopt(state, going.state)
	return (isYesThere or isNoThere) and merge or nil
end

---@class lusl.Path
---@field state lusl.State
---@field block lusl.ir.Block

--- Brings two paths together: `a and b or c` for small ones, `if` and variables for the others.
---@param condition lusl.ir.Node
---@param yes lusl.Path
---@param no lusl.Path
---@param after integer[] the blocks which can come next
---@param state lusl.State
---@param block lusl.ir.Block
---@return nil
function Frame:join(condition, yes, no, after, state, block)
	if condition.op == "unary" and condition.name == "not" then condition, yes, no = ir.arg(condition, 1), no, yes end
	local isSmall = #yes.block + #no.block <= CHEAP and isPure(yes.block) and isPure(no.block)
	---@type { register: integer, type: lusl.ir.Type, yes: lusl.Operand?, no: lusl.Operand? }[]
	local changed = {}
	for register in pairs(self.flow:liveIn(after)) do
		local left, right = yes.state[register], no.state[register]
		state[register] = left
		if left ~= right then
			local isLeft, isRight = ops.isOperand(left), ops.isOperand(right)
			local held
			if isLeft and isRight then
				held = ops.join(left, right)
			elseif (isLeft and right == nil) or (isRight and left == nil) then
				if isLeft then held = ops.typeOf(left) else held = ops.typeOf(right --[[@as lusl.Operand]]) end
				isSmall = false
			end
			if held then
				local change = { register = register, type = held }
				if isLeft then change.yes = left end
				if isRight then change.no = right end
				changed[#changed + 1] = change
			else
				local isNil = left == values.NIL or right == values.NIL
				state[register] = isNil and values.NIL
					or values.unknown("this is not the same kind of value on both sides of the `if`")
			end
		end
	end
	table.sort(changed, function(left, right) return left.register < right.register end)

	if isSmall then
		append(block, yes.block)
		append(block, no.block)
		for _, change in ipairs(changed) do
			state[change.register] = ops.select(block, condition,
				ops.expect(block, change.yes --[[@as lusl.Operand]], change.type, "a value"),
				ops.expect(block, change.no --[[@as lusl.Operand]], change.type, "a value"))
		end
		return
	end

	---@type table<integer, lusl.ir.Root>
	local roots = {}
	for _, change in ipairs(changed) do
		local root = self:variable(block, self:nameOf(change.register, after[1] or 1), change.type)
		roots[change.register] = root
		if change.yes ~= nil then store(yes.block, root, ops.expect(yes.block, change.yes, change.type, "a value")) end
		if change.no ~= nil then store(no.block, root, ops.expect(no.block, change.no, change.type, "a value")) end
	end
	local statement = ir.statement("if")
	if #yes.block == 0 then condition, yes, no = ops.lift(ops.negate(block, condition)), no, yes end
	statement.condition, statement.body, statement.otherwise = condition, yes.block, no.block
	block[#block + 1] = statement
	for register, root in pairs(roots) do state[register] = ops.add(block, ir.settled(root)) end
end

--- Compiles a loop. A variable's type can turn out wider than its first value, `local sum = 0` and
--- then a float, so the body is compiled again until the types hold.
---@param loop lusl.Loop
---@param counter lusl.Block? the block that starts a `for`
---@param state lusl.State
---@param block lusl.ir.Block
---@return integer? next the block after the loop, if anything gets there
function Frame:repeats(loop, counter, state, block)
	local outer = self.loop
	local registers = self.flow:changedBy(loop, counter)
	-- A `for` can go past its body without running it.
	local isRead = self.flow:liveIn(counter and { loop.header, loop.exit } or { loop.header })
	---@type table<integer, lusl.ir.Type>
	local known = {}
	while true do
		---@type lusl.LoopFrame
		local loopFrame = { loop = loop, variables = {}, types = known, isStale = false, hasBreak = false }
		---@type lusl.ir.Block, lusl.ir.Block
		local before, body = {}, {}
		local inside = copy(state, self.module:region())
		for _, register in ipairs(registers) do
			if not isRead[register] then inside[register] = nil end
			self:loopVariable(loopFrame, register, inside, before, body)
		end

		local statement = counter and step.counted(self, counter, state, inside, before) or ir.statement("loop")
		self.loop = loopFrame
		local isThere = self:run(loop.header, counter and loop.latch or nil, inside, body, counter == nil)
		self.loop = outer
		self.state = state
		if isThere then saveVariables(loopFrame, inside, body) end

		if not loopFrame.isStale then
			local last = body[#body]
			if last and not last.isNode and last.statement == "continue" then body[#body] = nil end
			statement.body = body
			append(block, before)
			block[#block + 1] = statement
			for _, variable in ipairs(loopFrame.variables) do
				state[variable.register] = variable.root and ops.add(block, ir.settled(variable.root))
					or values.unknown("a loop changes this to another kind of value")
			end
			return (counter or loopFrame.hasBreak) and loop.exit or nil
		end
	end
end

---@param loopFrame lusl.LoopFrame
---@param register integer
---@param inside lusl.State
---@param before lusl.ir.Block
---@param body lusl.ir.Block
---@return nil
function Frame:loopVariable(loopFrame, register, inside, before, body)
	local held = inside[register]
	---@type lusl.LoopVariable
	local variable = { register = register, loaded = held }
	local wanted = loopFrame.types[register]
	if not wanted and ops.isOperand(held) then wanted = ops.typeOf(held) end
	if wanted then
		local first = ops.isOperand(held) and ops.expect(before, held, wanted, "a loop's variable") or nil
		variable.root = self:variable(before, self:nameOf(register, loopFrame.loop.header), wanted, first)
		if first then
			variable.loaded = ops.add(body, ir.load(ir.place(variable.root)))
			inside[register] = variable.loaded
		end
	end
	loopFrame.variables[#loopFrame.variables + 1] = variable
end

local frame = {}

---@param module lusl.ModuleBuilder
---@param prototype lusl.Prototype
---@param func lusl.ir.Function
---@param callee function|lusl.Closure
---@return lusl.Frame
function frame.new(module, prototype, func, callee)
	---@type lusl.Frame
	local made = {
		module = module,
		prototype = prototype,
		flow = flow.of(prototype),
		func = func,
		callee = type(callee) == "function" and callee or nil,
		closure = values.isClosure(callee) and callee or nil,
		state = { region = 0 } --[[@as lusl.State]],
		isStale = false,
	}
	return setmetatable(made, Frame)
end

return frame
