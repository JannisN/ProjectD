#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// the exposure of the camera follows the brightness of the picture, a bit less than an eye does

layout(set = 0, binding = 7) uniform sampler2D glow;
layout(location = 0) flat out float exposure;

void main() {
	float sum = 0.0, weight = 0.0;
	for (int y = 0; y < 9; y++) for (int x = 0; x < 16; x++) {
		vec2 uv = (vec2(x, y) + 0.5) / vec2(16.0, 9.0), q = uv - 0.5;
		vec3 c = textureLod(glow, uv * frame.water.zw, 5.0).rgb;
		float w = exp(-4.0 * dot(q, q));
		sum += w * log2(max(dot(c, vec3(0.2126, 0.7152, 0.0722)), 0.004));
		weight += w;
	}
	float average = exp2(sum / weight);
	exposure = clamp(pow(0.30 / average, 0.55), 0.55, 2.6);
	gl_Position = vec4(gl_VertexIndex == 1 ? 3.0 : -1.0, gl_VertexIndex == 2 ? 3.0 : -1.0, 0.0, 1.0);
}
