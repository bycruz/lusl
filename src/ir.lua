--- What every backend reads. A function body is a tree of blocks; a block is a list of statements
--- and of the values computed between them. Values are only ever assigned once, what changes is in
--- a variable.

---@alias lusl.ir.RootKind "variable"|"uniform"|"storage"|"input"|"output"|"constant"

--- Something with an address: a variable, a buffer, an input or an output of the stage.
---@class lusl.ir.Root
---@field kind lusl.ir.RootKind
---@field name string
---@field type lusl.ir.Type
---@field isWritable boolean
---@field builtin string? "position", "vertexIndex", ...
---@field location integer?
---@field isFlat boolean?
---@field binding lusl.Binding?
---@field value lusl.ir.Node? what a constant holds

--- One step from a place into it: a field, or an element.
---@class lusl.ir.Step
---@field field lusl.ir.Field?
---@field index lusl.ir.Node?

---@class lusl.ir.Place
---@field root lusl.ir.Root
---@field path lusl.ir.Step[]
---@field type lusl.ir.Type

---@alias lusl.ir.Op
---| "const" `value`
---| "construct" a vector, matrix or array of `args`
---| "binary" `name` of two args
---| "unary" `name` of one
---| "convert" a scalar or vector to another component type
---| "swizzle" `components` of a vector
---| "column" `components[1]` of a matrix
---| "result" `components[1]` of what a function returned
---| "select" args 2 and 3 by arg 1
---| "builtin" the function `name`
---| "texture" the texture operation `name`
---| "invoke" the function `callee`
---| "load" `place`
---| "length" of the array at `place`
---| "name" a parameter or a loop's index

---@class lusl.ir.Node
---@field isNode true
---@field op lusl.ir.Op
---@field type lusl.ir.Type
---@field args lusl.ir.Node[]
---@field name string
---@field label string? the local variable it was assigned to
---@field value number|boolean
---@field components integer[]
---@field place lusl.ir.Place?
---@field callee lusl.ir.Function?
---@field texture lusl.Binding?
---@field sampler lusl.Binding?
---@field uses integer how many live values and statements read it
---@field depth integer how many loops it is in
---@field isSettled boolean whether the variable it loads does not change any more
---@field isNatural boolean? whether a loop's index is never negative
---@field isKept boolean whether a loop reads it which it is not in
local Node = { isNode = true }
Node.__index = Node

---@alias lusl.ir.StatementOp "variable"|"store"|"if"|"for"|"loop"|"break"|"continue"|"return"|"discard"|"write"

---@class lusl.ir.Statement
---@field isNode false
---@field statement lusl.ir.StatementOp
---@field root lusl.ir.Root? of "variable"
---@field place lusl.ir.Place? of "store"
---@field value lusl.ir.Node? of "store", "return", "variable" and "write"
---@field condition lusl.ir.Node? of "if"
---@field body lusl.ir.Block the first branch of an "if", the body of a loop
---@field otherwise lusl.ir.Block
---@field index lusl.ir.Node? of "for"
---@field from lusl.ir.Node?
---@field to lusl.ir.Node?
---@field step number
---@field isBelow boolean? whether a "for" stops before `to`, and not after it
---@field texture lusl.Binding? of "write"
---@field at lusl.ir.Node?

---@alias lusl.ir.Block table<integer, lusl.ir.Node|lusl.ir.Statement>

---@class lusl.ir.Function
---@field name string
---@field parameters lusl.ir.Node[]
---@field returnType lusl.ir.Type?
---@field body lusl.ir.Block
---@field hasEffect boolean whether it writes something outside or discards
---@field hasBareReturn boolean whether a path ends without a result

---@class lusl.ir.Module
---@field name string
---@field stage lusl.Stage
---@field inputs lusl.ir.Root[]
---@field outputs lusl.ir.Root[]
---@field bindings lusl.Binding[] the bindings it uses
---@field constants lusl.ir.Root[]
---@field functions lusl.ir.Function[] every function after the ones it calls
---@field main lusl.ir.Function
---@field workgroupSize integer[]

local ir = {}

---@type lusl.ir.Node[]
local NO_ARGS = {}
---@type integer[]
local NO_COMPONENTS = {}
---@type lusl.ir.Block
local NO_BLOCK = {}

---@param op lusl.ir.Op
---@param held lusl.ir.Type
---@param args lusl.ir.Node[]?
---@param name string?
---@return lusl.ir.Node
function ir.node(op, held, args, name)
	---@type lusl.ir.Node
	local node = {
		isNode = true, op = op, type = held, args = args or NO_ARGS, name = name or "", value = 0, components = NO_COMPONENTS,
		uses = 0, depth = 0, isKept = false, isSettled = false,
	}
	return setmetatable(node, Node)
end

---@param value unknown
---@return value is lusl.ir.Node
function ir.isNode(value)
	return type(value) == "table" and getmetatable(value) == Node
end

---@param value number|boolean
---@param held lusl.ir.Type
---@return lusl.ir.Node
function ir.const(value, held)
	local node = ir.node("const", held)
	node.value = value
	return node
end

---@param place lusl.ir.Place
---@return lusl.ir.Node
function ir.load(place)
	local node = ir.node("load", place.type)
	node.place = place
	return node
end

--- Reads a variable after the last write to it.
---@param root lusl.ir.Root
---@return lusl.ir.Node
function ir.settled(root)
	local node = ir.load(ir.place(root))
	node.isSettled = true
	return node
end

---@param op lusl.ir.StatementOp
---@return lusl.ir.Statement
function ir.statement(op)
	return { isNode = false, statement = op, body = NO_BLOCK, otherwise = NO_BLOCK, step = 1 }
end

---@param root lusl.ir.Root
---@return lusl.ir.Place
function ir.place(root)
	return { root = root, path = {}, type = root.type }
end

---@param place lusl.ir.Place
---@param step lusl.ir.Step
---@param held lusl.ir.Type
---@return lusl.ir.Place
function ir.into(place, step, held)
	local path = {}
	for index = 1, #place.path do path[index] = place.path[index] end
	path[#path + 1] = step
	return { root = place.root, path = path, type = held }
end

---@param node lusl.ir.Node
---@param index integer
---@return lusl.ir.Node
function ir.arg(node, index)
	return node.args[index] or error(string.format("lusl: `%s` has no argument %d", node.op, index))
end

--- Whether every index on the way is a constant.
---@param place lusl.ir.Place
---@return boolean
function ir.isFixed(place)
	for _, step in ipairs(place.path) do
		if step.index and step.index.op ~= "const" then return false end
	end
	return true
end

--- Whether a value can be computed again, or for nothing, without anyone noticing.
---@param node lusl.ir.Node
---@return boolean
function ir.isPure(node)
	if node.op == "texture" then return node.name == "size" end
	if node.op == "invoke" then return false end
	if node.op == "load" and node.place then return node.place.root.kind ~= "storage" or ir.isFixed(node.place) end
	return true
end

---@param node lusl.ir.Node
---@param depth integer
---@return nil
local function use(node, depth)
	node.uses = node.uses + 1
	if depth > node.depth then node.isKept = true end
	if node.uses > 1 then return end
	for _, arg in ipairs(node.args) do use(arg, node.depth) end
	if node.place then
		for _, step in ipairs(node.place.path) do
			if step.index then use(step.index, node.depth) end
		end
	end
end

---@param block lusl.ir.Block
---@param depth integer
---@return nil
local function setDepth(block, depth)
	for _, item in ipairs(block) do
		if item.isNode then
			item.uses, item.depth, item.isKept = 0, depth, false
		else
			local inner = (item.statement == "for" or item.statement == "loop") and depth + 1 or depth
			if item.index then item.index.uses, item.index.depth = 0, inner end
			setDepth(item.body, inner)
			setDepth(item.otherwise, inner)
		end
	end
end

---@param block lusl.ir.Block
---@param depth integer
---@return nil
local function countUses(block, depth)
	for _, item in ipairs(block) do
		if item.isNode then
			if item.op == "invoke" and item.callee and item.callee.hasEffect then use(item, depth) end
		else
			local inner = (item.statement == "for" or item.statement == "loop") and depth + 1 or depth
			if item.value then use(item.value, depth) end
			if item.condition then use(item.condition, depth) end
			if item.from then use(item.from, depth) end
			if item.to then use(item.to, depth) end
			if item.at then use(item.at, depth) end
			if item.place then
				for _, step in ipairs(item.place.path) do
					if step.index then use(step.index, depth) end
				end
			end
			countUses(item.body, inner)
			countUses(item.otherwise, inner)
		end
	end
end

--- Counts who reads each value. A value nobody reads is not part of the shader.
---@param func lusl.ir.Function
---@return nil
function ir.countUses(func)
	setDepth(func.body, 0)
	countUses(func.body, 0)
end

return ir
