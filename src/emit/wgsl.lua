--- WGSL. Inputs and outputs are parameters and results there; they are kept in private variables so
--- that helper functions reach them as in GLSL.

local layout = require("lusl.layout")
local names = require("lusl.emit.names")
local text = require("lusl.emit.text")

---@class lusl.Wgsl: lusl.Dialect
---@field structNames table<lusl.LayoutRule, table<lusl.ir.Type, string>>
local Wgsl = { builtin = "wgsl", loop = "loop {" }
Wgsl.__index = Wgsl

---@type table<lusl.ir.ScalarName, string>
local SCALARS = { float = "f32", int = "i32", uint = "u32", bool = "bool" }
---@type table<lusl.ir.ScalarName, string>
local SUFFIX = { float = "f", int = "i", uint = "u", bool = "<bool>" }

--- The name of a built-in value, its type in WGSL, and what turns it into the type it has here.
---@class lusl.WgslBuiltin
---@field name string
---@field type string
---@field convert string?

---@type table<string, lusl.WgslBuiltin>
local BUILTINS = {
	position = { name = "position", type = "vec4f" }, vertexIndex = { name = "vertex_index", type = "u32", convert = "i32" },
	instanceIndex = { name = "instance_index", type = "u32", convert = "i32" }, fragCoord = { name = "position", type = "vec4f" },
	frontFacing = { name = "front_facing", type = "bool" }, fragDepth = { name = "frag_depth", type = "f32" },
	globalId = { name = "global_invocation_id", type = "vec3u" }, localId = { name = "local_invocation_id", type = "vec3u" },
	localIndex = { name = "local_invocation_index", type = "u32" }, groupId = { name = "workgroup_id", type = "vec3u" },
}

---@param held lusl.ir.Type
---@return string
function Wgsl:typeName(held)
	if held.kind == "scalar" then return SCALARS[held.scalar] or "f32" end
	if held.kind == "vector" then return "vec" .. held.size .. SUFFIX[held.scalar] end
	if held.kind == "matrix" then return string.format("mat%dx%df", held.size, held.size) end
	if held.element then
		return string.format("array<%s%s>", self:typeName(held.element), held.count and ", " .. held.count or "")
	end
	return self.resultNames[held] or held.name
end

--- Elements of an array in a uniform buffer are 16 bytes apart, which WGSL only does for structs.
---@param held lusl.ir.Type
---@param rule lusl.LayoutRule
---@return boolean
local function isWide(held, rule)
	local element = held.kind == "array" and held.element
	return rule == "std140" and element ~= nil and element ~= false and (element.kind == "scalar" or element.kind == "vector")
		and element.size < 3
end

--- The type of something in a buffer.
---@param held lusl.ir.Type
---@param rule lusl.LayoutRule
---@return string
function Wgsl:storedName(held, rule)
	if held.fields then return self.structNames[rule][held] or held.name end
	if held.element and held.kind == "array" then
		local element = self:storedName(held.element, rule)
		if isWide(held, rule) then element = "Wide_" .. element end
		return string.format("array<%s%s>", element, held.count and ", " .. held.count or "")
	end
	return self:typeName(held)
end

---@param held lusl.ir.Type
---@param value number|boolean
---@return string
function Wgsl:constant(held, value)
	if type(value) == "boolean" then return tostring(value) end
	if held.scalar == "float" then return text.float(value) end
	return string.format("%d%s", value, held.scalar == "uint" and "u" or "")
end

---@param writer lusl.Writer
---@param root lusl.ir.Root
---@return string
function Wgsl:root(writer, root)
	if root.kind ~= "input" and root.kind ~= "output" then return writer:nameOf(root) end
	local name = root.kind .. "." .. names.escape(root.name)
	local builtin = BUILTINS[root.builtin or ""]
	local convert = builtin and builtin.convert
	return convert and convert .. "(" .. name .. ")" or name
end

---@param place lusl.ir.Place
---@param depth integer
---@return string
function Wgsl:element(place, depth)
	local held = place.root.type
	for index, step in ipairs(place.path) do
		if index < depth then held = step.field and step.field.type or held.element or held end
	end
	return place.root.kind == "uniform" and isWide(held, "std140") and ".value" or ""
end

---@param name string
---@param held lusl.ir.Type
---@param value string?
---@return string
function Wgsl:variable(name, held, value)
	return string.format("var %s: %s%s;", name, self:typeName(held), value and " = " .. value or "")
end

---@param name string
---@param _ lusl.ir.Type
---@param value string
---@return string
function Wgsl:let(name, _, value) return string.format("let %s = %s;", name, value) end

---@param condition string
---@param yes string
---@param no string
---@return string
function Wgsl:select(condition, yes, no) return string.format("select(%s, %s, %s)", no, yes, condition) end

---@param left string
---@param right string
---@return string
function Wgsl:modulo(left, right) return string.format("(%s - %s * floor(%s / %s))", left, right, left, right) end

---@param place string
---@return string
function Wgsl:length(place) return "i32(arrayLength(&" .. place .. "))" end

---@param writer lusl.Writer
---@param node lusl.ir.Node
---@param args string[]
---@return string
function Wgsl:texture(writer, node, args)
	local texture = node.texture or error("lusl: a texture operation without a texture")
	local name = writer:nameOf(texture)
	if node.name == "size" then return "vec2i(textureDimensions(" .. name .. "))" end
	if node.name == "fetch" then return string.format("textureLoad(%s, %s)", name, table.concat(args, ", ")) end
	if texture.type.isArrayed then args[2] = "i32(round(" .. (args[2] or "0.0") .. "))" end
	local sampler = node.sampler and writer:nameOf(node.sampler) or ""
	return string.format("%s(%s, %s, %s)", node.name == "sample" and "textureSample" or "textureSampleLevel", name, sampler,
		table.concat(args, ", "))
end

---@param writer lusl.Writer
---@param texture lusl.Binding
---@param at string
---@param value string
---@return string
function Wgsl:write(writer, texture, at, value)
	return string.format("textureStore(%s, %s, %s);", writer:nameOf(texture), at, value)
end

---@param name string
---@param held lusl.ir.Type
---@return string
function Wgsl:parameter(name, held) return name .. ": " .. self:typeName(held) end

---@param name string
---@param parameters string[]
---@param result lusl.ir.Type?
---@return string
function Wgsl:signature(name, parameters, result)
	return string.format("fn %s(%s)%s", name, table.concat(parameters, ", "), result and " -> " .. self:typeName(result) or "")
end

---@param writer lusl.Writer
---@param held lusl.ir.Type
---@param rule lusl.LayoutRule
---@return nil
function Wgsl:struct(writer, held, rule)
	local whole = layout.of(held, rule)
	for _, field in ipairs(whole.fields) do
		local element = field.type.element
		if element and isWide(field.type, rule) then self:wide(writer, element) end
	end
	local name = writer.names:take(held.name)
	self.structNames[rule][held] = name
	writer:line("struct " .. name .. " {")
	for index, field in ipairs(whole.fields) do
		local after = whole.fields[index + 1]
		local room = (after and after.offset or whole.size) - field.offset
		local isOpen = field.type.kind == "array" and not field.type.count
		writer:line(string.format("\t%s%s: %s,", room > field.size and not isOpen and "@size(" .. room .. ") " or "",
			names.escape(field.name), self:storedName(field.type, rule)))
	end
	writer:line("}")
end

---@param writer lusl.Writer
---@param element lusl.ir.Type
---@return nil
function Wgsl:wide(writer, element)
	local name = "Wide_" .. self:typeName(element)
	if writer.names.used[name] then return end
	writer.names.used[name] = true
	writer:line(string.format("struct %s { @size(16) value: %s }", name, self:typeName(element)))
end

---@param writer lusl.Writer
---@param binding lusl.Binding
---@return nil
function Wgsl:binding(writer, binding)
	local head = string.format("@group(%d) @binding(%d) var", binding.group, binding.binding)
	local name = writer:nameOf(binding.root or binding)
	if binding.kind == "uniform" then
		local element = binding.type.element
		if element and isWide(binding.type, "std140") then self:wide(writer, element) end
		writer:line(string.format("%s<uniform> %s: %s;", head, name, self:storedName(binding.type, "std140")))
	elseif binding.kind == "storage" then
		writer:line(string.format("%s<storage, %s> %s: %s;", head, binding.isWritable and "read_write" or "read", name,
			self:storedName(binding.type, "std430")))
	elseif binding.kind == "storageTexture" then
		writer:line(string.format("%s %s: texture_storage_2d<%s, write>;", head, name, binding.type.format))
	elseif binding.kind == "texture" then
		writer:line(string.format("%s %s: texture_2d%s<f32>;", head, name, binding.type.isArrayed and "_array" or ""))
	else
		writer:line(string.format("%s %s: sampler;", head, name))
	end
end

---@param writer lusl.Writer
---@param name "Input"|"Output"
---@param roots lusl.ir.Root[]
---@return nil
function Wgsl:interface(writer, name, roots)
	if #roots == 0 then return end
	writer:line("struct " .. name .. " {")
	for _, root in ipairs(roots) do
		local builtin = BUILTINS[root.builtin or ""]
		local at = builtin and "@builtin(" .. builtin.name .. ")" or "@location(" .. (root.location or 0) .. ")"
		writer:line(string.format("\t%s%s %s: %s,", at, root.isFlat and " @interpolate(flat)" or "", names.escape(root.name),
			builtin and builtin.type or self:typeName(root.type)))
	end
	writer:line("}")
	writer:line(string.format("var<private> %s: %s;", name:lower(), name))
end

---@param module lusl.ir.Module
---@return boolean
local function hasSampling(module)
	if module.stage ~= "fragment" then return false end
	for _, binding in ipairs(module.bindings) do
		if binding.kind == "sampler" then return true end
	end
	return false
end

local wgsl = {}

---@param module lusl.ir.Module
---@return string
function wgsl.write(module)
	local hasInput, hasOutput = #module.inputs > 0, #module.outputs > 0
	---@type lusl.Wgsl
	local dialect = setmetatable({
		resultNames = {}, structNames = { std140 = {}, std430 = {} }, finish = hasOutput and "return output;" or "return;",
	}, Wgsl)
	local writer = text.new(dialect, module)
	-- Sampling under a condition is allowed in GLSL and SPIR-V, and an error in WGSL without this.
	if hasSampling(module) then writer:line("diagnostic(off, derivative_uniformity);") end
	for _, held in ipairs(text.structs(module)) do dialect:struct(writer, held.type, held.rule) end
	dialect:interface(writer, "Input", module.inputs)
	dialect:interface(writer, "Output", module.outputs)
	for _, binding in ipairs(module.bindings) do dialect:binding(writer, binding) end
	for _, root in ipairs(module.constants) do
		local value = root.value and writer:expression(root.value, 0)
		writer:line(string.format("const %s = %s;", writer:nameOf(root), value or ""))
	end
	for _, func in ipairs(module.functions) do writer:helper(func) end

	local size = module.workgroupSize
	writer.func = module.main
	writer:line("")
	writer:line(module.stage == "compute" and string.format("@compute @workgroup_size(%d, %d, %d)", size[1], size[2], size[3])
		or "@" .. module.stage)
	writer:line(string.format("fn main(%s)%s {", hasInput and "stage: Input" or "", hasOutput and " -> Output" or ""))
	if hasInput then writer:line("\tinput = stage;") end
	writer:block(module.main.body)
	if hasOutput then writer:line("\treturn output;") end
	writer:line("}")
	return table.concat(writer.lines, "\n") .. "\n"
end

return wgsl
