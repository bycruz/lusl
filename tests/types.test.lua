--- What the checker finds in `tests/fixtures/mistakes.lua`, in a package that depends on lush.
--- `lye.json` leaves the file out of the check of lush itself.

local lye = require("lye")
local test = require("lde-test")
local tools = require("tests.fixtures.tools")

local PATH = "tests/fixtures/mistakes.lua"

test.it("lye finds every mistake, and nothing else", function()
	---@type table<integer, boolean>
	local expected = {}
	local line = 0
	for text in tools.read(PATH):gmatch("([^\n]*)\n") do
		line = line + 1
		expected[line] = text:find("%-%-!$") ~= nil
	end

	local directory = tools.write("lye.json", '{ "strict": true }'):match("^(.*)/")
	tools.write("lde.json", '{ "name": "app", "version": "0.1.0" }')
	local path = tools.write("mistakes.lua", tools.read(PATH))
	os.execute(string.format("mkdir -p '%s/target' && ln -sfn \"$PWD/src\" '%s/target/lush'", directory, directory))
	local reporter = lye.report.collect() -- Of its severities, 1 is an error.
	lye.check.file(path, reporter)
	---@type table<integer, string>
	local found = {}
	for _, finding in ipairs(reporter.collect) do
		if finding.severity == 1 then found[finding.line or 0] = finding.message end
	end
	for at = 1, line do
		test.equal(found[at] ~= nil, expected[at], string.format("line %d of %s: %s", at, PATH, found[at] or "nothing found"))
	end
end)
