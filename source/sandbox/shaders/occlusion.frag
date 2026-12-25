#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// How much of the light of the sky reaches a point, from the depth of the picture around it. Drawn at half the size,
// every pixel of a square of 4 x 4 looks into other directions, shade.frag evens that out.

layout(set = 0, binding = 4) uniform sampler2D sceneDepth;
layout(location = 0) out float open;

vec3 placeOf(ivec2 pixel) {
	pixel = clamp(pixel, ivec2(0), ivec2(frame.screen.xy) - 1);
	vec2 q = (vec2(pixel) + 0.5) / frame.screen.xy * 2.0 - 1.0;
	return (frame.right.xyz * q.x - frame.up.xyz * q.y + frame.forward.xyz) * distanceOf(texelFetch(sceneDepth, pixel, 0).x);
}
vec3 smaller(vec3 a, vec3 b) { return dot(a, a) < dot(b, b) ? a : b; }

void main() {
	ivec2 pixel = ivec2(gl_FragCoord.xy) * 2;
	vec3 p = placeOf(pixel);
	float away = dot(p, frame.forward.xyz);
	open = 1.0;
	if (away > 70.0) return;
	vec3 dx = smaller(placeOf(pixel + ivec2(1, 0)) - p, p - placeOf(pixel - ivec2(1, 0)));
	vec3 dy = smaller(placeOf(pixel + ivec2(0, 1)) - p, p - placeOf(pixel - ivec2(0, 1)));
	vec3 n = normalize(cross(dx, dy));
	if (dot(n, p) > 0.0) n = -n;
	const float radius = 0.9;
	float reach = min(radius / away * 0.5 * frame.screen.y / length(frame.up.xyz), 0.2 * frame.screen.y);
	ivec2 cell = ivec2(gl_FragCoord.xy) & 3;
	float turn = float((cell.x * 5 + cell.y * 7 + (cell.x ^ cell.y) * 3) & 15) / 16.0;
	const int count = 10;
	float sum = 0.0;
	for (int i = 0; i < count; i++) {
		float r = (float(i) + turn) / float(count), a = (float(i) * 2.4 + turn * 6.283);
		vec3 v = placeOf(pixel + ivec2(vec2(cos(a), sin(a)) * (r * r * 0.9 + 0.1 * r) * reach + sign(vec2(cos(a), sin(a))) * 1.5)) - p;
		float l = dot(v, v);
		sum += max(dot(v, n) - 0.012 * away * 0.3 - 0.01, 0.0) / (sqrt(l) + 0.02) * smoothstep(radius * radius * 1.6, 0.0, l);
	}
	open = mix(clamp(1.0 - 2.1 * sum / float(count), 0.0, 1.0), 1.0, smoothstep(40.0, 70.0, away));
}
