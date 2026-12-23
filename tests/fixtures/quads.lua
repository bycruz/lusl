--- A scene that takes every path of wonderland's shader, drawn with any build of it.

local ffi = require("ffi")
local core = require("hood-core")
local gpu = require("tests.fixtures.gpu")

local SIZE, TILE, LAYERS = 256, 16, 6

local quads = { SIZE = SIZE }

---@class tests.Quad
---@field x number the middle of its box, in clip space
---@field y number
---@field half number half of its box, in clip space
---@field picture integer
---@field own number
---@field radius number
---@field sharpness number
---@field blur number
---@field border number
---@field colour number[]
---@field clip number[]
---@field skew number

--- One quad for each combination, laid out in a grid.
---@return tests.Quad[]
local function scene()
	---@type tests.Quad[]
	local list = {}
	local clips = { { 0, 0, 0, 0 }, { -0.9, 0.9, 0.35, -0.8 } }
	for _, picture in ipairs({ 0, 1, 2 }) do
		for _, own in ipairs({ 0, 1, 2 }) do
			for _, blur in ipairs({ 0, 3 }) do
				for shape = 1, 4 do
					local index = #list
					local column, row = index % 9, math.floor(index / 9)
					list[index + 1] = {
						x = -0.88 + column * 0.22, y = 0.85 - row * 0.23, half = 0.09, picture = picture, own = own,
						radius = shape == 1 and 0 or shape * 2, sharpness = shape == 1 and 0 or 1 / shape,
						blur = blur, border = shape == 4 and 3 or 0, skew = shape == 2 and 0.02 or 0,
						colour = { 0.2 + 0.1 * column, 0.9 - 0.1 * row, 0.5, 0.4 + 0.15 * shape },
						clip = clips[shape == 3 and 2 or 1] or clips[1],
					}
				end
			end
		end
	end
	return list
end

---@param list tests.Quad[]
---@return ffi.array<ffi.float>
---@return integer stride how many floats a quad has
local function instances(list)
	local stride = 35
	local data = ffi.new("float[?]", #list * stride)
	for index, quad in ipairs(list) do
		local x, y, half, spread = quad.x, quad.y, quad.half, quad.blur * 2 / SIZE * 2
		local left, right, top, bottom = x - half - spread, x + half + spread, y + half + spread, y - half - spread
		local pixels = half * SIZE / 2
		local values = {
			left + quad.skew, top, right + quad.skew, top, right, bottom, left, bottom,
			x, y, pixels - quad.radius, pixels - quad.radius,
			0.1, 0.05, 0.9, 0.95,
			quad.radius, quad.sharpness, quad.blur,
			quad.colour[1], quad.colour[2], quad.colour[3], quad.colour[4],
			quad.picture, 0.5, quad.own / 255, quad.border / 255,
			quad.clip[1], quad.clip[2], quad.clip[3], quad.clip[4],
		}
		for at, value in ipairs(values) do data[(index - 1) * stride + at - 1] = value end
	end
	return data, stride
end

---@param device hood.Device
---@param data ffi.array<ffi.float>
---@param size integer
---@param usage "STORAGE"|"VERTEX"
---@return hood.Buffer
local function upload(device, data, size, usage)
	---@type hood.BufferUsage[]
	local usages = { "COPY_DST", usage }
	local buffer = device:createBuffer({ size = size, usages = usages })
	device.queue:writeBuffer(buffer, size, data, 0, size)
	return buffer
end

--- A texture whose every texel is different, so that a wrong coordinate or layer shows.
---@param device hood.Device
---@return hood.Texture
local function pictures(device)
	local texture = device:createTexture({
		extents = { dim = "2d", width = TILE, height = TILE, count = LAYERS },
		format = "rgba8unorm", usages = { "TEXTURE_BINDING", "COPY_DST" },
	})
	for layer = 0, LAYERS - 1 do
		local texels = ffi.new("uint8_t[?]", TILE * TILE * 4)
		for at = 0, TILE * TILE - 1 do
			texels[at * 4] = (at * 37 + layer * 91) % 256
			texels[at * 4 + 1] = (at * 11 + layer * 53) % 256
			texels[at * 4 + 2] = (at * 5 + layer * 17) % 256
			texels[at * 4 + 3] = 120 + (at * 13 + layer) % 136
		end
		device.queue:writeTexture(texture, { width = TILE, height = TILE, layer = layer, bytesPerRow = TILE * 4 }, texels)
	end
	return texture
end

---@return hood.VertexLayout, hood.VertexLayout
local function vertexLayouts()
	local corner = core.VertexLayout.new()
		:withAttribute({ type = "f32", size = 2, offset = 0 })
		:withAttribute({ type = "f32", size = 2, offset = 8 })
	local instance = core.VertexLayout.new({ stride = 35 * 4, stepMode = "instance" })
	local offset = 0
	for _, size in ipairs({ 4, 4, 4, 4, 3, 4, 1, 1, 1, 1, 4 }) do
		instance:withAttribute({ type = "f32", size = size, offset = offset })
		offset = offset + size * 4
	end
	return corner, instance
end

--- Draws the scene and returns its pixels, four bytes for each.
---@param vertex string SPIR-V
---@param fragment string SPIR-V
---@return string
function quads.draw(vertex, fragment)
	local device = gpu.device()
	local layout = device:createBindGroupLayout({
		{ type = "texture", binding = 0, visibility = { "FRAGMENT" } },
		{ type = "sampler", binding = 1, visibility = { "FRAGMENT" } },
		{ type = "storage-buffer", binding = 2, visibility = { "FRAGMENT" } },
	})
	local corner, instance = vertexLayouts()
	local pipeline = device:createPipeline({
		layout = layout,
		vertex = { module = { type = "spirv", source = vertex }, buffers = { corner, instance } },
		fragment = {
			module = { type = "spirv", source = fragment },
			targets = { { format = "rgba8unorm", blend = "alpha-blending", writeMask = core.ColorWrites.All } },
		},
	})

	local list = scene()
	local data, stride = instances(list)
	local half = SIZE / 2
	local corners = ffi.new("float[24]", {
		0, 0, half, half, 1, 0, half, half, 1, 1, half, half, 0, 0, half, half, 1, 1, half, half, 0, 1, half, half,
	})
	-- Per picture: its first layer, how many it spans, the last one, and whether it is coverage.
	local bands = ffi.new("float[12]", { 0, 1, 0, 0, 1, 3, 3, 0, 4, 2, 5, 1 })
	local sampler = device:createSampler({
		magFilter = "linear", minFilter = "linear", mipmapFilter = "nearest", addressModeU = "clamp-to-edge",
		addressModeV = "clamp-to-edge", addressModeW = "clamp-to-edge",
	})
	local group = device:createBindGroup({
		layout = layout,
		entries = {
			{ type = "texture", binding = 0, visibility = { "FRAGMENT" }, texture = pictures(device):createView({}) },
			{ type = "sampler", binding = 1, visibility = { "FRAGMENT" }, sampler = sampler },
			{ type = "storage-buffer", binding = 2, visibility = { "FRAGMENT" }, buffer = upload(device, bands, 48, "STORAGE") },
		},
	})
	local target = device:createTexture({
		extents = { dim = "2d", width = SIZE, height = SIZE }, format = "rgba8unorm",
		usages = { "RENDER_ATTACHMENT", "COPY_SRC" },
	})
	local result = device:createBuffer({ size = SIZE * SIZE * 4, usages = { "MAP_READ" } })

	local encoder = device:createCommandEncoder()
	encoder:beginRendering({
		colorAttachments = { {
			op = { type = "clear", color = { r = 0.1, g = 0.2, b = 0.3, a = 1 } }, texture = target:createView({}),
		} },
	})
	encoder:setPipeline(pipeline)
	encoder:setViewport(0, 0, SIZE, SIZE)
	encoder:setBindGroup(0, group)
	encoder:setVertexBuffer(0, upload(device, corners, 96, "VERTEX"))
	encoder:setVertexBuffer(1, upload(device, data, #list * stride * 4, "VERTEX"))
	encoder:draw(6, #list)
	encoder:endRendering()
	encoder:copyTextureToBuffer({ texture = target }, { buffer = result, bytesPerRow = SIZE * 4 }, { width = SIZE, height = SIZE })
	device.queue:submit(encoder:finish())
	device.queue:waitIdle()
	result:mapAsync()
	local pixels = ffi.string(ffi.cast("uint8_t *", result:getMappedRange()), SIZE * SIZE * 4)
	result:unmap()
	return pixels
end

return quads
