--- The texel formats every backend can write to, by their name in WebGPU.

---@class lush.Format
---@field glsl string
---@field spirv integer

---@type table<string, lush.Format>
local KNOWN = {
	rgba8unorm = { glsl = "rgba8", spirv = 4 },
	rgba16float = { glsl = "rgba16f", spirv = 2 },
	rgba32float = { glsl = "rgba32f", spirv = 1 },
	r32float = { glsl = "r32f", spirv = 3 },
}

local formats = {}

---@param name string?
---@return lush.Format
function formats.of(name)
	return KNOWN[name or ""] or error("lush: no storage texture has the format " .. tostring(name), 0)
end

return formats
