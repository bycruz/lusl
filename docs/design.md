# Design

## How a function becomes a shader

| | Tracing | Lua source | Bytecode |
|---|---|---|---|
| `if a > b` | no | yes | yes |
| Needs the source at run time | no | yes | no |
| Upvalues and helpers | yes | only by name | yes, `debug.getupvalue` |
| LuaJIT 3 syntax (`+=`, `?:`, `continue`) | operators only | with a new parser | for free |
| Lines in errors | yes | yes | yes, unless stripped |

**Tracing** runs the function with objects that record. For a table and a number Lua does not call `__lt` but raises an
error; for cdata it does, and turns the result into a boolean, so one run sees one branch. Running again for the other
outcome doubles the runs with every `if`: 12 in a row took 4096. The way out is `S.when`, `S.select` and `S.loop`, and a
plain `if`, `and` or `not` could still be written and be silently wrong.

**Source** has to be found first. A compiled application or a web page has no files, and two functions on one line cannot
be told apart.

**A plugin or build step** would work in a checkout only, and lye's types already reach far enough without one.

**Bytecode** is what lusl uses. `string.dump` has a versioned format (2), which is byte for byte the same in LuaJIT, lde and
lj, also in WebAssembly.

## Stages of the compiler

1. `bytecode.lua` reads the dump: instructions, constants, lines, names of locals.
2. `flow.lua` finds blocks, loops, live registers, and `and`/`or` chains.
3. `frame.lua` and `step.lua` run the instructions on values that are not there yet. A register holds a value of the shader,
   or something of compile time: a number, a table, a function, `io`. Where two paths meet with different values, the
   register becomes a variable, or a `select` if both sides are small. Loops are compiled again until the types of their
   variables hold (`local sum = 0`, and then a float).
4. A helper function is compiled once for each combination of argument types, and stays a function.
5. `ir.lua` is a tree of blocks with values that are assigned once. `emit/` writes it as text or as SPIR-V.
6. Before that, `memory.lua` keeps elements of writable buffers in variables, see below.

SPIR-V is written directly. It was the smaller part: about 900 lines. Drivers optimise it. glslc is
only used by the tests. The version is 1.0, so that every Vulkan driver takes it.

WGSL turns `derivative_uniformity` off when it samples, because GLSL and SPIR-V allow what it forbids. Inputs and outputs
are private variables there, so that helpers reach them.

## Speed

A shader should be as fast as one written by hand. Eleven pairs were compiled by the drivers of AMD and NVIDIA, and the
machine code compared: what drivers optimise themselves is not worth doing here. What they cannot do is:

- **Memory.** `local p = io.particles[i]` is the element and no copy, so `p.speed` was read and written again at every use. A
  driver cannot merge that. `memory.lua` loads each field once, all fields of an element together, and writes it once, where
  the block is left. It only does so if no other access to that buffer can be the same memory, and it never writes where the
  shader would not have: another invocation may own the element. A particle system took 1.29 ms before and 0.53 ms after,
  as by hand. This counts on two bindings never being the same buffer, as Vulkan and WebGPU do.
- **Whole numbers.** `a % 8` is `a & 7`, and `math.floor(a / 8)` is `a >> 3`. Where neither side can be negative, `%` is one
  instruction. Elsewhere it is made of a division, because the instruction for it is wrong for negative numbers in the driver
  of NVIDIA (`-3 % 5` was 3).
- **Several results.** `return distance, colour` is a struct. Drivers take it apart: a raymarcher with it has the machine code
  of one where the function was copied to each of its calls by hand.
- **Powers.** `x ^ 5` is three products, `x ^ 0.5` a square root.

## Types

What the experiments with lye 0.2.2 showed, and the difference it made to the first sketch:

- `io` is typed from tables beside the function, but only one level deep. So `vertex` and `fragment` are functions next to
  `inputs`, `varyings` and `outputs`, and not tables with their own.
- `{ [0] = { pos = S.vec3 } }` becomes a list of the last type. So everything is keyed by name, with
  `S.location(0, S.vec3)` and `S.uniform(0, 0, Camera)`.
- Outputs are assigned (`io.color = ...`) and not returned. A returned table is compared without the types of `io`, so
  `return { color = io.uv }` passes, and other errors point at the whole function.
- Scalars are plain `number`, `integer` and `boolean`, because the function never runs as Lua. That is what makes
  comparisons, `and`, `or` and `math.*` typed for free.
- Vectors have a private `kind` field, because lye compares classes by their fields. All 336 swizzles of a `vec4`, twice,
  are listed in `vectors.lua`, which `tools/vectors.lua` writes.

Not found by the checker, but by lusl when it compiles: `vec2 * vec3`, `int + uint`, writing a new field or an input, an
output nobody writes. lye gives up on a long expression which a function captures and says `any`; a long list of
constants needs `---@type lusl.vec3[]`, and array types in a large struct need a name of their own.

## Struct layout

A struct is a table by name, and lusl owns the order of its fields, as Rust does by default. It takes the largest field
that fits where the last one ended, so a number fills the four bytes after a `vec3`. Ties go by alignment, size and then
name, never by the order of `pairs`, which can change between processes. One order serves std140 and std430: the better of
the two that are best for each. An array without a length is last.

A third argument lists the fields in a declared order, for data that C code writes. Its offsets are those of C, and a
buffer whose rules need others is an error that names the field. There is no type for bytes or halves, so a struct like
wonderland's `wl_instance` stays a vertex buffer.

## How hood would use it

hood keeps taking `{ type = "spirv", source = ... }`. An application or hood itself picks the target of the backend:

```lua
local target = ({ vulkan = "spirv", opengl = "glsl430", webgpu = "wgsl" })[backend]
module = { type = ..., source = shader:emit("vertex", target) }
layout = device:createBindGroupLayout(shader:layout())
```

- `shader:layout()` has the entries of `createBindGroupLayout`. hood-webgpu would not have to parse WGSL any more.
- hood-gl has to bind a sampler to the unit of its texture. `shader:samplerPairs()` says which belong together. Groups
  follow each other in one row of numbers in OpenGL, which hood-gl does not do yet, as hood has one group.
- Compiling takes a few milliseconds. A build script can call `emit` too and ship the result.

## Missing for real use

- Atomics, workgroup variables and barriers; `mat2`, matrix inverse, boolean vectors; cube, 3D, depth and integer
  textures; more formats of storage textures; specialisation constants; interpolation other than smooth and flat.
- Whole numbers are only divided as such by a constant, and where they may be negative only by a power of two.
- Helpers return numbers, booleans and vectors, not a table, and take no part of a buffer.
- A long chain where one side samples or reads a buffer can write a block twice.
- OpenGL output is only compiled by glslc, never drawn. `instanceIndex` does not count the first instance there.
- WGSL and OpenGL have other conventions for clip space than Vulkan. lusl leaves that to hood.
- The output is not made for reading: names repeat with numbers, and `>` appears as `<` with its sides swapped.
