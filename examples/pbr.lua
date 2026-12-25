local S = require("lusl")

local Camera = S.struct("Camera", {
	viewProj = S.mat4,
	eyePos = S.vec3,
	time = S.float,
})

local Material = S.struct("Material", {
	baseColor = S.vec4,
	roughness = S.float,
	metallic = S.float,
})

return S.shader({
	name = "pbr",
	bindings = {
		cam = S.uniform(0, 0, Camera),
		mat = S.uniform(1, 0, Material),
		albedoMap = S.texture2D(1, 1),
		linearSampler = S.sampler(1, 2),
	},
	inputs = {
		pos = S.location(0, S.vec3),
		normal = S.location(1, S.vec3),
		uv = S.location(2, S.vec2),
	},
	varyings = { vUv = S.vec2, vNormal = S.vec3, vWorldPos = S.vec3 },
	outputs = { fragColor = S.location(0, S.vec4) },

	vertex = function(io)
		local world = S.vec4(io.pos, 1.0)
		io.position = io.cam.viewProj * world
		io.vUv = io.uv
		io.vNormal = io.normal
		io.vWorldPos = io.pos
	end,

	fragment = function(io)
		local tex = S.sample(io.albedoMap, io.linearSampler, io.vUv)
		local n = S.normalize(io.vNormal)
		local v = S.normalize(io.cam.eyePos - io.vWorldPos)

		local ndotv = S.max(S.dot(n, v), 0.0)
		local rgb = tex.rgb * io.mat.baseColor.rgb * ndotv

		if io.mat.metallic > 0.5 then
			rgb = rgb + S.vec3(0.04, 0.04, 0.04)
		end

		io.fragColor = S.vec4(rgb, tex.a * io.mat.baseColor.a)
	end,
})
