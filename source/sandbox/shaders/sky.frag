#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

layout(location = 0) in vec3 direction;
layout(location = 0) out vec4 outColor;

float cloudShape(vec2 p) {
	float sum = 0.0, a = 0.5;
	for (int i = 0; i < 5; i++) {
		sum += a * noise(vec3(p, frame.camera.w * 0.01 * float(i + 1)));
		p = mat2(1.6, 1.2, -1.2, 1.6) * p + 3.1;
		a *= 0.5;
	}
	return sum;
}

void main() {
	vec3 d = normalize(direction);
	if (frame.water.x > 0.5) {
		outColor = vec4(waterFog, 1.0);
		return;
	}
	vec3 color = skyColor(d);
	if (d.y > 0.02) {
		vec2 p = d.xz / (d.y + 0.12) * 1.5 + frame.camera.w * vec2(0.006, 0.003);
		float shape = cloudShape(p), cover = smoothstep(0.52, 0.74, shape) * smoothstep(0.02, 0.22, d.y);
		// darker where there is more cloud towards the sun
		float shade = clamp((cloudShape(p + normalize(frame.sun.xz) * 0.12) - shape) * 3.0 + 0.35, 0.0, 1.0);
		vec3 cloud = mix(vec3(1.25, 1.2, 1.12), vec3(0.52, 0.57, 0.66), shade);
		cloud += vec3(1.0, 0.8, 0.5) * pow(max(dot(d, frame.sun.xyz), 0.0), 24.0) * (1.0 - cover) * 1.2;
		color = mix(color, cloud, cover * 0.88);
	}
	outColor = vec4(color, 1.0);
}
