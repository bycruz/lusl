--- What lusl says about a mistake. The checker finds many of them first, so the shaders here are text.

local test = require("lde-test")

---@param body string the body of a fragment shader, from line 9 on
---@return string
local function problemOf(body)
	local source = [[
local S = require("lusl")
local function twice(value) return value * 2 end
return S.shader({
	name = "broken",
	bindings = { tint = S.uniform(0, 0, S.vec4), picture = S.texture2D(0, 1), smooth = S.sampler(0, 2),
		list = S.storage(0, 3, S.array(S.uint)) },
	varyings = { uv = S.vec2, normal = S.vec3, count = S.int },
	outputs = { color = S.location(0, S.vec4) }, fragment = function(io)
]] .. body .. "\nend })"
	local shader = assert(loadstring(source, "=broken.lua"))() --[[@as lusl.Shader]]
	local isOk, problem = pcall(shader.emit, shader, "fragment", "wgsl")
	test.falsy(isOk, "this compiles: " .. body)
	return tostring(problem)
end

---@param name string
---@param body string
---@param expected string
---@return nil
local function says(name, body, expected)
	test.it(name, function() test.equal(problemOf(body), expected) end)
end

says("vectors of different sizes", "local a = io.uv.x\nio.color = S.vec4(io.uv * io.normal, 1)",
	"broken.lua:10: lusl: fragment shader of `broken`: `*` does not take vec2 and vec3")
says("int and uint", "io.color = S.vec4(io.count + io.list[0])",
	"broken.lua:9: lusl: fragment shader of `broken`: `+` does not take int and uint, convert one with S.int or S.uint")
says("a wrong output type", "\n\nio.color = io.normal",
	"broken.lua:11: lusl: fragment shader of `broken`: `color` has to be vec4, not vec3")
says("an unknown field", "io.color = io.tnt", "broken.lua:9: lusl: fragment shader of `broken`: there is no input, output or binding `tnt`")
says("an unknown swizzle", "io.color = io.tint * io.uv.z", "broken.lua:9: lusl: fragment shader of `broken`: vec2 has no field `z`")
says("a write to an input", "io.uv = S.vec2(0)", "broken.lua:9: lusl: fragment shader of `broken`: `uv` cannot be written")
says("a write to a uniform", "io.tint.x = 1", "broken.lua:9: lusl: fragment shader of `broken`: `tint` cannot be written")
says("an output nobody writes", "local a = io.uv", "lusl: fragment shader of `broken`: `color` is never written")
says("too few components", "io.color = S.vec4(io.uv, 1)", "broken.lua:9: lusl: fragment shader of `broken`: vec4 needs 4 components, got 3")
says("a wrong count of arguments", "io.color = S.vec4(S.max(io.uv.x))", "broken.lua:9: lusl: fragment shader of `broken`: max takes 2 arguments, not 1")
says("an index that is not whole", "io.color = S.vec4(io.list[io.uv.x])",
	"broken.lua:9: lusl: fragment shader of `broken`: an index has to be int, not float")
says("strings", "local name = 'a' .. io.uv.x", "broken.lua:9: lusl: fragment shader of `broken`: a shader has no strings")
says("pairs", "for _, value in ipairs({ 1, 2 }) do io.color = S.vec4(value) end",
	"broken.lua:9: lusl: fragment shader of `broken`: this function does not exist in shaders")
says("a result of main", "return io.tint",
	"broken.lua:9: lusl: fragment shader of `broken`: a shader has nothing to return, assign to the outputs: `io.color = ...`")
says("a local a helper captures", "local a = io.uv * 2\nlocal function get() return a end\nio.color = S.vec4(get(), 0, 1)",
	"broken.lua:10: lusl: fragment shader of `broken`: a function cannot use this variable of the function around it, pass it as a parameter")
says("a variable that may be nil", "local a\nif io.uv.x > 0 then a = 1 end\nio.color = S.vec4(a)",
	"broken.lua:11: lusl: fragment shader of `broken`: argument 1 of vec4 cannot be nil")
says("a mistake in a helper", "io.color = twice(io.picture)",
	"broken.lua:2: lusl: fragment shader of `broken`: texture2D is not a number, a boolean or a vector")

says("another number of results", "local function two(a) if a > 1 then return a, a end return a end\nio.color = S.vec4(two(io.uv.x))",
	"broken.lua:9: lusl: fragment shader of `broken`: this returns 2 values, and 1 elsewhere")
says("a result of another type", "local function two(a) if a > 1 then return a, a end return a, io.uv end\nio.color = S.vec4(two(io.uv.x), 0, 1)",
	"broken.lua:9: lusl: fragment shader of `broken`: this returns float, and vec2 elsewhere")

test.it("recursion", function()
	local problem = problemOf("local down\nfunction down(n) if n > 0 then return down(n - 1) end return 0 end\nio.color = S.vec4(down(3))")
	test.includes(problem, "`down` calls itself, which shaders cannot do")
end)
