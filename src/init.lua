--- Shaders written in Lua. A stage is a Lua function; lush reads its bytecode, so `if`, `for`, local
--- variables and helper functions are the ones of Lua, and lye checks them.

local ffi = require("ffi")
local builtins = require("lush.builtins")
local fault = require("lush.fault")
local formats = require("lush.formats")
local layout = require("lush.layout")
local shader = require("lush.shader")
local types = require("lush.types")

--- A type of the shader: what a value of it is in a shader, and what it is in memory. Both fields
--- are only there for the checker.
---@class lush.Type<T, Stored>
---@field __value T
---@field __stored Stored

---@alias lush.AnyType { __value: unknown }

---@class lush.texture2D
---@field private kind "texture2D"
---@class lush.texture2DArray
---@field private kind "texture2DArray"
---@class lush.storageTexture2D
---@field private kind "storageTexture2D"
---@class lush.sampler
---@field private kind "sampler"

---@alias lush.Values<Fields> { [Name in keyof Fields]: Fields[Name]["__value"] }

--- Besides what a shader declares, each stage has these. `position` is in clip space.
--- lye only checks writes to a join of tables when all of them went through `lush.Values`.
---@alias lush.VertexBuiltins { position: lush.Type<lush.vec4, nil>, vertexIndex: lush.Type<integer, nil>, instanceIndex: lush.Type<integer, nil> }
---@alias lush.FragmentBuiltins { fragCoord: lush.Type<lush.vec4, nil>, frontFacing: lush.Type<boolean, nil>, fragDepth: lush.Type<number, nil> }
---@alias lush.ComputeBuiltins { globalId: lush.Type<lush.ivec3, nil>, localId: lush.Type<lush.ivec3, nil>, groupId: lush.Type<lush.ivec3, nil>, localIndex: lush.Type<integer, nil> }

---@alias lush.Array<T> ffi.array<T> starts at 0, as arrays of C do in LuaJIT
---@alias lush.ValueOf<Held> Held extends { __value: infer Value } ? Value : never
---@alias lush.StoredOf<Held> Held extends { __stored: infer Stored } ? Stored : never
---@alias lush.StoredValues<Fields> { [Name in keyof Fields]: Fields[Name]["__stored"] }

---@class lush: lush.Functions
---@field float lush.make.float
---@field int lush.make.int
---@field uint lush.make.uint
---@field vec2 lush.make.vec2
---@field vec3 lush.make.vec3
---@field vec4 lush.make.vec4
---@field ivec2 lush.make.ivec2
---@field ivec3 lush.make.ivec3
---@field ivec4 lush.make.ivec4
---@field uvec2 lush.make.uvec2
---@field uvec3 lush.make.uvec3
---@field uvec4 lush.make.uvec4
---@field mat3 lush.make.mat3
---@field mat4 lush.make.mat4
local lush = {}

for name in pairs({
	float = true, int = true, uint = true, vec2 = true, vec3 = true, vec4 = true, ivec2 = true, ivec3 = true,
	ivec4 = true, uvec2 = true, uvec3 = true, uvec4 = true, mat3 = true, mat4 = true,
}) do lush[name] = types[name] end
for name, stub in pairs(builtins.stubs()) do lush[name] = stub end

--- A struct for buffers. lush decides where its fields are, to leave few holes, so data for it is
--- written by name to what `S.ctype` makes, and never as a list of values.
---
--- `order` is for a layout that comes from somewhere else, as a C struct does: it names every field
--- in the order it is declared there. A buffer which would need other offsets is an error.
---@generic Fields
---@param name string
---@param fields Fields
---@param order (keyof Fields)[]?
---@return lush.Type<lush.Values<Fields>, lush.StoredValues<Fields>>
function lush.struct(name, fields, order)
	return layout.struct(name, fields, order)
end

--- An array. Only the last thing in a storage buffer can be without a length.
---@generic T
---@param element T
---@param count integer?
---@return lush.Type<lush.Array<lush.ValueOf<T>>, lush.Array<lush.StoredOf<T>>>
function lush.array(element, count)
	return types.array(element --[[@as lush.ir.Type]], count) --[[@as lush.Type<lush.Array<lush.ValueOf<T>>, lush.Array<lush.StoredOf<T>>>]]
end

---@generic T
---@param group integer
---@param binding integer
---@param kind lush.BindingKind
---@param held T
---@param isWritable boolean
---@return T
local function bind(group, binding, kind, held, isWritable)
	if not types.isType(held) then error("lush: a binding needs a type, as in S.uniform(0, 0, Camera)", 3) end
	if kind == "uniform" or kind == "storage" then
		if kind == "uniform" and types.isOpen(held) then error("lush: a uniform buffer cannot end in an array without a length", 3) end
		layout.of(held, kind == "uniform" and "std140" or "std430")
	end
	return { group = group, binding = binding, kind = kind, type = held, isWritable = isWritable }
end

---@generic T: lush.AnyType
---@param group integer
---@param binding integer
---@param held T
---@return T
function lush.uniform(group, binding, held)
	return bind(group, binding, "uniform", held, false)
end

--- A storage buffer the shader reads.
---@generic T: lush.AnyType
---@param group integer
---@param binding integer
---@param held T
---@return T
function lush.storage(group, binding, held)
	return bind(group, binding, "storage", held, false)
end

--- A storage buffer the shader reads and writes.
---@generic T: lush.AnyType
---@param group integer
---@param binding integer
---@param held T
---@return T
function lush.readWrite(group, binding, held)
	return bind(group, binding, "storage", held, true)
end

---@param group integer
---@param binding integer
---@return lush.Type<lush.texture2D, nil>
function lush.texture2D(group, binding)
	return bind(group, binding, "texture", types.texture2D --[[@as lush.Type<lush.texture2D, nil>]], false)
end

---@param group integer
---@param binding integer
---@return lush.Type<lush.texture2DArray, nil>
function lush.texture2DArray(group, binding)
	return bind(group, binding, "texture", types.texture2DArray --[[@as lush.Type<lush.texture2DArray, nil>]], false)
end

---@param group integer
---@param binding integer
---@return lush.Type<lush.sampler, nil>
function lush.sampler(group, binding)
	return bind(group, binding, "sampler", types.sampler --[[@as lush.Type<lush.sampler, nil>]], false)
end

--- A texture a compute or fragment shader writes to with `S.write`.
---@param group integer
---@param binding integer
---@param format "rgba8unorm"|"rgba16float"|"rgba32float"|"r32float"
---@return lush.Type<lush.storageTexture2D, nil>
function lush.storageTexture2D(group, binding, format)
	formats.of(format)
	local held = types.storageTexture2D(format) --[[@as lush.Type<lush.storageTexture2D, nil>]]
	return bind(group, binding, "storageTexture", held, true)
end

--- Where a vertex attribute or a colour target is.
---@generic T: lush.AnyType
---@param location integer
---@param held T
---@return T
function lush.location(location, held)
	return { type = held, location = location, isFlat = false }
end

--- A varying that is not interpolated. Whole numbers never are.
---@generic T: lush.AnyType
---@param held T
---@return T
function lush.flat(held)
	return { type = held, isFlat = true }
end

--- The C type with the layout a buffer has: std140 for a uniform buffer, std430 for a storage buffer.
--- `S.ctype(Camera, "std140")()` is a zeroed camera to fill in and upload.
---@generic T, Stored
---@param held lush.Type<T, Stored>
---@param rule lush.LayoutRule
---@return fun(): Stored
function lush.ctype(held, rule)
	local declared = layout.declare(held --[[@as lush.ir.Type]], rule):gsub(" ?%%s", "")
	return ffi.typeof(declared) --[[@as fun(): Stored]]
end

--- A shader with a vertex and a fragment stage, or with a compute stage. `io` has the bindings, what
--- the stage reads and what it writes: a varying is written in `vertex` and read in `fragment`.
---@generic Bindings = {}, Inputs = {}, Varyings = {}, Outputs = {}
---@param spec { name?: string, bindings?: Bindings, inputs?: Inputs, varyings?: Varyings, outputs?: Outputs, workgroupSize?: integer[], vertex?: fun(io: lush.Values<Bindings> & lush.Values<Inputs> & lush.Values<Varyings> & lush.Values<lush.VertexBuiltins>), fragment?: fun(io: lush.Values<Bindings> & lush.Values<Varyings> & lush.Values<Outputs> & lush.Values<lush.FragmentBuiltins>), compute?: fun(io: lush.Values<Bindings> & lush.Values<lush.ComputeBuiltins>) }
---@return lush.Shader
function lush.shader(spec)
	return shader.new(spec)
end

return lush
