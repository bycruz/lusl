--- Compiles one stage: its `main` and every function that calls, each once per kind of arguments.

local bytecode = require("lusl.bytecode")
local fault = require("lusl.fault")
local frame = require("lusl.frame")
local ir = require("lusl.ir")
local memory = require("lusl.memory")
local ops = require("lusl.ops")
local values = require("lusl.values")

---@alias lusl.Stage "vertex"|"fragment"|"compute"

---@class lusl.Compiled
---@field callee unknown
---@field signature unknown[]
---@field func lusl.ir.Function
---@field isDone boolean

---@class lusl.ModuleBuilder
---@field stage lusl.Stage
---@field main lusl.ir.Function
---@field functions lusl.ir.Function[]
---@field constants lusl.ir.Root[]
---@field constantOf table<unknown, lusl.ir.Root>
---@field names table<unknown, string> of helpers and lists, from the variables they are in
---@field compiled lusl.Compiled[]
---@field regionCount integer
---@field frame lusl.Frame? where it is right now, for the message of an error
---@field at integer
local Builder = {}
Builder.__index = Builder

---@param name string
---@return lusl.ir.Function
local function newFunction(name)
	return { name = name, parameters = {}, body = {}, hasEffect = false, hasBareReturn = false }
end

--- A number no other branch has.
---@return integer
function Builder:region()
	self.regionCount = self.regionCount + 1
	return self.regionCount
end

--- A list of constants every function can index.
---@param list table<unknown, unknown>
---@param name string
---@param array lusl.ir.Node?
---@return lusl.ir.Root
function Builder:constant(list, name, array)
	local held = self.constantOf[list]
	if held then return held end
	array = array or values.array({}, list)
	held = { kind = "constant", name = name, type = array.type, isWritable = false, value = array }
	self.constantOf[list] = held
	self.constants[#self.constants + 1] = held
	return held
end

--- What tells two calls of a function apart: the types of the values, and everything else itself.
---@param arg unknown
---@param index integer
---@return unknown
local function signatureOf(arg, index)
	if ops.isOperand(arg) then return ops.typeOf(arg) end
	if values.isReference(arg) and not ir.isFixed(arg.place) then
		fault.raise("argument %d is a part of a buffer, pass its fields", index)
	end
	if values.isRecord(arg) then
		for _, held in pairs(arg.fields) do
			if ir.isNode(held) then fault.raise("argument %d is a table, pass its fields", index) end
		end
	end
	return arg
end

---@param callee unknown
---@param signature unknown[]
---@return lusl.Compiled?
function Builder:find(callee, signature)
	for _, held in ipairs(self.compiled) do
		local isSame = held.callee == callee and #held.signature == #signature
		for index = 1, #signature do isSame = isSame and held.signature[index] == signature[index] end
		if isSame then return held end
	end
	return nil
end

---@param prototype lusl.Prototype
---@param callee function|lusl.Closure
---@param func lusl.ir.Function
---@param args unknown[]
---@return nil
function Builder:compile(prototype, callee, func, args)
	repeat
		func.body, func.parameters = {}, {}
		local made = frame.new(self, prototype, func, callee)
		for index = 1, prototype.parameterCount do
			local arg = args[index]
			if ops.isOperand(arg) then
				local parameter = ir.node("name", ops.typeOf(arg))
				parameter.label = bytecode.localName(prototype, index - 1, 1) or "argument"
				func.parameters[#func.parameters + 1] = parameter
				arg = parameter
			end
			made.state[index - 1] = arg == nil and values.NIL or arg
		end
		made:run(1, nil, made.state, func.body)
	until not made.isStale
	local last = func.body[#func.body]
	if last and not last.isNode and last.statement == "return" and not last.value then func.body[#func.body] = nil end
	if func.returnType and func.hasBareReturn then fault.raise("not every path of `%s` returns a value", func.name) end
	ir.countUses(func)
end

---@param callee function|lusl.Closure
---@param prototype lusl.Prototype
---@param args unknown[]
---@param block lusl.ir.Block
---@return unknown[] results
function Builder:invoke(callee, prototype, args, block)
	---@type unknown[], lusl.ir.Node[]
	local signature, nodes = {}, {}
	for index = 1, prototype.parameterCount do
		local arg = args[index]
		if arg == nil then arg = values.NIL end
		signature[index] = signatureOf(arg, index)
		if ops.isOperand(arg) then nodes[#nodes + 1] = ops.lift(arg) end
	end

	local key = values.isClosure(callee) and prototype or callee
	local held = self:find(key, signature)
	local caller = self.frame
	if not held then
		local name = values.isClosure(callee) and callee.name or self.names[callee] or "helper"
		held = { callee = key, signature = signature, func = newFunction(name), isDone = false }
		self.compiled[#self.compiled + 1] = held
		self:compile(prototype, callee, held.func, args)
		held.isDone = true
		self.functions[#self.functions + 1] = held.func
	elseif not held.isDone then
		fault.raise("`%s` calls itself, which shaders cannot do", held.func.name)
	end
	if held.func.hasEffect and caller then caller.func.hasEffect = true end

	local node = ir.node("invoke", held.func.returnType or ops.typeOf(true), nodes)
	node.callee = held.func
	ops.add(block, node)
	local result = held.func.returnType
	if not result then return {} end
	if not result.isResults then return { node } end
	node.label = "results"
	---@type lusl.ir.Node[]
	local results = {}
	for index, field in ipairs(result.fields or {}) do
		local part = ir.node("result", field.type, { node })
		part.components = { index }
		results[index] = ops.add(block, part)
	end
	return results
end

local module = {}

--- Adds the shader and the line to a mistake.
---@param builder lusl.ModuleBuilder
---@param name string
---@param message string
---@return string
local function describe(builder, name, message)
	local where = ""
	if builder.frame then
		local prototype = builder.frame.prototype
		local line = prototype.lines[builder.at]
		where = prototype.source:gsub("^[@=]", "") .. ":" .. (line or "?") .. ": "
	end
	return string.format("%slusl: %s shader of `%s`: %s", where, builder.stage, name, message)
end

---@param name string
---@param stage lusl.Stage
---@param main function
---@param io lusl.Io
---@return lusl.ModuleBuilder
function module.build(name, stage, main, io)
	---@type lusl.ModuleBuilder
	local builder = setmetatable({
		stage = stage, main = newFunction("main"), functions = {}, constants = {}, constantOf = {}, names = {},
		compiled = {}, regionCount = 0, at = 1,
	}, Builder)
	---@param problem unknown
	---@return string
	local function explain(problem)
		if fault.is(problem) then return describe(builder, name, problem.message) end
		return describe(builder, name, debug.traceback("internal error: " .. tostring(problem)))
	end
	local isOk, problem = xpcall(function()
		builder:compile(bytecode.read(main), main, builder.main, { io })
	end, explain)
	if not isOk then error(tostring(problem), 0) end
	---@type lusl.ir.Function[]
	local functions = {}
	for index, func in ipairs(builder.functions) do functions[index] = func end
	functions[#functions + 1] = builder.main
	memory.keep(functions)
	return builder
end

return module
