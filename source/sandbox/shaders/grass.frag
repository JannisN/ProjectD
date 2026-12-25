#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "light.glsl"

layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec3 worldNormal;
layout(location = 2) in vec4 color;

layout(location = 3) in float up;

layout(location = 0) out vec4 outColor;

void main() {
	vec3 n = normalize(worldNormal), toEye = normalize(frame.camera.xyz - worldPosition);
	// the blades take the light from each other close to the ground
	float deep = mix(0.30, 1.0, smoothstep(0.0, 0.75, up)), away = distance(worldPosition, frame.camera.xyz);
	deep = mix(deep, 0.85, smoothstep(12.0, 35.0, away));
	vec3 c = illuminate(color.rgb, worldPosition, n, n, color.w, deep, 0.48, 0.0);
	// light shines through the blades
	float through = 0.25 + 0.75 * pow(max(dot(-toEye, frame.sun.xyz), 0.0), 3.0);
	c += color.rgb * vec3(1.15, 1.25, 0.45) * sunLight * through * 0.42 * deep * color.w * sunShadow(worldPosition, vec3(0.0, 1.0, 0.0));
	outColor = vec4(fog(c, worldPosition), 1.0);
}
