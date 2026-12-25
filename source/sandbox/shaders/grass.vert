#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// Tufts of blades. No mesh, only a place per tuft. Near the camera a blade has 15 vertices and a tuft six of them (90),
// farther away nine vertices and three wider blades (27), see renderer.d

#include "columns.glsl"

layout(location = 0) in vec3 place;
layout(location = 1) in uint data; // light, 24 random bits
layout(push_constant) uniform Push { int detail; } pc; // 1: near

layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec3 worldNormal;
layout(location = 2) out vec4 color; // w: light
layout(location = 3) out float up; // 0 at the ground, 1 at the tip

// the side and how far up the vertices are
const vec2 fineShape[15] = vec2[15](vec2(-1, 0), vec2(1, 0), vec2(-1, 0.38), vec2(1, 0), vec2(1, 0.38), vec2(-1, 0.38),
	vec2(-1, 0.38), vec2(1, 0.38), vec2(-1, 0.74), vec2(1, 0.38), vec2(1, 0.74), vec2(-1, 0.74), vec2(-1, 0.74), vec2(1, 0.74), vec2(0, 1));
const vec2 coarseShape[9] = vec2[9](vec2(-1, 0), vec2(1, 0), vec2(-1, 0.55), vec2(1, 0), vec2(1, 0.55), vec2(-1, 0.55), vec2(-1, 0.55), vec2(1, 0.55), vec2(0, 1));

void main() {
	int size = pc.detail == 1 ? 15 : 9, blade = gl_VertexIndex / size;
	vec2 s = pc.detail == 1 ? fineShape[gl_VertexIndex % 15] : coarseShape[gl_VertexIndex % 9];
	uint seed = (data >> 8) * 2654435u + uint(blade) * 2654435769u;
	seed = (seed ^ (seed >> 15)) * 2246822519u;
	seed ^= seed >> 13;
	float a = float(seed & 1023u) / 1023.0, b = float(seed >> 10 & 1023u) / 1023.0, c = float(seed >> 20 & 1023u) / 1023.0, e = fract(a * 7.0 + c * 13.0);
	float away = distance(place, frame.camera.xyz);
	float meadow = noise(place * 0.35), dry = noise(place * 0.45 + 5.0);
	// three of the blades vanish before the other kind of tufts begins
	float there = pc.detail == 1 && blade >= 3 ? smoothstep(15.0, 9.0, away) : 1.0;
	float height = (0.10 + 0.17 * a * a + 0.05 * b) * (0.45 + 1.15 * meadow) * smoothstep(46.0, 32.0, away) * there;
	ivec2 under = clamp(ivec2(place.xz / voxel + 0.5), ivec2(0), ivec2(columns - 1));
	if (column[under.y * columns + under.x].level > place.y + 0.12) height = 0.0;
	float width = (0.0028 + 0.0022 * b) * (1.0 + 0.9 * smoothstep(5.0, 15.0, away) + away * 0.13);
	width *= s.y < 0.2 ? 0.8 : s.y < 0.6 ? 1.0 : 0.72;
	// some are other plants: weeds with broad leaves, in patches, and stalks with seeds
	float kind = fract(float(data >> 8 & 4095u) * 0.61803), patchy = noise(place * 0.7 + 31.0);
	bool weed = kind < 0.05 + 0.30 * smoothstep(0.60, 0.80, patchy), stalk = !weed && blade == 1 && kind > 0.80 && meadow > 0.42;
	if (weed) {
		height *= 0.62;
		width = (0.010 + 0.007 * b) * (s.y < 0.2 ? 0.25 : s.y < 0.6 ? 1.0 : 0.85) * (1.0 + 0.4 * smoothstep(5.0, 15.0, away));
	} else if (stalk) {
		height *= 1.75;
		width *= s.y < 0.6 ? 0.45 : 1.5;
	}
	float angle = weed ? 6.2832 * (float(blade) + 0.6 * c) / (pc.detail == 1 ? 6.0 : 3.0) : 6.2832 * c;
	vec3 side = vec3(cos(angle), 0.0, sin(angle)), ahead = vec3(-side.z, 0.0, side.x);
	// the wind comes in gusts that run over the meadow
	float t = frame.camera.w;
	float gust = noise(vec3(place.xz * 0.12 - t * vec2(0.55, 0.3), t * 0.08));
	vec3 wind = vec3(0.85, 0.0, 0.5) * (0.12 + 0.55 * gust * gust + 0.08 * sin(t * (3.2 + e) + place.x * 2.0 + 6.0 * a)) * height;
	float lean = (0.15 + 0.85 * b * b) * height, spread = pc.detail == 1 ? 0.21 : 0.16;
	if (weed) { lean = (0.9 + 0.6 * b) * height; spread = 0.02; }
	if (stalk) lean *= 0.35;
	vec3 root = place + vec3(cos(e * 6.2832), 0.0, sin(e * 6.2832)) * spread * sqrt(a);
	vec3 bent = ahead * lean + wind;
	vec3 p = root + side * s.x * width * step(0.001, height) + vec3(0.0, (s.y - 0.22 * b * s.y * s.y) * height, 0.0) + bent * s.y * s.y;
	worldPosition = p;
	up = s.y;
	// round across, and turned with the bend
	vec3 along = normalize(vec3(0.0, height + 1e-4, 0.0) + bent * 2.0 * s.y);
	vec3 n = cross(along, side);
	if (n.y < 0.0) n = -n;
	worldNormal = normalize(n + side * s.x * 0.55 + vec3(0.0, 1.1, 0.0));
	vec3 green = mix(vec3(0.048, 0.082, 0.016), vec3(0.105, 0.135, 0.030), 0.6 * a + 0.4 * meadow);
	green = mix(green, vec3(0.23, 0.185, 0.085), clamp(smoothstep(0.62, 0.92, dry) * 0.5 + 0.9 * smoothstep(0.86, 1.0, e), 0.0, 0.9)); // dead ones
	green = mix(green, green * vec3(1.5, 1.2, 0.9), s.y * s.y * 0.6);
	if (weed) green = mix(vec3(0.040, 0.088, 0.020), vec3(0.075, 0.125, 0.026), a) * (0.75 + 0.5 * s.y);
	if (stalk) green = mix(green, vec3(0.30, 0.235, 0.12), s.y < 0.6 ? 0.35 : 0.9);
	color = vec4(green, float(data & 255u) / 255.0);
	if (blade == 0 && !weed && height > 0.0 && s.y > 0.5 && (data >> 8 & 63u) < uint(7.0 * smoothstep(0.55, 0.80, noise(place * 0.55 + 71.0)) + 0.6)) {
		// a flower
		int k = gl_VertexIndex % size - (size - 3);
		float turn = float(k) * 2.0944 + angle;
		worldPosition = root + bent * 0.7 + vec3(0.0, height * 0.9 + 0.03, 0.0) + (k >= 0 ? vec3(cos(turn), 0.15, sin(turn)) * 0.021 : vec3(0.0));
		worldNormal = vec3(0.0, 1.0, 0.0);
		color.rgb = (data >> 16 & 1u) == 0u ? vec3(0.75, 0.72, 0.66) : vec3(0.78, 0.55, 0.06);
	}
	gl_Position = frame.viewProjection * vec4(worldPosition, 1.0);
}
