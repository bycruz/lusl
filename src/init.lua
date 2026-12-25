--- Shaders written in Lua. A stage is a Lua function; lusl reads its bytecode, so `if`, `for`, local
--- variables and helper functions are the ones of Lua, and lye checks them.

local ffi = require("ffi")
local builtins = require("lusl.builtins")
local fault = require("lusl.fault")
local formats = require("lusl.formats")
local layout = require("lusl.layout")
local shader = require("lusl.shader")
local types = require("lusl.types")

--- A type of the shader: what a value of it is in a shader, and what it is in memory. Both fields
--- are only there for the checker.
---@class lusl.Type<T, Stored>
---@field __value T
---@field __stored Stored

---@alias lusl.AnyType { __value: unknown }

---@class lusl.texture2D
---@field private kind "texture2D"
---@class lusl.texture2DArray
---@field private kind "texture2DArray"
---@class lusl.storageTexture2D
---@field private kind "storageTexture2D"
---@class lusl.sampler
---@field private kind "sampler"

---@alias lusl.Values<Fields> { [Name in keyof Fields]: Fields[Name]["__value"] }

--- Besides what a shader declares, each stage has these. `position` is in clip space.
--- lye only checks writes to a join of tables when all of them went through `lusl.Values`.
---@alias lusl.VertexBuiltins { position: lusl.Type<lusl.vec4, nil>, vertexIndex: lusl.Type<integer, nil>, instanceIndex: lusl.Type<integer, nil> }
---@alias lusl.FragmentBuiltins { fragCoord: lusl.Type<lusl.vec4, nil>, frontFacing: lusl.Type<boolean, nil>, fragDepth: lusl.Type<number, nil> }
---@alias lusl.ComputeBuiltins { globalId: lusl.Type<lusl.ivec3, nil>, localId: lusl.Type<lusl.ivec3, nil>, groupId: lusl.Type<lusl.ivec3, nil>, localIndex: lusl.Type<integer, nil> }

---@alias lusl.Array<T> ffi.array<T> starts at 0, as arrays of C do in LuaJIT
---@alias lusl.ValueOf<Held> Held extends { __value: infer Value } ? Value : never
---@alias lusl.StoredOf<Held> Held extends { __stored: infer Stored } ? Stored : never
---@alias lusl.StoredValues<Fields> { [Name in keyof Fields]: Fields[Name]["__stored"] }

---@class lusl: lusl.Functions
---@field float lusl.make.float
---@field int lusl.make.int
---@field uint lusl.make.uint
---@field vec2 lusl.make.vec2
---@field vec3 lusl.make.vec3
---@field vec4 lusl.make.vec4
---@field ivec2 lusl.make.ivec2
---@field ivec3 lusl.make.ivec3
---@field ivec4 lusl.make.ivec4
---@field uvec2 lusl.make.uvec2
---@field uvec3 lusl.make.uvec3
---@field uvec4 lusl.make.uvec4
---@field mat3 lusl.make.mat3
---@field mat4 lusl.make.mat4
local lusl = {}

for name in pairs({
	float = true, int = true, uint = true, vec2 = true, vec3 = true, vec4 = true, ivec2 = true, ivec3 = true,
	ivec4 = true, uvec2 = true, uvec3 = true, uvec4 = true, mat3 = true, mat4 = true,
}) do lusl[name] = types[name] end
for name, stub in pairs(builtins.stubs()) do lusl[name] = stub end

--- A struct for buffers. lusl decides where its fields are, to leave few holes, so data for it is
--- written by name to what `S.ctype` makes, and never as a list of values.
---
--- `order` is for a layout that comes from somewhere else, as a C struct does: it names every field
--- in the order it is declared there. A buffer which would need other offsets is an error.
---@generic Fields
---@param name string
---@param fields Fields
---@param order (keyof Fields)[]?
---@return lusl.Type<lusl.Values<Fields>, lusl.StoredValues<Fields>>
function lusl.struct(name, fields, order)
	return layout.struct(name, fields, order)
end

--- An array. Only the last thing in a storage buffer can be without a length.
---@generic T
---@param element T
---@param count integer?
---@return lusl.Type<lusl.Array<lusl.ValueOf<T>>, lusl.Array<lusl.StoredOf<T>>>
function lusl.array(element, count)
	return types.array(element --[[@as lusl.ir.Type]], count) --[[@as lusl.Type<lusl.Array<lusl.ValueOf<T>>, lusl.Array<lusl.StoredOf<T>>>]]
end

---@generic T
---@param group integer
---@param binding integer
---@param kind lusl.BindingKind
---@param held T
---@param isWritable boolean
---@return T
local function bind(group, binding, kind, held, isWritable)
	if not types.isType(held) then error("lusl: a binding needs a type, as in S.uniform(0, 0, Camera)", 3) end
	if kind == "uniform" or kind == "storage" then
		if kind == "uniform" and types.isOpen(held) then error("lusl: a uniform buffer cannot end in an array without a length", 3) end
		layout.of(held, kind == "uniform" and "std140" or "std430")
	end
	return { group = group, binding = binding, kind = kind, type = held, isWritable = isWritable }
end

---@generic T: lusl.AnyType
---@param group integer
---@param binding integer
---@param held T
---@return T
function lusl.uniform(group, binding, held)
	return bind(group, binding, "uniform", held, false)
end

--- A storage buffer the shader reads.
---@generic T: lusl.AnyType
---@param group integer
---@param binding integer
---@param held T
---@return T
function lusl.storage(group, binding, held)
	return bind(group, binding, "storage", held, false)
end

--- A storage buffer the shader reads and writes.
---@generic T: lusl.AnyType
---@param group integer
---@param binding integer
---@param held T
---@return T
function lusl.readWrite(group, binding, held)
	return bind(group, binding, "storage", held, true)
end

---@param group integer
---@param binding integer
---@return lusl.Type<lusl.texture2D, nil>
function lusl.texture2D(group, binding)
	return bind(group, binding, "texture", types.texture2D --[[@as lusl.Type<lusl.texture2D, nil>]], false)
end

---@param group integer
---@param binding integer
---@return lusl.Type<lusl.texture2DArray, nil>
function lusl.texture2DArray(group, binding)
	return bind(group, binding, "texture", types.texture2DArray --[[@as lusl.Type<lusl.texture2DArray, nil>]], false)
end

---@param group integer
---@param binding integer
---@return lusl.Type<lusl.sampler, nil>
function lusl.sampler(group, binding)
	return bind(group, binding, "sampler", types.sampler --[[@as lusl.Type<lusl.sampler, nil>]], false)
end

--- A texture a compute or fragment shader writes to with `S.write`.
---@param group integer
---@param binding integer
---@param format "rgba8unorm"|"rgba16float"|"rgba32float"|"r32float"
---@return lusl.Type<lusl.storageTexture2D, nil>
function lusl.storageTexture2D(group, binding, format)
	formats.of(format)
	local held = types.storageTexture2D(format) --[[@as lusl.Type<lusl.storageTexture2D, nil>]]
	return bind(group, binding, "storageTexture", held, true)
end

--- Where a vertex attribute or a colour target is.
---@generic T: lusl.AnyType
---@param location integer
---@param held T
---@return T
function lusl.location(location, held)
	return { type = held, location = location, isFlat = false }
end

--- A varying that is not interpolated. Whole numbers never are.
---@generic T: lusl.AnyType
---@param held T
---@return T
function lusl.flat(held)
	return { type = held, isFlat = true }
end

--- The C type with the layout a buffer has: std140 for a uniform buffer, std430 for a storage buffer.
--- `S.ctype(Camera, "std140")()` is a zeroed camera to fill in and upload.
---@generic T, Stored
---@param held lusl.Type<T, Stored>
---@param rule lusl.LayoutRule
---@return fun(): Stored
function lusl.ctype(held, rule)
	local declared = layout.declare(held --[[@as lusl.ir.Type]], rule):gsub(" ?%%s", "")
	return ffi.typeof(declared) --[[@as fun(): Stored]]
end

--- A shader with a vertex and a fragment stage, or with a compute stage. `io` has the bindings, what
--- the stage reads and what it writes: a varying is written in `vertex` and read in `fragment`.
---@generic Bindings = {}, Inputs = {}, Varyings = {}, Outputs = {}
---@param spec { name?: string, bindings?: Bindings, inputs?: Inputs, varyings?: Varyings, outputs?: Outputs, workgroupSize?: integer[], vertex?: fun(io: lusl.Values<Bindings> & lusl.Values<Inputs> & lusl.Values<Varyings> & lusl.Values<lusl.VertexBuiltins>), fragment?: fun(io: lusl.Values<Bindings> & lusl.Values<Varyings> & lusl.Values<Outputs> & lusl.Values<lusl.FragmentBuiltins>), compute?: fun(io: lusl.Values<Bindings> & lusl.Values<lusl.ComputeBuiltins>) }
---@return lusl.Shader
function lusl.shader(spec)
	return shader.new(spec)
end

return lusl
