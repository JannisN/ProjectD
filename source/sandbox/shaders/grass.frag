#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "light.glsl"

layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec3 worldNormal;
layout(location = 2) in vec4 color;

layout(location = 0) out vec4 outColor;

void main() {
	vec3 n = normalize(worldNormal);
	vec3 c = illuminate(color.rgb, worldPosition, n, color.w, 0.10, 0.0);
	// light shines through the blades
	vec3 toEye = normalize(frame.camera.xyz - worldPosition);
	float through = pow(max(dot(-toEye, frame.sun.xyz), 0.0), 3.0);
	if (through > 0.02) c += color.rgb * vec3(1.1, 1.25, 0.6) * sunLight * through * 0.35 * sunShadow(worldPosition, n);
	outColor = vec4(fog(c, worldPosition), 1.0);
}
