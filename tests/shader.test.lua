local test = require("lde-test")
local S = require("lusl")
local tools = require("tests.fixtures.tools")

package.path = "./?.lua;" .. package.path

---@param shader lusl.Shader
---@param stage lusl.Stage
---@return nil
local function assertValid(shader, stage)
	test.equal(tools.validate(shader:emit(stage, "spirv")), nil)
	test.equal(tools.validate(tools.glslc(shader:emit(stage, "glsl450"), stage)), nil)
	tools.glslc(shader:emit(stage, "glsl430"), stage, true)
end

for name, stages in pairs({
	["examples.pbr"] = { "vertex", "fragment" },
	["examples.wonderland"] = { "vertex", "fragment" },
	["tests.fixtures.everything"] = { "compute" },
}) do
	for _, stage in ipairs(stages) do
		---@cast stage lusl.Stage
		test.it("the " .. stage .. " shader of " .. name .. " is valid", function()
			assertValid(require(name) --[[@as lusl.Shader]], stage)
		end)
	end
end

--- The body of a fragment shader with a few things to read, as GLSL.
---@param fragment fun(io: { uv: lusl.vec2, count: integer, tint: lusl.vec4, color: lusl.vec4, fragCoord: lusl.vec4 })
---@return string
local function glslOf(fragment)
	local shader = S.shader({
		name = "small",
		bindings = { tint = S.uniform(0, 0, S.vec4) },
		varyings = { uv = S.vec2, count = S.int },
		outputs = { color = S.location(0, S.vec4) },
		fragment = fragment,
	})
	assertValid(shader, "fragment")
	return shader:emit("fragment", "glsl450")
end

test.it("a value read once stays where it is read", function()
	local source = glslOf(function(io)
		local scaled = io.uv * 2
		io.color = S.vec4(scaled, 0, 1)
	end)
	test.includes(source, "color = vec4(uv * 2.0, 0.0, 1.0);")
end)

test.it("a value read twice keeps the name of its variable", function()
	local source = glslOf(function(io)
		local scaled = io.uv * 2
		io.color = S.vec4(scaled, scaled)
	end)
	test.includes(source, "vec2 scaled = uv * 2.0;")
end)

test.it("reading an output gives what was written before the next write", function()
	local source = glslOf(function(io)
		io.color = io.tint
		local before = io.color
		io.color = S.vec4(1)
		io.color.a = before.x
	end)
	test.includes(source, "vec4 before = color;")
end)

test.it("conditions that are known at compile time leave no trace", function()
	local isDebug = false
	local source = glslOf(function(io)
		io.color = io.tint
		if isDebug then io.color = S.vec4(1, 0, 0, 1) end
	end)
	test.falsy(source:find("if (", 1, true))
end)

test.it("a helper with several results can end the invocation", function()
	---@param uv lusl.vec2
	---@return number, lusl.vec3
	local function scene(uv)
		if uv.x < 0.1 then S.discard() end
		if uv.x < 0.5 then return 1, S.vec3(0) end
		return uv.y, S.vec3(uv, 1)
	end
	local source = glslOf(function(io)
		local distance, colour = scene(io.uv)
		local again = scene(io.uv * 2)
		io.color = S.vec4(colour * again, distance)
	end)
	test.includes(source, "Results scene(vec2 uv")
	-- As Lua has it: what nobody takes is dropped.
	test.equal(select(2, source:gsub("%.r2", "")), 1)
end)

test.it("arithmetic is what someone would write by hand", function()
	local source = glslOf(function(io)
		local row, rest = S.floor(io.count / 8), io.count % 8
		io.color = S.vec4(row, rest, io.uv.x ^ 0.5, io.uv.y ^ 3)
	end)
	test.includes(source, "count >> 3")
	test.includes(source, "count & 7")
	test.includes(source, "sqrt(uv.x)")
	test.falsy(source:find("pow(", 1, true))
end)

test.it("components of a local vector can be written", function()
	local source = glslOf(function(io)
		local held = io.tint
		held.a = 0.5
		io.color = held
	end)
	test.includes(source, "0.5")
	test.falsy(source:find("tint.w = ", 1, true))
end)

test.it("names that mean something in GLSL or WGSL are changed", function()
	local source = glslOf(function(io)
		local texture = io.uv * 2
		io.color = S.vec4(texture, texture)
	end)
	test.includes(source, "l_texture")
end)

test.it("works without names and lines, as compiled applications have it", function()
	local source = [[
		local S = require("lusl")
		local SCALE = 0.5
		local function half(value) return value * SCALE end
		return S.shader({
			varyings = { uv = S.vec2 },
			outputs = { color = S.location(0, S.vec4) },
			fragment = function(io)
				local sum = 0
				for index = 1, 3 do if io.uv.x > index then sum = sum + half(io.uv.y) end end
				io.color = S.vec4(sum)
			end,
		})
	]]
	local chunk = assert(loadstring(string.dump(assert(loadstring(source)), true)))
	assertValid(chunk() --[[@as lusl.Shader]], "fragment")
end)

test.it("says which bindings a stage uses", function()
	local pbr = require("examples.pbr")
	local listed = {}
	for index, binding in ipairs(pbr:layout()) do
		listed[index] = string.format("%d.%d %s %s %s", binding.group, binding.binding, binding.name, binding.type,
			table.concat(binding.visibility, "+"))
	end
	test.deepEqual(listed, {
		"0.0 cam uniform-buffer VERTEX+FRAGMENT", "1.0 mat uniform-buffer FRAGMENT", "1.1 albedoMap texture FRAGMENT",
		"1.2 linearSampler sampler FRAGMENT",
	})
	test.deepEqual(pbr:samplerPairs(), { albedoMap = "linearSampler" })
end)
