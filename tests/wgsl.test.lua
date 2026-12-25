--- Hands the WGSL to a browser. Needs node and playwright: set LUSL_PLAYWRIGHT to a directory which
--- has it in its node_modules, and LUSL_CHROMIUM to a Chromium with WebGPU.

local test = require("lde-test")
local examples = require("tests.fixtures.examples") --[[@as tests.Example[] ]]
local kernels = require("tests.fixtures.kernels")
local tools = require("tests.fixtures.tools")

---@param text string
---@return string
local function quote(text)
	return '"' .. text:gsub('[%c"\\]', function(letter) return string.format("\\u%04x", letter:byte()) end) .. '"'
end

---@param list number[]
---@return string
local function numbers(list)
	local parts = {}
	for index, value in ipairs(list) do parts[index] = string.format("%.17g", value) end
	return "[" .. table.concat(parts, ",") .. "]"
end

--- The vertex attributes of a shader, from its WGSL.
---@param source string
---@return string
local function attributes(source)
	local formats = { f32 = "float32", vec2f = "float32x2", vec3f = "float32x3", vec4f = "float32x4" }
	local parts = {}
	for location, kind in (source:match("struct Input (%b{})") or ""):gmatch("@location%((%d+)%) %w+: (%w+)") do
		parts[#parts + 1] = string.format('{"shaderLocation":%s,"offset":%d,"format":"%s"}', location, 16 * #parts, formats[kind])
	end
	return "[" .. table.concat(parts, ",") .. "]"
end

---@return string
local function job()
	local render, compute = {}, {}
	for _, held in ipairs(examples) do
		local shader = held.shader
		if held.stages[1] == "compute" then
			compute[#compute + 1] = string.format('{"name":%s,"code":%s}', quote(held.name), quote(shader:emit("compute", "wgsl")))
		else
			local vertex = shader:emit("vertex", "wgsl")
			render[#render + 1] = string.format('{"name":%s,"vertex":%s,"fragment":%s,"attributes":%s}', quote(held.name),
				quote(vertex), quote(shader:emit("fragment", "wgsl")), attributes(vertex))
		end
	end
	for _, kernel in ipairs(kernels.list) do
		compute[#compute + 1] = string.format('{"name":%s,"code":%s,"given":%s,"expected":%s}', quote(kernel.name),
			quote(kernels.shader(kernel.run):emit("compute", "wgsl")), numbers(kernels.given), numbers(kernels.expected(kernel.run)))
	end
	return string.format('{"render":[%s],"compute":[%s]}', table.concat(render, ","), table.concat(compute, ","))
end

test.skipIf(os.getenv("LUSL_PLAYWRIGHT") == nil)("a browser takes the WGSL, and gets the results of Lua", function()
	local path = tools.write("job.json", job())
	local pipe = assert(io.popen("node tests/fixtures/webgpu.mjs '" .. path .. "' 2>&1"))
	local output = pipe:read("*a") or ""
	pipe:close()
	test.equal(output, string.format("ok: 4 render, %d compute\n", #kernels.list + 2))
end)
