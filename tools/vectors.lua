--- Writes `src/vectors.lua`, the types of vectors, of their constructors and of the functions which
--- take them: `lde run tools/vectors.lua`. lye has no way to say "every swizzle", so all are listed.

local lines = {
	"---@meta", "--- Written by tools/vectors.lua. Only types: nothing requires this file.", "",
}

---@param text string
---@param ... string|number
---@return nil
local function put(text, ...)
	lines[#lines + 1] = select("#", ...) > 0 and string.format(text, ...) or text
end

local FAMILIES = {
	{ prefix = "", scalar = "number" }, { prefix = "i", scalar = "integer" }, { prefix = "u", scalar = "integer" },
}

---@param letters string
---@param length integer
---@param visit fun(name: string)
---@param start string?
---@return nil
local function eachName(letters, length, visit, start)
	start = start or ""
	if #start == length then return visit(start) end
	for letter in letters:gmatch(".") do eachName(letters, length, visit, start .. letter) end
end

for _, family in ipairs(FAMILIES) do
	for size = 2, 4 do
		local name = string.format("lusl.%svec%d", family.prefix, size)
		put("---@class %s", name)
		-- Without this a vec4 would do as a vec3: it has every field of one.
		put('---@field private kind "%svec%d"', family.prefix, size)
		for _, letters in ipairs({ "xyzw", "rgba" }) do
			for length = 1, 4 do
				local held = length == 1 and family.scalar or string.format("lusl.%svec%d", family.prefix, length)
				eachName(letters:sub(1, size), length, function(field) put("---@field %s %s", field, held) end)
			end
		end
		for _, operator in ipairs({ "add", "sub", "mul", "mod" }) do
			put("---@operator %s(%s|%s): %s", operator, family.scalar, name, name)
		end
		if family.prefix == "" then
			put("---@operator div(number|%s): %s", name, name)
			put("---@operator pow(number|%s): %s", name, name)
		end
		if family.prefix ~= "u" then put("---@operator unm: %s", name) end
		put("")
	end
end

for size = 3, 4 do
	put("---@class lusl.mat%d", size)
	put('---@field private kind "mat%d"', size)
	put("---@operator mul(lusl.vec%d): lusl.vec%d", size, size)
	put("---@operator mul(number): lusl.mat%d", size)
	put("---@operator add(lusl.mat%d): lusl.mat%d", size, size)
	put("---@operator sub(lusl.mat%d): lusl.mat%d", size, size)
	put("")
end

--- Every way to split a vector into parts, as parameters.
---@param size integer
---@param prefix string
---@param scalar string
---@param visit fun(parameters: string)
---@param before string?
---@param at integer?
---@return nil
local function eachSplit(size, prefix, scalar, visit, before, at)
	before, at = before or "", at or 1
	if at > size then return visit(before) end
	for length = 1, math.min(size - at + 1, size - 1) do
		local held = length == 1 and scalar or string.format("lusl.%svec%d", prefix, length)
		local parameter = string.format("%s: %s", ("xyzw"):sub(at, at + length - 1), held)
		eachSplit(size, prefix, scalar, visit, before .. (before == "" and "" or ", ") .. parameter, at + length)
	end
end

for _, family in ipairs(FAMILIES) do
	for size = 2, 4 do
		local name = string.format("%svec%d", family.prefix, size)
		local parts = { string.format("(fun(value: %s): lusl.%s)", family.scalar, name) }
		eachSplit(size, family.prefix, family.scalar, function(parameters)
			parts[#parts + 1] = string.format("(fun(%s): lusl.%s)", parameters, name)
		end)
		for _, other in ipairs(FAMILIES) do
			if other ~= family then
				parts[#parts + 1] = string.format("(fun(from: lusl.%svec%d): lusl.%s)", other.prefix, size, name)
			end
		end
		put("---@alias lusl.make.%s lusl.Type<lusl.%s, ffi.array<number>> & %s", name, name, table.concat(parts, " & "))
	end
end
put("---@alias lusl.make.float lusl.Type<number, number> & (fun(value: number|boolean): number)")
put("---@alias lusl.make.int lusl.Type<integer, number> & (fun(value: number|boolean): integer)")
put("---@alias lusl.make.uint lusl.Type<integer, number> & (fun(value: number|boolean): integer)")
put("---@alias lusl.make.mat3 lusl.Type<lusl.mat3, ffi.array<ffi.array<number>>> & (fun(x: lusl.vec3, y: lusl.vec3, z: lusl.vec3): lusl.mat3)")
put("---@alias lusl.make.mat4 lusl.Type<lusl.mat4, ffi.array<number>> & "
	.. "(fun(x: lusl.vec4, y: lusl.vec4, z: lusl.vec4, w: lusl.vec4): lusl.mat4)")
put("")

local FLOATS = { "number", "lusl.vec2", "lusl.vec3", "lusl.vec4" }
local NUMBERS = { "number", "lusl.vec2", "lusl.vec3", "lusl.vec4", "lusl.ivec2", "lusl.ivec3", "lusl.ivec4" }
local VECTORS = { "lusl.vec2", "lusl.vec3", "lusl.vec4" }

--- `T` is the vector, `S` the vector or one number for all of its components.
---@param name string
---@param parameters string
---@param result string
---@param sizes string[]
---@param about string?
---@return nil
local function overloads(name, parameters, result, sizes, about)
	local parts = {}
	for index, held in ipairs(sizes) do
		local either = held == "number" and "number" or held .. "|" .. (held:find("ivec") and "integer" or "number")
		local text = string.format("fun(%s): %s", parameters, result):gsub("%f[%w]T%f[%W]", held):gsub("%f[%w]S%f[%W]", either)
		parts[index] = "(" .. text .. ")"
	end
	put("---@field %s %s%s", name, table.concat(parts, " & "), about and " " .. about or "")
end

put("---@class lusl.Functions")
overloads("abs", "x: T", "T", NUMBERS)
overloads("sign", "x: T", "T", NUMBERS)
overloads("min", "a: T, b: S", "T", NUMBERS)
overloads("max", "a: T, b: S", "T", NUMBERS)
overloads("clamp", "x: T, low: S, high: S", "T", NUMBERS)
for _, name in ipairs({
	"round", "trunc", "floor", "ceil", "fract", "radians", "degrees", "sin", "cos", "tan", "asin", "acos", "atan", "exp",
	"log", "exp2", "log2", "sqrt", "inverseSqrt", "dpdx", "dpdy", "fwidth",
}) do overloads(name, "x: T", "T", FLOATS) end
overloads("atan2", "y: T, x: T", "T", FLOATS)
overloads("pow", "x: T, power: S", "T", FLOATS)
overloads("mix", "a: T, b: T, amount: S", "T", FLOATS)
overloads("step", "edge: S, x: T", "T", FLOATS)
overloads("smoothstep", "low: S, high: S, x: T", "T", FLOATS)
overloads("length", "x: T", "number", VECTORS)
overloads("distance", "a: T, b: T", "number", VECTORS)
overloads("dot", "a: T, b: T", "number", VECTORS)
overloads("normalize", "x: T", "T", VECTORS)
overloads("reflect", "direction: T, normal: T", "T", VECTORS)
overloads("cross", "a: T, b: T", "T", { "lusl.vec3" })
overloads("transpose", "matrix: T", "T", { "lusl.mat3", "lusl.mat4" })
overloads("determinant", "matrix: T", "number", { "lusl.mat3", "lusl.mat4" })
put("---@field mul (fun(a: lusl.mat4, b: lusl.mat4): lusl.mat4) & (fun(a: lusl.mat3, b: lusl.mat3): lusl.mat3) & "
	.. "(fun(a: lusl.vec4, b: lusl.mat4): lusl.vec4) & (fun(a: lusl.vec3, b: lusl.mat3): lusl.vec3) "
	.. "The products `*` has no type for.")
put("---@field arrayLength fun(array: ffi.array<unknown>): integer How long an array in a buffer is.")
put("---@field column (fun(matrix: lusl.mat3, index: integer): lusl.vec3) & "
	.. "(fun(matrix: lusl.mat4, index: integer): lusl.vec4) A column by a constant index, from 0.")
overloads("select", "condition: boolean, yes: T, no: T", "T", NUMBERS)
put("---@field sample (fun(texture: lusl.texture2D, sampler: lusl.sampler, uv: lusl.vec2): lusl.vec4) & "
	.. "(fun(texture: lusl.texture2DArray, sampler: lusl.sampler, uv: lusl.vec2, layer: number): lusl.vec4)")
put("---@field sampleLevel (fun(texture: lusl.texture2D, sampler: lusl.sampler, uv: lusl.vec2, level: number): lusl.vec4) & "
	.. "(fun(texture: lusl.texture2DArray, sampler: lusl.sampler, uv: lusl.vec2, layer: number, level: number): lusl.vec4)")
put("---@field fetch (fun(texture: lusl.texture2D, texel: lusl.ivec2, level: integer): lusl.vec4) & "
	.. "(fun(texture: lusl.texture2DArray, texel: lusl.ivec2, layer: integer, level: integer): lusl.vec4)")
put("---@field textureSize fun(texture: lusl.texture2D|lusl.texture2DArray|lusl.storageTexture2D): lusl.ivec2")
put("---@field write fun(texture: lusl.storageTexture2D, texel: lusl.ivec2, colour: lusl.vec4)")
put("---@field discard fun() Throws the pixel away.")

local file = assert(io.open("src/vectors.lua", "w"))
file:write(table.concat(lines, "\n"), "\n")
file:close()
