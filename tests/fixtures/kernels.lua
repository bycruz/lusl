--- Lua functions of three numbers which run on the CPU and, through lusl, on a GPU.

local S = require("lusl")

---@alias tests.Kernel fun(a: number, b: number, c: number): number

---@class tests.Kernels
---@field list { name: string, run: tests.Kernel }[]
---@field given number[] the arguments they are run with, four numbers for each call
local kernels = { list = {}, given = {} }

for _, a in ipairs({ -3, -1, 0, 0.5, 1, 2, 7 }) do
	for _, b in ipairs({ -2, 0, 0.25, 1, 3 }) do
		for _, c in ipairs({ -1, 0, 1, 4 }) do
			for _, value in ipairs({ a, b, c, 0 }) do kernels.given[#kernels.given + 1] = value end
		end
	end
end

---@param kernel tests.Kernel
---@return lusl.Shader
function kernels.shader(kernel)
	return S.shader({
		name = "kernel",
		bindings = {
			given = S.storage(0, 0, S.array(S.vec4)),
			results = S.readWrite(0, 1, S.array(S.float)),
		},
		compute = function(io)
			local index = io.globalId.x
			local held = io.given[index]
			io.results[index] = kernel(held.x, held.y, held.z)
		end,
	})
end

--- What LuaJIT says the results are.
---@param kernel tests.Kernel
---@return number[]
function kernels.expected(kernel)
	---@type number[]
	local results = {}
	local given = kernels.given
	for at = 1, #given, 4 do
		results[#results + 1] = kernel(given[at] or 0, given[at + 1] or 0, given[at + 2] or 0)
	end
	return results
end

---@param name string
---@param run tests.Kernel
---@return nil
local function add(name, run)
	kernels.list[#kernels.list + 1] = { name = name, run = run }
end

add("if, elseif and else", function(a, b, c)
	local result = 1
	if a > b then
		result = a - b
	elseif a == c then
		result = 10
	else
		result = result + b
	end
	return result
end)

add("early returns", function(a, b, c)
	if a < 0 then return -1 end
	if b < 0 then
		if c > 0 then return -2 end
		a = a + 5
	end
	return a * c
end)

add("and, or and not in conditions", function(a, b, c)
	local result = 0
	if a > 0 and b > 0 then result = result + 1 end
	if a > 0 or b > 0 then result = result + 2 end
	if a > 0 and (b > 0 or c > 0) then result = result + 4 end
	if (a > 0 and b > 0) or c > 0 then result = result + 8 end
	if not (a > 0 or b > 0) and c > 0 then result = result + 16 end
	if not (a > 0 and not (b > 0 and c > 0)) then result = result + 32 end
	return result
end)

add("and, or and not as values", function(a, b, c)
	local isBoth = a > 0 and b > 0
	local isAny = isBoth or c > 0
	local isNone = not isAny
	local picked = isBoth and a or b
	local other = isNone and 1 or isAny and 2 or 3
	return picked * 10 + other
end)

add("a second condition with work in it", function(a, b, c)
	local sum = 0
	for index = 1, 3 do
		if a > index and math.sqrt(math.abs(b * index)) + c > 1 then
			local held = a * index
			if held > 4 or held + b < 3 then sum = sum + held end
		end
	end
	return sum
end)

add("for with break and continue", function(a, b, c)
	local sum = 0
	for index = 1, 10 do
		if index == a then continue end
		if index > b + 5 then break end
		sum = sum + index * c
	end
	return sum
end)

add("for backwards, by two and from a value", function(a, b, c)
	local sum = 0
	for index = 9, 1, -2 do sum = sum * 0.5 + index end
	for index = math.abs(a), 8 do sum = sum + index * b end
	for step = 0, 1, 0.25 do sum = sum + step * c end
	return sum
end)

add("nested loops", function(a, b, c)
	local sum = 0
	for outer = 1, 4 do
		for inner = 1, 4 do
			if inner > outer then break end
			if inner == b then continue end
			sum = sum + outer * inner
		end
		if sum > 20 + a then break end
	end
	return sum + c
end)

add("while and repeat", function(a, b, c)
	local count = 0
	while a > 0 and count < 20 do
		a = a - 0.75
		count = count + 1
		if a < b then break end
	end
	repeat
		count = count + 1
		c = c + 1
	until c > 3 or count > 30
	return count * 100 + c
end)

add("a while loop inside a while loop", function(a, b, c)
	local sum, outer = 0, 0
	while outer < 4 do
		outer = outer + 1
		local inner = 0
		while inner < 5 do
			inner = inner + 1
			if inner > a then break end
			sum = sum + inner
		end
		if outer == b then continue end
		sum = sum + c
	end
	return sum
end)

add("variables that swap", function(a, b, c)
	for _ = 1, 3 do a, b, c = b, c, a + 1 end
	return a + b * 10 + c * 100
end)

add("return inside of loops", function(a, b, c)
	for outer = 1, 5 do
		for inner = 1, 5 do
			if outer * inner > a + 6 then return outer * 10 + inner end
		end
	end
	return b + c
end)

add("arithmetic as Lua has it", function(a, b, c)
	local whole = 7
	return whole / 2 + a % 3 + (a - 5) % 3 + (whole - 9) % 4 + math.abs(b) ^ 1.5 + a ^ 2 - -c
end)

add("the syntax of LuaJIT 3", function(a, b, c)
	local picked = a > b ? a : c
	picked += 2
	picked *= b
	return picked
end)

---@param value number
---@param power number
---@return number
local function raise(value, power)
	local result = 1
	for _ = 1, power do result = result * value end
	return result
end

add("helper functions", function(a, b, c)
	if c > 0 then return raise(a, 3) + raise(b, 2) end
	return raise(a + b, 1)
end)

local WEIGHTS = { 0.5, 1.5, 2.5, 4 }

add("tables of constants and of values", function(a, b, c)
	local sum = 0
	local held = { a, b, c, 1 }
	for index = 1, #WEIGHTS do sum = sum + WEIGHTS[index] * (held[index] or 0) end
	return sum
end)

add("a loop that runs no round", function(a, b, c)
	local last = c
	for index = 1, a do
		last = index * b
		if last > 4 then return last end
	end
	for _ = 3, 1 do last = 100 end
	return last
end)

add("an assignment between two conditions", function(a, b, c)
	if a > 0 then
		b = c + 1
		if b > a then c = 7 end
	end
	if c ~= a then
		a = 3
		if b > 1 then end
	end
	return a + b * 10 + c * 100
end)

add("whole numbers divided and with a rest", function(a, b, c)
	local sum = 0
	for index = -9, 9 do
		local from = index + math.floor(b)
		sum = sum * 0.5 + from % 8 + from % 3 * 10 + math.floor(from / 4) + math.floor(from / 3) * 2
	end
	for index = 0, 9 do sum = sum * 0.5 + index % 3 + math.floor(index / 3) + math.floor((index * 2 + 1) / 4) end
	return sum + a + c
end)

add("rests of whole numbers by any sign", function(a, b, c)
	local sum = 0
	for left = -7, 7 do
		for right = -4, 4 do
			if right ~= 0 then sum = sum * 0.75 + left % right end
		end
		sum = sum + left % -3 + left % 5
	end
	return sum + a + b * c
end)

add("loops that end before a number", function(a, b, c)
	local sum = 0
	for last = 0, 5 do
		for index = 0, last - 1 do sum = sum * 0.5 + index * c + 1 end
		for index = last - 1, 0, -1 do sum = sum * 0.75 + index % 3 end
		for index = -3, last - 2 do sum = sum * 0.5 + b + index % 5 end
	end
	return sum + a
end)

add("powers with a constant exponent", function(a, b, c)
	local base = math.abs(a) * 0.25 + 0.5
	local sum = base ^ 1 + base ^ 3 + base ^ 4 * 2 + base ^ 5 * 3 + base ^ 6 + base ^ 8 + base ^ 2.5
	return sum + base ^ 0.5 + base ^ -0.5 * 2 + base ^ -1 + base ^ -2 + base ^ -1.5 + math.pow(base, 3) + a ^ 3 + b * c
end)

---@param left number
---@param right number
---@return number, number
local function sorted(left, right)
	if left < right then return left, right end
	return right, left
end

---@param value number
---@return number, boolean, number
local function about(value)
	if value > 2 then return 1, true, value end
	return value * 0.5, value < 0, 3
end

---@param a number
---@param b number
---@param c number
---@return number, number, number
local function three(a, b, c) return a, sorted(b, c) end

---@param a number
---@param b number
---@return number, number
local function swapped(a, b) return sorted(b, a) end

add("several results", function(a, b, c)
	local low, high = sorted(a, b)
	local half, isBig, rest = about(c)
	local sum = low + high * 10 + half * 100 + rest
	if isBig then sum = sum + 1000 end
	return sum
end)

add("several results, passed on", function(a, b, c)
	local x, y, z = three(a, b, c)
	local low, high = swapped(three(c, a, b))
	local first = sorted(a, c)
	local only = (sorted(b, c))
	local held = { 1, three(b, c, a) }
	return x + y * 10 + z * 100 + low + high * 0.5 + first * 7 + only + (held[1] or 0) + (held[3] or 0) * 3 + (held[4] or 0) * 5
end)

add("several results in a loop", function(a, b, c)
	local low, high, steps = a, b, 0
	for index = 1, 6 do
		low, high = sorted(high - 1, low + index)
		if high > 12 then break end
		steps = steps + 1
	end
	return low + high * 10 + steps * 100 + c
end)

return kernels
