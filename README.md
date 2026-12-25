# lusl

Write shaders in Lua. Run them on Vulkan, OpenGL and WebGPU.

```lua
local S = require("lusl")

local glow = S.shader({
	bindings = { time = S.uniform(0, 0, S.float) },
	inputs = { pos = S.location(0, S.vec2) },
	varyings = { at = S.vec2 },
	outputs = { color = S.location(0, S.vec4) },

	vertex = function(io)
		io.position = S.vec4(io.pos, 0, 1)
		io.at = io.pos
	end,

	fragment = function(io)
		local ring = S.abs(S.length(io.at) - 0.5 - S.sin(io.time) * 0.1)
		io.color = S.vec4(S.vec3(0.2, 0.6, 1) * 0.02 / ring, 1)
	end,
})

glow:emit("fragment", "spirv") -- or "wgsl", "glsl450", "glsl430"
```

lusl reads the bytecode of the function and writes the shader. What you write, and what it makes of it:

<table>
<tr><th>Lua</th><th>WGSL</th></tr>
<tr><td>

```lua
compute = function(io)
	local index = io.globalId.x
	local ball = io.balls[index]
	ball.speed.y -= 9.8 * io.delta
	ball.pos += ball.speed * io.delta
	if ball.pos.y < 0 then
		ball.pos.y = 0
		ball.speed *= S.vec3(0.9, -0.6, 0.9)
	end
end
```

</td><td>

```wgsl
fn main(stage: Input) {
	input = stage;
	let index = vec3i(input.globalId).x;
	var speed: vec3f = balls[index].speed;
	var pos: vec3f = balls[index].pos;
	let value = speed;
	speed = vec3f(value.x, value.y - 9.8 * delta, value.z);
	pos = pos + speed * delta;
	if (pos.y < 0.0) {
		let value_2 = pos;
		pos = vec3f(value_2.x, 0.0, value_2.z);
		speed = speed * vec3f(0.9, -0.6, 0.9);
	}
	balls[index].speed = speed;
	balls[index].pos = pos;
}
```

</td></tr>
</table>

- **Real Lua.** `if`, loops, early returns, local variables, helper functions, modules.
- **Type checked.** [lye](https://github.com/lye-org/lye) finds a wrong field, swizzle or argument in your editor.
- **As fast as by hand.** Drivers make [the same machine code](docs/design.md#speed) of it as of handwritten GLSL.
- **No tools to install.** It is plain Lua, so it also compiles shaders on a phone or in a web page.

## Installation

Use this package with the [lde](https://lde.sh/) package manager.

```bash
lde add lusl
```

## Targets

| Target      | For                                     |
| ----------- | --------------------------------------- |
| `"spirv"`   | Vulkan                                  |
| `"glsl450"` | Vulkan, through a compiler like `glslc` |
| `"glsl430"` | OpenGL 4.3+                             |
| `"wgsl"`    | WebGPU                                  |

## Writing a shader

A shader has a `vertex` and a `fragment` function, or a `compute` function. Everything goes through `io`:

| Declared in | With                                                 | In `vertex` | In `fragment` | In `compute` |
| ----------- | ---------------------------------------------------- | ----------- | ------------- | ------------ |
| `bindings`  | `S.uniform(group, binding, type)` and the ones below | read        | read          | read         |
| `inputs`    | `S.location(0, S.vec3)`                              | read        |               |              |
| `varyings`  | `S.vec2`, or `S.flat(S.vec2)` to not interpolate     | write       | read          |              |
| `outputs`   | `S.location(0, S.vec4)`                              |             | write         |              |

These are always there:

| Stage      | Read                                           | Write       |
| ---------- | ---------------------------------------------- | ----------- |
| `vertex`   | `vertexIndex`, `instanceIndex`                 | `position`  |
| `fragment` | `fragCoord`, `frontFacing`                     | `fragDepth` |
| `compute`  | `globalId`, `localId`, `groupId`, `localIndex` |             |

### Helpers and files

A shader can call any Lua function it can reach, also one of another file.

```lua
-- noise.lua
local S = require("lusl")
local noise = {}

---@param p lusl.vec2
---@return number
function noise.hash(p)
	return S.fract(S.sin(S.dot(p, S.vec2(12.99, 78.23))) * 43758.55)
end

return noise
```

They can return several values. A function outside of the shader does not see `io`: pass what it needs.

### Buffers

```lua
local Particle = S.struct("Particle", { pos = S.vec3, life = S.float, speed = S.vec3 })

local step = S.shader({
	workgroupSize = { 64, 1, 1 },
	bindings = {
		delta = S.uniform(0, 0, S.float),
		particles = S.readWrite(0, 1, S.array(Particle)), -- S.storage only reads
	},
	compute = function(io)
		local p = io.particles[io.globalId.x]
		p.pos += p.speed * io.delta
		p.life -= io.delta
	end,
})
```

lusl orders the fields of a struct to waste little space. `S.ctype` is the C type to fill in from Lua, by name:

```lua
local particle = S.ctype(Particle, "std430")() -- "std140" for a uniform buffer
particle.life = 2
particle.pos[1] = 0.5
```

To match a layout you already have, list the fields in its order:

```lua
S.struct("Draw", { count = S.uint, first = S.uint }, { "count", "first" })
```

### Textures

```lua
bindings = {
	albedo = S.texture2D(0, 0), -- also S.texture2DArray
	smooth = S.sampler(0, 1),
	image = S.storageTexture2D(0, 2, "rgba8unorm"),
}
```

`S.sample(io.albedo, io.smooth, uv)` filters, and `S.sampleLevel` does in any stage. `S.fetch(io.albedo, texel, level)`
reads one texel, `S.write(io.image, texel, color)` writes one, and `S.textureSize` has the size.

### Functions

- **Math:** the functions of GLSL, as `S.mix`, `S.dot` or `S.normalize`. For numbers, `math.sin` and most others of
  `math` work, too.
- **Bits:** `bit.band`, `bit.bor`, `bit.bxor`, `bit.lshift` and `bit.rshift`.
- **Others:** `S.select(condition, a, b)`, `S.discard()`, `S.dpdx`, `S.dpdy`, `S.fwidth`, `S.arrayLength`.

### Good to know

- Buffers count from 0. Tables count from 1, as always.
- `/` gives a float, also for two ints.
- A condition which is known when the shader is compiled leaves no branch, as in `if QUALITY > 1 then`.
- Changing a vector in a local variable does not change where it came from.
- Use `S.mul(a, b)` for two matrices. `a * b` works, but lye gets its type wrong.

## With hood

`shader:layout()` lists the bindings for `createBindGroupLayout` of [hood](https://github.com/bycruz/hood), and `emit`
makes the source of a module:

```lua
module = { type = "spirv", source = shader:emit("fragment", "spirv") }
```

## Examples

Each opens a window with [hood](https://github.com/bycruz/hood), which gets the sources, the layouts and the bindings
from lusl. They run on Vulkan, OpenGL and in a browser.

<p align="center">
  <a href="examples/triangle"><img src="examples/triangle/prev.png" alt="A triangle" width="32%"></a>
  <a href="examples/pbr"><img src="examples/pbr/prev.png" alt="Lit spheres" width="32%"></a>
  <a href="examples/particles"><img src="examples/particles/prev.png" alt="Particles" width="32%"></a>
</p>

| Example                          | Shows                                                       |
| -------------------------------- | ----------------------------------------------------------- |
| [triangle](examples/triangle)    | The least there is: no vertex buffer, one uniform buffer    |
| [pbr](examples/pbr)              | Lights, a texture, depth, and a shader in two files         |
| [particles](examples/particles)  | A compute shader and a drawing shader which share a buffer  |

```bash
lde run -C examples/particles                 # BACKEND=opengl picks a backend
lde run -C examples/particles --target web
```

[docs/design.md](docs/design.md) explains how it works and what is missing, like atomics, cube maps and shadow samplers.

## Development

```bash
lde test       # needs glslc, SPIRV-Tools and a Vulkan device
ldx lye check
```
