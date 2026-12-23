--- What the checker finds in `tests/fixtures/mistakes.lua`, in a package that depends on lush.
--- `lye.json` leaves the file out of the check of lush itself.

local test = require("lde-test")
local tools = require("tests.fixtures.tools")

local PATH = "tests/fixtures/mistakes.lua"

local probe = io.popen("lye --version 2>/dev/null")
local hasLye = probe ~= nil and (probe:read("*a") or "") ~= ""
if probe then probe:close() end

test.skipIf(not hasLye)("lye finds every mistake, and nothing else", function()
	---@type table<integer, boolean>
	local expected = {}
	local line = 0
	for text in tools.read(PATH):gmatch("([^\n]*)\n") do
		line = line + 1
		expected[line] = text:find("%-%-!$") ~= nil
	end

	local directory = tools.write("lye.json", '{ "strict": true }'):match("^(.*)/")
	tools.write("lde.json", '{ "name": "app", "version": "0.1.0" }')
	tools.write("mistakes.lua", tools.read(PATH))
	os.execute(string.format("mkdir -p '%s/target' && ln -sfn \"$PWD/src\" '%s/target/lush'", directory, directory))
	local pipe = assert(io.popen(string.format("cd '%s' && LYE_AUTO_SYNC=off lye check --cold mistakes.lua 2>&1", directory)))
	local output = pipe:read("*a") or ""
	pipe:close()
	---@type table<integer, boolean>
	local found = {}
	for at in output:gmatch("mistakes%.lua:(%d+):%d+: error") do found[tonumber(at) or 0] = true end
	for at = 1, line do
		test.equal(found[at] == true, expected[at], string.format("line %d of %s\n%s", at, PATH, output))
	end
end)
