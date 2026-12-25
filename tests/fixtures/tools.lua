--- The tools which say whether what lush writes is right. lush itself needs none of them.

local ffi = require("ffi")

ffi.cdef [[
	int getpid(void);
	typedef struct { size_t line, column, index; } lush_spv_position;
	typedef struct { lush_spv_position position; char *error; bool isTextSource; } lush_spv_diagnostic;
	void *spvContextCreate(int environment);
	void spvContextDestroy(void *context);
	int spvValidateBinary(void *context, const uint32_t *words, size_t count, lush_spv_diagnostic **diagnostic);
	void spvDiagnosticDestroy(lush_spv_diagnostic *diagnostic);
]]

local tools = {}

-- The test files run at the same time, each in its own process.
local directory = string.format("%s/lush-tests-%d", os.getenv("TMPDIR") or "/tmp", ffi.C.getpid())
os.execute("mkdir -p '" .. directory .. "'")

---@param path string
---@return string
function tools.read(path)
	local file = assert(io.open(path, "rb"))
	local text = file:read("*a")
	file:close()
	return assert(text)
end

---@param name string
---@param text string
---@return string path
function tools.write(name, text)
	local path = directory .. "/" .. name
	local file = assert(io.open(path, "wb"))
	file:write(text)
	file:close()
	return path
end

--- Compiles GLSL to SPIR-V with glslc.
---@param source string
---@param stage "vertex"|"fragment"|"compute"
---@param isOpenGl boolean?
---@return string
function tools.glslc(source, stage, isOpenGl)
	local path = tools.write(stage .. ".glsl", source)
	os.remove(path .. ".spv")
	local command = string.format("glslc %s -fshader-stage=%s '%s' -o '%s.spv' 2>&1",
		isOpenGl and "--target-env=opengl4.5" or "", stage, path, path)
	local pipe = assert(io.popen(command))
	local output = pipe:read("*a") or ""
	pipe:close()
	local made = io.open(path .. ".spv", "rb")
	if not made then error("glslc refused this:\n" .. output .. "\n" .. source) end
	made:close()
	return tools.read(path .. ".spv")
end

-- Some distributions package the library of SPIRV-Tools, and others only its programs.
local hasLibrary, library = pcall(ffi.load, "SPIRV-Tools-shared") ---@cast library ffi.namespace*

--- What is wrong with a SPIR-V module by the validator of SPIRV-Tools, for Vulkan 1.0.
---@param binary string
---@return string? problem
function tools.validate(binary)
	if not hasLibrary then
		local path = tools.write("module.spv", binary)
		local pipe = assert(io.popen(string.format("spirv-val --target-env vulkan1.0 '%s' 2>&1 || echo 'spirv-val failed'", path)))
		local output = pipe:read("*a") or ""
		pipe:close()
		return output ~= "" and output or nil
	end
	local count = #binary / 4
	local words = ffi.new("uint32_t[?]", count)
	ffi.copy(words, binary, #binary)
	local context = library.spvContextCreate(1)
	local diagnostic = ffi.new("lush_spv_diagnostic *[1]")
	local code = library.spvValidateBinary(context, words, count, diagnostic)
	local problem
	if code ~= 0 then
		problem = ffi.string(diagnostic[0].error)
		library.spvDiagnosticDestroy(diagnostic[0])
	end
	library.spvContextDestroy(context)
	return problem
end

return tools
