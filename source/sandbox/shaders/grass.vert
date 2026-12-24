#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// Tufts of three blades, nine vertices each. No mesh, only a place per tuft.

layout(set = 0, binding = 1, std430) readonly buffer Moisture { vec2 moisture[]; };

layout(location = 0) in vec3 place;
layout(location = 1) in uint data; // light, 24 random bits

layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec3 worldNormal;
layout(location = 2) out vec4 color; // w: light

const vec2 shape[9] = vec2[9](vec2(-1, 0), vec2(1, 0), vec2(-0.75, 0.5), vec2(1, 0), vec2(0.75, 0.5), vec2(-0.75, 0.5), vec2(-0.75, 0.5), vec2(0.75, 0.5), vec2(0, 1));

void main() {
	int blade = gl_VertexIndex / 9;
	vec2 s = shape[gl_VertexIndex % 9];
	uint seed = (data >> 8) * 2654435u + uint(blade) * 9781u;
	float a = float(seed >> 3 & 1023u) / 1023.0, b = float(seed >> 13 & 1023u) / 1023.0, c = float(seed >> 21 & 1023u) / 1023.0;
	float away = distance(place, frame.camera.xyz);
	float meadow = noise(place * 0.35), dry = noise(place * 0.45 + 5.0);
	float height = (0.10 + 0.13 * a) * (0.40 + 1.2 * meadow) * smoothstep(46.0, 32.0, away);
	ivec2 column = clamp(ivec2(place.xz / voxel + 0.5), ivec2(0), ivec2(columns - 1));
	if (moisture[column.y * columns + column.x].x > place.y + 0.12) height = 0.0;
	// fewer tufts are drawn far away, so they are wider there
	float width = (0.009 + 0.006 * b) * (1.0 + away * 0.10);
	float angle = 6.283 * c;
	vec3 side = vec3(cos(angle), 0.0, sin(angle)), ahead = vec3(-side.z, 0.0, side.x);
	// the wind comes in gusts that run over the meadow
	float t = frame.camera.w;
	float gust = noise(vec3(place.xz * 0.12 - t * vec2(0.55, 0.3), t * 0.08));
	vec3 wind = vec3(0.85, 0.0, 0.5) * (0.12 + 0.55 * gust * gust + 0.10 * sin(t * 4.0 + place.x * 2.0 + 6.0 * a)) * height;
	float lean = (0.25 + 0.5 * b) * height;
	vec3 p = place + (side * 0.11 * (a - 0.5) + ahead * 0.11 * (b - 0.5)) * 1.5;
	p += side * s.x * width * step(0.001, height) + vec3(0.0, s.y * height, 0.0) + (ahead * lean + wind) * s.y * s.y;
	worldPosition = p;
	worldNormal = normalize(vec3(0.0, 1.0, 0.0) + ahead * 0.35 * (b - 0.5) + side * s.x * 0.25);
	vec3 green = mix(vec3(0.045, 0.080, 0.018), vec3(0.098, 0.128, 0.034), 0.6 * a + 0.4 * meadow);
	green = mix(green, vec3(0.20, 0.165, 0.075), smoothstep(0.62, 0.92, dry) * 0.5 + 0.18 * c * c);
	color = vec4(green * mix(0.45, 1.35, s.y), float(data & 255u) / 255.0);
	if (blade == 0 && (data >> 8 & 63u) == 0u && gl_VertexIndex >= 6 && height > 0.0 && dry > 0.45) {
		// a flower
		worldPosition = place + ahead * lean * 0.5 + wind * 0.6 + vec3(0.0, height * 0.9 + 0.03, 0.0) + side * s.x * 0.020 + ahead * (s.y > 0.9 ? 0.022 : -0.014) + vec3(0.0, s.y > 0.9 ? 0.012 : 0.0, 0.0);
		worldNormal = vec3(0.0, 1.0, 0.0);
		color.rgb = (data >> 16 & 1u) == 0u ? vec3(0.75, 0.72, 0.66) : vec3(0.78, 0.55, 0.06);
	}
	gl_Position = frame.viewProjection * vec4(worldPosition, 1.0);
}
