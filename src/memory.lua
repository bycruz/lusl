--- Keeps what a function reads from and writes to a buffer in variables. `local p = io.particles[i]`
--- is the element itself and not a copy, so every use of `p.speed` would be another access to memory.
--- Drivers do not merge them, because they cannot tell what else the buffer is; here it is known
--- that nothing else in the function touches it, and other invocations see plain writes in no order.

local ir = require("lusl.ir")
local ops = require("lusl.ops")

---@class lusl.memory.Access
---@field place lusl.ir.Place
---@field func lusl.ir.Function

--- One value in a buffer, which a function always finds with the same indices.
---@class lusl.memory.Cell
---@field place lusl.ir.Place
---@field key string

---@class lusl.memory.Pass
---@field ids table<unknown, integer>
---@field count integer
---@field keys table<lusl.ir.Node, string>
---@field declared table<lusl.ir.Statement, boolean> the variables this made, and whether they can be read earlier
---@field hasDiscard boolean whether a helper can end the invocation
local Pass = {}
Pass.__index = Pass

---@param held unknown
---@return string
function Pass:id(held)
	if not self.ids[held] then
		self.count = self.count + 1
		self.ids[held] = self.count
	end
	return tostring(self.ids[held])
end

local REPEATABLE = { binary = true, unary = true, convert = true, swizzle = true, column = true, select = true, construct = true }

--- The same text for two nodes means the same value, wherever both are there.
---@param node lusl.ir.Node
---@return string
function Pass:keyOf(node)
	local key = self.keys[node]
	if key then return key end
	local place = node.op == "load" and node.place
	if node.op == "const" then
		key = node.type.name .. " " .. tostring(node.value)
	elseif place and not place.root.isWritable then
		key = self:pathOf(place)
	elseif REPEATABLE[node.op] then
		local parts = { node.op, node.name, node.type.name, table.concat(node.components, " ") }
		for _, arg in ipairs(node.args) do parts[#parts + 1] = self:keyOf(arg) end
		key = "(" .. table.concat(parts, ",") .. ")"
	else
		key = "#" .. self:id(node)
	end
	self.keys[node] = key
	return key
end

---@param place lusl.ir.Place
---@return string
function Pass:pathOf(place)
	local parts = { "@" .. self:id(place.root) }
	for _, step in ipairs(place.path) do
		parts[#parts + 1] = step.field and "." .. step.field.name or step.index and "[" .. self:keyOf(step.index) .. "]" or ""
	end
	return table.concat(parts)
end

--- Whether two different places in one buffer can never be the same memory.
---@param left lusl.ir.Place
---@param right lusl.ir.Place
---@return boolean
function Pass:areApart(left, right)
	for index, step in ipairs(left.path) do
		local other = right.path[index]
		if not other then return false end
		if step.field and other.field then
			if step.field ~= other.field then return true end
		elseif step.index and other.index and self:keyOf(step.index) ~= self:keyOf(other.index) then
			return step.index.op == "const" and other.index.op == "const"
		end
	end
	return false
end

---@param item lusl.ir.Node|lusl.ir.Statement
---@return lusl.ir.Place? place in a buffer the shader writes to
---@return boolean isStore
local function accessOf(item)
	local place, isStore = item.place, false
	if item.isNode then
		if item.op ~= "load" or item.uses == 0 then return nil, false end
	else
		if item.statement ~= "store" then return nil, false end
		isStore = true
	end
	if not place or place.root.kind ~= "storage" or not place.root.isWritable then return nil, false end
	return place, isStore
end

---@param block lusl.ir.Block
---@param visit fun(item: lusl.ir.Node|lusl.ir.Statement)
---@return nil
local function walk(block, visit)
	for _, item in ipairs(block) do
		visit(item)
		if not item.isNode then
			walk(item.body, visit)
			walk(item.otherwise, visit)
		end
	end
end

--- The values which can be kept: no other access to their buffer can be to the same memory.
---@param functions lusl.ir.Function[]
---@return { func: lusl.ir.Function, cell: lusl.memory.Cell }[]
function Pass:cells(functions)
	---@type { root: lusl.ir.Root, accesses: lusl.memory.Access[] }[], table<lusl.ir.Root, lusl.memory.Access[]>
	local buffers, byRoot = {}, {}
	for _, func in ipairs(functions) do
		walk(func.body, function(item)
			local place = accessOf(item)
			if not item.isNode and item.statement == "discard" and func ~= functions[#functions] then self.hasDiscard = true end
			if not place then return end
			local list = byRoot[place.root]
			if not list then
				list = {}
				byRoot[place.root] = list
				buffers[#buffers + 1] = { root = place.root, accesses = list }
			end
			list[#list + 1] = { place = place, func = func }
		end)
	end

	---@type { func: lusl.ir.Function, cell: lusl.memory.Cell }[]
	local found = {}
	for _, buffer in ipairs(buffers) do
		---@type lusl.memory.Cell[], table<string, boolean>
		local cells, seen = {}, {}
		local func, isAlone = nil, true
		for _, access in ipairs(buffer.accesses) do
			func = func or access.func
			isAlone = isAlone and func == access.func
			local key = self:pathOf(access.place)
			if not seen[key] then
				seen[key] = true
				for _, other in ipairs(cells) do isAlone = isAlone and self:areApart(other.place, access.place) end
				cells[#cells + 1] = { place = access.place, key = key }
			end
		end
		if isAlone and func then
			for _, cell in ipairs(cells) do found[#found + 1] = { func = func, cell = cell } end
		end
	end
	return found
end

---@param block lusl.ir.Block
---@param cell lusl.memory.Cell
---@param counts { loads: integer, stores: integer, isLoadedLater: boolean }
---@return nil
function Pass:tally(block, cell, counts)
	walk(block, function(item)
		local place, isStore = accessOf(item)
		if not place or self:pathOf(place) ~= cell.key then return end
		if isStore then
			counts.stores = counts.stores + 1
		else
			counts.loads = counts.loads + 1
			if counts.stores > 0 then counts.isLoadedLater = true end
		end
	end)
end

--- Puts the final value into memory.
---@param made lusl.ir.Block
---@param cell lusl.memory.Cell
---@param root lusl.ir.Root
---@return nil
local function writeBack(made, cell, root)
	local store = ir.statement("store")
	store.place, store.value = cell.place, ops.add(made, ir.load(ir.place(root)))
	made[#made + 1] = store
end

--- Redirects the accesses of a block to the variable.
---@param block lusl.ir.Block
---@param cell lusl.memory.Cell
---@param root lusl.ir.Root
---@param isLate boolean whether memory is written where the block is left, and not at every write
---@param isLast boolean whether nothing reads the variable after a write
---@param loops integer how many loops it is in, from the block the variable is in
---@return lusl.ir.Block
function Pass:redirect(block, cell, root, isLate, isLast, loops)
	---@type lusl.ir.Block
	local made = {}
	for _, item in ipairs(block) do
		local place, isStore = accessOf(item)
		if place and self:pathOf(place) == cell.key then
			if isStore and not isLate and not isLast and not item.isNode then
				local kept = ir.statement("store")
				kept.place, kept.value = place, item.value
				made[#made + 1] = kept
			end
			if not isStore or not isLast then item.place = ir.place(root) end
		elseif not item.isNode then
			local op = item.statement
			local isExit = op == "return" or op == "discard" or (loops == 0 and (op == "break" or op == "continue"))
			if isLate and isExit then writeBack(made, cell, root) end
			local inner = (op == "for" or op == "loop") and loops + 1 or loops
			if #item.body > 0 then item.body = self:redirect(item.body, cell, root, isLate, isLast, inner) end
			if #item.otherwise > 0 then item.otherwise = self:redirect(item.otherwise, cell, root, isLate, isLast, inner) end
		end
		made[#made + 1] = item
	end
	return made
end

local ENDS = { ["return"] = true, discard = true, ["break"] = true, ["continue"] = true }

--- Finds where a value is first used for certain, and keeps it in a variable from there to the end
--- of the block. Nothing is written that the shader would not have written: another invocation may
--- be the one which writes it.
---@param block lusl.ir.Block
---@param cell lusl.memory.Cell
---@return lusl.ir.Block
function Pass:keep(block, cell)
	---@type integer?
	local first
	for index, item in ipairs(block) do
		local place = accessOf(item)
		if place and self:pathOf(place) == cell.key then
			first = index
			break
		end
		if not item.isNode then
			local statement = item --[[@as lusl.ir.Statement]]
			statement.body, statement.otherwise = self:keep(item.body, cell), self:keep(item.otherwise, cell)
		end
	end
	if not first then return block end

	---@type lusl.ir.Block, lusl.ir.Block
	local made, rest = {}, {}
	---@type lusl.ir.Block
	local earliest = {}
	for index, item in ipairs(block) do
		if index < first then
			made[#made + 1] = item
			earliest[#earliest + 1] = item
		else
			rest[#rest + 1] = item
		end
	end
	local counts = { loads = 0, stores = 0, isLoadedLater = false }
	self:tally(rest, cell, counts)
	if counts.loads < 2 and counts.stores < 2 and not counts.isLoadedLater then return block end

	-- The first write says whether there is always one.
	local certain
	for index, item in ipairs(rest) do
		local inside = { loads = 0, stores = 0, isLoadedLater = false }
		self:tally({ item }, cell, inside)
		if inside.stores > 0 then
			if not item.isNode and item.statement == "store" then certain = index end
			break
		end
	end
	local isLate = certain ~= nil and counts.stores > 1 and not self.hasDiscard
	local isLast = certain ~= nil and counts.stores == 1 and not counts.isLoadedLater

	local field = cell.place.path[#cell.place.path]
	local name = field and field.field and field.field.name or cell.place.root.name
	---@type lusl.ir.Root
	local root = { kind = "variable", name = name, type = cell.place.type, isWritable = true }
	local opening = rest[1] or error("lusl: a use of a buffer is lost")
	local place, isStore = accessOf(opening)
	local declared = ir.statement("variable")
	declared.root = root
	if place and not isStore then
		local load = ops.add(made, ir.load(place))
		load.uses, declared.value = 1, load
	end
	made[#made + 1] = declared
	-- One that a branch before this wrote to has to be read after it.
	local earlier = { loads = 0, stores = 0, isLoadedLater = false }
	self:tally(earliest, cell, earlier)
	self.declared[declared] = earlier.stores == 0
	cell = { key = cell.key, place = place or cell.place }

	---@type lusl.ir.Block, lusl.ir.Block
	local before, after = {}, {}
	for index, item in ipairs(rest) do
		if certain and index < certain then before[#before + 1] = item else after[#after + 1] = item end
	end
	for _, item in ipairs(self:redirect(before, cell, root, false, false, 0)) do made[#made + 1] = item end
	for _, item in ipairs(self:redirect(after, cell, root, isLate, isLast, 0)) do made[#made + 1] = item end
	local last = made[#made]
	if isLate and not (last and not last.isNode and ENDS[last.statement]) then writeBack(made, cell, root) end
	return made
end

--- The part of a path up to its last index, which is one element, and how long that is.
---@param place lusl.ir.Place
---@return string?
---@return integer
function Pass:elementOf(place)
	local length = 0
	for index, step in ipairs(place.path) do
		if step.index then length = index end
	end
	if length == 0 then return nil, 0 end
	local whole = { root = place.root, path = { unpack(place.path, 1, length) }, type = place.type }
	return self:pathOf(whole), length
end

--- Loads the fields of an element together, where the first of them is needed. That is one trip to
--- memory instead of several, and the element is known to be there.
---@param block lusl.ir.Block
---@return lusl.ir.Block
function Pass:gather(block)
	---@type table<string, lusl.ir.Block>
	local groups = {}
	---@type (lusl.ir.Block)[]
	local made = {}
	local index = 1
	while index <= #block do
		local item = block[index] or error("lusl: a block has a hole")
		local following = block[index + 1]
		local place = accessOf(item)
		local element, length
		if place then element, length = self:elementOf(place) end
		local isOurs = item.isNode and following and not following.isNode and self.declared[following] and following.value == item
		local taken = isOurs and { item, following } or { item }
		index = index + #taken
		local group = element and groups[element]
		if group and isOurs and place then
			-- The index is computed here, but was there, too.
			local first = group[1].place --[[@as lusl.ir.Place]]
			local path = { unpack(first.path, 1, length) }
			for at = length + 1, #place.path do path[at] = place.path[at] end
			item.place = { root = place.root, path = path, type = place.type }
			for _, part in ipairs(taken) do group[#group + 1] = part end
		else
			made[#made + 1] = taken
			if element and item.isNode and not group then groups[element] = taken end
			if not item.isNode then
				item.body, item.otherwise = self:gather(item.body), self:gather(item.otherwise)
			end
		end
	end
	---@type lusl.ir.Block
	local flat = {}
	for _, part in ipairs(made) do
		for _, item in ipairs(part) do flat[#flat + 1] = item end
	end
	return flat
end

local memory = {}

---@param functions lusl.ir.Function[] main is last
---@return nil
function memory.keep(functions)
	---@type lusl.memory.Pass
	local pass = setmetatable({ ids = {}, count = 0, keys = {}, declared = {}, hasDiscard = false }, Pass)
	---@type table<lusl.ir.Function, boolean>
	local changed = {}
	for _, held in ipairs(pass:cells(functions)) do
		held.func.body = pass:keep(held.func.body, held.cell)
		changed[held.func] = true
	end
	for func in pairs(changed) do
		func.body = pass:gather(func.body)
		ir.countUses(func)
	end
end

return memory
