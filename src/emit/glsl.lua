--- GLSL 450 for Vulkan and GLSL 430 for OpenGL. OpenGL has no samplers of their own, so a texture
--- and the sampler it is read with become one there.

local formats = require("lusl.formats")
local names = require("lusl.emit.names")
local text = require("lusl.emit.text")
local types = require("lusl.types")

---@class lusl.Glsl: lusl.Dialect
---@field isVulkan boolean
---@field structNames table<lusl.ir.Type, string>
---@field isSamplerless boolean whether it reads a texture without a sampler, which is an extension
---@field shift table<integer, integer> what a group adds to its bindings, OpenGL having no groups
local Glsl = { builtin = "glsl", loop = "while (true) {", finish = "return;" }
Glsl.__index = Glsl

---@type table<string, string>
local BUILTINS = {
	position = "gl_Position", vertexIndex = "gl_VertexIndex", instanceIndex = "gl_InstanceIndex", fragCoord = "gl_FragCoord",
	frontFacing = "gl_FrontFacing", fragDepth = "gl_FragDepth", globalId = "gl_GlobalInvocationID",
	localId = "gl_LocalInvocationID", localIndex = "gl_LocalInvocationIndex", groupId = "gl_WorkGroupID",
}
---@type table<string, string>
local OPENGL = { vertexIndex = "gl_VertexID", instanceIndex = "gl_InstanceID" }

---@param held lusl.ir.Type
---@return string
function Glsl:typeName(held)
	if held.element and held.kind == "array" then return string.format("%s[%s]", self:typeName(held.element), held.count or "") end
	return self.resultNames[held] or self.structNames[held] or held.name
end

---@param held lusl.ir.Type
---@param value number|boolean
---@return string
function Glsl:constant(held, value)
	if type(value) == "boolean" then return tostring(value) end
	if held.scalar == "float" then return text.float(value) end
	return string.format("%d%s", value, held.scalar == "uint" and "u" or "")
end

---@param writer lusl.Writer
---@param root lusl.ir.Root
---@return string
function Glsl:root(writer, root)
	local builtin = root.builtin
	if builtin then return not self.isVulkan and OPENGL[builtin] or BUILTINS[builtin] or builtin end
	return writer:nameOf(root)
end

---@return string
function Glsl:element() return "" end

---@param name string
---@param held lusl.ir.Type
---@param value string?
---@return string
function Glsl:variable(name, held, value)
	return self:parameter(name, held) .. (value and " = " .. value or "") .. ";"
end

---@param name string
---@param held lusl.ir.Type
---@param value string
---@return string
function Glsl:let(name, held, value) return self:variable(name, held, value) end

---@param condition string
---@param yes string
---@param no string
---@return string
function Glsl:select(condition, yes, no) return string.format("(%s ? %s : %s)", condition, yes, no) end

---@param left string
---@param right string
---@return string
function Glsl:modulo(left, right) return string.format("mod(%s, %s)", left, right) end

---@param place string
---@return string
function Glsl:length(place) return place .. ".length()" end

---@param writer lusl.Writer
---@param texture lusl.Binding
---@param sampler lusl.Binding?
---@return string
function Glsl:sampled(writer, texture, sampler)
	local name = writer:nameOf(texture)
	if not self.isVulkan then return name end
	if not sampler then
		self.isSamplerless = texture.kind == "texture" or self.isSamplerless
		return name
	end
	return string.format("sampler%s(%s, %s)", texture.type.isArrayed and "2DArray" or "2D", name, writer:nameOf(sampler))
end

---@param writer lusl.Writer
---@param node lusl.ir.Node
---@param args string[]
---@return string
function Glsl:texture(writer, node, args)
	local texture = node.texture or error("lusl: a texture operation without a texture")
	local sampled = self:sampled(writer, texture, node.sampler)
	if node.name == "size" then
		if texture.kind == "storageTexture" then return "imageSize(" .. sampled .. ")" end
		return string.format("textureSize(%s, 0)%s", sampled, texture.type.isArrayed and ".xy" or "")
	end
	local level = args[#args]
	if node.name == "fetch" then
		local at = texture.type.isArrayed and string.format("ivec3(%s, %s)", args[1], args[2]) or args[1]
		return string.format("texelFetch(%s, %s, %s)", sampled, at, level)
	end
	local at = texture.type.isArrayed and string.format("vec3(%s, %s)", args[1], args[2]) or args[1]
	if node.name == "sample" then return string.format("texture(%s, %s)", sampled, at) end
	return string.format("textureLod(%s, %s, %s)", sampled, at, level)
end

---@param writer lusl.Writer
---@param texture lusl.Binding
---@param at string
---@param value string
---@return string
function Glsl:write(writer, texture, at, value)
	return string.format("imageStore(%s, %s, %s);", writer:nameOf(texture), at, value)
end

---@param name string
---@param held lusl.ir.Type
---@return string
function Glsl:parameter(name, held)
	if held.element and held.kind == "array" then
		return string.format("%s %s[%s]", self:typeName(held.element), name, held.count or "")
	end
	return self:typeName(held) .. " " .. name
end

---@param name string
---@param parameters string[]
---@param result lusl.ir.Type?
---@return string
function Glsl:signature(name, parameters, result)
	return string.format("%s %s(%s)", result and self:typeName(result) or "void", name, table.concat(parameters, ", "))
end

---@param binding lusl.Binding
---@param more string?
---@return string
function Glsl:layout(binding, more)
	local at = self.isVulkan and string.format("set = %d, binding = %d", binding.group, binding.binding)
		or "binding = " .. binding.binding + (self.shift[binding.group] or 0)
	return string.format("layout(%s%s) ", at, more and ", " .. more or "")
end

---@param writer lusl.Writer
---@param binding lusl.Binding
---@return nil
function Glsl:binding(writer, binding)
	local name = writer:nameOf(binding.root or binding)
	if binding.root then
		local isUniform = binding.kind == "uniform"
		local head = string.format("%s%s %s", self:layout(binding, isUniform and "std140" or "std430"),
			isUniform and "uniform" or binding.isWritable and "buffer" or "readonly buffer", writer.names:take(name .. "Buffer"))
		-- Only the block itself can end in an array without a length.
		if binding.type.fields and types.isOpen(binding.type) then
			local fields = {}
			for index, field in ipairs(binding.type.fields or {}) do
				fields[index] = self:parameter(names.escape(field.name), field.type) .. ";"
			end
			writer:line(string.format("%s { %s } %s;", head, table.concat(fields, " "), name))
		else
			writer:line(string.format("%s { %s; };", head, self:parameter(name, binding.type)))
		end
	elseif binding.kind == "storageTexture" then
		writer:line(string.format("%suniform writeonly image2D %s;", self:layout(binding, formats.of(binding.type.format).glsl), name))
	elseif self.isVulkan then
		writer:line(string.format("%suniform %s %s;", self:layout(binding), binding.type.name, name))
	elseif binding.kind == "texture" then
		local kind = binding.type.isArrayed and "sampler2DArray" or "sampler2D"
		writer:line(string.format("%suniform %s %s;", self:layout(binding), kind, name))
	end
end

---@param writer lusl.Writer
---@param root lusl.ir.Root
---@param direction "in"|"out"
---@return nil
local function interface(writer, root, direction)
	if root.builtin then return end
	writer:line(string.format("layout(location = %d) %s%s %s %s;", root.location or 0, root.isFlat and "flat " or "", direction,
		root.type.name, writer:nameOf(root)))
end

---@param dialect lusl.Glsl
---@param module lusl.ir.Module
---@return string
local function write(dialect, module)
	local writer = text.new(dialect, module)
	writer:line(dialect.isVulkan and "#version 450" or "#version 430 core")
	if module.stage == "vertex" then writer:line("out gl_PerVertex { vec4 gl_Position; };") end
	if module.stage == "compute" then
		local size = module.workgroupSize
		writer:line(string.format("layout(local_size_x = %d, local_size_y = %d, local_size_z = %d) in;", size[1], size[2], size[3]))
	end
	for _, held in ipairs(text.structs(module)) do
		if not dialect.structNames[held.type] and not types.isOpen(held.type) then
			local name = writer.names:take(held.type.name)
			dialect.structNames[held.type] = name
			writer:line("struct " .. name .. " {")
			for _, field in ipairs(held.type.fields or {}) do
				writer:line("\t" .. dialect:parameter(names.escape(field.name), field.type) .. ";")
			end
			writer:line("};")
		end
	end
	for _, root in ipairs(module.inputs) do interface(writer, root, "in") end
	for _, root in ipairs(module.outputs) do interface(writer, root, "out") end
	for _, binding in ipairs(module.bindings) do dialect:binding(writer, binding) end
	for _, root in ipairs(module.constants) do
		local value = root.value and writer:expression(root.value, 0)
		writer:line("const " .. dialect:variable(writer:nameOf(root), root.type, value or nil))
	end
	for _, func in ipairs(module.functions) do writer:helper(func) end
	writer.func = module.main
	writer:line("")
	writer:line("void main() {")
	writer:block(module.main.body)
	writer:line("}")
	if dialect.isSamplerless then
		table.insert(writer.lines, 2, "#extension GL_EXT_samplerless_texture_functions : require")
	end
	return table.concat(writer.lines, "\n") .. "\n"
end

local glsl = {}

---@param module lusl.ir.Module
---@return string
function glsl.vulkan(module)
	---@type lusl.Glsl
	local dialect = setmetatable({ isVulkan = true, resultNames = {}, structNames = {}, isSamplerless = false, shift = {} }, Glsl)
	return write(dialect, module)
end

---@param module lusl.ir.Module
---@param shift table<integer, integer>
---@return string
function glsl.opengl(module, shift)
	---@type lusl.Glsl
	local dialect = setmetatable({ isVulkan = false, resultNames = {}, structNames = {}, isSamplerless = false, shift = shift }, Glsl)
	return write(dialect, module)
end

return glsl
