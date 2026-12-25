--- The shaders of the examples, without the windows around them.

--- `pbr.lighting` is a file of the package `pbr`, which the tests do not install.
---@param name string
---@return (fun(...: unknown): unknown)|string
local function find(name)
	local package, file = name:match("^(%w+)%.(%w+)$")
	local loaded = package and loadfile(string.format("examples/%s/src/%s.lua", package, file))
	return loaded or "\n\tno example " .. name
end
table.insert(package.loaders, find)

local particles = dofile("examples/particles/src/shaders.lua") --[[@as { move: lusl.Shader, draw: lusl.Shader }]]
local pbr = dofile("examples/pbr/src/shader.lua") --[[@as { program: lusl.Shader }]]
local triangle = dofile("examples/triangle/src/shader.lua") --[[@as { program: lusl.Shader }]]

---@class tests.Example
---@field name string
---@field shader lusl.Shader
---@field stages lusl.Stage[]

---@type tests.Example[]
local examples = {
	{ name = "triangle", shader = triangle.program, stages = { "vertex", "fragment" } },
	{ name = "pbr", shader = pbr.program, stages = { "vertex", "fragment" } },
	{ name = "particles, moved", shader = particles.move, stages = { "compute" } },
	{ name = "particles, drawn", shader = particles.draw, stages = { "vertex", "fragment" } },
	{ name = "wonderland", shader = require("tests.fixtures.wonderland.shader"), stages = { "vertex", "fragment" } },
	{ name = "everything", shader = require("tests.fixtures.everything"), stages = { "compute" } },
}

return examples
