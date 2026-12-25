--- SPIR-V 1.0, which every Vulkan driver takes, written without a compiler in between.

local assembler = require("lusl.emit.assembler")
local instructions = require("lusl.emit.instructions")

---@type table<string, integer>
local BUILTINS = {
	position = 0, fragCoord = 15, frontFacing = 17, fragDepth = 22, groupId = 26, localId = 27, globalId = 28,
	localIndex = 29, vertexIndex = 42, instanceIndex = 43,
}

---@param name string
---@return integer
local function builtinOf(name)
	return BUILTINS[name] or error("lusl: SPIR-V has nothing for " .. name)
end

--- Declares what the stage shares with the outside. Returns the ids of its inputs and outputs.
---@param writer lusl.SpirvWriter
---@return integer[]
local function globals(writer)
	local asm, module = writer.asm, writer.module
	---@type integer[]
	local interface = {}
	for _, list in ipairs({ module.inputs, module.outputs }) do
		for _, root in ipairs(list) do
			local made = asm:variable(instructions.CLASSES[root.kind], asm:type(root.type))
			writer.variables[root] = made
			interface[#interface + 1] = made
			if root.builtin then asm:decorate(made, 11, builtinOf(root.builtin)) else asm:decorate(made, 30, root.location or 0) end
			if root.isFlat then asm:decorate(made, 14) end
		end
	end
	for _, binding in ipairs(module.bindings) do
		local root = binding.root
		local made
		if root then
			made = asm:variable("Uniform", asm:block(binding.type, binding.kind == "uniform" and "std140" or "std430"))
			writer.variables[root] = made
			if binding.kind == "storage" and not binding.isWritable then asm:decorate(made, 24) end
		else
			made = asm:variable("UniformConstant", asm:type(binding.type))
			writer.variables[binding] = made
			if binding.kind == "storageTexture" then asm:decorate(made, 25) end
		end
		asm:decorate(made, 34, binding.group)
		asm:decorate(made, 33, binding.binding)
	end
	for _, root in ipairs(module.constants) do
		if root.value then writer.variables[root] = asm:variable("Private", asm:type(root.type), asm:constant(root.value)) end
	end
	return interface
end

---@param writer lusl.SpirvWriter
---@param main integer
---@param interface integer[]
---@return nil
local function entry(writer, main, interface)
	local asm, stage = writer.asm, writer.module.stage
	local modes = asm.sections.modes
	asm:putList(modes, 11, { writer.library, unpack(asm:text("GLSL.std.450")) })
	asm:put(modes, 14, 0, 1)
	---@type integer[]
	local words = { stage == "vertex" and 0 or stage == "fragment" and 4 or 5, main }
	for _, word in ipairs(asm:text("main")) do words[#words + 1] = word end
	for _, id in ipairs(interface) do words[#words + 1] = id end
	asm:putList(modes, 15, words)
	if stage == "fragment" then asm:put(modes, 16, main, 7) end
	for _, root in ipairs(writer.module.outputs) do
		if root.builtin == "fragDepth" then asm:put(modes, 16, main, 12) end
	end
	local size = writer.module.workgroupSize
	if stage == "compute" then asm:put(modes, 16, main, 17, size[1] or 1, size[2] or 1, size[3] or 1) end
end

local spirv = {}

---@param module lusl.ir.Module
---@return string
function spirv.write(module)
	local asm = assembler.new()
	local writer = instructions.new(asm, module)
	writer:needs(1)
	local interface = globals(writer)
	for _, func in ipairs(module.functions) do
		local id = asm:id()
		writer.functions[func] = id
		writer:func(func, id)
	end
	local main = asm:id()
	writer:func(module.main, main)
	entry(writer, main, interface)
	return asm:binary()
end

return spirv
