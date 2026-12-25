# lusl

Shaders written in Lua, once, for every backend of [hood](https://github.com/bycruz/hood): WGSL, GLSL 450 for Vulkan,
GLSL 430 for OpenGL, and SPIR-V.

```lua
local S = require("lusl")

local Camera = S.struct("Camera", { viewProj = S.mat4, eyePos = S.vec3, time = S.float })

local shader = S.shader({
	name = "fog",
	bindings = {
		cam = S.uniform(0, 0, Camera),
		albedo = S.texture2D(0, 1),
		smooth = S.sampler(0, 2),
	},
	inputs = { pos = S.location(0, S.vec3), uv = S.location(1, S.vec2) },
	varyings = { vUv = S.vec2, vPos = S.vec3 },
	outputs = { color = S.location(0, S.vec4) },

	vertex = function(io)
		io.position = io.cam.viewProj * S.vec4(io.pos, 1)
		io.vUv = io.uv
		io.vPos = io.pos
	end,

	fragment = function(io)
		local texel = S.sample(io.albedo, io.smooth, io.vUv)
		local distance = S.length(io.cam.eyePos - io.vPos)
		if distance > 10 then
			texel.rgb = S.mix(texel.rgb, S.vec3(0.5), S.min((distance - 10) / 20, 1))
		end
		io.color = texel
	end,
})

local wgsl = shader:emit("fragment", "wgsl") -- or "glsl450", "glsl430", "spirv"
```

- **It is Lua.** `if`, `for`, `while`, `break`, `continue`, early returns, `and`/`or`, local variables and helper
  functions work as they are. lusl reads the bytecode of the function, so it needs no source files, no build step and no
  other program: it also runs on a phone and in a web page.
- **It is typed.** [lye](https://github.com/lye-org/lye) knows the fields of `io` and their types from the tables above
  them. A wrong name, swizzle, argument or output is an error in the editor.
- **It says where.** ``fog.lua:26: lusl: fragment shader of `fog`: `*` does not take vec2 and vec3``

## What to know

- `io` has everything: bindings, what the stage reads, and what it writes. A varying is written in `vertex` and read in
  `fragment`; lusl gives it a location. Built-in values are there too: `position`, `vertexIndex`, `instanceIndex`,
  `fragCoord`, `frontFacing`, `fragDepth`, and `globalId`, `localId`, `groupId`, `localIndex` in `compute`.
- Vectors are values. Writing a component of a local vector does not change where it came from.
- Lists in Lua start at 1. Arrays in buffers start at 0, as C arrays do in LuaJIT.
- `/` always divides with a fraction, and an int becomes a float where it meets one. Nothing else converts by itself.
- What is known while compiling is gone from the shader: `if QUALITY > 1 then` leaves one branch.
- A helper function can return several values: `local distance, colour = scene(at)`.
- Helper functions inside of `main` see `io`. Other locals of `main` have to be passed as parameters.
- `*` of two matrices has the wrong type in the checker. Use `S.mul(a, b)`.

## Data for buffers

lusl decides where the fields of a struct are, and leaves few holes. Write to them by name, through the C type it makes.
Do not initialise that type with a list of values: the order is not the one in your source.

```lua
local camera = S.ctype(Camera, "std140")() -- std140 for S.uniform, std430 for S.storage
camera.time = 1.5
camera.eyePos[0] = 3
queue:writeBuffer(buffer, ffi.sizeof(camera), camera)
```

For a layout that is given by something else, name the fields in its order. It is an error if a buffer cannot have it.

```lua
local Draw = S.struct("Draw", { count = S.uint, first = S.uint, base = S.int }, { "count", "first", "base" })
```

## State

A prototype. `examples/wonderland.lua` is the shader of wonderland, and draws the same pixels as the original.
[docs/design.md](docs/design.md) has the reasons and what is missing.

`lde test` needs `glslc`, SPIRV-Tools and a Vulkan device. The test of WGSL is skipped without a browser
(`LUSL_PLAYWRIGHT`, see `tests/wgsl.test.lua`).
