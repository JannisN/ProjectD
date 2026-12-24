// Shared by the path tracing / denoising passes. All passes use the same descriptor set.
//
//  gbuffer         rasterized: what every pixel sees (normal, distance, color, how it moved)
//  cache_update    a few long paths keep the light on the faces of the blocks up to date
//  cache_resolve   averages them
//  direct          sun and lamps, one ray each
//  indirect        light from everywhere else, one ray that ends in the cache
//  gradient        how much did the light change since the last frame, for one pixel of 3x3
//  temporal        averages the frames
//  atrous          blurs what is still noisy, but not over edges
//  composite       puts the colors back in. The anti aliasing pass taa.comp follows
//  debug           only for F4 and /debug: shows what one of the others has written
//
// "Direct" and "indirect" light are kept apart until the end, since they need a different amount of filtering. Both are
// without the color of the surface, so that the filters do not blur the textures.
// Of the images with two versions, [0] belongs to this frame and [1] to the last one.

layout(set = 0, binding = 2, rg16f) uniform image2D normalImage[2]; // octahedral
layout(set = 0, binding = 3, r32f) uniform image2D distanceImage[2]; // from the camera. Negative: sky or glowing, nothing to light
layout(set = 0, binding = 4, rgba8) uniform image2D albedoImage; // a: flags
layout(set = 0, binding = 5, rg16f) uniform readonly image2D bumpedImage; // normal bent by the normal map
layout(set = 0, binding = 6, rgba16f) uniform image2D motionImage; // xy: to the place in the last frame (part of the image), z: distance back then, w: 1 = the sun shines on it
layout(set = 0, binding = 7, r32f) uniform readonly image2D waterImage; // water in front of the surface, see packWater
layout(set = 0, binding = 8, r32ui) uniform uimage2D addedImage; // light that is not filtered: sky, lamps, reflections
layout(set = 0, binding = 10, r32ui) uniform uimage2D noisyDirect[2];
layout(set = 0, binding = 13, r32ui) uniform uimage2D noisyIndirect[2];
layout(set = 0, binding = 14, rgba16f) uniform image2D historyDirect[2]; // light, number of frames (negative: near the light of the sun)
layout(set = 0, binding = 15, rgba16f) uniform image2D historyIndirect[2];
layout(set = 0, binding = 16, rgba16f) uniform image2D moments[2]; // first and second moment of the luminance, direct and indirect
layout(set = 0, binding = 17, rgba16f) uniform image2D filteredDirect[2]; // light, variance. (Here 0 and 1 take turns)
layout(set = 0, binding = 18, rgba16f) uniform image2D filteredIndirect[2];
layout(set = 0, binding = 19, rgba16f) uniform image2D gradientImage[2]; // a third of the size
layout(set = 0, binding = 20, rgba16f) uniform writeonly image2D sceneColor; // result of the composite pass
layout(set = 0, binding = 25, rgba32f) uniform image2D referenceImage; // sum, see reference.comp

#define FRAME_BINDING 9
#include "frame.glsl"

layout(push_constant) uniform PassConstants {
	uvec4 pass;
} pc;

const float PI = 3.14159265;

#include "pack.glsl"

float luminance(vec3 c) {
	return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

ivec2 frameSize() {
	return ivec2(frame.misc.z, frame.misc.w);
}

// direction of the ray through a pixel position (in pixels, the pixel center is +0.5)
vec3 rayDirection(vec2 pixelPos) {
	vec2 ndc = pixelPos / vec2(frameSize()) * 2.0 - 1.0;
	return normalize(frame.forward.xyz + frame.right.xyz * (ndc.x * frame.forward.w * frame.right.w) - frame.up.xyz * (ndc.y * frame.forward.w));
}

// what the pixel shows, at the given distance
vec3 positionOf(ivec2 pixel, float distance) {
	return frame.pos.xyz + rayDirection(vec2(pixel) + 0.5 - frame.jitter.xy) * distance;
}

// the same in the last frame
vec3 previousPosition(ivec2 pixel, float distance) {
	vec2 ndc = (vec2(pixel) + 0.5 - frame.jitter.zw) / vec2(frameSize()) * 2.0 - 1.0;
	vec3 dir = normalize(frame.prevForward.xyz + frame.prevRight.xyz * (ndc.x * frame.prevForward.w * frame.prevRight.w) - frame.prevUp.xyz * (ndc.y * frame.prevForward.w));
	return frame.prevPos.xyz + dir * distance;
}

uint flagsOf(ivec2 pixel) {
	return uint(imageLoad(albedoImage, pixel).a * 255.0 + 0.5);
}

// is what the last frame has at q the surface with the normal n that was at this distance?
bool sameSurface(ivec2 q, vec3 n, float distance) {
	ivec2 size = frameSize();
	if (q.x < 0 || q.y < 0 || q.x >= size.x || q.y >= size.y) return false;
	float before = imageLoad(distanceImage[1], q).r;
	if (before < 0.0 || abs(before - distance) > 0.05 * distance + 0.05) return false;
	return dot(unpackNormal(imageLoad(normalImage[1], q).rg), n) > 0.85;
}

#include "sky.glsl"
