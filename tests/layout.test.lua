local ffi = require("ffi")
local test = require("lde-test")
local S = require("lush")
local layout = require("lush.layout")
local gpu = require("tests.fixtures.gpu")
local tools = require("tests.fixtures.tools")

--- A type as the compiler sees it, which the checker keeps apart from what users see.
---@generic T, Stored
---@param held lush.Type<T, Stored>
---@return lush.ir.Type
local function inner(held)
	return held --[[@as unknown]] --[[@as lush.ir.Type]]
end

---@param held lush.ir.Type
---@param rule lush.LayoutRule
---@return string
local function offsets(held, rule)
	local whole = layout.of(held, rule)
	local parts = {}
	for index, field in ipairs(whole.fields) do parts[index] = field.name .. "@" .. field.offset end
	return table.concat(parts, " ") .. " =" .. whole.size
end

test.it("a number fills the hole after a vec3", function()
	local held = inner(S.struct("Light", { at = S.vec3, colour = S.vec3, power = S.float, range = S.float }))
	test.equal(offsets(held, "std430"), "at@0 power@12 colour@16 range@28 =32")
	test.equal(offsets(held, "std140"), "at@0 power@12 colour@16 range@28 =32")
end)

test.it("large fields come first and what fits follows", function()
	local held = inner(S.struct("Camera", {
		time = S.float, viewProj = S.mat4, eye = S.vec3, size = S.vec2, frame = S.uint, near = S.float,
	}))
	test.equal(offsets(held, "std140"), "viewProj@0 eye@64 frame@76 size@80 near@88 time@92 =96")
end)

test.it("arrays have the stride of their rule", function()
	local held = inner(S.struct("Weights", { list = S.array(S.float, 3), scale = S.float }))
	test.equal(layout.of(held, "std140").size, 64)
	test.equal(layout.of(held, "std430").size, 16)
end)

test.it("an array without a length goes last", function()
	local held = inner(S.struct("List", { items = S.array(S.vec4), count = S.uint }))
	test.equal(offsets(held, "std430"), "count@0 items@16 =16")
end)

test.it("the order is the same in every process", function()
	local script = [[
		package.path = "./target/?.lua;./target/?/init.lua"
		local S, layout = require("lush"), require("lush.layout")
		local fields = {}
		local kinds = { S.float, S.vec2, S.vec3, S.vec4, S.mat4, S.int }
		for index = 1, 40 do fields["field" .. (index * 7919) % 1000] = kinds[index % 6 + 1] end
		for _, field in ipairs(layout.of(S.struct("Many", fields), "std430").fields) do
			io.write(field.name, "@", field.offset, " ")
		end
	]]
	---@type string?
	local first
	for _ = 1, 5 do
		local pipe = assert(io.popen("luajit -e '" .. script .. "' 2>&1"))
		local listed = assert(pipe:read("*a"))
		pipe:close()
		test.includes(listed, "field")
		first = first or listed
		test.equal(listed, first)
	end
end)

test.it("a declared order keeps the offsets of C", function()
	local held = inner(S.struct("Instance", { corner = S.vec4, cut = S.vec3, depth = S.float, id = S.uint },
		{ "corner", "cut", "id", "depth" }))
	test.equal(offsets(held, "std430"), "corner@0 cut@16 id@28 depth@32 =48")
end)

test.it("a declared order that a rule cannot express is an error", function()
	local bad = S.struct("Bad", { a = S.float, b = S.vec3 }, { "a", "b" })
	test.errors(function() S.storage(0, 0, bad) end, "lush: `b` of `Bad` is 12 bytes at 4 as declared, and std430 needs 12 at 16")

	local list = S.struct("List", { a = S.array(S.float, 4) }, { "a" })
	S.storage(0, 0, list)
	test.errors(function() S.uniform(0, 0, list) end, "lush: `a` of `List` is 16 bytes at 0 as declared, and std140 needs 64 at 0")

	local odd = S.struct("Odd", { a = S.vec3, b = S.float, c = S.float }, { "a", "b", "c" })
	S.storage(0, 0, odd)
	test.errors(function() S.storage(0, 0, S.array(odd)) end, "lush: `Odd` is 20 bytes as declared, and std430 needs 32 for each in an array")
end)

test.it("a declared order has to have every field once", function()
	test.errors(function() S.struct("Short", { a = S.float, b = S.float }, { "a" }) end)
	test.errors(function() S.struct("Twice", { a = S.float, b = S.float }, { "a", "b", "a" }) end)
end)

local Inner = S.struct("Inner", { direction = S.vec3, amount = S.float, side = S.vec2 })
-- Under their own names, because lye gives up on a long expression that a function captures.
local Weights, Inners, Pairs = S.array(S.float, 3), S.array(Inner, 2), S.array(S.vec2, 2)
local Scene = S.struct("Scene", {
	tint = S.vec3, scale = S.float, basis = S.mat3, weights = Weights, inner = Inner, count = S.int,
	list = Inners, pairs = Pairs, whole = S.mat4,
})

---@param rule lush.LayoutRule
---@param size integer
---@return string
local function written(rule, size)
	local scene = S.ctype(Scene, rule)()
	scene.tint[0], scene.tint[1], scene.tint[2], scene.scale = 1, 2, 3, 4
	scene.basis[2][1] = 5
	scene.inner.direction[2], scene.inner.amount, scene.inner.side[1] = 7, 8, 9
	scene.count = 10
	scene.list[1].direction[0], scene.list[1].amount, scene.list[1].side[0] = 11, 12, 13
	scene.whole[14] = 14
	return ffi.string(ffi.cast("const char *", scene), size)
end

--- Writes one field of the scene per invocation.
---@param shader lush.Shader
---@param rule lush.LayoutRule
---@param kind "storage-buffer"|"uniform-buffer"
---@return nil
local function readsBack(shader, rule, kind)
	local size = layout.of(inner(Scene), rule).size
	test.equal(#written(rule, size), size)
	local spirv = shader:emit("compute", "spirv")
	test.equal(tools.validate(spirv), nil)
	for _, binary in ipairs({ spirv, tools.glslc(shader:emit("compute", "glsl450"), "compute") }) do
		local results = gpu.compute(binary, written(rule, size), 14, kind)
		test.deepEqual(results, { 1, 2, 3, 4, 5, 0, 7, 8, 9, 10, 11, 12, 13, 14 })
	end
end

test.it("a shader reads what a C struct wrote to a uniform buffer", function()
	readsBack(S.shader({
		bindings = { scene = S.uniform(0, 0, Scene), results = S.readWrite(0, 1, S.array(S.float)) },
		compute = function(io)
			local scene, item = io.scene, io.scene.list[1]
			local list = {
				scene.tint.x, scene.tint.y, scene.tint.z, scene.scale, S.column(scene.basis, 2).y, scene.weights[2],
				scene.inner.direction.z, scene.inner.amount, scene.inner.side.y, scene.count, item.direction.x, item.amount,
				item.side.x, S.column(scene.whole, 3).z,
			}
			io.results[io.globalId.x] = list[io.globalId.x + 1] or 0
		end,
	}), "std140", "uniform-buffer")
end)

test.it("a shader reads what a C struct wrote to a storage buffer", function()
	readsBack(S.shader({
		bindings = { scene = S.storage(0, 0, Scene), results = S.readWrite(0, 1, S.array(S.float)) },
		compute = function(io)
			local scene, item = io.scene, io.scene.list[1]
			local list = {
				scene.tint.x, scene.tint.y, scene.tint.z, scene.scale, S.column(scene.basis, 2).y, scene.weights[2],
				scene.inner.direction.z, scene.inner.amount, scene.inner.side.y, scene.count, item.direction.x, item.amount,
				item.side.x, S.column(scene.whole, 3).z,
			}
			io.results[io.globalId.x] = list[io.globalId.x + 1] or 0
		end,
	}), "std430", "storage-buffer")
end)
