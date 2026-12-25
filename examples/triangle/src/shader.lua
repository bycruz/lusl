--- A triangle which turns. Its corners are in the shader, so there is no vertex buffer.

local S = require("lusl")

local CORNERS = { S.vec2(0, 0.7), S.vec2(-0.6, -0.4), S.vec2(0.6, -0.4) }
local COLOURS = { S.vec3(1, 0.3, 0.3), S.vec3(0.3, 1, 0.4), S.vec3(0.3, 0.5, 1) }

local Frame = S.struct("Frame", { seconds = S.float, aspect = S.float })

local shader = S.shader({
	name = "triangle",
	bindings = { frame = S.uniform(0, 0, Frame) },
	varyings = { colour = S.vec3 },
	outputs = { result = S.location(0, S.vec4) },

	vertex = function(io)
		local corner = CORNERS[io.vertexIndex + 1] or S.vec2(0)
		local cosine, sine = S.cos(io.frame.seconds), S.sin(io.frame.seconds)
		io.position = S.vec4((corner.x * cosine - corner.y * sine) / io.frame.aspect, corner.x * sine + corner.y * cosine, 0, 1)
		io.colour = COLOURS[io.vertexIndex + 1] or S.vec3(0)
	end,

	fragment = function(io)
		io.result = S.vec4(io.colour, 1)
	end,
})

return { program = shader, Frame = S.ctype(Frame, "std140") }
