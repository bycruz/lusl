--- Mistakes lye has to find. A line that ends in `--!` has one, and no other line does.

local S = require("lush")

local Light = S.struct("Light", { at = S.vec3, power = S.float })
local Lights = S.array(Light)

S.struct("Typo", { a = S.float }, { "b" }) --!

return S.shader({
	bindings = {
		tint = S.uniform(0, 0, S.vec4),
		lights = S.storage(0, 1, Lights),
		picture = S.texture2D(0, 2),
		layers = S.texture2DArray(0, 3),
		smooth = S.sampler(0, 4),
	},
	inputs = { pos = S.location(0, S.vec3), uv = S.location(1, S.vec2) },
	varyings = { vUv = S.vec2, vNormal = S.vec3, vCount = S.int },
	outputs = { color = S.location(0, S.vec4) },

	vertex = function(io)
		io.position = S.vec4(io.pos, 1)
		io.position = io.pos --!
		io.vUv = io.uv * 2
		io.vUv = io.pos * 2 --!
		io.vUv = io.uv.xyz --!
		io.vCount = io.vertexIndex
		io.vNormal = S.normalize(io.pos)
		io.vNormal = S.normalize(io.normal) --!
	end,

	fragment = function(io)
		---@param uv lush.vec2
		---@return lush.vec4
		local function read(uv) return S.sample(io.picture, io.smooth, uv) end

		local light = io.lights[io.vCount]
		local toLight = light.at - io.vNormal
		local shade = S.max(S.dot(toLight, io.vNormal), 0) * light.power
		io.color = read(io.vUv) * shade * io.tint
		io.color = read(io.vNormal) --!
		io.color = S.vec4(io.vUv, io.vUv, 1) --!
		io.color = S.sample(io.layers, io.smooth, io.vUv) --!
		io.color = S.sample(io.smooth, io.picture, io.vUv) --!
		io.color.rgb = S.mix(io.tint.rgb, io.vNormal, 0.5)
		io.color.rgb = io.tint --!
		io.color = io.tint * true --!
		io.color = io.tint + io.picture --!
		if io.vUv < 1 then return end --!
		local power = light.pwer --!
		local wrong = S.dot(io.vUv, io.vNormal) --!
		io.color = S.vec4(io.pos, power + wrong) --!
	end,
})
