--- Runs shaders on a Vulkan device without a window.

local ffi = require("ffi")
local vk = require("hood-vk")

local gpu = {}

local instance = vk.new({ backend = "vulkan", flags = { "headless" } })
local device = assert(instance:requestAdapter({})):requestDevice()

---@return hood.Device
function gpu.device() return device end

--- The bytes of 32-bit floats.
---@param list number[]
---@return string
function gpu.floats(list)
	return ffi.string(ffi.new("float[?]", #list, list), #list * 4)
end

--- Runs a compute shader with an input buffer at binding 0 and an output buffer of floats at
--- binding 1, and returns the output.
---@param spirv string
---@param input string
---@param count integer how many floats come out, and how many times it runs
---@param kind ("storage-buffer"|"uniform-buffer")?
---@return number[]
function gpu.compute(spirv, input, count, kind)
	local held = gpu.device()
	kind = kind or "storage-buffer"
	local layout = held:createBindGroupLayout({
		{ type = kind, binding = 0, visibility = { "COMPUTE" } },
		{ type = "storage-buffer", binding = 1, visibility = { "COMPUTE" } },
	})
	local pipeline = held:createComputePipeline({ module = { type = "spirv", source = spirv }, layout = layout })
	local bytes = ffi.new("uint8_t[?]", #input)
	ffi.copy(bytes, input, #input)
	local inputs = held:createBuffer({ size = #input, usages = { "STORAGE", "UNIFORM", "COPY_DST" } })
	held.queue:writeBuffer(inputs, #input, bytes, 0, #input)
	local outputs = held:createBuffer({ size = count * 4, usages = { "STORAGE", "MAP_READ" } })
	local group = held:createBindGroup({
		layout = layout,
		entries = {
			{ type = kind, binding = 0, visibility = { "COMPUTE" }, buffer = inputs },
			{ type = "storage-buffer", binding = 1, visibility = { "COMPUTE" }, buffer = outputs },
		},
	})

	local encoder = held:createCommandEncoder()
	encoder:setComputePipeline(pipeline)
	encoder:setBindGroup(0, group)
	encoder:beginComputePass({})
	encoder:dispatchWorkgroups(count, 1, 1)
	encoder:endComputePass()
	held.queue:submit(encoder:finish())
	held.queue:waitIdle()

	outputs:mapAsync()
	local mapped = ffi.cast("float *", outputs:getMappedRange())
	---@type number[]
	local results = {}
	for index = 1, count do results[index] = tonumber(mapped[index - 1]) or 0 end
	outputs:unmap()
	pipeline:destroy()
	return results
end

return gpu
