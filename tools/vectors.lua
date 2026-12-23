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
		local name = string.format("lush.%svec%d", family.prefix, size)
		put("---@class %s", name)
		-- Without this a vec4 would do as a vec3: it has every field of one.
		put('---@field private kind "%svec%d"', family.prefix, size)
		for _, letters in ipairs({ "xyzw", "rgba" }) do
			for length = 1, 4 do
				local held = length == 1 and family.scalar or string.format("lush.%svec%d", family.prefix, length)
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
	put("---@class lush.mat%d", size)
	put('---@field private kind "mat%d"', size)
	put("---@operator mul(lush.vec%d): lush.vec%d", size, size)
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
		local held = length == 1 and scalar or string.format("lush.%svec%d", prefix, length)
		local parameter = string.format("%s: %s", ("xyzw"):sub(at, at + length - 1), held)
		eachSplit(size, prefix, scalar, visit, before .. (before == "" and "" or ", ") .. parameter, at + length)
	end
end

for _, family in ipairs(FAMILIES) do
	for size = 2, 4 do
		local name = string.format("%svec%d", family.prefix, size)
		local parts = { string.format("(fun(value: %s): lush.%s)", family.scalar, name) }
		eachSplit(size, family.prefix, family.scalar, function(parameters)
			parts[#parts + 1] = string.format("(fun(%s): lush.%s)", parameters, name)
		end)
		for _, other in ipairs(FAMILIES) do
			if other ~= family then
				parts[#parts + 1] = string.format("(fun(from: lush.%svec%d): lush.%s)", other.prefix, size, name)
			end
		end
		put("---@alias lush.make.%s lush.Type<lush.%s, ffi.array<number>> & %s", name, name, table.concat(parts, " & "))
	end
end
put("---@alias lush.make.float lush.Type<number, number> & (fun(value: number|boolean): number)")
put("---@alias lush.make.int lush.Type<integer, number> & (fun(value: number|boolean): integer)")
put("---@alias lush.make.uint lush.Type<integer, number> & (fun(value: number|boolean): integer)")
put("---@alias lush.make.mat3 lush.Type<lush.mat3, ffi.array<ffi.array<number>>> & (fun(x: lush.vec3, y: lush.vec3, z: lush.vec3): lush.mat3)")
put("---@alias lush.make.mat4 lush.Type<lush.mat4, ffi.array<number>> & "
	.. "(fun(x: lush.vec4, y: lush.vec4, z: lush.vec4, w: lush.vec4): lush.mat4)")
put("")

local FLOATS = { "number", "lush.vec2", "lush.vec3", "lush.vec4" }
local NUMBERS = { "number", "lush.vec2", "lush.vec3", "lush.vec4", "lush.ivec2", "lush.ivec3", "lush.ivec4" }
local VECTORS = { "lush.vec2", "lush.vec3", "lush.vec4" }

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

put("---@class lush.Functions")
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
overloads("cross", "a: T, b: T", "T", { "lush.vec3" })
overloads("transpose", "matrix: T", "T", { "lush.mat3", "lush.mat4" })
overloads("determinant", "matrix: T", "number", { "lush.mat3", "lush.mat4" })
put("---@field mul (fun(a: lush.mat4, b: lush.mat4): lush.mat4) & (fun(a: lush.mat3, b: lush.mat3): lush.mat3) & "
	.. "(fun(a: lush.vec4, b: lush.mat4): lush.vec4) & (fun(a: lush.vec3, b: lush.mat3): lush.vec3) "
	.. "The products `*` has no type for.")
put("---@field arrayLength fun(array: ffi.array<unknown>): integer How long an array in a buffer is.")
put("---@field column (fun(matrix: lush.mat3, index: integer): lush.vec3) & "
	.. "(fun(matrix: lush.mat4, index: integer): lush.vec4) A column by a constant index, from 0.")
overloads("select", "condition: boolean, yes: T, no: T", "T", NUMBERS)
put("---@field sample (fun(texture: lush.texture2D, sampler: lush.sampler, uv: lush.vec2): lush.vec4) & "
	.. "(fun(texture: lush.texture2DArray, sampler: lush.sampler, uv: lush.vec2, layer: number): lush.vec4)")
put("---@field sampleLevel (fun(texture: lush.texture2D, sampler: lush.sampler, uv: lush.vec2, level: number): lush.vec4) & "
	.. "(fun(texture: lush.texture2DArray, sampler: lush.sampler, uv: lush.vec2, layer: number, level: number): lush.vec4)")
put("---@field fetch (fun(texture: lush.texture2D, texel: lush.ivec2, level: integer): lush.vec4) & "
	.. "(fun(texture: lush.texture2DArray, texel: lush.ivec2, layer: integer, level: integer): lush.vec4)")
put("---@field textureSize fun(texture: lush.texture2D|lush.texture2DArray|lush.storageTexture2D): lush.ivec2")
put("---@field write fun(texture: lush.storageTexture2D, texel: lush.ivec2, colour: lush.vec4)")
put("---@field discard fun() Throws the pixel away.")

local file = assert(io.open("src/vectors.lua", "w"))
file:write(table.concat(lines, "\n"), "\n")
file:close()
