--- Which registers an instruction reads and writes.

--- `a`, `b`, `c` and `d` are read, `A` is written.
---@type table<string, string>
local OPERANDS = {
	ISLT = "ad", ISGE = "ad", ISLE = "ad", ISGT = "ad", ISEQV = "ad", ISNEV = "ad", ISEQS = "a", ISNES = "a",
	ISEQN = "a", ISNEN = "a", ISEQP = "a", ISNEP = "a", ISTC = "d", ISFC = "d", IST = "d", ISF = "d",
	MOV = "dA", NOT = "dA", UNM = "dA", LEN = "dA", BNOT = "dA", KSTR = "A", KCDATA = "A", KSHORT = "A", KNUM = "A",
	KPRI = "A", UGET = "A", USETV = "d", FNEW = "A", TNEW = "A", TDUP = "A", GGET = "A", GSET = "a",
	TGETV = "bcA", TGETS = "bA", TGETB = "bA", TGETR = "bcA", TSETV = "abc", TSETS = "ab", TSETB = "ab",
	TSETR = "abc", RET1 = "a",
}
for _, name in ipairs({ "ADD", "SUB", "MUL", "DIV", "MOD" }) do
	OPERANDS[name .. "VN"], OPERANDS[name .. "NV"], OPERANDS[name .. "VV"] = "bA", "bA", "bcA"
end
for _, name in ipairs({ "POW", "BAND", "BOR", "BXOR", "BSHL", "BSHR", "BSAR" }) do OPERANDS[name] = "bcA" end

local operands = {}

---@param instruction lusl.Instruction
---@param argumentBase integer
---@param read fun(register: integer)
---@param write fun(register: integer)
---@return nil
function operands.visit(instruction, argumentBase, read, write)
	local op, a = instruction.op, instruction.a
	local listed = OPERANDS[op]
	if listed then
		if listed:find("a", 1, true) then read(a) end
		if listed:find("b", 1, true) then read(instruction.b) end
		if listed:find("c", 1, true) then read(instruction.c) end
		if listed:find("d", 1, true) then read(instruction.d) end
		if listed:find("A", 1, true) then write(a) end
	elseif op:find("^CALL") then
		-- The M forms end in what the call before returned. Nothing is between the two, so only the
		-- first of those values has to be here.
		local isTail = op:find("T$") ~= nil
		local count = (isTail and instruction.d or instruction.c) + (op:find("M") and 1 or -1)
		read(a)
		for index = 0, count - 1 do read(a + argumentBase + index) end
		if not isTail then
			for index = 0, math.max(instruction.b - 2, instruction.b == 0 and 0 or -1) do write(a + index) end
		end
	elseif op == "TSETM" then
		read(a - 1)
		read(a)
	elseif op == "RET" then
		for index = 0, instruction.d - 2 do read(a + index) end
	elseif op == "RETM" then
		for index = 0, instruction.d do read(a + index) end
	elseif op == "KNIL" then
		for index = a, instruction.d do write(index) end
	elseif op == "CAT" then
		for index = instruction.b, instruction.c do read(index) end
		write(a)
	elseif op == "FORI" or op == "FORL" then
		for index = 0, 2 do read(a + index) end
		write(a + 3)
	end
end

return operands
