--- A grid of lit spheres. The pointer turns the camera around them.

local ffi = require("ffi")
local common = require("common")
local hood = require("hood")
local shader = require("pbr.shader")

local AROUND, ALONG = 64, 32
local PICTURE = 256

--- A sphere: a normal and a place in the picture for each corner, and its triangles.
---@return ffi.array<ffi.float> corners
---@return ffi.array<ffi.uint32_t> indices
---@return integer count
local function sphere()
	local corners = ffi.new("float[?]", (AROUND + 1) * (ALONG + 1) * 5)
	local count = AROUND * ALONG * 6
	local indices = ffi.new("uint32_t[?]", count)
	local at, last = 0, 0
	for row = 0, ALONG do
		for column = 0, AROUND do
			local around, down = column / AROUND * math.pi * 2, row / ALONG * math.pi
			corners[at], corners[at + 1] = math.sin(down) * math.cos(around), math.cos(down)
			corners[at + 2] = math.sin(down) * math.sin(around)
			corners[at + 3], corners[at + 4] = column / AROUND * 2, row / ALONG
			at = at + 5
			if row < ALONG and column < AROUND then
				local first = row * (AROUND + 1) + column
				local below = first + AROUND + 1
				for index, corner in ipairs({ first, below, first + 1, first + 1, below, below + 1 }) do
					indices[last + index - 1] = corner
				end
				last = last + 6
			end
		end
	end
	return corners, indices, count
end

--- Panels with dark lines between them.
---@return ffi.array<ffi.uint8_t>
local function picture()
	local pixels = ffi.new("uint8_t[?]", PICTURE * PICTURE * 4)
	for y = 0, PICTURE - 1 do
		for x = 0, PICTURE - 1 do
			local isLine = x % 64 < 2 or y % 32 < 2
			local shade = isLine and 0.3 or 0.92 + math.random() * 0.08
			local at = (y * PICTURE + x) * 4
			pixels[at], pixels[at + 1], pixels[at + 2], pixels[at + 3] = 215 * shade, 95 * shade, 35 * shade, 255
		end
	end
	return pixels
end

--- Where a point is on the screen, for a camera at `eye` which looks at the origin. Column by column.
---@param matrix ffi.array<ffi.float>
---@param x number
---@param y number
---@param z number
---@param aspect number
---@return nil
local function look(matrix, x, y, z, aspect)
	local length = math.sqrt(x * x + y * y + z * z)
	local bx, by, bz = x / length, y / length, z / length -- backwards
	local flat = math.sqrt(bx * bx + bz * bz)
	local rx, rz = bz / flat, -bx / flat -- to the right
	local ux, uy, uz = by * rz, bz * rx - bx * rz, -by * rx -- up
	local near, far, zoom = 0.1, 50, 1 / math.tan(math.rad(20))
	local depth = far / (near - far)
	local rows = {
		{ rx * zoom / aspect, 0, rz * zoom / aspect, 0 },
		{ ux * zoom, uy * zoom, uz * zoom, 0 },
		{ bx * depth, by * depth, bz * depth, -length * depth + near * depth },
		{ -bx, -by, -bz, length },
	}
	for row = 1, 4 do
		for column = 1, 4 do matrix[(column - 1) * 4 + row - 1] = rows[row][column] end
	end
end

common.run("PBR", function(app)
	local device = app.device
	local corners, indices, count = sphere()
	local vertexBuffer, indexBuffer = app:buffer("VERTEX", corners), app:buffer("INDEX", indices)

	local albedo = device:createTexture({
		extents = { dim = "2d", width = PICTURE, height = PICTURE }, format = "rgba8unorm", usages = { "TEXTURE_BINDING", "COPY_DST" },
	})
	device.queue:writeTexture(albedo, { width = PICTURE, height = PICTURE, bytesPerRow = PICTURE * 4 }, picture())
	local sampler = device:createSampler({
		addressModeU = "repeat", addressModeV = "repeat", addressModeW = "repeat",
		magFilter = "linear", minFilter = "linear", mipmapFilter = "nearest",
	})

	local camera = shader.Camera()
	camera.isLinear = app.isLinear and 1 or 0
	local uniforms = app:buffer("UNIFORM", camera)
	local layout = app:layout(shader.program)
	local group = app:group(shader.program, layout, { camera = uniforms, albedoMap = albedo:createView({}), smooth = sampler })
	local pipeline = app:pipeline(shader.program, layout, {
		hasDepth = true,
		buffers = {
			hood.VertexLayout.new()
				:withAttribute({ type = "f32", size = 3, offset = 0 })
				:withAttribute({ type = "f32", size = 2, offset = 12 }),
		},
	})

	return function(encoder, target, seconds)
		local turn, height = math.sin(seconds * 0.3) * 0.3 + app.pointer.x * 0.8, app.pointer.y * 3
		local x, z = math.sin(turn) * 9, math.cos(turn) * 9
		look(camera.viewProj, x, height, z, app.swapchain.width / app.swapchain.height)
		camera.eye[0], camera.eye[1], camera.eye[2] = x, height, z
		for index = 0, shader.LIGHTS - 1 do
			local light, angle = camera.lights[index], seconds * 0.7 + index * 2.1
			light.at[0], light.at[1], light.at[2] = math.cos(angle) * 5, math.sin(angle * 1.3) * 3, 4
			light.colour[0], light.colour[1], light.colour[2] = 45 + index * 15, 50, 75 - index * 20
		end
		encoder:writeBuffer(uniforms, ffi.sizeof(camera), camera)

		app:begin(encoder, target, { r = 0.03, g = 0.03, b = 0.04, a = 1 }, true)
		encoder:setPipeline(pipeline)
		encoder:setBindGroup(0, group)
		encoder:setVertexBuffer(0, vertexBuffer)
		encoder:setIndexBuffer(indexBuffer, "u32")
		encoder:drawIndexed(count, shader.SPHERES)
		encoder:endRendering()
	end
end)
