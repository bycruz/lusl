--- Where the fields of a buffer are, by the rules of GLSL: std140 for uniform buffers, std430 for
--- storage buffers. WGSL and C get the same offsets with explicit padding.

local types = require("lush.types")

---@alias lush.LayoutRule "std140"|"std430"

---@class lush.LayoutField
---@field name string
---@field type lush.ir.Type
---@field offset integer
---@field size integer

---@class lush.Layout
---@field size integer 0 for an array whose length the buffer decides
---@field align integer
---@field stride integer from one element of an array, or column of a matrix, to the next; else 0
---@field fields lush.LayoutField[]

local layout = {}

---@param value integer
---@param align integer
---@return integer
local function roundUp(value, align)
	return math.ceil(value / align) * align
end

--- The layout C gives the same declaration: everything here is made of four bytes, so nothing needs
--- padding.
---@param held lush.ir.Type
---@return integer size
local function sizeInC(held)
	if held.kind == "matrix" then return 16 * held.size end
	if held.element then return sizeInC(held.element) * (held.count or 0) end
	if not held.fields then return 4 * held.size end
	local size = 0
	for _, field in ipairs(held.fields) do size = size + sizeInC(field.type) end
	return size
end

---@param held lush.ir.Type
---@param element lush.ir.Type
---@param rule lush.LayoutRule
---@return lush.Layout
local function ofArray(held, element, rule)
	local inner = layout.of(element, rule)
	local align = math.max(inner.align, rule == "std140" and 16 or 1)
	local stride = roundUp(inner.size, align)
	if element.isFixed and stride ~= sizeInC(element) then
		error(string.format("lush: `%s` is %d bytes as declared, and %s needs %d for each in an array", element.name,
			sizeInC(element), rule, stride), 0)
	end
	return { size = stride * (held.count or 0), align = align, stride = stride, fields = {} }
end

---@param held lush.ir.Type
---@param rule lush.LayoutRule
---@return lush.Layout
function layout.of(held, rule)
	if held.scalar == "bool" or held.kind == "texture" or held.kind == "sampler" or held.kind == "storageTexture" then
		error("lush: a buffer cannot hold " .. held.name, 0)
	end
	if held.kind == "matrix" then return { size = 16 * held.size, align = 16, stride = 16, fields = {} } end
	if held.element then return ofArray(held, held.element, rule) end
	if not held.fields then
		return { size = 4 * held.size, align = held.size == 3 and 16 or 4 * held.size, stride = 0, fields = {} }
	end

	---@type lush.LayoutField[]
	local fields = {}
	local offset, declared, align = 0, 0, rule == "std140" and 16 or 1
	for index, field in ipairs(held.fields) do
		local inner = layout.of(field.type, rule)
		offset = roundUp(offset, inner.align)
		if held.isFixed and (offset ~= declared or inner.size ~= sizeInC(field.type)) then
			error(string.format("lush: `%s` of `%s` is %d bytes at %d as declared, and %s needs %d at %d", field.name, held.name,
				sizeInC(field.type), declared, rule, inner.size, offset), 0)
		end
		align = math.max(align, inner.align)
		fields[index] = { name = field.name, type = field.type, offset = offset, size = inner.size }
		offset = offset + inner.size
		declared = declared + sizeInC(field.type)
	end
	return { size = roundUp(offset, align), align = align, stride = 0, fields = fields }
end

---@class lush.PackedField: lush.ir.Field
---@field align integer
---@field size integer

--- Orders fields so that they leave few holes under a rule: always the largest one which fits where
--- the last one ended, so a number goes into the four bytes after a vec3. Ties go by name, never by
--- the order of `pairs`, which can be another one in every process.
---@param fields table<string, lush.ir.Type>
---@param rule lush.LayoutRule
---@return lush.ir.Field[]
local function pack(fields, rule)
	---@type lush.PackedField[]
	local waiting = {}
	---@type lush.PackedField?
	local open
	for name, held in pairs(fields) do
		local inner = layout.of(held, rule)
		local field = { name = name, type = held, align = inner.align, size = inner.size }
		if not types.isOpen(held) then
			waiting[#waiting + 1] = field
		elseif open then
			error(string.format("lush: only one of `%s` and `%s` can be without a length", open.name, name), 0)
		else
			open = field
		end
	end
	table.sort(waiting, function(left, right)
		if left.align ~= right.align then return left.align > right.align end
		if left.size ~= right.size then return left.size > right.size end
		return left.name < right.name
	end)

	---@type lush.ir.Field[]
	local ordered = {}
	local offset = 0
	while #waiting > 0 do
		local picked = 1
		for index = #waiting, 1, -1 do
			if offset % waiting[index].align == 0 then picked = index end
		end
		local field = table.remove(waiting, picked)
		offset = roundUp(offset, field.align) + field.size
		ordered[#ordered + 1] = { name = field.name, type = field.type }
	end
	if open then ordered[#ordered + 1] = { name = open.name, type = open.type } end
	return ordered
end

---@param struct string
---@param fields table<string, lush.ir.Type>
---@param order string[]
---@return lush.ir.Field[]
local function declaredOrder(struct, fields, order)
	---@type lush.ir.Field[]
	local ordered = {}
	---@type table<string, boolean>
	local seen = {}
	for index, name in ipairs(order) do
		local held = fields[name]
		if not held or seen[name] then
			error(string.format("lush: the order of `%s` has `%s`, which is not a field or there twice", struct, name), 0)
		end
		if types.isOpen(held) and index < #order then
			error(string.format("lush: `%s` of `%s` has no length, so it has to be last", name, struct), 0)
		end
		seen[name] = true
		ordered[index] = { name = name, type = held }
	end
	for name in pairs(fields) do
		if not seen[name] then error(string.format("lush: the order of `%s` does not have all of its fields", struct), 0) end
	end
	return ordered
end

--- A struct whose fields are where they need the least room, or in the order given.
---@param name string
---@param fields table<string, lush.ir.Type>
---@param order string[]?
---@return lush.ir.Type
function layout.struct(name, fields, order)
	if order then
		local fixed = types.struct(name, declaredOrder(name, fields, order))
		fixed.isFixed = true
		return fixed
	end
	-- One order serves both rules. They only disagree about arrays and structs in it.
	local first, second = types.struct(name, pack(fields, "std140")), types.struct(name, pack(fields, "std430"))
	---@param held lush.ir.Type
	---@return integer
	local function cost(held) return layout.of(held, "std140").size + layout.of(held, "std430").size end
	return cost(second) < cost(first) and second or first
end

---@type table<string, string>
local C_SCALARS = { float = "float", int = "int32_t", uint = "uint32_t" }

--- The C declaration of a type, `%s` being where a name goes.
---@param held lush.ir.Type
---@param rule lush.LayoutRule
---@return string
function layout.declare(held, rule)
	local scalar = C_SCALARS[held.scalar] or error("lush: a buffer cannot hold " .. held.name, 0)
	if held.kind == "scalar" then return scalar .. " %s" end
	if held.kind == "vector" then return string.format("%s %%s[%d]", scalar, held.size) end
	if held.kind == "matrix" then
		if held.size == 4 then return "float %s[16]" end
		return string.format("float %%s[%d][4]", held.size)
	end
	if held.element then
		local count = held.count or error("lush: " .. held.name .. " has no length to make a C type of", 0)
		local inner = held.element
		if inner.kind == "scalar" or inner.kind == "vector" then
			local wide = layout.of(held, rule).stride / 4
			if wide > 1 then return string.format("%s %%s[%d][%d]", scalar, count, wide) end
		end
		return (layout.declare(inner, rule):gsub("%%s", "%%s[" .. count .. "]", 1))
	end

	local whole = layout.of(held, rule)
	local parts, offset, padding = {}, 0, 0
	---@param to integer
	---@return nil
	local function pad(to)
		if to > offset then
			parts[#parts + 1] = string.format("uint32_t _pad%d[%d];", padding, (to - offset) / 4)
			padding = padding + 1
		end
	end
	for _, field in ipairs(whole.fields) do
		pad(field.offset)
		parts[#parts + 1] = string.format(layout.declare(field.type, rule), field.name) .. ";"
		offset = field.offset + field.size
	end
	pad(whole.size)
	return "struct { " .. table.concat(parts, " ") .. " } %s"
end

return layout
