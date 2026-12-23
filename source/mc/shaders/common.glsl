// Shared by the path tracing / denoising passes. All passes use the same descriptor set.
//
// pipeline per frame:  pathtrace -> temporal -> atrous (x4) -> composite
//  pathtrace: one noisy sample per pixel. Lighting is "demodulated" (the albedo of the first hit is divided
//             out) so that textures/colors are not blurred by the filters, plus a g-buffer (normal, distance)
//  temporal:  reprojects last frame's filtered lighting with the previous camera, rejects it where the
//             surface differs (distance / normal test) and accumulates, also estimates the variance
//  atrous:    edge stopping a-trous wavelet filter (normals, plane distance, luminance scaled by variance)
//  composite: multiplies the albedo back in and tone maps (the temporal anti aliasing pass taa.comp follows)

layout(set = 0, binding = 2, rgba32f) uniform image2D gbuf[2]; // normal.xyz, distance (< 0: sky)
layout(set = 0, binding = 3, rgba8) uniform image2D albedoImage; // a: 0 = moves with the camera (what the player holds)
layout(set = 0, binding = 4, rgba32f) uniform image2D noisyImage; // demodulated light of this frame
layout(set = 0, binding = 5, rgba32f) uniform image2D history[2]; // filtered light, history length
layout(set = 0, binding = 6, rgba32f) uniform image2D moments[2]; // first and second moment of the luminance
layout(set = 0, binding = 7, rgba32f) uniform image2D filtered[2]; // light, variance
layout(set = 0, binding = 8, rgba16f) uniform writeonly image2D sceneColor; // result of the composite pass
layout(set = 0, binding = 10, r32f) uniform writeonly image2D sceneDepth; // distance along the view direction

#define FRAME_BINDING 9
#include "frame.glsl"

layout(push_constant) uniform PassConstants {
	uvec4 pass; // x: index of the current frame's buffers (0/1), y: a-trous iteration
} pc;

const float PI = 3.14159265;

vec4 loadG(uint i, ivec2 p) { return i == 0u ? imageLoad(gbuf[0], p) : imageLoad(gbuf[1], p); }
void storeG(uint i, ivec2 p, vec4 v) { if (i == 0u) imageStore(gbuf[0], p, v); else imageStore(gbuf[1], p, v); }
vec4 loadHistory(uint i, ivec2 p) { return i == 0u ? imageLoad(history[0], p) : imageLoad(history[1], p); }
void storeHistory(uint i, ivec2 p, vec4 v) { if (i == 0u) imageStore(history[0], p, v); else imageStore(history[1], p, v); }
vec4 loadMoments(uint i, ivec2 p) { return i == 0u ? imageLoad(moments[0], p) : imageLoad(moments[1], p); }
void storeMoments(uint i, ivec2 p, vec4 v) { if (i == 0u) imageStore(moments[0], p, v); else imageStore(moments[1], p, v); }
vec4 loadFiltered(uint i, ivec2 p) { return i == 0u ? imageLoad(filtered[0], p) : imageLoad(filtered[1], p); }
void storeFiltered(uint i, ivec2 p, vec4 v) { if (i == 0u) imageStore(filtered[0], p, v); else imageStore(filtered[1], p, v); }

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

#include "sky.glsl"
