--- Seconds on a clock which only goes forwards.

local ffi = require("ffi")

if jit.arch == "wasm32" then
	local web = require("web") --[[@as { now: fun(): number }]]
	---@return number
	return function() return web.now() / 1000 end
end

if ffi.os == "Windows" then
	ffi.cdef [[
		int QueryPerformanceCounter(int64_t *count);
		int QueryPerformanceFrequency(int64_t *frequency);
	]]
	local value = ffi.new("int64_t[1]")
	ffi.C.QueryPerformanceFrequency(value)
	local frequency = tonumber(value[0]) or 1
	---@return number
	return function()
		ffi.C.QueryPerformanceCounter(value)
		return (tonumber(value[0]) or 0) / frequency
	end
end

ffi.cdef [[
	struct lusl_time { long seconds; long nanoseconds; };
	int lusl_clock(int clock, struct lusl_time *time) __asm__("clock_gettime");
]]
local MONOTONIC = ffi.os == "OSX" and 6 or 1
local now = ffi.new("struct lusl_time")

---@return number
return function()
	ffi.C.lusl_clock(MONOTONIC, now)
	return (tonumber(now.seconds) or 0) + (tonumber(now.nanoseconds) or 0) / 1e9
end
