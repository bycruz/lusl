--- 60000 particles which follow the pointer, moved by a compute shader.

local ffi = require("ffi")
local common = require("common")
local shaders = require("particles.shaders")

common.run("Particles", function(app)
	local start = ffi.new("float[?]", shaders.COUNT * shaders.PARTICLE_SIZE / 4)
	for index = 0, shaders.COUNT - 1 do
		start[index * 4], start[index * 4 + 1] = math.random() * 3 - 1.5, math.random() * 2 - 1
	end
	local particles = app:buffer("STORAGE", start)

	local step, view = shaders.Step(), shaders.View()
	local stepBuffer, viewBuffer = app:buffer("UNIFORM", step), app:buffer("UNIFORM", view)

	local moveLayout = app:layout(shaders.move)
	local moveGroup = app:group(shaders.move, moveLayout, { step = stepBuffer, particles = particles })
	local move = app.device:createComputePipeline({ layout = moveLayout, module = app:module(shaders.move, "compute") })

	local drawLayout = app:layout(shaders.draw)
	local drawGroup = app:group(shaders.draw, drawLayout, { view = viewBuffer, particles = particles })
	local draw = app:pipeline(shaders.draw, drawLayout, { isBlended = true })

	return function(encoder, target, seconds, passed)
		local width, height = app.swapchain.width, app.swapchain.height
		step.pointer[0], step.pointer[1] = app.pointer.x * width / height, app.pointer.y
		step.passed, step.seconds = passed, seconds
		view.size[0], view.size[1] = width, height
		encoder:writeBuffer(stepBuffer, ffi.sizeof(step), step)
		encoder:writeBuffer(viewBuffer, ffi.sizeof(view), view)

		encoder:setComputePipeline(move)
		encoder:setBindGroup(0, moveGroup)
		encoder:beginComputePass({})
		encoder:dispatchWorkgroups(math.ceil(shaders.COUNT / shaders.GROUP), 1, 1)
		encoder:endComputePass()

		app:begin(encoder, target, { r = 0.01, g = 0.01, b = 0.03, a = 1 })
		encoder:setPipeline(draw)
		encoder:setBindGroup(0, drawGroup)
		encoder:draw(6, shaders.COUNT)
		encoder:endRendering()
	end
end)
