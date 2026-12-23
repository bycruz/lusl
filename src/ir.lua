--- What every backend reads. A function body is a tree of blocks; a block is a list of statements
--- and of the values computed between them. Values are only ever assigned once, what changes is in
--- a variable.

---@alias lush.ir.RootKind "variable"|"uniform"|"storage"|"input"|"output"|"constant"

--- Something with an address: a variable, a buffer, an input or an output of the stage.
---@class lush.ir.Root
---@field kind lush.ir.RootKind
---@field name string
---@field type lush.ir.Type
---@field isWritable boolean
---@field builtin string? "position", "vertexIndex", ...
---@field location integer?
---@field isFlat boolean?
---@field binding lush.Binding?
---@field value lush.ir.Node? what a constant holds

--- One step from a place into it: a field, or an element.
---@class lush.ir.Step
---@field field lush.ir.Field?
---@field index lush.ir.Node?

---@class lush.ir.Place
---@field root lush.ir.Root
---@field path lush.ir.Step[]
---@field type lush.ir.Type

---@alias lush.ir.Op
---| "const" `value`
---| "construct" a vector, matrix or array of `args`
---| "binary" `name` of two args
---| "unary" `name` of one
---| "convert" a scalar or vector to another component type
---| "swizzle" `components` of a vector
---| "column" `components[1]` of a matrix
---| "select" args 2 and 3 by arg 1
---| "builtin" the function `name`
---| "texture" the texture operation `name`
---| "invoke" the function `callee`
---| "load" `place`
---| "length" of the array at `place`
---| "name" a parameter or a loop's index

---@class lush.ir.Node
---@field isNode true
---@field op lush.ir.Op
---@field type lush.ir.Type
---@field args lush.ir.Node[]
---@field name string
---@field label string? the local variable it was assigned to
---@field value number|boolean
---@field components integer[]
---@field place lush.ir.Place?
---@field callee lush.ir.Function?
---@field texture lush.Binding?
---@field sampler lush.Binding?
---@field uses integer how many live values and statements read it
---@field depth integer how many loops it is in
---@field isSettled boolean whether the variable it loads does not change any more
---@field isKept boolean whether a loop reads it which it is not in
local Node = { isNode = true }
Node.__index = Node

---@alias lush.ir.StatementOp "variable"|"store"|"if"|"for"|"loop"|"break"|"continue"|"return"|"discard"|"write"

---@class lush.ir.Statement
---@field isNode false
---@field statement lush.ir.StatementOp
---@field root lush.ir.Root? of "variable"
---@field place lush.ir.Place? of "store"
---@field value lush.ir.Node? of "store", "return", "variable" and "write"
---@field condition lush.ir.Node? of "if"
---@field body lush.ir.Block the first branch of an "if", the body of a loop
---@field otherwise lush.ir.Block
---@field index lush.ir.Node? of "for"
---@field from lush.ir.Node?
---@field to lush.ir.Node?
---@field step number
---@field texture lush.Binding? of "write"
---@field at lush.ir.Node?

---@alias lush.ir.Block table<integer, lush.ir.Node|lush.ir.Statement>

---@class lush.ir.Function
---@field name string
---@field parameters lush.ir.Node[]
---@field returnType lush.ir.Type?
---@field body lush.ir.Block
---@field hasEffect boolean whether it writes something outside or discards
---@field hasBareReturn boolean whether a path ends without a result

---@class lush.ir.Module
---@field name string
---@field stage lush.Stage
---@field inputs lush.ir.Root[]
---@field outputs lush.ir.Root[]
---@field bindings lush.Binding[] the bindings it uses
---@field constants lush.ir.Root[]
---@field functions lush.ir.Function[] every function after the ones it calls
---@field main lush.ir.Function
---@field workgroupSize integer[]

local ir = {}

---@type lush.ir.Node[]
local NO_ARGS = {}
---@type integer[]
local NO_COMPONENTS = {}
---@type lush.ir.Block
local NO_BLOCK = {}

---@param op lush.ir.Op
---@param held lush.ir.Type
---@param args lush.ir.Node[]?
---@param name string?
---@return lush.ir.Node
function ir.node(op, held, args, name)
	---@type lush.ir.Node
	local node = {
		isNode = true, op = op, type = held, args = args or NO_ARGS, name = name or "", value = 0, components = NO_COMPONENTS,
		uses = 0, depth = 0, isKept = false, isSettled = false,
	}
	return setmetatable(node, Node)
end

---@param value unknown
---@return value is lush.ir.Node
function ir.isNode(value)
	return type(value) == "table" and getmetatable(value) == Node
end

---@param value number|boolean
---@param held lush.ir.Type
---@return lush.ir.Node
function ir.const(value, held)
	local node = ir.node("const", held)
	node.value = value
	return node
end

---@param place lush.ir.Place
---@return lush.ir.Node
function ir.load(place)
	local node = ir.node("load", place.type)
	node.place = place
	return node
end

--- Reads a variable after the last write to it.
---@param root lush.ir.Root
---@return lush.ir.Node
function ir.settled(root)
	local node = ir.load(ir.place(root))
	node.isSettled = true
	return node
end

---@param op lush.ir.StatementOp
---@return lush.ir.Statement
function ir.statement(op)
	return { isNode = false, statement = op, body = NO_BLOCK, otherwise = NO_BLOCK, step = 1 }
end

---@param root lush.ir.Root
---@return lush.ir.Place
function ir.place(root)
	return { root = root, path = {}, type = root.type }
end

---@param place lush.ir.Place
---@param step lush.ir.Step
---@param held lush.ir.Type
---@return lush.ir.Place
function ir.into(place, step, held)
	local path = {}
	for index = 1, #place.path do path[index] = place.path[index] end
	path[#path + 1] = step
	return { root = place.root, path = path, type = held }
end

---@param node lush.ir.Node
---@param index integer
---@return lush.ir.Node
function ir.arg(node, index)
	return node.args[index] or error(string.format("lush: `%s` has no argument %d", node.op, index))
end

--- Whether every index on the way is a constant.
---@param place lush.ir.Place
---@return boolean
function ir.isFixed(place)
	for _, step in ipairs(place.path) do
		if step.index and step.index.op ~= "const" then return false end
	end
	return true
end

--- Whether a value can be computed again, or for nothing, without anyone noticing.
---@param node lush.ir.Node
---@return boolean
function ir.isPure(node)
	if node.op == "texture" then return node.name == "size" end
	if node.op == "invoke" then return false end
	if node.op == "load" and node.place then return node.place.root.kind ~= "storage" or ir.isFixed(node.place) end
	return true
end

---@param node lush.ir.Node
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

---@param block lush.ir.Block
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

---@param block lush.ir.Block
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
---@param func lush.ir.Function
---@return nil
function ir.countUses(func)
	setDepth(func.body, 0)
	countUses(func.body, 0)
end

return ir
