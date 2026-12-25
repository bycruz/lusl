--- Runs the same Lua functions on the CPU, by LuaJIT, and on the GPU, by lusl.

local test = require("lde-test")
local gpu = require("tests.fixtures.gpu")
local kernels = require("tests.fixtures.kernels")
local tools = require("tests.fixtures.tools")

---@param route string
---@param spirv string
---@param expected number[]
---@return nil
local function compare(route, spirv, expected)
	test.equal(tools.validate(spirv), nil, route)
	local results = gpu.compute(spirv, gpu.floats(kernels.given), #expected)
	for index, wanted in ipairs(expected) do
		local got = results[index] or 0
		if math.abs(wanted - got) > 1e-4 * math.max(1, math.abs(wanted)) then
			local at = index * 4 - 3
			local a, b, c = kernels.given[at] or 0, kernels.given[at + 1] or 0, kernels.given[at + 2] or 0
			error(string.format("through %s, (%g, %g, %g) is %g and not %g", route, a, b, c, got, wanted))
		end
	end
end

---@param name string
---@param run tests.Kernel
---@return nil
local function same(name, run)
	test.it("does what Lua does: " .. name, function()
		local shader, expected = kernels.shader(run), kernels.expected(run)
		compare("SPIR-V", shader:emit("compute", "spirv"), expected)
		compare("GLSL", tools.glslc(shader:emit("compute", "glsl450"), "compute"), expected)
	end)
end

for _, kernel in ipairs(kernels.list) do same(kernel.name, kernel.run) end
