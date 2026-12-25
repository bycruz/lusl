--- A compute shader with every kind of binding, layout and statement, for the validators.

local S = require("lusl")

local Particle = S.struct("Particle", { pos = S.vec3, mass = S.float, velocity = S.vec3, id = S.uint })
local Particles = S.array(Particle)
local Weights, Offsets = S.array(S.float, 4), S.array(S.vec2, 3)
local Inner = S.struct("Inner", { amount = S.float, side = S.vec2 })
local Params = S.struct("Params", {
	delta = S.float, count = S.int, weights = Weights, offsets = Offsets, basis = S.mat3, inner = Inner,
})
local Alive = S.struct("Alive", { count = S.uint, items = Particles })

---@param value number
---@return number
local function square(value) return value * value end

return S.shader({
	name = "everything",
	workgroupSize = { 8, 4, 1 },
	bindings = {
		params = S.uniform(0, 0, Params),
		source = S.storage(0, 1, Particles),
		alive = S.readWrite(0, 2, Alive),
		image = S.storageTexture2D(0, 3, "rgba8unorm"),
		picture = S.texture2D(1, 0),
		pictureSampler = S.sampler(1, 1),
		raw = S.readWrite(1, 2, S.array(S.uint)),
	},
	compute = function(io)
		local index = io.globalId.x
		if index >= S.arrayLength(io.source) then return end

		local particle = io.source[index]
		local velocity = particle.velocity
		local force = S.vec3(0)
		for at = 0, 3 do
			if at == 2 then continue end
			force = force + velocity * io.params.weights[at]
			if S.length(force) > 10 then break end
		end
		velocity.x += io.params.offsets[1].y
		velocity = io.params.basis * velocity

		io.alive.items[index].pos = particle.pos + (velocity + force) * io.params.delta
		io.alive.items[index].velocity.y *= 0.5
		io.alive.items[index + 1] = {
			pos = particle.pos, mass = square(particle.mass), velocity = -velocity, id = particle.id + 1,
		}
		io.alive.count = io.alive.count + 1

		local size = S.textureSize(io.image)
		local texel = S.ivec2(index % size.x, S.clamp(io.params.count, 0, size.y - 1))
		local list = { velocity.x, velocity.y, 3 }
		local colour = S.sampleLevel(io.picture, io.pictureSampler, S.vec2(texel) / S.vec2(size), 0)
			+ S.fetch(io.picture, texel, 0)
		S.write(io.image, texel, S.vec4(colour.rgb, list[texel.y % 3 + 1] or 0))

		io.raw[index] = (io.raw[index] & 255) | (particle.id << 8) ~ 3
		local cell = S.floor(S.vec2(io.globalId.xy) / 8) + S.floor(S.vec2(io.globalId.xy) / 3) + S.vec2((texel - 5) % 3 + texel % 4 + texel % S.ivec2(3, 5))
		io.raw[index] = S.uint(cell.x + cell.y) + S.uint(bit.band(index + 3, 6)) + S.uint(S.floor(particle.id / 3)) + particle.id % 3
		local bent = S.mul(io.params.basis, io.params.basis) + io.params.basis * 0.5 - io.params.basis
		io.alive.items[index].mass = S.length(bent * velocity) ^ 0.5
		local isOdd = index % 2 == 1
		if isOdd and S.sampleLevel(io.picture, io.pictureSampler, S.vec2(0.5), 0).a > 0.5 or particle.mass > 4 then
			io.raw[0] = 1
		elseif not isOdd then
			io.raw[0] = S.uint(io.params.inner.side.x ^ 2 + io.params.inner.amount)
		end
	end,
})
