--- The functions a shader can call which are not written in Lua.

local bit = require("bit")
local fault = require("lusl.fault")
local ir = require("lusl.ir")
local ops = require("lusl.ops")
local types = require("lusl.types")
local values = require("lusl.values")

--- How a function's arguments and result relate:
--- "any": every argument is made as wide as the widest, int, uint or float; "float": the same,
--- float only; "scalar": like float, but the result is one number; "matrix": one matrix.
---@alias lusl.Shape "any"|"float"|"scalar"|"matrix"

---@class lusl.Builtin
---@field count integer how many arguments
---@field shape lusl.Shape
---@field glsl string
---@field wgsl string
---@field spirv integer|integer[]|string the number in GLSL.std.450
--- (for float, uint and int where they differ), or the name of an instruction
---@field isFragment boolean? whether it needs the pixels beside this one

local builtins = {}

---@param count integer
---@param shape lusl.Shape
---@param spirv integer|integer[]|string
---@param glsl string
---@param wgsl string?
---@return lusl.Builtin
local function builtin(count, shape, spirv, glsl, wgsl)
	return { count = count, shape = shape, spirv = spirv, glsl = glsl, wgsl = wgsl or glsl }
end

---@param spirv string
---@param glsl string
---@param wgsl string?
---@return lusl.Builtin
local function derivative(spirv, glsl, wgsl)
	local made = builtin(1, "float", spirv, glsl, wgsl)
	made.isFragment = true
	return made
end

---@type table<string, lusl.Builtin>
local FUNCTIONS = {
	abs = builtin(1, "any", { 4, 5, 5 }, "abs"),
	sign = builtin(1, "any", { 6, 7, 7 }, "sign"),
	min = builtin(2, "any", { 37, 38, 39 }, "min"),
	max = builtin(2, "any", { 40, 41, 42 }, "max"),
	clamp = builtin(3, "any", { 43, 44, 45 }, "clamp"),
	round = builtin(1, "float", 2, "roundEven", "round"),
	trunc = builtin(1, "float", 3, "trunc"),
	floor = builtin(1, "float", 8, "floor"),
	ceil = builtin(1, "float", 9, "ceil"),
	fract = builtin(1, "float", 10, "fract"),
	radians = builtin(1, "float", 11, "radians"),
	degrees = builtin(1, "float", 12, "degrees"),
	sin = builtin(1, "float", 13, "sin"),
	cos = builtin(1, "float", 14, "cos"),
	tan = builtin(1, "float", 15, "tan"),
	asin = builtin(1, "float", 16, "asin"),
	acos = builtin(1, "float", 17, "acos"),
	atan = builtin(1, "float", 18, "atan"),
	atan2 = builtin(2, "float", 25, "atan", "atan2"),
	pow = builtin(2, "float", 26, "pow"),
	exp = builtin(1, "float", 27, "exp"),
	log = builtin(1, "float", 28, "log"),
	exp2 = builtin(1, "float", 29, "exp2"),
	log2 = builtin(1, "float", 30, "log2"),
	sqrt = builtin(1, "float", 31, "sqrt"),
	inverseSqrt = builtin(1, "float", 32, "inversesqrt", "inverseSqrt"),
	mix = builtin(3, "float", 46, "mix"),
	step = builtin(2, "float", 48, "step"),
	smoothstep = builtin(3, "float", 49, "smoothstep"),
	length = builtin(1, "scalar", 66, "length"),
	distance = builtin(2, "scalar", 67, "distance"),
	cross = builtin(2, "float", 68, "cross"),
	normalize = builtin(1, "float", 69, "normalize"),
	reflect = builtin(2, "float", 71, "reflect"),
	dot = builtin(2, "scalar", "Dot", "dot"),
	dpdx = derivative("DPdx", "dFdx", "dpdx"),
	dpdy = derivative("DPdy", "dFdy", "dpdy"),
	fwidth = derivative("Fwidth", "fwidth"),
	transpose = builtin(1, "matrix", "Transpose", "transpose"),
	determinant = builtin(1, "matrix", 33, "determinant"),
}

---@param name string
---@return lusl.Builtin
function builtins.of(name)
	return FUNCTIONS[name] or error("lusl: there is no function " .. name)
end

--- What the compiler hands a function besides its arguments.
---@class lusl.CallSite
---@field block lusl.ir.Block
---@field stage lusl.Stage

---@alias lusl.Handler fun(site: lusl.CallSite, args: unknown[]): unknown

---@param name string
---@param index integer
---@param value unknown
---@return lusl.Operand
local function operand(name, index, value)
	if ops.isOperand(value) then return value end
	fault.raise("argument %d of %s is not a value", index, name)
end

---@param name string
---@param site lusl.CallSite
---@param args unknown[]
---@return lusl.ir.Node
local function call(name, site, args)
	local known = builtins.of(name)
	if #args ~= known.count then fault.raise("%s takes %d arguments, not %d", name, known.count, #args) end
	if known.isFragment and site.stage ~= "fragment" then fault.raise("%s only works in a fragment shader", name) end

	local size, scalar, isAllConstant = 1, "int", true
	for index = 1, known.count do
		local held = ops.typeOf(operand(name, index, args[index]))
		if held.kind == "matrix" ~= (known.shape == "matrix") or held.scalar == "bool" then
			fault.raise("%s does not take %s", name, held.name)
		end
		if held.size > 1 and size > 1 and held.size ~= size then
			fault.raise("%s takes vectors of one size, not %s and vec%d", name, held.name, size)
		end
		if type(args[index]) ~= "number" then isAllConstant = false end
		size = math.max(size, held.size)
		if held.scalar == "float" or (held.scalar == "uint" and scalar == "int") then scalar = held.scalar end
	end
	if known.shape ~= "any" or isAllConstant then scalar = "float" end
	if name == "cross" and size ~= 3 then fault.raise("cross takes two vec3") end

	---@type lusl.ir.Node[]
	local nodes = {}
	for index = 1, known.count do
		local value = operand(name, index, args[index])
		local held = ops.typeOf(value)
		if known.shape ~= "matrix" then
			local wanted = types.sized(scalar --[[@as lusl.ir.ScalarName]], held.size)
			local node = ops.expect(site.block, value, wanted, string.format("argument %d of %s", index, name))
			nodes[index] = ops.splat(site.block, node, size)
		else
			nodes[index] = ops.lift(value)
		end
	end
	local result = types.sized(scalar --[[@as lusl.ir.ScalarName]], size)
	if known.shape == "matrix" then result = ops.typeOf(operand(name, 1, args[1])) end
	if known.shape == "scalar" or name == "determinant" then result = types.float end
	return ops.add(site.block, ir.node("builtin", result, nodes, name))
end

---@param name string
---@return lusl.Handler
local function handlerOf(name)
	return function(site, args) return call(name, site, args) end
end

---@type table<string, lusl.Handler>
local handlers = {}
for name in pairs(FUNCTIONS) do handlers[name] = handlerOf(name) end

---@param site lusl.CallSite
---@param name string
---@param value unknown
---@param kind lusl.ir.Kind
---@return lusl.Binding
local function binding(site, name, value, kind)
	if values.isBinding(value) and value.type.kind == kind then return value end
	fault.raise("%s needs a %s here", name, kind)
end

---@param name "sample"|"sampleLevel"
---@return lusl.Handler
local function sampling(name)
	return function(site, args)
		local texture = binding(site, name, args[1], "texture")
		local sampler = binding(site, name, args[2], "sampler")
		local isImplicit = name == "sample"
		local count = 3 + (texture.type.isArrayed and 1 or 0) + (isImplicit and 0 or 1)
		if #args ~= count then fault.raise("%s of a %s takes %d arguments, not %d", name, texture.type.name, count, #args) end
		if isImplicit and site.stage ~= "fragment" then
			fault.raise("sample only works in a fragment shader, use sampleLevel")
		end
		---@type lusl.ir.Node[]
		local nodes = { ops.expect(site.block, operand(name, 3, args[3]), types.vec2, "the coordinate") }
		for index = 4, count do
			nodes[index - 2] = ops.expect(site.block, operand(name, index, args[index]), types.float, "argument " .. index)
		end
		local node = ir.node("texture", types.vec4, nodes, name)
		node.texture, node.sampler = texture, sampler
		return ops.add(site.block, node)
	end
end
handlers.sample, handlers.sampleLevel = sampling("sample"), sampling("sampleLevel")

---@param site lusl.CallSite
---@param args unknown[]
---@return unknown
function handlers.floor(site, args)
	return #args == 1 and ops.quotient(site.block, args[1] --[[@as lusl.Operand]]) or call("floor", site, args)
end

---@param site lusl.CallSite
---@param args unknown[]
---@return unknown
function handlers.pow(site, args)
	if #args == 2 and type(args[2]) == "number" and ir.isNode(args[1]) then
		return ops.arithmetic(site.block, "pow", args[1], args[2])
	end
	return call("pow", site, args)
end

---@param site lusl.CallSite
---@param args unknown[]
---@return lusl.Operand
function handlers.mul(site, args)
	return ops.arithmetic(site.block, "mul", operand("mul", 1, args[1]), operand("mul", 2, args[2]))
end

---@param site lusl.CallSite
---@param args unknown[]
---@return lusl.ir.Node|number
function handlers.arrayLength(site, args)
	local array = args[1]
	if not values.isReference(array) or array.place.type.kind ~= "array" then
		fault.raise("arrayLength takes an array in a buffer")
	end
	if array.place.type.count then return array.place.type.count end
	local node = ir.node("length", types.int)
	node.place = array.place
	return ops.add(site.block, node)
end

---@param site lusl.CallSite
---@param args unknown[]
---@return lusl.ir.Node
function handlers.column(site, args)
	local matrix, index = ops.lift(operand("column", 1, args[1])), args[2]
	local size = matrix.type.size
	if matrix.type.kind ~= "matrix" or type(index) ~= "number" or index < 0 or index >= size or index % 1 ~= 0 then
		fault.raise("column takes a matrix and a constant index from 0 to its size")
	end
	return ops.column(site.block, matrix, index + 1)
end

--- `fetch(texture, texel [, layer], level)`: one texel, without a sampler.
---@param site lusl.CallSite
---@param args unknown[]
---@return lusl.ir.Node
function handlers.fetch(site, args)
	local texture = binding(site, "fetch", args[1], "texture")
	local count = texture.type.isArrayed and 4 or 3
	if #args ~= count then fault.raise("fetch of a %s takes %d arguments, not %d", texture.type.name, count, #args) end
	---@type lusl.ir.Node[]
	local nodes = { ops.expect(site.block, operand("fetch", 2, args[2]), types.ivec2, "the texel") }
	for index = 3, count do
		nodes[index - 1] = ops.expect(site.block, operand("fetch", index, args[index]), types.int, "argument " .. index)
	end
	local node = ir.node("texture", types.vec4, nodes, "fetch")
	node.texture = texture
	return ops.add(site.block, node)
end

---@param site lusl.CallSite
---@param args unknown[]
---@return lusl.ir.Node
function handlers.textureSize(site, args)
	local texture = args[1]
	if not values.isBinding(texture) or (texture.type.kind ~= "texture" and texture.type.kind ~= "storageTexture") then
		fault.raise("textureSize needs a texture")
	end
	local node = ir.node("texture", types.ivec2, nil, "size")
	node.texture = texture
	return ops.add(site.block, node)
end

---@param site lusl.CallSite
---@param args unknown[]
---@return nil
function handlers.write(site, args)
	local statement = ir.statement("write")
	statement.texture = binding(site, "write", args[1], "storageTexture")
	statement.at = ops.expect(site.block, operand("write", 2, args[2]), types.ivec2, "the texel")
	statement.value = ops.expect(site.block, operand("write", 3, args[3]), types.vec4, "the colour")
	site.block[#site.block + 1] = statement
end

---@param site lusl.CallSite
---@param args unknown[]
---@return unknown
function handlers.select(site, args)
	local condition = args[1]
	if type(condition) == "boolean" then return condition and args[2] or args[3] end
	local yes, no = operand("select", 2, args[2]), operand("select", 3, args[3])
	local held = ops.join(yes, no)
	if not ir.isNode(condition) or condition.type ~= types.bool or not held then
		fault.raise("select takes a boolean and two values of one type")
	end
	return ops.select(site.block, condition, ops.expect(site.block, yes, held, "argument 2"),
		ops.expect(site.block, no, held, "argument 3"))
end

--- Functions of `math` and `bit` a shader can call as they are.
---@type table<function, lusl.Handler>
local lua = {
	[math.pow] = handlers.pow, [math.atan2] = handlers.atan2, [math.log] = handlers.log, [math.rad] = handlers.radians,
	[math.deg] = handlers.degrees, [math.abs] = handlers.abs, [math.floor] = handlers.floor, [math.ceil] = handlers.ceil,
	[math.sin] = handlers.sin, [math.cos] = handlers.cos, [math.tan] = handlers.tan, [math.asin] = handlers.asin,
	[math.acos] = handlers.acos, [math.atan] = handlers.atan, [math.exp] = handlers.exp, [math.sqrt] = handlers.sqrt,
	[math.min] = handlers.min, [math.max] = handlers.max,
}

---@param callee function
---@param op "band"|"bor"|"bxor"|"shl"|"shr"
---@return nil
local function bitwise(callee, op)
	---@param site lusl.CallSite
	---@param args unknown[]
	---@return lusl.ir.Node
	lua[callee] = function(site, args)
		return ops.bitwise(site.block, op, operand(op, 1, args[1]), operand(op, 2, args[2]))
	end
end
bitwise(bit.band, "band")
bitwise(bit.bor, "bor")
bitwise(bit.bxor, "bxor")
bitwise(bit.lshift, "shl")
bitwise(bit.rshift, "shr")

---@type table<function, lusl.Handler>
local byFunction = setmetatable({}, { __index = lua })

--- The functions as they are on the `lusl` module. They only mean something to the compiler.
---@return table<string, function>
function builtins.stubs()
	---@type table<string, function>
	local stubs = {}
	for name, handler in pairs(handlers) do
		local function stub()
			error("lusl: " .. name .. " only works inside a shader", 2)
		end
		byFunction[stub] = handler
		stubs[name] = stub
	end
	local function discard()
		error("lusl: discard only works inside a shader", 2)
	end
	stubs.discard = discard
	builtins.discard = discard
	return stubs
end

---@param callee function
---@return lusl.Handler?
function builtins.handler(callee)
	return byFunction[callee]
end

return builtins
