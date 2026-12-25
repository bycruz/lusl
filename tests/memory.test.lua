--- Runs functions which change the elements of a buffer on the CPU, one invocation after the other,
--- and on the GPU, where the compiler keeps those elements in variables.

local ffi = require("ffi")
local test = require("lde-test")
local S = require("lusl")
local gpu = require("tests.fixtures.gpu")
local tools = require("tests.fixtures.tools")

local COUNT = 32
local Item = S.struct("Item", { a = S.float, b = S.float, c = S.float, d = S.float }, { "a", "b", "c", "d" })

---@alias tests.Item { a: number, b: number, c: number, d: number }
---@alias tests.Change fun(io: { items: lusl.Array<tests.Item>, results: lusl.Array<tests.Item>, globalId: { x: integer } })

---@param change tests.Change
---@return lusl.Shader
local function shaderOf(change)
	return S.shader({
		name = "change",
		bindings = { items = S.readWrite(0, 0, S.array(Item)), results = S.readWrite(0, 1, S.array(Item)) },
		compute = change --[[@as fun(io: unknown)]],
	})
end

---@return ffi.array<ffi.float>
local function given()
	local items = ffi.new("float[?]", COUNT * 4)
	for index = 0, COUNT * 4 - 1 do items[index] = (index * 7) % 11 - 3 end
	return items
end

---@param change tests.Change
---@return number[]
local function expected(change)
	local item = ffi.typeof("struct { float a, b, c, d; } *")
	local items, results = given(), ffi.new("float[?]", COUNT * 4)
	for index = 0, COUNT - 1 do
		change({ items = ffi.cast(item, items), results = ffi.cast(item, results), globalId = { x = index } } --[[@as unknown]])
	end
	---@type number[]
	local list = {}
	for index = 1, COUNT * 4 do list[index] = tonumber(results[index - 1]) or 0 end
	return list
end

---@param name string
---@param change tests.Change it has to return for a globalId.x of 32 and more
---@return nil
local function same(name, change)
	test.it("a buffer has what Lua leaves in it: " .. name, function()
		local shader, wanted = shaderOf(change), expected(change)
		local input = ffi.string(given(), COUNT * 16)
		for _, spirv in ipairs({ shader:emit("compute", "spirv"), tools.glslc(shader:emit("compute", "glsl450"), "compute") }) do
			test.equal(tools.validate(spirv), nil)
			test.deepEqual(gpu.compute(spirv, input, COUNT * 4), wanted)
		end
	end)
end

same("fields which are read and written again", function(io)
	local index = io.globalId.x
	if index >= 32 then return end
	local item, result = io.items[index], io.results[index]
	item.a = item.a + 1
	item.b = item.a * item.b
	if item.b < 0 then item.b = -item.b end
	item.a = item.a + item.b
	result.a, result.b, result.c, result.d = item.a, item.b, item.c, item.d
end)

same("a return between two writes", function(io)
	local index = io.globalId.x
	if index >= 32 then return end
	local item, result = io.items[index], io.results[index]
	result.a, result.b, result.c, result.d = 1, 2, 3, 4
	item.a = item.a * 2
	result.a = item.a
	if item.a > 4 then
		result.b = result.a + 1
		if item.c > 0 then return end
		result.c = 9
	end
	result.a = result.a + 0.5
	result.d = item.d
end)

same("writes in only one branch", function(io)
	local index = io.globalId.x
	if index >= 32 then return end
	local item, result = io.items[index], io.results[index]
	result.a, result.b, result.c, result.d = 0, 0, 0, 0
	if item.a > 1 then item.b = 5 end
	result.a = item.b
	if item.c > 1 then item.b = item.b + 2 else item.d = 1 end
	result.b, result.c = item.b, item.d
end)

same("a branch which writes a field before it is read", function(io)
	local index = io.globalId.x
	if index >= 32 then return end
	local item, result = io.items[index], io.results[index]
	local first = item.a
	if first > 1 then
		item.b = first
		item.c = item.b + item.c
	end
	item.b = item.b + 1
	item.d = item.b + item.c
	result.a, result.b, result.c, result.d = first, item.b, item.c, item.d
end)

same("break and continue in a loop over elements", function(io)
	if io.globalId.x ~= 0 then return end
	for index = 0, 31 do
		local item, result = io.items[index], io.results[index]
		result.a = item.a
		result.b, result.c, result.d = 0, 0, 0
		if item.b == 0 then continue end
		result.a = result.a + item.b
		result.b = 1
		if index > 28 then break end
		result.b = result.b + result.a
	end
end)

same("a loop inside the use of one element", function(io)
	local index = io.globalId.x
	if index >= 32 then return end
	local item, result = io.items[index], io.results[index]
	result.a, result.b, result.c, result.d = 0, 0, 0, 0
	for round = 1, 6 do
		if round == 2 then continue end
		result.a = result.a + item.a * round
		if result.a > 20 then break end
		item.a = item.a + 0.5
	end
	result.b = item.a
	for round = 1, item.c do
		result.c = result.c + round
		if result.c > 9 then return end
	end
	result.d = result.c + 1
end)

same("elements which can be the same one", function(io)
	if io.globalId.x ~= 0 then return end
	for index = 0, 31 do
		local other = (index * 5) % 8
		io.items[index].a = io.items[index].a + 1
		io.items[other].a = io.items[other].a * 2
		io.results[index].a = io.items[index].a + io.items[other].a
		io.results[index].b, io.results[index].c, io.results[index].d = io.items[other].a, 0, 0
	end
end)

same("elements which are apart, by constants", function(io)
	if io.globalId.x ~= 0 then return end
	---@type tests.Item, tests.Item
	local first, second = io.items[0], io.items[1]
	first.a, second.a = second.a, first.a
	first.a = first.a + 1
	second.a = second.a * first.a
	for index = 0, 31 do
		io.results[index].a = first.a
		io.results[index].b, io.results[index].c, io.results[index].d = second.a, first.b, second.b
	end
end)

--- The body of `main` in GLSL.
---@param change tests.Change
---@return string
local function bodyOf(change)
	return shaderOf(change):emit("compute", "glsl450"):match("void main.*") or ""
end

---@param text string
---@param pattern string
---@return integer
local function count(text, pattern)
	return (select(2, text:gsub(pattern, "")))
end

test.it("an element is read once and written once", function()
	local source = bodyOf(function(io)
		local item = io.items[io.globalId.x]
		item.a = item.a + item.b
		if item.a < 0 then item.a = -item.a end
		item.a = item.a * item.b
	end)
	test.equal(count(source, "items%[%w+%]%.a = "), 1)
	test.equal(count(source, "= items%[%w+%]%.a"), 1)
	test.equal(count(source, "= items%[%w+%]%.b"), 1)
end)

test.it("an element which is found by its index again is the same one", function()
	local source = bodyOf(function(io)
		io.items[io.globalId.x].a = io.items[io.globalId.x].a + 1
		io.items[io.globalId.x].a = io.items[io.globalId.x].a * 2
	end)
	test.equal(count(source, "items%[%w+%]%.a = "), 1)
end)

test.it("a write is never made up, because another invocation can own the element", function()
	local source = bodyOf(function(io)
		---@type tests.Item
		local item = io.items[0]
		if io.globalId.x == item.a then item.b = 1 end
		io.results[io.globalId.x].a = item.b
		if io.globalId.x == 3 then item.b = item.b + 1 end
	end)
	-- One in each branch, and none at the end.
	test.equal(count(source, "\n\t\titems%[0%]%.b = "), 2)
	test.equal(count(source, "\n\titems%[0%]%.b = "), 0)
end)
