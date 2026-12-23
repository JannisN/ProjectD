#version 450
#extension GL_GOOGLE_include_directive : require

// background of the rasterizer

layout(location = 0) in vec2 ndc;

layout(push_constant) uniform SkyConstants {
	vec4 forward; // w: tan(fov / 2)
	vec4 right; // w: aspect ratio
	vec4 up; // w: time in seconds
	vec4 sun;
} pc;

layout(location = 0) out vec4 outColor;
layout(location = 1) out float outDepth;

#include "sky.glsl"

void main() {
	vec3 dir = normalize(pc.forward.xyz + pc.right.xyz * (ndc.x * pc.forward.w * pc.right.w) - pc.up.xyz * (ndc.y * pc.forward.w));
	outColor = vec4(tonemap(skyView(dir, normalize(pc.sun.xyz), pc.up.w)), 1.0);
	outDepth = 1e6;
}
