--- Spheres which get rougher from left to right, and more metallic from the bottom to the top.

local S = require("lusl")
local lighting = require("pbr.lighting")

local COLUMNS, ROWS, LIGHTS = 7, 4, 3

local Light = S.struct("Light", { at = S.vec3, colour = S.vec3 })
local Lights = S.array(Light, LIGHTS)
local Camera = S.struct("Camera", { viewProj = S.mat4, eye = S.vec3, isLinear = S.float, lights = Lights })

local shader = S.shader({
	name = "pbr",
	bindings = {
		camera = S.uniform(0, 0, Camera),
		albedoMap = S.texture2D(0, 1),
		smooth = S.sampler(0, 2),
	},
	inputs = {
		normal = S.location(0, S.vec3),
		uv = S.location(1, S.vec2),
	},
	varyings = { vUv = S.vec2, vNormal = S.vec3, vWorld = S.vec3, vRough = S.flat(S.float), vMetal = S.flat(S.float) },
	outputs = { result = S.location(0, S.vec4) },

	vertex = function(io)
		local column, row = io.instanceIndex % COLUMNS, S.floor(io.instanceIndex / COLUMNS)
		local centre = S.vec3((column - (COLUMNS - 1) / 2) * 1.15, (row - (ROWS - 1) / 2) * 1.15, 0)
		-- On a sphere the normal is where the point is.
		local world = centre + io.normal * 0.5
		io.position = io.camera.viewProj * S.vec4(world, 1)
		io.vUv, io.vNormal, io.vWorld = io.uv, io.normal, world
		io.vRough = S.mix(0.08, 0.95, column / (COLUMNS - 1))
		io.vMetal = row / (ROWS - 1)
	end,

	fragment = function(io)
		local albedo = S.sample(io.albedoMap, io.smooth, io.vUv).rgb
		local normal, toEye = S.normalize(io.vNormal), S.normalize(io.camera.eye - io.vWorld)
		local facing = S.mix(S.vec3(0.04), albedo, io.vMetal)
		local own = albedo * (1 - io.vMetal)

		local mirrored = lighting.fresnel(S.max(S.dot(normal, toEye), 0), facing) * lighting.surroundings(S.reflect(-toEye, normal), io.vRough)
		local sum = own * lighting.surroundings(normal, 1) * 0.22 + mirrored
		for index = 0, LIGHTS - 1 do
			local light = io.camera.lights[index]
			local away = light.at - io.vWorld
			local scattered, reflected = lighting.shade(normal, toEye, S.normalize(away), io.vRough, facing)
			sum += (own * scattered + reflected) * light.colour / S.dot(away, away)
		end

		local mapped = sum / (sum + 0.7)
		io.result = S.vec4(io.camera.isLinear > 0.5 and mapped or mapped ^ (1 / 2.2), 1)
	end,
})

return { program = shader, Camera = S.ctype(Camera, "std140"), LIGHTS = LIGHTS, SPHERES = COLUMNS * ROWS }
