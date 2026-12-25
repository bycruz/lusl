--- Names that no backend takes for something else.

local WORDS = [[
abs acos acosh active alias all any array arrayLength asin asinh asm atan atan2 atanh atomicAdd atomicLoad atomicStore
attribute bitcast bool break buffer bvec2 bvec3 bvec4 case cast ceil centroid clamp class coherent common const
const_assert continue continuing cos cosh countLeadingZeros countOneBits countTrailingZeros cross dFdx dFdy default
degrees demote determinant diagnostic discard distance do dot double dpdx dpdxCoarse dpdxFine dpdy dpdyCoarse dpdyFine
else enable enum equal exp exp2 extern external extractBits f16 f32 faceForward faceforward false filter firstLeadingBit
firstTrailingBit fixed flat float floor fma fn for fract frexp fwidth fwidthCoarse fwidthFine goto greaterThan half
highp hvec2 hvec3 hvec4 i32 if image2D image2DArray imageLoad imageSize imageStore in inline inout input insertBits
int interface invariant inverse inverseSqrt inversesqrt isampler2D isinf isnan itexture2D ivec2 ivec3 ivec4 layout ldexp
length lessThan let log log2 long loop lowp main mat2 mat2x2 mat3 mat3x3 mat4 mat4x4 max mediump min mix mod modf module
namespace noinline noperspective normalize not notEqual null out output override pack2x16float partition patch pow
precise precision private ptr public quantizeToF16 radians readonly reflect refract requires resource restrict return
reverseBits round roundEven sample sampler sampler1D sampler2D sampler2DArray sampler2DShadow sampler3D samplerCube
sampler_comparison saturate select shared short sign sin sinh sizeof smooth smoothstep sqrt stage static staticAssert step
storage storageBarrier struct subroutine superp switch tan tanh template texelFetch texture texture2D texture2DArray
textureDimensions textureLoad textureLod textureSample textureSampleLevel textureSize textureStore texture_2d
texture_2d_array this transpose true trunc type typedef u32 uimage2D uint uniform union unpack2x16float unsigned
usampler2D using uvec2 uvec3 uvec4 var varying vec2 vec2f vec2i vec2u vec3 vec3f vec3i vec3u vec4 vec4f vec4i vec4u
vertex void volatile while workgroup workgroupBarrier writeonly Input Output
abstract async await become crate debugger delete do dyn explicit export extends final finally friend from get handle
impl implements import instanceof macro match meta mod move mut mutable new nil noexcept nointerpolation of operator
package packoffset pass pixelfragment protected pub reinterpret_cast regardless register self set super target throw
trait try typename typeof unless unsafe use virtual wgsl where with writable yield
]]

---@type table<string, boolean>
local RESERVED = {}
for word in WORDS:gmatch("%S+") do RESERVED[word] = true end

---@class lusl.Names
---@field used table<string, boolean>
local Names = {}
Names.__index = Names

---@param name string
---@return string
local function escape(name)
	name = name:gsub("[^%w_]", "_"):gsub("__+", "_")
	if RESERVED[name] or name == "_" or name:find("^gl_") or name:find("^%d") then return "l_" .. name:gsub("^_", "") end
	return name
end

--- A name like this one which nothing in the module has yet.
---@param name string
---@return string
function Names:take(name)
	local base = escape(name)
	local made, count = base, 1
	while self.used[made] do
		count = count + 1
		made = base:gsub("_$", "") .. "_" .. count
	end
	self.used[made] = true
	return made
end

local names = { escape = escape }

---@return lusl.Names
function names.new()
	return setmetatable({ used = {} }, Names)
end

return names
