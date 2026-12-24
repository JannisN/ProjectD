// The textures of the blocks and creatures, shared by the rasterizer and the path tracer. Every material has an image
// with colors and a normal map of the same size, see documentation/textures.md. texture_generator.d draws them.
// They are looked up at the texture coordinates of the mesh: the position in the world for blocks, the
// position within the model for entities, so that the texture moves with them.
// TEXTURE_BINDING selects the binding.

layout(set = 0, binding = TEXTURE_BINDING) uniform sampler2DArray textureColors;
layout(set = 0, binding = TEXTURE_BINDING + 1) uniform sampler2DArray textureNormals;

#include "texture_table.glsl"

// the same numbers as in mc/mesh.d
const uint matGrass = 1u, matDirt = 2u, matWood = 5u, matPlanks = 8u, matBirchWood = 26u, matBookshelf = 28u;
const uint materialMask = 0xffu;
const uint heldFlag = 0x100u; // what the player holds in the hand, moves with the camera (rasterizer)

// where and in which directions a texture lies on a face
struct TextureFace {
	vec3 u, v; // axes of the image in texture coordinates, v points up on the sides
	vec2 at; // position in blocks
	bool top; // the face looks up or down
	bool up;
};

// position, normal: in texture coordinates
TextureFace textureFace(vec3 position, vec3 normal) {
	TextureFace f;
	vec3 a = abs(normal);
	f.u = vec3(1, 0, 0);
	f.v = vec3(0, 1, 0);
	f.top = false;
	float depth = position.z, side = normal.z;
	if (a.x > a.y && a.x > a.z) {
		f.u = vec3(0, 0, 1);
		depth = position.x;
		side = normal.x;
	} else if (a.y > a.z) {
		f.v = vec3(0, 0, 1);
		depth = position.y;
		side = normal.y;
		f.top = true;
	}
	f.up = side > 0.0;
	f.at = vec2(dot(position, f.u), dot(position, f.v));
	// Every plane starts at another block of the image, so that parallel faces differ (a quarter texel into the
	// surface to be safe on the border)
	uint h = uint(int(floor(depth * 8.0 - sign(side) * 0.25))) * 2654435761u;
	f.at += vec2((h >> 20u) & 3u, (h >> 24u) & 3u);
	return f;
}

int textureLayer(uint material, TextureFace f) {
	if (material == matGrass && !f.top) return layerGrassSide;
	if (material == matGrass && !f.up) return int(matDirt);
	if ((material == matWood || material == matBirchWood) && f.top) return layerWoodTop;
	if (material == matBookshelf && f.top) return int(matPlanks); // (both have the same usual color)
	return int(material);
}

// blocks: that one image covers. base: color of the vertex. dx, dy: size and shape of a pixel of the screen on the
// surface, in blocks, along u and v. Returns the color and in slope the gradient of the height in texture coordinates
vec3 surfaceDetail(float blocks, uint material, vec3 base, TextureFace f, vec2 dx, vec2 dy, out vec3 slope) {
	material &= materialMask;
	// (the first row of an image is the top one)
	vec2 scale = vec2(1.0, -1.0) / blocks;
	dx *= scale;
	dy *= scale;
	// Texels stay sharp when they are large on the screen: only within one pixel around their borders two of them are
	// mixed. (A sampler without a filter would do that without the smooth border, but some drivers ignore the
	// setting for anisotropic filtering)
	vec2 size = vec2(textureSize(textureColors, 0).xy);
	vec2 texel = f.at * scale * size, border = floor(texel + 0.5);
	vec2 pixel = clamp((abs(dx) + abs(dy)) * size, 1e-4, 1.0);
	texel = border + clamp((texel - border) / pixel, -0.5, 0.5);
	vec3 place = vec3(texel / size, textureLayer(material, f));
	vec3 n = textureGrad(textureNormals, place, dx, dy).xyz * 2.0 - 1.0;
	// 128 / 255 is meant to be zero
	n.xy -= 1.0 / 255.0;
	slope = -(f.u * n.x + f.v * n.y) / max(n.z, 0.1);
	return textureGrad(textureColors, place, dx, dy).rgb * base * textureTint[material];
}

// only the color, for surfaces that are not seen directly. pixel: size in blocks of what is averaged
vec3 surfaceColor(float blocks, uint material, vec3 base, TextureFace f, float pixel) {
	material &= materialMask;
	vec2 size = vec2(textureSize(textureColors, 0).xy);
	vec3 place = vec3(f.at * vec2(1.0, -1.0) / blocks, textureLayer(material, f));
	return textureLod(textureColors, place, log2(max(pixel * size.x / blocks, 1.0))).rgb * base * textureTint[material];
}

// The normal n of a surface bent by the slope of the height. dP1, dP2: two directions within the surface in
// the world, dT1, dT2: the same in texture coordinates
vec3 bumpNormal(vec3 n, vec3 slope, vec3 dP1, vec3 dP2, vec3 dT1, vec3 dT2) {
	vec3 r1 = cross(dP2, n), r2 = cross(n, dP1);
	float det = dot(dP1, r1);
	if (abs(det) < 1e-20) return n;
	return normalize(n - (r1 * dot(slope, dT1) + r2 * dot(slope, dT2)) / det);
}

// the normal of the face in texture coordinates
vec3 textureNormal(vec3 n, vec3 dP1, vec3 dP2, vec3 dT1, vec3 dT2) {
	vec3 t = cross(dT1, dT2);
	return normalize(dot(cross(dP1, dP2), n) < 0.0 ? -t : t);
}
