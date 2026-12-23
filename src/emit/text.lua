--- What GLSL and WGSL have in common: statements, expressions, and which values get a name. A value
--- that is read once is written where it is read; the others become a `let`.

local builtins = require("lush.builtins")
local ir = require("lush.ir")
local names = require("lush.emit.names")
local ops = require("lush.ops")

--- What the two languages write differently.
---@class lush.Dialect
---@field typeName fun(self: lush.Dialect, held: lush.ir.Type): string
---@field constant fun(self: lush.Dialect, held: lush.ir.Type, value: number|boolean): string
---@field root fun(self: lush.Dialect, writer: lush.Writer, root: lush.ir.Root): string
---@field element fun(self: lush.Dialect, place: lush.ir.Place, depth: integer): string what follows an index
---@field variable fun(self: lush.Dialect, name: string, held: lush.ir.Type, value: string?): string
---@field let fun(self: lush.Dialect, name: string, held: lush.ir.Type, value: string): string
---@field select fun(self: lush.Dialect, condition: string, yes: string, no: string): string
---@field modulo fun(self: lush.Dialect, left: string, right: string): string
---@field length fun(self: lush.Dialect, place: string): string
---@field texture fun(self: lush.Dialect, writer: lush.Writer, node: lush.ir.Node, args: string[]): string
---@field write fun(self: lush.Dialect, writer: lush.Writer, texture: lush.Binding, at: string, value: string): string
---@field signature fun(self: lush.Dialect, name: string, parameters: string[], result: lush.ir.Type?): string
---@field parameter fun(self: lush.Dialect, name: string, held: lush.ir.Type): string
---@field builtin "glsl"|"wgsl"
---@field loop string
---@field finish string how `main` returns

---@class lush.Writer
---@field dialect lush.Dialect
---@field module lush.ir.Module
---@field names lush.Names
---@field lines string[]
---@field indent integer
---@field named table<lush.ir.Node, string>
---@field rootNames table<lush.ir.Root|lush.Binding|lush.ir.Function, string>
---@field pending lush.ir.Node[] reads of variables which are not written yet
---@field isWaiting table<lush.ir.Node, boolean>
---@field func lush.ir.Function
local Writer = {}
Writer.__index = Writer

local ATOM, UNARY, TERM, SUM, COMPARE, LOGIC, BITS = 9, 8, 6, 5, 3, 1, 0
---@type table<string, { symbol: string, level: integer }>
local OPERATORS = {
	mul = { symbol = "*", level = TERM }, div = { symbol = "/", level = TERM }, add = { symbol = "+", level = SUM }, sub = { symbol = "-", level = SUM }, lt = { symbol = "<", level = COMPARE },
	le = { symbol = "<=", level = COMPARE }, eq = { symbol = "==", level = COMPARE }, ["and"] = { symbol = "&&", level = LOGIC }, ["or"] = { symbol = "||", level = LOGIC },
	band = { symbol = "&", level = BITS }, bor = { symbol = "|", level = BITS }, bxor = { symbol = "^", level = BITS }, shl = { symbol = "<<", level = BITS }, shr = { symbol = ">>", level = BITS },
}

---@param text string
---@return nil
function Writer:line(text)
	self.lines[#self.lines + 1] = text == "" and "" or ("\t"):rep(self.indent) .. text
end

---@param held lush.ir.Root|lush.Binding|lush.ir.Function
---@return string
function Writer:nameOf(held)
	local name = self.rootNames[held]
	if not name then
		name = self.names:take(held.name)
		self.rootNames[held] = name
	end
	return name
end

---@param place lush.ir.Place
---@return string
function Writer:place(place)
	local text = self.dialect:root(self, place.root)
	for depth, step in ipairs(place.path) do
		if step.field then
			text = text .. "." .. names.escape(step.field.name)
		elseif step.index then
			text = text .. "[" .. self:expression(step.index, BITS) .. "]" .. self.dialect:element(place, depth)
		end
	end
	return text
end

--- An operand of an operator. Shader languages want more parentheses than precedence asks for: WGSL
--- refuses `a && b || c` and `a << b + c`.
---@param node lush.ir.Node
---@param outer integer
---@param isRight boolean
---@return string
function Writer:operand(node, outer, isRight)
	local text, level = self:term(node)
	local isLoose = level == LOGIC or level == BITS or level < outer or (level == outer and (isRight or level ~= SUM and level ~= TERM))
	return level ~= ATOM and isLoose and "(" .. text .. ")" or text
end

---@param node lush.ir.Node
---@return string text
---@return integer level how tightly it binds
function Writer:binary(node)
	local left, right = ir.arg(node, 1), ir.arg(node, 2)
	if node.name == "mod" then
		if node.type.scalar == "uint" then
			return self:operand(left, TERM, false) .. " % " .. self:operand(right, TERM, true), TERM
		end
		local first, second = self:atom(left), self:atom(right)
		if node.type.scalar == "int" then return string.format("((%s %% %s) + %s) %% %s", first, second, second, second), TERM end
		return self.dialect:modulo(first, second), ATOM
	end
	local operator = OPERATORS[node.name] or error("lush: there is no operator " .. node.name)
	local symbol, level = operator.symbol, operator.level
	if (node.name == "shl" or node.name == "shr") and self.dialect.builtin == "wgsl" then
		return self:operand(left, level, false) .. " " .. symbol .. " u32(" .. self:expression(right, BITS) .. ")", level
	end
	if level == LOGIC and left.op == "binary" and left.name == node.name and not self.named[left] then
		return self:term(left) .. " " .. symbol .. " " .. self:operand(right, level, true), level
	end
	return self:operand(left, level, false) .. " " .. symbol .. " " .. self:operand(right, level, true), level
end

---@param node lush.ir.Node
---@return string
---@return integer
function Writer:term(node)
	local dialect = self.dialect
	if self.named[node] then return self.named[node], ATOM end
	self.isWaiting[node] = nil
	local op = node.op
	if op == "const" then
		local text = dialect:constant(node.type, node.value)
		return text, text:sub(1, 1) == "-" and UNARY or ATOM
	elseif op == "load" and node.place then
		return self:place(node.place), ATOM
	elseif op == "length" and node.place then
		return dialect:length(self:place(node.place)), ATOM
	elseif op == "binary" then
		return self:binary(node)
	elseif op == "unary" then
		local inner = ir.arg(node, 1)
		if node.name == "not" and inner.op == "binary" and inner.name == "eq" and not self.named[inner] then
			return self:operand(ir.arg(inner, 1), COMPARE, false) .. " != "
				.. self:operand(ir.arg(inner, 2), COMPARE, true), COMPARE
		end
		return (node.name == "not" and "!" or "-") .. self:operand(inner, UNARY, true), UNARY
	elseif op == "swizzle" then
		local letters = {}
		for index, component in ipairs(node.components) do letters[index] = ("xyzw"):sub(component, component) end
		return self:operand(ir.arg(node, 1), ATOM, false) .. "." .. table.concat(letters), ATOM
	elseif op == "column" then
		return self:operand(ir.arg(node, 1), ATOM, false) .. "[" .. (node.components[1] or 1) - 1 .. "]", ATOM
	end

	if op == "select" then
		return dialect:select(self:expression(ir.arg(node, 1), BITS), self:expression(ir.arg(node, 2), BITS),
			self:expression(ir.arg(node, 3), BITS)), ATOM
	end
	---@type string[]
	local args = {}
	for index, arg in ipairs(node.args) do args[index] = self:expression(arg, BITS) end
	if op == "texture" then return dialect:texture(self, node, args), ATOM end
	local name = dialect:typeName(node.type)
	if op == "builtin" then
		local known = builtins.of(node.name)
		name = dialect.builtin == "glsl" and known.glsl or known.wgsl
	end
	if op == "invoke" and node.callee then name = self:nameOf(node.callee) end
	return name .. "(" .. table.concat(args, ", ") .. ")", ATOM
end

---@param node lush.ir.Node
---@param outer integer
---@return string
function Writer:expression(node, outer)
	local text, level = self:term(node)
	return level < outer and "(" .. text .. ")" or text
end

--- A value under a name, for text that repeats it.
---@param node lush.ir.Node
---@return string
function Writer:atom(node)
	if not self:isTrivial(node) then self:let(node) end
	return self:expression(node, UNARY)
end

---@param node lush.ir.Node
---@return nil
function Writer:let(node)
	local text = self:term(node)
	local name = self.names:take(node.label or "value")
	self:line(self.dialect:let(name, node.type, text))
	self.named[node] = name
end

--- Names the reads that are still waiting, before something changes what they read.
---@return nil
function Writer:flush()
	local pending = self.pending
	self.pending = {}
	for _, node in ipairs(pending) do
		if self.isWaiting[node] then self:let(node) end
	end
end

---@param node lush.ir.Node
---@return boolean
local function isChanging(node)
	local place = node.place
	return node.op == "load" and place ~= nil and place.root.isWritable and not node.isSettled
end

--- Whether writing it twice is as good as giving it a name.
---@param node lush.ir.Node
---@return boolean
function Writer:isTrivial(node)
	if self.named[node] or node.op == "name" or ops.isConstant(node) then return true end
	if node.op == "swizzle" or node.op == "column" then return self:isTrivial(ir.arg(node, 1)) end
	local place = node.op == "load" and node.place
	return place and not isChanging(node) and ir.isFixed(place) or false
end

---@param node lush.ir.Node
---@return nil
function Writer:value(node)
	if node.op == "invoke" and node.callee then
		local hasEffect = node.callee.hasEffect
		if node.uses == 0 and not hasEffect then return end
		if hasEffect then
			local text = self:term(node)
			self:flush()
			if node.uses == 0 then return self:line((self:discarded(node) and "_ = " or "") .. text .. ";") end
			local name = self.names:take(node.label or "value")
			self:line(self.dialect:let(name, node.type, text))
			self.named[node] = name
			return
		end
	end
	if node.uses == 0 or self:isTrivial(node) then return end
	if not ir.isPure(node) and node.op ~= "load" or node.isKept or node.uses > 1 then return self:let(node) end
	if isChanging(node) then
		self.pending[#self.pending + 1] = node
		self.isWaiting[node] = true
	end
end

--- Whether a call has a result which the language does not let one ignore.
---@param node lush.ir.Node
---@return boolean
function Writer:discarded(node)
	return self.dialect.builtin == "wgsl" and node.callee ~= nil and node.callee.returnType ~= nil
end

---@param block lush.ir.Block
---@return nil
function Writer:block(block)
	self.indent = self.indent + 1
	for _, item in ipairs(block) do
		if item.isNode then
			self:value(item)
		else
			self:statement(item)
		end
	end
	self.pending = {}
	self.indent = self.indent - 1
end

---@param item lush.ir.Statement
---@return nil
function Writer:statement(item)
	local dialect, op = self.dialect, item.statement
	if op == "variable" and item.root then
		local text = item.value and self:expression(item.value, BITS)
		self:flush()
		self:line(dialect:variable(self:nameOf(item.root), item.root.type, text))
	elseif op == "store" and item.place and item.value then
		local value = self:expression(item.value, BITS)
		local place = self:place(item.place)
		self:flush()
		self:line(place .. " = " .. value .. ";")
	elseif op == "write" and item.texture and item.at and item.value then
		local at, value = self:expression(item.at, BITS), self:expression(item.value, BITS)
		self:flush()
		self:line(dialect:write(self, item.texture, at, value))
	elseif op == "if" and item.condition then
		local condition = self:expression(item.condition, BITS)
		self:flush()
		self:line("if (" .. condition .. ") {")
		self:block(item.body)
		if #item.otherwise > 0 then
			self:line("} else {")
			self:block(item.otherwise)
		end
		self:line("}")
	elseif op == "for" and item.index and item.from and item.to then
		local from, to = self:expression(item.from, BITS), self:atom(item.to)
		self:flush()
		local name = self.names:take(item.index.label or "index")
		self.named[item.index] = name
		self:line(string.format("for (%s %s %s %s; %s += %s) {", dialect:variable(name, item.index.type, from), name,
			item.step > 0 and "<=" or ">=", to, name, dialect:constant(item.index.type, item.step)))
		self:block(item.body)
		self:line("}")
	elseif op == "loop" then
		self:flush()
		self:line(dialect.loop)
		self:block(item.body)
		self:line("}")
	elseif op == "return" then
		self:finish(item.value)
	elseif op == "discard" then
		self:flush()
		self:line("discard;")
		-- WGSL goes on after a discard, and wants a result from every path.
		if self.func.returnType then
			self:line("return " .. dialect:typeName(self.func.returnType) .. "();")
		end
	else
		self:line(op .. ";")
	end
end

---@param value lush.ir.Node?
---@return nil
function Writer:finish(value)
	if value then
		self:line("return " .. self:expression(value, BITS) .. ";")
	else
		self:line(self.func == self.module.main and self.dialect.finish or "return;")
	end
end

---@param func lush.ir.Function
---@return nil
function Writer:helper(func)
	---@type string[]
	local parameters = {}
	for index, parameter in ipairs(func.parameters) do
		local name = self.names:take(parameter.label or "argument")
		self.named[parameter] = name
		parameters[index] = self.dialect:parameter(name, parameter.type)
	end
	self.func = func
	self:line("")
	self:line(self.dialect:signature(self:nameOf(func), parameters, func.returnType) .. " {")
	self:block(func.body)
	self:line("}")
end

local text = {}

---@param dialect lush.Dialect
---@param module lush.ir.Module
---@return lush.Writer
function text.new(dialect, module)
	---@type lush.Writer
	local writer = {
		dialect = dialect, module = module, names = names.new(), lines = {}, indent = 0, named = {}, rootNames = {},
		pending = {}, isWaiting = {}, func = module.main,
	}
	return setmetatable(writer, Writer)
end

--- A number as text that reads back as the same 32-bit float.
---@param value number
---@return string
function text.float(value)
	if value ~= value or value == math.huge or value == -math.huge then
		error("lush: a shader cannot have the constant " .. tostring(value), 0)
	end
	local short = string.format("%.9g", value)
	for digits = 6, 8 do
		local shorter = string.format("%." .. digits .. "g", value)
		if tonumber(shorter) == value then
			short = shorter
			break
		end
	end
	return short:find("[%.e]") and short or short .. ".0"
end

--- The structs of the module's buffers, every one after the ones it contains.
---@param module lush.ir.Module
---@return { type: lush.ir.Type, rule: lush.LayoutRule }[]
function text.structs(module)
	---@type { type: lush.ir.Type, rule: lush.LayoutRule }[]
	local list = {}
	---@type table<lush.ir.Type, boolean>, table<lush.ir.Type, boolean>
	local uniform, storage = {}, {}
	---@param held lush.ir.Type
	---@param rule lush.LayoutRule
	---@return nil
	local function visit(held, rule)
		if held.element and held.kind == "array" then return visit(held.element, rule) end
		local seen = rule == "std140" and uniform or storage
		if not held.fields or seen[held] then return end
		seen[held] = true
		for _, field in ipairs(held.fields) do visit(field.type, rule) end
		list[#list + 1] = { type = held, rule = rule }
	end
	for _, binding in ipairs(module.bindings) do
		if binding.root then visit(binding.type, binding.kind == "uniform" and "std140" or "std430") end
	end
	return list
end

return text
