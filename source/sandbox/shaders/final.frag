#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// from light to the colors of the screen, and smooth edges (after "FXAA" by Timothy Lottes)

layout(set = 0, binding = 5) uniform sampler2D picture;
layout(location = 0) out vec4 outColor;

vec3 display(vec2 uv) {
	vec3 c = textureLod(picture, uv, 0.0).rgb * 0.80;
	// a filmic curve (Krzysztof Narkowicz)
	c = clamp(c * (2.51 * c + 0.03) / (c * (2.43 * c + 0.59) + 0.14), 0.0, 1.0);
	return pow(c, vec3(1.0 / 2.2));
}
float luma(vec3 c) { return dot(c, vec3(0.299, 0.587, 0.114)); }

void main() {
	vec2 size = 1.0 / frame.screen.xy, uv = gl_FragCoord.xy * size;
	vec3 middle = display(uv);
	float m = luma(middle);
	float a = luma(display(uv + vec2(-0.5, -0.5) * size)), b = luma(display(uv + vec2(0.5, -0.5) * size));
	float c = luma(display(uv + vec2(-0.5, 0.5) * size)), d = luma(display(uv + vec2(0.5, 0.5) * size));
	float low = min(m, min(min(a, b), min(c, d))), high = max(m, max(max(a, b), max(c, d)));
	vec3 color = middle;
	if (high - low > max(0.04, high * 0.10)) {
		vec2 along = vec2(-((a + b) - (c + d)), (a + c) - (b + d));
		float scale = 1.0 / (min(abs(along.x), abs(along.y)) + max((a + b + c + d) * 0.03, 0.008));
		along = clamp(along * scale, -8.0, 8.0) * size;
		vec3 near = 0.5 * (display(uv - along / 6.0) + display(uv + along / 6.0));
		vec3 wide = near * 0.5 + 0.25 * (display(uv - along * 0.5) + display(uv + along * 0.5));
		float l = luma(wide);
		color = l < low || l > high ? near : wide;
	}
	vec2 q = uv - 0.5;
	color *= 1.0 - 0.35 * dot(q, q);
	outColor = vec4(color, 1.0);
}
