--- The control flow of a function: its blocks, its loops, which registers a block still reads, and
--- which conditions are one `and`/`or` chain. LuaJIT only jumps backwards to repeat a loop, so the
--- order of the blocks is an order they can run in.

local bytecode = require("lush.bytecode")
local operands = require("lush.operands")

---@class lush.Block
---@field first integer
---@field last integer
---@field kind "next"|"goto"|"branch"|"for"|"repeat"|"return"
---@field fall integer the block after this one
---@field jump integer the block the last instruction jumps to
---@field live table<integer, boolean> registers read before they are written, from here on
---@field sources integer[] the blocks which lead here

---@class lush.Loop
---@field header integer the first block of the body
---@field latch integer the block a `continue` goes to
---@field exit integer
---@field isCounted boolean
---@field written table<integer, boolean>

---@class lush.Chain
---@field op "and"|"or" how the two sides combine
---@field block integer the first block
---@field left lush.Chain? nil for a single test
---@field right lush.Chain?
---@field isNegated boolean whether the right side is only tested when the left one is the opposite
---@field yes integer
---@field no integer
---@field blocks table<integer, boolean>

---@class lush.Flow
---@field prototype lush.Prototype
---@field blocks table<integer, lush.Block>
---@field order integer[]
---@field loops table<integer, lush.Loop> `while` and `repeat` loops, by header
---@field counted table<integer, lush.Loop> `for` loops, by the block after them
---@field inner table<integer, lush.Loop> the innermost loop of a block
local Flow = {}
Flow.__index = Flow

local COMPARES = {
	ISLT = true, ISGE = true, ISLE = true, ISGT = true, ISEQV = true, ISNEV = true, ISEQS = true, ISNES = true,
	ISEQN = true, ISNEN = true, ISEQP = true, ISNEP = true, ISTC = true, ISFC = true, IST = true, ISF = true,
}
local RETURNS = { RET = true, RET0 = true, RET1 = true, RETM = true, CALLT = true, CALLMT = true }

---@param at integer
---@param instruction lush.Instruction
---@return integer
local function target(at, instruction)
	return at + 1 + instruction.d - 0x8000
end

---@param prototype lush.Prototype
---@return table<integer, boolean>
local function leaders(prototype)
	---@type table<integer, boolean>
	local starts = { [1] = true }
	local code = prototype.code
	for at = 1, #code do
		local op = code[at].op
		if op == "JMP" or op == "UCLO" or op == "FORI" or op == "FORL" then
			starts[target(at, code[at])] = true
			starts[at + 1] = true
			if op == "FORL" then starts[at] = true end
		elseif RETURNS[op] then
			starts[at + 1] = true
		end
	end
	return starts
end

---@return nil
function Flow:findBlocks()
	local code = self.prototype.code
	local starts = leaders(self.prototype)
	local first = 1
	for at = 1, #code do
		if starts[at + 1] or at == #code then
			local op = code[at].op
			---@type lush.Block
			local block = {
				first = first, last = at, kind = "next", fall = at + 1, jump = 0, live = {}, sources = {},
			}
			if op == "JMP" or op == "UCLO" then
				local isBranch = op == "JMP" and at > first and COMPARES[bytecode.at(self.prototype, at - 1).op]
				block.kind = isBranch and "branch" or "goto"
				block.jump = target(at, code[at])
			elseif op == "FORI" then
				block.kind, block.jump = "for", target(at, code[at])
			elseif op == "FORL" then
				block.kind, block.jump = "repeat", target(at, code[at])
			elseif RETURNS[op] then
				block.kind = "return"
			end
			self.blocks[first] = block
			self.order[#self.order + 1] = first
			first = at + 1
		end
	end
	for _, start in ipairs(self.order) do
		for _, after in ipairs(self:following(start)) do
			local sources = self:block(after).sources
			sources[#sources + 1] = start
		end
	end
end

---@param start integer
---@return lush.Block
function Flow:block(start)
	return self.blocks[start] or error("lush: there is no block at " .. start)
end

---@param start integer
---@return integer[]
function Flow:following(start)
	local block = self:block(start)
	if block.kind == "return" then return {} end
	if block.kind == "goto" then return { block.jump } end
	if block.kind == "next" or block.fall == block.jump then return { block.fall } end
	return { block.fall, block.jump }
end

---@return nil
function Flow:findLoops()
	for _, start in ipairs(self.order) do
		local block = self:block(start)
		if block.jump > 0 and block.jump <= start then
			local exit = block.last + 1
			---@type lush.Loop
			local loop = { header = block.jump, latch = block.jump, exit = exit, isCounted = false, written = {} }
			if block.kind == "repeat" then
				loop.latch, loop.isCounted = start, true
				self.counted[exit] = loop
			else
				local held = self.loops[block.jump]
				if not held or held.exit < exit then self.loops[block.jump] = loop end
			end
		end
	end
	for _, loop in pairs(self.loops) do self:fillLoop(loop) end
	for _, loop in pairs(self.counted) do self:fillLoop(loop) end
end

---@param loop lush.Loop
---@return nil
function Flow:fillLoop(loop)
	for at = loop.header, loop.exit - 1 do
		local instruction = bytecode.at(self.prototype, at)
		operands.visit(instruction, self.prototype.argumentBase, function() end, function(register)
			loop.written[register] = true
		end)
		if instruction.op == "ISTC" or instruction.op == "ISFC" then loop.written[instruction.a] = true end
		local innermost = self.inner[at]
		if self.blocks[at] and (not innermost or innermost.exit - innermost.header > loop.exit - loop.header) then
			self.inner[at] = loop
		end
	end
end

---@return nil
function Flow:findLive()
	local prototype = self.prototype
	-- A closure reads its captures whenever it is called, which the bytecode does not show.
	---@type table<integer, boolean>
	local captured = {}
	for _, object in pairs(prototype.objects) do
		if bytecode.isPrototype(object) then
			for _, upvalue in ipairs(object.upvalues) do
				if upvalue >= 0x8000 then captured[upvalue % 256] = true end
			end
		end
	end

	local isChanged = true
	while isChanged do
		isChanged = false
		for index = #self.order, 1, -1 do
			local start = self.order[index]
			local block = self:block(start)
			local live = self:liveOut(start)
			for register in pairs(captured) do live[register] = true end
			for at = block.last, block.first, -1 do
				self:liveBefore(at, live)
			end
			for register in pairs(live) do
				if not block.live[register] then
					block.live[register] = true
					isChanged = true
				end
			end
		end
	end
end

--- What is read after a block.
---@param start integer
---@return table<integer, boolean>
function Flow:liveOut(start)
	local block = self:block(start)
	---@type table<integer, boolean>
	local live = {}
	if block.kind == "branch" then
		for register in pairs(self:block(block.jump).live) do live[register] = true end
		-- These write their register when they jump.
		local test = bytecode.at(self.prototype, block.last - 1)
		if test.op == "ISTC" or test.op == "ISFC" then live[test.a] = nil end
		for register in pairs(self:block(block.fall).live) do live[register] = true end
		return live
	end
	for _, after in ipairs(self:following(start)) do
		for register in pairs(self:block(after).live) do live[register] = true end
	end
	return live
end

--- Turns what is read after an instruction into what is read before it.
---@param at integer
---@param live table<integer, boolean>
---@return nil
function Flow:liveBefore(at, live)
	local instruction, base = bytecode.at(self.prototype, at), self.prototype.argumentBase
	operands.visit(instruction, base, function() end, function(register) live[register] = nil end)
	operands.visit(instruction, base, function(register) live[register] = true end, function() end)
end

--- Whether a register is read after an instruction.
---@param start integer
---@param at integer
---@param register integer
---@return boolean
function Flow:isLiveAfter(start, at, register)
	local block, live = self:block(start), self:liveOut(start)
	for later = block.last, at + 1, -1 do self:liveBefore(later, live) end
	return live[register] == true
end

---@param start integer
---@return boolean
function Flow:isTest(start)
	local block = self.blocks[start]
	if not block or block.kind ~= "branch" or block.fall == block.jump or self.loops[start] then return false end
	local op = bytecode.at(self.prototype, block.last - 1).op
	return op ~= "ISTC" and op ~= "ISFC"
end

--- The largest `and`/`or` chain which starts at a branch.
---@param start integer
---@return lush.Chain
function Flow:chain(start)
	local block = self:block(start)
	---@type lush.Chain
	local chain = {
		op = "and", block = start, isNegated = false, yes = block.jump, no = block.fall, blocks = { [start] = true },
	}
	local op = bytecode.at(self.prototype, block.last - 1).op
	if op == "ISTC" or op == "ISFC" then return chain end
	while true do
		local longer = self:extend(chain, true) or self:extend(chain, false)
		if not longer then return chain end
		chain = longer
	end
end

---@param blocks table<integer, boolean>
---@param registers table<integer, boolean>
---@return boolean
function Flow:writesTo(blocks, registers)
	local isWritten = false
	for start in pairs(blocks) do
		for at = start, self:block(start).last do
			operands.visit(bytecode.at(self.prototype, at), self.prototype.argumentBase, function() end, function(register)
				isWritten = isWritten or registers[register] == true
			end)
		end
	end
	return isWritten
end

---@param left lush.Chain
---@param isYes boolean whether to look at the side the chain goes to when it holds
---@return lush.Chain?
function Flow:extend(left, isYes)
	local start, other = isYes and left.yes or left.no, isYes and left.no or left.yes
	if not self:isTest(start) or self.inner[start] ~= self.inner[left.block] then return nil end
	for _, source in ipairs(self:block(start).sources) do
		if not left.blocks[source] then return nil end
	end
	local right = self:chain(start)
	if right.yes ~= other and right.no ~= other then return nil end
	-- `if a then b = 1; if b > c then ... end end` is no chain: what comes after reads another `b`.
	if self:writesTo(right.blocks, self:block(other).live) then return nil end

	---@type table<integer, boolean>
	local blocks = {}
	for held in pairs(left.blocks) do blocks[held] = true end
	for held in pairs(right.blocks) do blocks[held] = true end
	-- The right side runs when the left one holds (`and`) or fails (`or`). Both sides have to agree on
	-- where their shared exit is, so a left side which goes there the other way round is negated.
	local op = right.no == other and "and" or "or"
	return {
		op = op,
		block = left.block,
		left = left,
		right = right,
		isNegated = (op == "and") ~= isYes,
		yes = right.yes,
		no = right.no,
		blocks = blocks,
	}
end

--- Everything two paths can reach without repeating the loop they are in or leaving it.
---@param start integer
---@param loop lush.Loop?
---@param without integer? a block to stop at
---@param reached table<integer, boolean>
---@return nil
function Flow:reach(start, loop, without, reached)
	if reached[start] or start == without then return end
	if loop and (start < loop.header or start >= loop.exit) then return end
	reached[start] = true
	for _, after in ipairs(self:following(start)) do
		if after > start then self:reach(after, loop, without, reached) end
	end
end

--- Where two paths meet again: the first block of both which neither can jump over.
---@param left integer
---@param right integer
---@param loop lush.Loop?
---@return integer?
function Flow:merge(left, right, loop)
	---@type table<integer, boolean>, table<integer, boolean>
	local fromLeft, fromRight = {}, {}
	self:reach(left, loop, nil, fromLeft)
	self:reach(right, loop, nil, fromRight)
	for _, start in ipairs(self.order) do
		if fromLeft[start] and fromRight[start] then
			---@type table<integer, boolean>
			local around = {}
			self:reach(left, loop, start, around)
			self:reach(right, loop, start, around)
			local isJumpedOver = false
			for held in pairs(around) do
				if held > start then isJumpedOver = true end
			end
			if not isJumpedOver then return start end
		end
	end
	return nil
end

--- Where a jump really goes, through blocks which only jump again.
---@param start integer
---@return integer
function Flow:resolve(start)
	local block = self.blocks[start]
	while block and block.kind == "goto" and block.first == block.last and block.jump > start do
		start = block.jump
		block = self.blocks[start]
	end
	if block and block.kind == "goto" and block.first == block.last then return block.jump end
	return start
end

---@param starts integer[]
---@return table<integer, boolean>
function Flow:liveIn(starts)
	---@type table<integer, boolean>
	local live = {}
	for _, start in ipairs(starts) do
		for register in pairs(self:block(start).live) do live[register] = true end
	end
	return live
end

--- The registers a loop changes which its next round or the code after it reads.
---@param loop lush.Loop
---@param counter lush.Block?
---@return integer[]
function Flow:changedBy(loop, counter)
	local live = self:liveIn(self.blocks[loop.exit] and { loop.header, loop.exit } or { loop.header })
	local counters = counter and bytecode.at(self.prototype, counter.last).a or 256
	---@type integer[]
	local registers = {}
	for register in pairs(loop.written) do
		if live[register] and (register < counters or register > counters + 3) then
			registers[#registers + 1] = register
		end
	end
	table.sort(registers)
	return registers
end

local flow = {}

---@type table<lush.Prototype, lush.Flow>
local cache = setmetatable({}, { __mode = "k" })

---@param prototype lush.Prototype
---@return lush.Flow
function flow.of(prototype)
	local held = cache[prototype]
	if held then return held end
	held = setmetatable({ prototype = prototype, blocks = {}, order = {}, loops = {}, counted = {}, inner = {} }, Flow)
	held:findBlocks()
	held:findLoops()
	held:findLive()
	cache[prototype] = held
	return held
end

return flow
