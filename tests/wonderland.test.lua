--- Draws the same scene with wonderland's shader as it is and as `examples/wonderland.lua` has it.

local test = require("lde-test")
local quads = require("tests.fixtures.quads")
local tools = require("tests.fixtures.tools")
package.path = "./?.lua;" .. package.path
local wonderland = require("examples.wonderland")

local ORIGINAL = quads.draw(
	tools.glslc(tools.read("tests/fixtures/wonderland/main.vert.glsl"), "vertex"),
	tools.glslc(tools.read("tests/fixtures/wonderland/main.frag.glsl"), "fragment")
)

---@param pixels string
---@return integer different how many bytes are not the same
---@return integer furthest by how much, at most
local function difference(pixels)
	local different, furthest = 0, 0
	for index = 1, #ORIGINAL do
		local distance = math.abs((ORIGINAL:byte(index) or 0) - (pixels:byte(index) or 0))
		if distance > 0 then different = different + 1 end
		furthest = math.max(furthest, distance)
	end
	return different, furthest
end

---@param pixels string
---@return nil
local function assertSame(pixels)
	test.equal(#pixels, #ORIGINAL)
	local different, furthest = difference(pixels)
	-- A driver may round `pow` and `mix` another way for another order of the same instructions.
	test.lessEqual(furthest, 1, different .. " bytes are different")
end

test.it("the scene draws something in most of its pixels", function()
	---@type table<string, boolean>
	local colours = {}
	local count = 0
	for index = 1, #ORIGINAL, 4 do
		local colour = ORIGINAL:sub(index, index + 3)
		if not colours[colour] then count = count + 1 end
		colours[colour] = true
	end
	test.greater(count, 2000)
end)

test.it("draws what the original draws, through SPIR-V", function()
	local vertex, fragment = wonderland:emit("vertex", "spirv"), wonderland:emit("fragment", "spirv")
	test.equal(tools.validate(vertex), nil)
	test.equal(tools.validate(fragment), nil)
	assertSame(quads.draw(vertex, fragment))
end)

test.it("draws what the original draws, through GLSL", function()
	assertSame(quads.draw(
		tools.glslc(wonderland:emit("vertex", "glsl450"), "vertex"),
		tools.glslc(wonderland:emit("fragment", "glsl450"), "fragment")
	))
end)

test.it("a wrong shader is noticed", function()
	local source = wonderland:emit("fragment", "glsl450"):gsub("0%.8", "0.7")
	local _, furthest = difference(quads.draw(wonderland:emit("vertex", "spirv"), tools.glslc(source, "fragment")))
	test.greater(furthest, 1)
end)
