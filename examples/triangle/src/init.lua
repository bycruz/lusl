local ffi = require("ffi")
local common = require("common")
local shader = require("triangle.shader")

common.run("Triangle", function(app)
	local frame = shader.Frame()
	local uniforms = app:buffer("UNIFORM", frame)
	local layout = app:layout(shader.program)
	local group = app:group(shader.program, layout, { frame = uniforms })
	local pipeline = app:pipeline(shader.program, layout)

	return function(encoder, target, seconds)
		frame.seconds = seconds
		frame.aspect = app.swapchain.width / app.swapchain.height
		encoder:writeBuffer(uniforms, ffi.sizeof(frame), frame)

		app:begin(encoder, target, { r = 0.05, g = 0.05, b = 0.08, a = 1 })
		encoder:setPipeline(pipeline)
		encoder:setBindGroup(0, group)
		encoder:draw(3, 1)
		encoder:endRendering()
	end
end)
