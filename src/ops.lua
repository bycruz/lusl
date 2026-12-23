--- Typed values: conversions, operators, swizzles and constructors. Numbers in Lua have no type,
--- so a constant takes the type of what it meets, and an int becomes a float where one is needed.

local constant = require("lush.constant")
local fault = require("lush.fault")
local ir = require("lush.ir")
local types = require("lush.types")

--- What a value of the shader looks like while it is compiled.
---@alias lush.Operand lush.ir.Node|lush.Constant|number|boolean

local ops = {}

---@param value unknown
---@return value is lush.Operand
function ops.isOperand(value)
	return type(value) == "number" or type(value) == "boolean" or ir.isNode(value) or constant.is(value)
end

---@param value number
---@return boolean
local function isWhole(value)
	return value == math.floor(value) and math.abs(value) < 2147483648
end

---@param value lush.Operand
---@return lush.ir.Type
function ops.typeOf(value)
	if type(value) == "number" then return isWhole(value) and types.int or types.float end
	if type(value) == "boolean" then return types.bool end
	return value.type
end

--- Adds a value to a block, which is where it is computed.
---@param block lush.ir.Block
---@param node lush.ir.Node
---@return lush.ir.Node
function ops.add(block, node)
	block[#block + 1] = node
	return node
end

---@param held lush.Constant
---@return lush.ir.Node
local function liftConstant(held)
	---@type lush.ir.Node[]
	local args = {}
	local scalar = types.sized(held.type.scalar, 1)
	if held.type.kind == "matrix" then
		local size = held.type.size
		for column = 0, size - 1 do
			---@type lush.ir.Node[]
			local rows = {}
			for row = 1, size do rows[row] = ir.const(held[column * size + row] or 0, scalar) end
			args[#args + 1] = ir.node("construct", types.sized("float", size), rows)
		end
	else
		for index = 1, held.type.size do args[index] = ir.const(held[index] or 0, scalar) end
	end
	return ir.node("construct", held.type, args)
end

---@param value lush.Operand
---@return lush.ir.Node
function ops.lift(value)
	if ir.isNode(value) then return value end
	if constant.is(value) then return liftConstant(value) end
	return ir.const(value --[[@as number|boolean]], ops.typeOf(value))
end

--- Whether a node is made of nothing but constants.
---@param node lush.ir.Node
---@return boolean
function ops.isConstant(node)
	if node.op == "const" then return true end
	if node.op ~= "construct" then return false end
	for _, arg in ipairs(node.args) do
		if not ops.isConstant(arg) then return false end
	end
	return true
end

--- The value as another type, where that loses nothing. Nil when it needs an explicit conversion.
---@param block lush.ir.Block
---@param value lush.Operand
---@param wanted lush.ir.Type
---@return lush.ir.Node?
function ops.coerce(block, value, wanted)
	if ops.typeOf(value) == wanted then return ops.lift(value) end
	if wanted.kind ~= "scalar" then return nil end
	if type(value) == "number" then
		if wanted.scalar == "bool" or (wanted.scalar ~= "float" and not isWhole(value))
			or (wanted.scalar == "uint" and value < 0) then
			return nil
		end
		return ir.const(value, wanted)
	end
	if ir.isNode(value) and wanted.scalar == "float" and value.type.kind == "scalar" and value.type.scalar ~= "bool" then
		return ops.convert(block, value, "float")
	end
	return nil
end

---@param block lush.ir.Block
---@param value lush.Operand
---@param wanted lush.ir.Type
---@param what string
---@return lush.ir.Node
function ops.expect(block, value, wanted, what)
	return ops.coerce(block, value, wanted)
		or fault.raise("%s has to be %s, not %s", what, wanted.name, ops.typeOf(value).name)
end

--- An explicit conversion of the components.
---@param block lush.ir.Block
---@param node lush.ir.Node
---@param scalar lush.ir.ScalarName
---@return lush.ir.Node
function ops.convert(block, node, scalar)
	if node.type.scalar == scalar then return node end
	return ops.add(block, ir.node("convert", types.sized(scalar, node.type.size), { node }))
end

--- The type both values can have, or nil. A constant 1 and a float are floats.
---@param left lush.Operand
---@param right lush.Operand
---@return lush.ir.Type?
function ops.join(left, right)
	local leftType, rightType = ops.typeOf(left), ops.typeOf(right)
	if leftType == rightType then return leftType end
	if ops.coerce({}, left, rightType) then return rightType end
	if ops.coerce({}, right, leftType) then return leftType end
	return nil
end

--- A vector with every component the same.
---@param block lush.ir.Block
---@param node lush.ir.Node
---@param size integer
---@return lush.ir.Node
function ops.splat(block, node, size)
	if node.type.size == size then return node end
	return ops.add(block, ir.node("construct", types.sized(node.type.scalar, size), { node }))
end

---@param block lush.ir.Block
---@param node lush.ir.Node
---@param names string
---@return lush.ir.Node
function ops.swizzle(block, node, names)
	local components = {}
	for letter in names:gmatch(".") do
		local component = constant.COMPONENTS[letter]
		if node.type.kind ~= "vector" or not component or component > node.type.size or #names > 4 then
			fault.raise("%s has no field `%s`", node.type.name, names)
		end
		components[#components + 1] = component
	end
	local held = types.sized(node.type.scalar, #components)
	if node.op == "construct" and #components == 1 and #node.args == node.type.size then
		return ir.arg(node, components[1] or 1)
	end
	local made = ir.node("swizzle", held, { node })
	made.components = components
	return ops.add(block, made)
end

--- The vector with some of its components replaced.
---@param block lush.ir.Block
---@param node lush.ir.Node
---@param names string
---@param value lush.Operand
---@return lush.ir.Node
function ops.insert(block, node, names, value)
	local target = ops.swizzle({}, node, names).type
	local given = ops.expect(block, value, target, "`" .. names .. "`")
	---@type lush.ir.Node[]
	local parts = {}
	for index = 1, node.type.size do parts[index] = ops.swizzle(block, node, ("xyzw"):sub(index, index)) end
	for index = 1, #names do
		local letter = ("xyzw"):sub(index, index)
		parts[constant.COMPONENTS[names:sub(index, index)]] = #names == 1 and given or ops.swizzle(block, given, letter)
	end
	return ops.add(block, ir.node("construct", node.type, parts))
end

--- A constructor or a conversion: `vec4(rgb, 1)`, `vec3(0)`, `int(x)`, `mat3(a, b, c)`.
---@param block lush.ir.Block
---@param held lush.ir.Type
---@param values lush.Operand[]
---@return lush.ir.Node
function ops.construct(block, held, values)
	if held.kind == "scalar" then
		if #values ~= 1 then fault.raise("%s takes one value, not %d", held.name, #values) end
		local node = ops.coerce(block, values[1], held) or ops.lift(values[1])
		if node.type.kind ~= "scalar" then fault.raise("%s cannot be made from %s", held.name, node.type.name) end
		return ops.convert(block, node, held.scalar)
	end
	if held.kind ~= "vector" and held.kind ~= "matrix" then fault.raise("%s is not something to call", held.name) end

	---@type lush.ir.Node[]
	local args = {}
	local count = 0
	local isVector = held.kind == "vector"
	local part = types.sized(held.scalar, isVector and 1 or held.size)
	for index, value in ipairs(values) do
		local node = ops.coerce(block, value, part) or ops.lift(value)
		local isMatrix = node.type.kind == "matrix"
		if isVector and node.type.kind == "vector" and #values == 1 and node.type.size == held.size then
			return ops.convert(block, node, held.scalar)
		end
		if node.type.scalar ~= held.scalar or isMatrix
			or (not isVector and node.type ~= part) then
			fault.raise("argument %d of %s cannot be %s", index, held.name, node.type.name)
		end
		args[index] = node
		count = count + (isVector and node.type.size or 1)
	end
	if count == 1 and isVector then return ops.add(block, ir.node("construct", held, args)) end
	if count ~= held.size then
		fault.raise("%s needs %d %s, got %d", held.name, held.size, isVector and "components" or "columns", count)
	end
	return ops.add(block, ir.node("construct", held, args))
end

---@param name "add"|"sub"|"mul"|"div"|"mod"|"pow"
---@param left number
---@param right number
---@return number
local function fold(name, left, right)
	if name == "add" then return left + right end
	if name == "sub" then return left - right end
	if name == "mul" then return left * right end
	if name == "div" then return left / right end
	if name == "mod" then return left % right end
	return left ^ right
end

local SYMBOLS = { add = "+", sub = "-", mul = "*", div = "/", mod = "%", pow = "^", lt = "<", le = "<=", eq = "==" }

---@param name string
---@param left lush.ir.Type
---@param right lush.ir.Type
---@return never
local function mismatch(name, left, right)
	local isMixed = left.scalar == "int" and right.scalar == "uint" or left.scalar == "uint" and right.scalar == "int"
	fault.raise("`%s` does not take %s and %s%s", SYMBOLS[name] or name, left.name, right.name,
		isMixed and ", convert one with S.int or S.uint" or "")
end

--- Brings two operands to one component type. Vectors of different sizes do not mix.
---@param block lush.ir.Block
---@param name string
---@param left lush.Operand
---@param right lush.Operand
---@return lush.ir.Node, lush.ir.Node
local function balance(block, name, left, right)
	local leftType, rightType = ops.typeOf(left), ops.typeOf(right)
	local leftScalar, rightScalar = types.sized(leftType.scalar, 1), types.sized(rightType.scalar, 1)
	local leftNode = leftType.kind == "scalar" and ops.coerce(block, left, rightScalar) or ops.lift(left)
	local rightNode = rightType.kind == "scalar" and ops.coerce(block, right, types.sized(leftNode.type.scalar, 1))
		or rightType.kind == "scalar" and ops.coerce(block, right, leftScalar) or ops.lift(right)
	if leftNode.type.scalar ~= rightNode.type.scalar or leftNode.type.scalar == "bool"
		or (leftNode.type.kind == "vector" and rightNode.type.kind == "vector" and leftNode.type ~= rightNode.type) then
		mismatch(name, leftType, rightType)
	end
	return leftNode, rightNode
end

---@param left lush.ir.Type
---@param right lush.ir.Type
---@return lush.ir.Type?
local function matrixProduct(left, right)
	if left.kind == "matrix" and right.kind == "scalar" then return left end
	if left.kind == "scalar" or left == right then return right end
	if left.kind == "matrix" then return right == left.element and right or nil end
	return left == right.element and left or nil
end

---@param block lush.ir.Block
---@param name "add"|"sub"|"mul"|"div"|"mod"|"pow"
---@param left lush.Operand
---@param right lush.Operand
---@return lush.Operand
function ops.arithmetic(block, name, left, right)
	if type(left) == "number" and type(right) == "number" then return fold(name, left, right) end
	-- Lua has one division, the one with a fraction.
	if name == "div" or name == "pow" then
		if ir.isNode(left) and left.type.scalar ~= "bool" then left = ops.convert(block, left, "float") end
		if ir.isNode(right) and right.type.scalar ~= "bool" then right = ops.convert(block, right, "float") end
		if type(left) == "number" then left = ir.const(left, types.float) end
	end
	-- pow() is undefined below zero, a square is not.
	if name == "pow" and right == 2 then name, right = "mul", left end

	local leftNode, rightNode = balance(block, name, left, right)
	local leftType, rightType = leftNode.type, rightNode.type
	if leftType.kind == "matrix" or rightType.kind == "matrix" then
		local product = name == "mul" and matrixProduct(leftType, rightType)
		if not product then mismatch(name, leftType, rightType) end
		return ops.add(block, ir.node("binary", product, { leftNode, rightNode }, "mul"))
	end
	local size = math.max(leftType.size, rightType.size)
	if name == "pow" or name == "mod" then
		leftNode, rightNode = ops.splat(block, leftNode, size), ops.splat(block, rightNode, size)
	end
	local op = name == "pow" and "builtin" or "binary"
	return ops.add(block, ir.node(op, types.sized(leftNode.type.scalar, size), { leftNode, rightNode }, name))
end

---@param block lush.ir.Block
---@param name "lt"|"le"|"eq"
---@param left lush.Operand
---@param right lush.Operand
---@return lush.ir.Node|boolean
function ops.compare(block, name, left, right)
	if name == "eq" and ops.typeOf(left) == types.bool and ops.typeOf(right) == types.bool then
		if right == true then return left --[[@as lush.ir.Node|boolean]] end
		if right == false then return ops.negate(block, left --[[@as lush.ir.Node|boolean]]) end
		return ops.add(block, ir.node("binary", types.bool, { ops.lift(left), ops.lift(right) }, name))
	end
	if type(left) == "number" and type(right) == "number" then
		if name == "lt" then return left < right end
		if name == "le" then return left <= right end
		return left == right
	end
	local leftNode, rightNode = balance(block, name, left, right)
	if leftNode.type.kind ~= "scalar" or rightNode.type.kind ~= "scalar" then
		mismatch(name, leftNode.type, rightNode.type)
	end
	return ops.add(block, ir.node("binary", types.bool, { leftNode, rightNode }, name))
end

---@param block lush.ir.Block
---@param name "band"|"bor"|"bxor"|"shl"|"shr"
---@param left lush.Operand
---@param right lush.Operand
---@return lush.ir.Node
function ops.bitwise(block, name, left, right)
	local leftNode, rightNode = balance(block, name, left, right)
	if leftNode.type.scalar == "float" or leftNode.type ~= rightNode.type then
		mismatch(name, leftNode.type, rightNode.type)
	end
	return ops.add(block, ir.node("binary", leftNode.type, { leftNode, rightNode }, name))
end

---@param block lush.ir.Block
---@param value lush.ir.Node|boolean
---@return lush.ir.Node|boolean
function ops.negate(block, value)
	if type(value) == "boolean" then return not value end
	if value.op == "unary" and value.name == "not" then return ir.arg(value, 1) end
	return ops.add(block, ir.node("unary", types.bool, { value }, "not"))
end

---@param block lush.ir.Block
---@param name "and"|"or"
---@param left lush.ir.Node|boolean
---@param right lush.ir.Node|boolean
---@return lush.ir.Node|boolean
function ops.logic(block, name, left, right)
	local isAnd = name == "and"
	if type(left) == "boolean" then
		if left == isAnd then return right end
		return left
	end
	if type(right) == "boolean" then
		if right == isAnd then return left end
		return right
	end
	if left.op == "unary" and right.op == "unary" then
		local either = ops.add(block, ir.node("binary", types.bool, { ir.arg(left, 1), ir.arg(right, 1) }, isAnd and "or" or "and"))
		return ops.negate(block, either)
	end
	return ops.add(block, ir.node("binary", types.bool, { left, right }, name))
end

--- `condition and yes or no` for two values of the same type.
---@param block lush.ir.Block
---@param condition lush.ir.Node
---@param yes lush.ir.Node
---@param no lush.ir.Node
---@return lush.ir.Node
function ops.select(block, condition, yes, no)
	if yes.type == types.bool then
		---@type lush.ir.Node|boolean, lush.ir.Node|boolean
		local left, right = yes, no
		if yes.op == "const" then left = yes.value == true end
		if no.op == "const" then right = no.value == true end
		if right == condition or right == false then return ops.lift(ops.logic(block, "and", condition, left)) end
		if left == condition or left == true then return ops.lift(ops.logic(block, "or", condition, right)) end
	end
	return ops.add(block, ir.node("select", yes.type, { condition, yes, no }))
end

return ops
