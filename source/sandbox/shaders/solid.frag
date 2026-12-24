#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "light.glsl"

layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec3 worldNormal;
layout(location = 2) in vec4 color;
layout(location = 3) in vec3 localPosition;

layout(location = 0) out vec4 outColor;

void main() {
	vec3 n = normalize(worldNormal);
	vec3 albedo = pow(color.rgb, vec3(1.9));
	albedo = mix(albedo, vec3(dot(albedo, vec3(0.3, 0.6, 0.1))), 0.22) * 0.85;
	albedo *= 0.62 + 0.3 * noise(localPosition * 9.0) + 0.3 * noise(localPosition * vec3(1.3, 4.0, 1.3));
	// what was in the water a moment ago is dark at the bottom
	float wet = smoothstep(0.1, -0.05, worldPosition.y - waterOver(worldPosition.xz).y);
	albedo *= mix(1.0, 0.6, wet);
	outColor = vec4(fog(illuminate(albedo, worldPosition, n, 0.9, mix(0.12, 0.6, wet), wet), worldPosition), color.a);
}
