--- A window to draw in, and the way from a shader of lusl to the pipelines and bind groups of hood.

local ffi = require("ffi")
local hood = require("hood")
local winit = require("winit")
local clock = require("common.clock")

--- What each backend of hood takes, and what lusl calls that.
---@type table<hood.InstanceBackend, { type: "spirv"|"glsl"|"wgsl", target: lusl.Target }>
local LANGUAGES = {
	vulkan = { type = "spirv", target = "spirv" },
	opengl = { type = "glsl", target = "glsl430" },
	webgpu = { type = "wgsl", target = "wgsl" },
}
local DEPTH_FORMAT = "depth24plus" ---@type hood.TextureFormat

---@class common.App
---@field backend hood.InstanceBackend
---@field window winit.Window
---@field device hood.Device
---@field surface hood.Surface
---@field swapchain hood.Swapchain
---@field format hood.TextureFormat
---@field isLinear boolean whether the display encodes the colours a shader writes once more
---@field pointer { x: number, y: number } from -1 to 1, up and to the right
---@field depth hood.Texture?
---@field depthWidth number?
---@field depthHeight number?
local App = {}
App.__index = App

---@param window winit.Window
---@param backend hood.InstanceBackend
---@return common.App
local function open(window, backend)
	local instance = hood.Instance.new({ backend = backend, flags = {} })
	local surface = instance:createSurface(window)
	local device = assert(instance:requestAdapter({ powerPreference = "high-performance" })):requestDevice()
	local swapchain = assert(surface:configure(device, { presentMode = "fifo" }), "the window has no size")
	-- The OpenGL backend does not say what its one format is.
	local format = swapchain.format or "rgba8unorm"
	return setmetatable({
		backend = backend, window = window, device = device, surface = surface, swapchain = swapchain, format = format,
		isLinear = format:find("srgb", 1, true) ~= nil, pointer = { x = 0, y = 0 },
	}, App)
end

--- The first backend that works, or the one the environment variable BACKEND names.
---@param window winit.Window
---@return common.App
local function openAny(window)
	local asked = os.getenv("BACKEND")
	local backends = asked and { asked } or jit.arch == "wasm32" and { "webgpu" } or { "vulkan", "opengl" }
	local reasons = {}
	for _, backend in ipairs(backends --[[@as hood.InstanceBackend[] ]]) do
		local isOpen, result = pcall(open, window, backend)
		if isOpen then return result --[[@as common.App]] end
		reasons[#reasons + 1] = backend .. ": " .. tostring(result)
	end
	error("there is no way to draw:\n" .. table.concat(reasons, "\n"), 0)
end

--- A stage of a shader in the language of the backend.
---@param shader lusl.Shader
---@param stage lusl.Stage
---@return hood.ShaderModule
function App:module(shader, stage)
	local language = LANGUAGES[self.backend]
	return { type = language.type, source = shader:emit(stage, language.target) } --[[@as hood.ShaderModule]]
end

--- lusl knows which bindings a shader uses, of what kind they are and which stages read them.
---@param shader lusl.Shader
---@return hood.BindGroupLayout
function App:layout(shader)
	return self.device:createBindGroupLayout(shader:layout() --[[@as unknown]] --[[@as hood.BindingLayout[] ]])
end

--- The bind group for the buffers, texture views and samplers, by their names in the shader.
---@param shader lusl.Shader
---@param layout hood.BindGroupLayout
---@param resources table<string, hood.Buffer|hood.TextureView|hood.Sampler>
---@return hood.BindGroup
function App:group(shader, layout, resources)
	---@type table<string, integer>
	local bindingOf = {}
	for _, binding in ipairs(shader:layout()) do bindingOf[binding.name] = binding.binding end
	-- OpenGL has a texture and its sampler at one binding.
	if self.backend == "opengl" then
		for texture, sampler in pairs(shader:samplerPairs()) do bindingOf[sampler] = bindingOf[texture] end
	end

	local entries = {}
	for index, binding in ipairs(shader:layout()) do
		local resource = assert(resources[binding.name], "nothing is given for " .. binding.name)
		local entry = { type = binding.type, binding = bindingOf[binding.name], visibility = binding.visibility }
		entry[binding.type:match("buffer") or binding.type:match("sampler") or "texture"] = resource
		entries[index] = entry
	end
	return self.device:createBindGroup({ layout = layout, entries = entries --[[@as unknown]] --[[@as hood.Binding[] ]] })
end

--- A pipeline which draws a shader to the window.
---@param shader lusl.Shader
---@param layout hood.BindGroupLayout
---@param options { buffers: hood.VertexLayout[]?, hasDepth: boolean?, isBlended: boolean? }?
---@return hood.Pipeline
function App:pipeline(shader, layout, options)
	options = options or {}
	return self.device:createPipeline({
		layout = layout,
		vertex = { module = self:module(shader, "vertex"), buffers = options.buffers or {} },
		fragment = {
			module = self:module(shader, "fragment"),
			targets = { { format = self.format, blend = options.isBlended and "alpha-blending" or nil, writeMask = hood.ColorWrites.All } },
		},
		depthStencil = options.hasDepth and { format = DEPTH_FORMAT, depthCompare = "less", depthWriteEnabled = true } or nil,
	})
end

--- A buffer with these bytes in it.
---@param usage "UNIFORM"|"STORAGE"|"VERTEX"|"INDEX"
---@param data unknown
---@return hood.Buffer
function App:buffer(usage, data)
	local size = ffi.sizeof(data --[[@as ffi.array<number>]])
	local buffer = self.device:createBuffer({ size = size, usages = { usage, "COPY_DST" } })
	self.device.queue:writeBuffer(buffer, size, data --[[@as ffi.array<number>]])
	return buffer
end

--- The image to draw to, once the window has one.
---@return hood.Texture?
function App:target()
	local texture = self.swapchain:getCurrentTexture()
	if texture then return texture end
	-- The window has another size now.
	local swapchain = self.surface:configure(self.device, { presentMode = "fifo" }, self.swapchain)
	if not swapchain then return nil end
	self.swapchain = swapchain
	return swapchain:getCurrentTexture()
end

--- Starts drawing to the window.
---@param encoder hood.CommandEncoder
---@param target hood.Texture
---@param colour hood.Color
---@param hasDepth boolean?
---@return nil
function App:begin(encoder, target, colour, hasDepth)
	local width, height = self.swapchain.width, self.swapchain.height
	local depth = self.depth
	if hasDepth then
		if not depth or self.depthWidth ~= width or self.depthHeight ~= height then
			if depth then
				self.device.queue:waitIdle()
				depth:destroy()
			end
			depth = self.device:createTexture({
				extents = { dim = "2d", width = width, height = height }, format = DEPTH_FORMAT, usages = { "RENDER_ATTACHMENT" },
			})
			self.depth, self.depthWidth, self.depthHeight = depth, width, height
		end
	end
	encoder:beginRendering({
		colorAttachments = { { op = { type = "clear", color = colour }, texture = target:createView({}) } },
		depthStencilAttachment = hasDepth and depth and { op = { type = "clear", depth = 1 }, texture = depth:createView({}) } or nil,
	})
	encoder:setViewport(0, 0, width, height)
end

local common = {}

--- Opens a window and draws in it until it is closed. `setup` makes what is needed and returns the
--- function which records a frame.
---@param title string
---@param setup fun(app: common.App): fun(encoder: hood.CommandEncoder, target: hood.Texture, seconds: number, passed: number)
---@return nil
function common.run(title, setup)
	local loop = winit.EventLoop.new()
	local window = winit.Window.new(loop, 960, 600)
	loop:register(window)
	local app = openAny(window)
	window:setTitle(title .. " - " .. app.backend)
	local frame = setup(app)
	local start = clock()
	local last = start

	loop:run(function(event, handler)
		if event.name == "windowClose" then
			handler:exit()
		elseif event.name == "mouseMove" then
			app.pointer.x = event.x / window.width * 2 - 1
			app.pointer.y = 1 - event.y / window.height * 2
		elseif event.name == "redraw" then
			local target = app:target()
			if not target then return end
			local now = clock()
			local encoder = app.swapchain:createCommandEncoder()
			frame(encoder, target, now - start, math.min(now - last, 0.05))
			last = now
			app.device.queue:submit(encoder:finish())
			app.device.queue:present(app.swapchain)
		elseif event.name == "aboutToWait" then
			handler:requestRedraw(window)
		end
	end)
end

return common
