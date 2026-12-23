--- `a.b`, `a[b]` and `#a`, read and written, on everything a register can hold.

local constant = require("lush.constant")
local fault = require("lush.fault")
local ir = require("lush.ir")
local ops = require("lush.ops")
local types = require("lush.types")
local values = require("lush.values")

local member = {}

---@param io lush.Io
---@param block lush.ir.Block
---@param key unknown
---@return unknown
local function getInput(io, block, key)
	local held = io.members[key --[[@as string]]]
	if not held then fault.raise("there is no input, output or binding `%s`", tostring(key)) end
	io.used[held] = true
	if not values.isBinding(held) then
		local value = values.fetch(block, ir.place(held))
		-- The ids of a compute shader are ints here, as every other index is.
		if ir.isNode(value) and held.builtin and held.type.scalar == "uint" then return ops.convert(block, value, "int") end
		return value
	end
	if held.root then return values.fetch(block, ir.place(held.root)) end
	return held
end

--- An element of a table of constants, or of values, by a value. Lua's lists start at 1.
---@param frame lush.Frame
---@param block lush.ir.Block
---@param base table<unknown, unknown>|lush.Record
---@param key lush.ir.Node
---@param name string?
---@return lush.ir.Node|lush.Reference
local function getElement(frame, block, base, key, name)
	local root
	if values.isRecord(base) then
		root = base.array
		-- A variable declared in one branch is not there in another one.
		if not root or (root.kind == "variable" and base.arrayRegion ~= frame.state.region) then
			local array = values.array(block, base.fields)
			if ops.isConstant(array) then
				root = frame.module:constant(base.fields, name or "list", array)
			else
				root = frame:variable(block, name or "list", array.type, ops.add(block, array))
			end
			base.array, base.arrayRegion = root, frame.state.region
		end
	else
		root = frame.module:constant(base, frame.module.names[base] or name or "list", nil)
	end
	local index = ops.arithmetic(block, "sub", key, 1)
	return values.fetch(block, values.into(block, ir.place(root), index))
end

---@param frame lush.Frame
---@param block lush.ir.Block
---@param base unknown
---@param key unknown
---@param name string? the variable the base is in
---@return unknown
function member.get(frame, block, base, key, name)
	if values.isUnknown(base) then fault.raise("%s", base.reason) end
	if values.isIo(base) then return getInput(base, block, key) end
	if values.isReference(base) then return values.fetch(block, values.into(block, base.place, key)) end
	if constant.is(base) then base = ops.lift(base) end
	if ir.isNode(base) then
		if type(key) ~= "string" then fault.raise("%s has no elements, only components", base.type.name) end
		return ops.swizzle(block, base, key)
	end
	if type(base) ~= "table" or values.isBinding(base) or types.isType(base) then
		fault.raise("%s has no fields", values.describe(base))
	end

	if ir.isNode(key) then return getElement(frame, block, base, key, name) end
	local held
	if values.isRecord(base) then
		held = base.fields[key]
	else
		---@cast base table<unknown, unknown>
		held = base[key]
	end
	return held == nil and values.NIL or held
end

--- Writes a field. Returns the new value of the register when that is what changed: vectors are
--- values, so a component of a local vector makes a new vector.
---@param frame lush.Frame
---@param block lush.ir.Block
---@param state lush.State
---@param base unknown
---@param key unknown
---@param held unknown
---@param isLive boolean whether anything reads the register after this
---@return lush.ir.Node?
function member.set(frame, block, state, base, key, held, isLive)
	if values.isUnknown(held) then fault.raise("%s", held.reason) end
	if values.isIo(base) then
		local root = base.members[key --[[@as string]]]
		if not root then fault.raise("there is no output `%s`", tostring(key)) end
		base.used[root] = true
		if values.isBinding(root) then root = root.root or fault.raise("`%s` cannot be written", tostring(key)) end
		if not root.isWritable then fault.raise("`%s` cannot be written", root.name) end
		frame.func.hasEffect = true
		values.store(block, ir.place(root), held, root.name)
		return nil
	end
	if values.isReference(base) then
		if not base.place.root.isWritable then fault.raise("`%s` cannot be written", base.place.root.name) end
		frame.func.hasEffect = true
		values.store(block, values.into(block, base.place, key), held, tostring(key))
		return nil
	end
	if constant.is(base) then base = ops.lift(base) end
	if ir.isNode(base) and type(key) == "string" then
		if not ops.isOperand(held) then fault.raise("`%s` cannot be %s", key, values.describe(held)) end
		local changed = ops.insert(block, base, key, held)
		if isLive then return changed end
		-- `io.color.a = 1` reads the vector only to write to it.
		local place = base.place
		if base.op ~= "load" or not place or place.root.kind == "variable" then return nil end
		if not place.root.isWritable then fault.raise("`%s` cannot be written", place.root.name) end
		frame.func.hasEffect = true
		values.store(block, place, changed, place.root.name)
		return nil
	end
	if values.isRecord(base) then
		if base.region ~= state.region or base.array then
			fault.raise("a table can only be changed where it was made")
		end
		base.fields[key] = held
		return nil
	end
	fault.raise("%s cannot be written", values.describe(base))
end

---@param base unknown
---@return number
function member.length(base)
	if values.isReference(base) then fault.raise("`#` is for tables, use S.arrayLength for a buffer") end
	if values.isRecord(base) then return #base.fields end
	if type(base) ~= "table" or values.isUnknown(base) or ops.isOperand(base) or values.isBinding(base) then
		fault.raise("%s has no length", values.describe(base))
	end
	return #base
end

---@param block lush.ir.Block
---@param held lush.Operand
---@return lush.Operand
function member.minus(block, held)
	if type(held) == "number" then return -held end
	local node = ops.lift(held)
	if node.type.kind == "matrix" or node.type.scalar == "bool" or node.type.scalar == "uint" then
		fault.raise("`-` does not take %s", node.type.name)
	end
	return ops.add(block, ir.node("unary", node.type, { node }, "neg"))
end

return member
