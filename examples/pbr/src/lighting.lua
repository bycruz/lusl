--- How light leaves a surface. Shaders can call functions of any file.

local S = require("lusl")

local lighting = {}

--- What the surroundings look like in a direction: a sky, a ground and a bright window.
---@param direction lusl.vec3
---@param rough number
---@return lusl.vec3
function lighting.surroundings(direction, rough)
	local sky = S.mix(S.vec3(0.10, 0.10, 0.12), S.vec3(0.35, 0.50, 0.80), S.smoothstep(-0.1 - rough, 0.1 + rough, direction.y))
	local window = S.smoothstep(0.93 - rough * 0.5, 0.96 + rough * 0.5, S.dot(direction, S.normalize(S.vec3(-0.5, 0.7, 0.5))))
	return sky + S.vec3(3.0, 2.8, 2.4) * window * (1 - rough * 0.8)
end

---@param cosine number
---@param facing lusl.vec3
---@return lusl.vec3
function lighting.fresnel(cosine, facing)
	return facing + (1 - facing) * (1 - cosine) ^ 5
end

--- The part of a light which is scattered and the part which is reflected.
---@param normal lusl.vec3
---@param toEye lusl.vec3
---@param toLight lusl.vec3
---@param rough number
---@param facing lusl.vec3 how much is reflected of light from the front
---@return lusl.vec3 scattered
---@return lusl.vec3 reflected
function lighting.shade(normal, toEye, toLight, rough, facing)
	local half = S.normalize(toEye + toLight)
	local nDotL, nDotV = S.max(S.dot(normal, toLight), 0), S.max(S.dot(normal, toEye), 0.001)
	local nDotH = S.max(S.dot(normal, half), 0)

	local spread = rough ^ 4
	local peak = nDotH * nDotH * (spread - 1) + 1
	local k = (rough + 1) ^ 2 / 8
	local hidden = 1 / ((nDotV * (1 - k) + k) * (nDotL * (1 - k) + k) * 4)
	local fresnel = lighting.fresnel(S.max(S.dot(half, toEye), 0), facing)
	return (1 - fresnel) / math.pi * nDotL, fresnel * (spread / (math.pi * peak * peak) * hidden * nDotL)
end

return lighting
