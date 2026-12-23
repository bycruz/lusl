--- A shader: its interface, and its stages compiled when somebody asks for them.

local glsl = require("lush.emit.glsl")
local ir = require("lush.ir")
local module = require("lush.module")
local spirv = require("lush.emit.spirv")
local types = require("lush.types")
local values = require("lush.values")
local wgsl = require("lush.emit.wgsl")

---@alias lush.Target "wgsl"|"glsl450"|"glsl430"|"spirv"

--- A type at a location, or a varying with its interpolation.
---@class lush.Slot
---@field type lush.ir.Type
---@field location integer?
---@field isFlat boolean

--- What a stage gets and gives, before it is checked.
---@class lush.ShaderSpec
---@field name string?
---@field bindings table<string, lush.Binding>?
---@field inputs table<string, lush.Slot|lush.ir.Type>?
---@field varyings table<string, lush.Slot|lush.ir.Type>?
---@field outputs table<string, lush.Slot|lush.ir.Type>?
---@field vertex function?
---@field fragment function?
---@field compute function?
---@field workgroupSize integer[]?

--- One binding as hood's `createBindGroupLayout` takes it.
---@class lush.BindingLayout
---@field name string
---@field group integer
---@field binding integer
---@field type "uniform-buffer"|"storage-buffer"|"texture"|"sampler"|"storageTexture"
---@field visibility ("VERTEX"|"FRAGMENT"|"COMPUTE")[]

---@class lush.Shader
---@field name string
---@field spec lush.ShaderSpec
---@field bindings lush.Binding[]
---@field modules table<lush.Stage, lush.ir.Module>
local Shader = {}
Shader.__index = Shader

---@type table<lush.Stage, { inputs: table<string, lush.ir.Type>, outputs: table<string, lush.ir.Type> }>
local BUILTINS = {
	vertex = { inputs = { vertexIndex = types.int, instanceIndex = types.int }, outputs = { position = types.vec4 } },
	fragment = { inputs = { fragCoord = types.vec4, frontFacing = types.bool }, outputs = { fragDepth = types.float } },
	compute = {
		inputs = { globalId = types.uvec3, localId = types.uvec3, groupId = types.uvec3, localIndex = types.uint },
		outputs = {},
	},
}
---@type table<lush.BindingKind, "uniform-buffer"|"storage-buffer"|"texture"|"sampler"|"storageTexture">
local LAYOUT_TYPES = {
	uniform = "uniform-buffer", storage = "storage-buffer", texture = "texture", sampler = "sampler",
	storageTexture = "storageTexture",
}
---@type lush.Stage[]
local STAGES = { "vertex", "fragment", "compute" }

---@generic T
---@param map table<string, T>?
---@return string[]
local function sortedNames(map)
	---@type string[]
	local list = {}
	for name in pairs(map or {}) do list[#list + 1] = name end
	table.sort(list)
	return list
end

---@param shader string
---@param slots table<string, lush.Slot|lush.ir.Type>?
---@param kind "input"|"output"
---@param isVarying boolean
---@return lush.ir.Root[]
local function roots(shader, slots, kind, isVarying)
	---@type lush.ir.Root[]
	local list = {}
	---@type table<integer, string>
	local taken = {}
	for index, name in ipairs(sortedNames(slots)) do
		local slot = (slots or {})[name]
		local held, location, isFlat
		if types.isType(slot) then
			held, isFlat = slot, false
		else
			---@cast slot lush.Slot
			held, location, isFlat = slot.type, slot.location, slot.isFlat
		end
		if isVarying then
			-- lush writes both sides of a varying, so it can number them itself.
			location, isFlat = index - 1, isFlat or held.scalar ~= "float"
		end
		if not location then
			error(string.format("lush: `%s` of `%s` needs a location: S.location(0, S.%s)", name, shader, held.name), 0)
		end
		if held.kind ~= "scalar" and held.kind ~= "vector" or held.scalar == "bool" then
			error(string.format("lush: `%s` of `%s` cannot be %s", name, shader, held.name), 0)
		end
		if taken[location] then
			error(string.format("lush: `%s` and `%s` of `%s` have the same location", taken[location], name, shader), 0)
		end
		taken[location] = name
		list[index] = { kind = kind, name = name, type = held, isWritable = kind == "output", location = location, isFlat = isFlat }
	end
	return list
end

---@param stage lush.Stage
---@param kind "input"|"output"
---@return lush.ir.Root[]
local function builtinRoots(stage, kind)
	local held = kind == "input" and BUILTINS[stage].inputs or BUILTINS[stage].outputs
	---@type lush.ir.Root[]
	local list = {}
	for index, name in ipairs(sortedNames(held)) do
		list[index] = { kind = kind, name = name, type = held[name], isWritable = kind == "output", builtin = name }
	end
	return list
end

---@param stage lush.Stage
---@return lush.ir.Root[] inputs
---@return lush.ir.Root[] outputs
function Shader:interface(stage)
	local spec = self.spec
	if stage == "vertex" then
		return roots(self.name, spec.inputs, "input", false), roots(self.name, spec.varyings, "output", true)
	elseif stage == "fragment" then
		return roots(self.name, spec.varyings, "input", true), roots(self.name, spec.outputs, "output", false)
	end
	return {}, {}
end

---@param stage lush.Stage
---@return lush.ir.Module
function Shader:compile(stage)
	local held = self.modules[stage]
	if held then return held end
	local main = self.spec[stage] or error(string.format("lush: `%s` has no %s shader", self.name, stage), 0)

	local inputs, outputs = self:interface(stage)
	local required = #outputs
	for _, root in ipairs(builtinRoots(stage, "input")) do inputs[#inputs + 1] = root end
	for _, root in ipairs(builtinRoots(stage, "output")) do outputs[#outputs + 1] = root end

	---@type table<string, lush.ir.Root|lush.Binding>
	local members = {}
	for _, list in ipairs({ inputs, outputs, self.bindings }) do
		for _, member in ipairs(list) do
			if members[member.name] then
				error(string.format("lush: `%s` has two things called `%s`", self.name, member.name), 0)
			end
			members[member.name] = member
		end
	end
	local io = values.io(members)
	local built = module.build(self.name, stage, main, io)

	for index, root in ipairs(outputs) do
		if not io.used[root] and (index <= required or root.name == "position") then
			error(string.format("lush: %s shader of `%s`: `%s` is never written", stage, self.name, root.name), 0)
		end
	end
	---@generic T
	---@param list T[]
	---@return T[]
	local function used(list)
		local kept = {}
		for _, member in ipairs(list) do
			if io.used[member] then kept[#kept + 1] = member end
		end
		return kept
	end
	held = {
		name = self.name, stage = stage, inputs = used(inputs), outputs = used(outputs), bindings = used(self.bindings),
		constants = built.constants, functions = built.functions, main = built.main,
		workgroupSize = self.spec.workgroupSize or { 1, 1, 1 },
	}
	self.modules[stage] = held
	return held
end

--- What each group adds to its binding numbers in OpenGL, which has one row of them.
---@return table<integer, integer>
function Shader:groupShifts()
	---@type table<integer, integer>
	local sizes, shifts = {}, {}
	local last = 0
	for _, binding in ipairs(self.bindings) do
		sizes[binding.group] = math.max(sizes[binding.group] or 0, binding.binding + 1)
		last = math.max(last, binding.group)
	end
	local shift = 0
	for group = 0, last do
		shifts[group] = shift
		shift = shift + (sizes[group] or 0)
	end
	return shifts
end

--- The source of a stage for a backend. SPIR-V is a string of bytes.
---@param stage lush.Stage
---@param target lush.Target
---@return string
function Shader:emit(stage, target)
	local compiled = self:compile(stage)
	if target == "wgsl" then return wgsl.write(compiled) end
	if target == "glsl450" then return glsl.vulkan(compiled) end
	if target == "glsl430" then
		self:samplerPairs()
		return glsl.opengl(compiled, self:groupShifts())
	end
	return spirv.write(compiled)
end

--- Every binding the stages use, and by which.
---@return lush.BindingLayout[]
function Shader:layout()
	---@type lush.BindingLayout[]
	local list = {}
	for _, binding in ipairs(self.bindings) do
		---@type ("VERTEX"|"FRAGMENT"|"COMPUTE")[]
		local visibility = {}
		for _, stage in ipairs(STAGES) do
			for _, used in ipairs(self.spec[stage] and self:compile(stage).bindings or {}) do
				if used == binding then visibility[#visibility + 1] = stage:upper() --[[@as "VERTEX"|"FRAGMENT"|"COMPUTE"]] end
			end
		end
		if #visibility > 0 then
			list[#list + 1] = {
				name = binding.name, group = binding.group, binding = binding.binding, type = LAYOUT_TYPES[binding.kind],
				visibility = visibility,
			}
		end
	end
	return list
end

---@param block lush.ir.Block
---@param pairs table<lush.Binding, lush.Binding>
---@param name string
---@return nil
local function findPairs(block, pairs, name)
	for _, item in ipairs(block) do
		if item.isNode then
			local texture, sampler = item.texture, item.sampler
			if item.uses > 0 and texture and sampler then
				if pairs[texture] and pairs[texture] ~= sampler then
					error(string.format("lush: `%s` reads `%s` with two samplers, which OpenGL cannot do", name, texture.name), 0)
				end
				pairs[texture] = sampler
			end
		else
			findPairs(item.body, pairs, name)
			findPairs(item.otherwise, pairs, name)
		end
	end
end

--- Which sampler each texture is read with. OpenGL has both in one, at the binding of the texture.
---@return table<string, string>
function Shader:samplerPairs()
	---@type table<lush.Binding, lush.Binding>
	local found = {}
	for _, stage in ipairs(STAGES) do
		if self.spec[stage] then
			local compiled = self:compile(stage)
			findPairs(compiled.main.body, found, self.name)
			for _, func in ipairs(compiled.functions) do findPairs(func.body, found, self.name) end
		end
	end
	---@type table<string, string>
	local named = {}
	for texture, sampler in pairs(found) do named[texture.name] = sampler.name end
	return named
end

local shader = {}

---@param spec lush.ShaderSpec
---@return lush.Shader
function shader.new(spec)
	local name = spec.name or "shader"
	---@type lush.Binding[]
	local bindings = {}
	---@type table<string, string>
	local taken = {}
	for index, key in ipairs(sortedNames(spec.bindings)) do
		local given = spec.bindings and spec.bindings[key] or error("lush: there is no binding " .. key)
		local at = given.group .. "." .. given.binding
		if taken[at] then
			error(string.format("lush: `%s` and `%s` of `%s` have the same binding", taken[at], key, name), 0)
		end
		taken[at] = key
		local binding = values.binding({
			name = key, group = given.group, binding = given.binding, kind = given.kind, type = given.type,
			isWritable = given.isWritable,
		})
		if given.kind == "uniform" or given.kind == "storage" then
			binding.root = {
				kind = given.kind, name = key, type = given.type, isWritable = given.isWritable, binding = binding,
			}
		end
		bindings[index] = binding
	end
	table.sort(bindings, function(left, right)
		if left.group ~= right.group then return left.group < right.group end
		return left.binding < right.binding
	end)
	return setmetatable({ name = name, spec = spec, bindings = bindings, modules = {} }, Shader)
end

return shader
