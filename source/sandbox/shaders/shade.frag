#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// darkens the picture with what occlusion.frag has found

layout(set = 0, binding = 4) uniform sampler2D sceneDepth;
layout(set = 0, binding = 6) uniform sampler2D occlusion;
layout(location = 0) out vec4 outColor;

void main() {
	ivec2 pixel = ivec2(gl_FragCoord.xy), base = pixel / 2 - 2 + (pixel & 1);
	float here = distanceOf(texelFetch(sceneDepth, pixel, 0).x);
	if (here > 70.0) { outColor = vec4(1.0, 1.0, 1.0, 0.0); return; }
	ivec2 last = (ivec2(frame.screen.xy) + 1) / 2 - 1;
	float sum = 0.0, weight = 0.0;
	for (int i = 0; i < 16; i++) {
		ivec2 q = clamp(base + ivec2(i & 3, i >> 2), ivec2(0), last);
		float there = distanceOf(texelFetch(sceneDepth, min(q * 2, ivec2(frame.screen.xy) - 1), 0).x);
		float w = max(1.0 - abs(there - here) / (0.04 * here + 0.05), 0.0) + 1e-3;
		sum += w * texelFetch(occlusion, q, 0).x;
		weight += w;
	}
	float open = sum / weight;
	// light that comes from the ground next to it is brown
	outColor = vec4(mix(vec3(0.16, 0.13, 0.11), vec3(1.0), open), 1.0);
}
