--- The shader wonderland draws every quad with, from its main.vert.glsl and main.frag.glsl.

local S = require("lusl")

--- What a blurred quad is sampled with: offsets in steps of the stride, and their weights, which are
--- a gaussian of them.
---@type lusl.vec3[]
local TAPS = {
	S.vec3(1, 0, 0.105), S.vec3(-1, 0, 0.105), S.vec3(0, 1, 0.105), S.vec3(0, -1, 0.105),
	S.vec3(1, 1, 0.072), S.vec3(-1, 1, 0.072), S.vec3(1, -1, 0.072), S.vec3(-1, -1, 0.072),
	S.vec3(2, 0, 0.035), S.vec3(-2, 0, 0.035), S.vec3(0, 2, 0.035), S.vec3(0, -2, 0.035),
}
local TAP_CENTRE = 0.152
local TAP_STRIDE = 0.8
local TEXT_GAMMA = 1.8

return S.shader({
	name = "wonderland",
	bindings = {
		pictures = S.texture2DArray(0, 0),
		pictureSampler = S.sampler(0, 1),
		pictureBand = S.storage(0, 2, S.array(S.vec4)),
	},
	inputs = {
		aUnit = S.location(0, S.vec2),
		aScale = S.location(1, S.vec2),
		aCorner01 = S.location(2, S.vec4),
		aCorner23 = S.location(3, S.vec4),
		aBox = S.location(4, S.vec4),
		aPart = S.location(5, S.vec4),
		aCut = S.location(6, S.vec3),
		aColour = S.location(7, S.vec4),
		aTexture = S.location(8, S.float),
		aDepth = S.location(9, S.float),
		aOwn = S.location(10, S.float),
		aBorder = S.location(11, S.float),
		aClip = S.location(12, S.vec4),
	},
	varyings = {
		vertexColor = S.flat(S.vec4),
		texCoord = S.vec2,
		texIndex = S.int,
		corner = S.vec2,
		inner = S.flat(S.vec2),
		edge = S.flat(S.vec2),
		own = S.flat(S.float),
		uvRect = S.flat(S.vec4),
		blur = S.flat(S.float),
		border = S.flat(S.float),
		clipCorner = S.vec2,
		clipInner = S.flat(S.vec2),
		clipRadius = S.flat(S.float),
	},
	outputs = { fragColor = S.location(0, S.vec4) },

	vertex = function(io)
		local across = S.mix(io.aCorner01.xy, io.aCorner01.zw, io.aUnit.x)
		local below = S.mix(io.aCorner23.zw, io.aCorner23.xy, io.aUnit.x)
		local at = S.mix(across, below, io.aUnit.y)
		io.position = S.vec4(at, io.aDepth, 1.0)

		local corner = (at - io.aBox.xy) * io.aScale
		io.corner = corner

		local clipCentre = (io.aClip.xy + io.aClip.zw) * 0.5
		local clipHalf = S.abs(io.aClip.zw - io.aClip.xy) * 0.5 * io.aScale
		local clipR = S.min(io.aCut.x, S.min(clipHalf.x, clipHalf.y))
		local isClipped = io.aClip.z > io.aClip.x and io.aClip.y > io.aClip.w and clipR > 0.0
		io.clipCorner = (at - clipCentre) * io.aScale
		io.clipInner = clipHalf - S.vec2(clipR)
		io.clipRadius = isClipped and clipR or 0.0

		local halfBox = io.aBox.zw + S.vec2(io.aCut.x)
		local along = (corner + halfBox) / S.max(2.0 * halfBox, S.vec2(1.0))
		io.texCoord = S.vec2(io.aPart.x + along.x * (io.aPart.z - io.aPart.x),
			io.aPart.w - along.y * (io.aPart.w - io.aPart.y))

		io.vertexColor = io.aColour
		io.texIndex = S.int(io.aTexture)
		io.inner = io.aBox.zw
		io.edge = io.aCut.xy
		io.blur = io.aCut.z
		io.uvRect = io.aPart
		io.own = io.aOwn * 255.0
		io.border = io.aBorder * 255.0
	end,

	fragment = function(io)
		--- One point of the picture, looked up through the picture's bands.
		---@param uv lusl.vec2
		---@param band lusl.vec4
		---@return lusl.vec4
		local function fetch(uv, band)
			if io.texIndex == 0 then return S.vec4(1.0) end

			local down = uv.y * band.y
			local at = S.vec2(uv.x, S.fract(down))
			-- A glyph is drawn a texel to a pixel, so it is read from the middle of one.
			if io.own > 1.5 and io.blur <= 0.0 then
				local size = S.vec2(S.textureSize(io.pictures))
				at = (S.floor(at * size) + 0.5) / size
			end

			local texel = S.sample(io.pictures, io.pictureSampler, at, S.min(band.x + S.floor(down), band.z))
			if band.w > 0.5 then return S.vec4(texel.r) end
			return texel
		end

		--- The same, premultiplied, and nothing outside of the part of the picture this box is.
		---@param uv lusl.vec2
		---@param band lusl.vec4
		---@return lusl.vec4
		local function tap(uv, band)
			local rect = io.uvRect
			if uv.x < rect.x or uv.x > rect.z or uv.y < rect.y or uv.y > rect.w then return S.vec4(0.0) end
			local texel = fetch(uv, band)
			return S.vec4(texel.rgb * texel.a, texel.a)
		end

		local band = io.pictureBand[io.texIndex]
		local texColor
		if io.blur > 0.0 then
			local span = io.uvRect.zw - io.uvRect.xy
			local box = 2.0 * (io.inner + S.vec2(io.edge.x))
			local stride = io.blur * TAP_STRIDE * span / S.max(box, S.vec2(1.0))
			local sum = tap(io.texCoord, band) * TAP_CENTRE
			for index = 1, #TAPS do
				local offset = TAPS[index]
				sum = sum + tap(io.texCoord + offset.xy * stride, band) * offset.z
			end
			texColor = S.vec4(sum.rgb / S.max(sum.a, 0.004), sum.a)
		else
			texColor = fetch(io.texCoord, band)
		end

		if io.own > 1.5 then
			local coverage = texColor.a
			local light = coverage ^ (1.0 / TEXT_GAMMA)
			local dark = 1.0 - (1.0 - coverage) ^ (1.0 / TEXT_GAMMA)
			local luma = S.dot(io.vertexColor.rgb, S.vec3(0.2126, 0.7152, 0.0722))
			io.fragColor = S.vec4(io.vertexColor.rgb, io.vertexColor.a * S.mix(dark, light, luma))
		elseif io.own > 0.5 then
			io.fragColor = S.vec4(texColor.rgb, texColor.a * io.vertexColor.a)
		else
			io.fragColor = texColor * io.vertexColor
		end

		-- A round box is cut here instead of being drawn with more geometry: by how far the pixel is
		-- from the box its arcs sit on, over the pixels the edge is spread across.
		if io.edge.y > 0.0 then
			local cutCorner, cutInner, cutRadius = io.corner, io.inner, io.edge.x
			if io.clipRadius > 0.0 then
				cutCorner, cutInner, cutRadius = io.clipCorner, io.clipInner, io.clipRadius
			end

			local q = S.abs(cutCorner) - cutInner
			local outside = S.length(S.max(q, S.vec2(0.0))) + S.min(S.max(q.x, q.y), 0.0) - cutRadius
			local outer = S.clamp(0.5 - outside * io.edge.y, 0.0, 1.0)
			if io.border > 0.5 then
				outer = outer * S.clamp(0.5 + (outside + io.border) * io.edge.y, 0.0, 1.0)
			end
			io.fragColor.a *= outer
		end
	end,
})
