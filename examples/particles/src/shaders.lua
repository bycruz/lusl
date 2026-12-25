--- Two shaders which share a buffer: one moves the particles, the other draws them.

local S = require("lusl")

local shaders = { COUNT = 60000, GROUP = 64 }

local Particle = S.struct("Particle", { at = S.vec2, speed = S.vec2 })
local Step = S.struct("Step", { pointer = S.vec2, passed = S.float, seconds = S.float })
local View = S.struct("View", { size = S.vec2 })

shaders.move = S.shader({
	name = "move",
	workgroupSize = { shaders.GROUP, 1, 1 },
	bindings = {
		step = S.uniform(0, 0, Step),
		particles = S.readWrite(0, 1, S.array(Particle)),
	},
	compute = function(io)
		local index = io.globalId.x
		if index >= shaders.COUNT then return end
		local particle, step = io.particles[index], io.step

		-- Each is pulled to a place of its own on a flower around the pointer, some harder than others.
		local share = S.float(index) / shaders.COUNT
		local angle = S.float(index) * 2.399963 + step.seconds * 0.4
		local radius = S.sqrt(share) * (0.5 + 0.22 * S.sin(angle * 5 - step.seconds * 1.7))
		local away = step.pointer + S.vec2(S.cos(angle), S.sin(angle)) * radius - particle.at
		local pull = away * S.mix(14, 5, share) + S.vec2(-away.y, away.x) * 4

		particle.speed = (particle.speed + pull * step.passed) * S.exp(-2.2 * step.passed)
		particle.at += particle.speed * step.passed
	end,
})

local CORNERS = { S.vec2(-1, -1), S.vec2(1, -1), S.vec2(-1, 1), S.vec2(-1, 1), S.vec2(1, -1), S.vec2(1, 1) }

shaders.draw = S.shader({
	name = "draw",
	bindings = {
		view = S.uniform(0, 0, View),
		particles = S.storage(0, 1, S.array(Particle)),
	},
	varyings = { corner = S.vec2, colour = S.flat(S.vec3) },
	outputs = { result = S.location(0, S.vec4) },

	vertex = function(io)
		local particle = io.particles[io.instanceIndex]
		local corner = CORNERS[io.vertexIndex + 1] or S.vec2(0)
		local aspect = io.view.size.x / io.view.size.y
		io.position = S.vec4((particle.at + corner * 0.004) / S.vec2(aspect, 1), 0, 1)
		io.corner = corner
		-- From blue over pink to orange, by how fast it is.
		local heat = S.length(particle.speed)
		io.colour = S.mix(S.mix(S.vec3(0.1, 0.35, 1), S.vec3(1, 0.2, 0.6), S.min(heat * 1.4, 1)), S.vec3(1, 0.7, 0.3),
			S.clamp(heat * 0.7 - 0.4, 0, 1))
	end,

	fragment = function(io)
		local round = 1 - S.dot(io.corner, io.corner)
		io.result = S.vec4(io.colour, S.max(round, 0) * 0.7)
	end,
})

shaders.Step = S.ctype(Step, "std140")
shaders.View = S.ctype(View, "std140")
shaders.PARTICLE_SIZE = require("ffi").sizeof(S.ctype(Particle, "std430")())

return shaders
