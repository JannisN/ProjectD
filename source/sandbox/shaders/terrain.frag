#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "light.glsl"

// color: how much grass, soil, sand and rock. The length of the normal is the light from the sky

layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec3 worldNormal;
layout(location = 2) in vec4 kinds;
layout(location = 3) in vec3 localPosition;

layout(location = 0) out vec4 outColor;

// stones: distance to the nearest point of a jittered grid, and which one it is
vec2 pebbles(vec3 p) {
	vec3 i = floor(p), f = p - i;
	vec2 best = vec2(9.0, 0.0);
	for (int k = 0; k < 8; k++) {
		vec3 o = vec3(k & 1, k >> 1 & 1, k >> 2) + step(vec3(0.5), f) - 1.0;
		vec3 c = i + o;
		float h = hash(c), g = hash(c + 17.0);
		vec3 d = o + 0.5 + 0.35 * (vec3(h, g, fract(h * 13.0 + g)) * 2.0 - 1.0) - f;
		float l = dot(d, d) / (0.25 + 0.75 * g);
		if (l < best.x) best = vec2(l, h);
	}
	return best;
}

void main() {
	vec3 p = worldPosition, n = normalize(worldNormal), flatN = n;
	float open = clamp(length(worldNormal), 0.0, 1.0);
	float away = distance(p, frame.camera.xyz);
	float fine = clamp(1.6 - away / 16.0, 0.0, 1.0), middle = clamp(1.6 - away / 60.0, 0.0, 1.0);

	vec4 big = noised(p * 0.11), wide = noised(p * 0.45 + 5.0), mid = noised(p * 1.9 + 11.0);
	vec4 small = fine > 0.0 ? noised(p * 7.3) * fine : vec4(0.0), tiny = fine > 0.0 ? noised(p * 23.0) * fine : vec4(0.0);

	// ragged borders between the materials
	vec4 w = kinds * (0.75 + 0.5 * vec4(mid.x, -mid.x, wide.x, -wide.x) + 0.35 * vec4(small.x, -small.x, -small.x, small.x));
	w = pow(max(w, 0.0), vec4(3.0));
	w /= max(w.x + w.y + w.z + w.w, 1e-5);
	// grass does not hold on steep places
	float bare = smoothstep(0.80, 0.66, flatN.y + 0.08 * mid.x) * w.x;
	w.x -= bare;
	w.y += bare;

	vec3 albedo = vec3(0.0), slope = vec3(0.0);
	float gloss = 0.0;
	if (w.x > 0.003) {
		vec3 c = mix(vec3(0.040, 0.062, 0.018), vec3(0.082, 0.100, 0.030), 0.5 + 0.5 * big.x);
		c = mix(c, vec3(0.125, 0.105, 0.045), smoothstep(0.25, 0.85, wide.x) * 0.45); // dry places
		c *= 0.85 + 0.25 * mid.x * middle + 0.35 * small.x + 0.25 * tiny.x;
		albedo += w.x * c;
		slope += w.x * (mid.yzw * 0.10 * middle + small.yzw * 0.05 + tiny.yzw * 0.012);
	}
	if (w.y > 0.003) {
		vec3 c = mix(vec3(0.082, 0.054, 0.034), vec3(0.135, 0.092, 0.058), 0.5 + 0.5 * wide.x) * (0.9 + 0.25 * mid.x + 0.3 * small.x + 0.25 * tiny.x);
		slope += w.y * (mid.yzw * 0.13 * middle + small.yzw * 0.06 + tiny.yzw * 0.012);
		if (fine > 0.0) {
			vec2 s = pebbles(p * 4.0);
			float stone = smoothstep(0.10, 0.05, s.x) * step(0.45, s.y) * fine;
			c = mix(c * (1.0 - 0.4 * smoothstep(0.2, 0.08, s.x) * step(0.45, s.y) * fine), vec3(0.20, 0.18, 0.155) * (0.7 + 0.6 * fract(s.y * 7.0)), stone);
		}
		albedo += w.y * c;
	}
	if (w.z > 0.003) {
		vec3 c = mix(vec3(0.38, 0.29, 0.18), vec3(0.47, 0.375, 0.245), 0.5 + 0.5 * wide.x) * (0.95 + 0.06 * mid.x + 0.10 * small.x + 0.22 * tiny.x);
		// ripples of the wind and the waves
		float a = dot(p.xz, vec2(9.0, 5.5)) + 2.6 * wide.x + 1.1 * mid.x;
		float ripple = smoothstep(0.75, 0.95, flatN.y) * middle * (0.4 + 0.6 * smoothstep(-0.3, 0.3, big.x));
		slope += w.z * (vec3(9.0, 0.0, 5.5) * cos(a) * 0.014 * ripple + mid.yzw * 0.03 * middle + tiny.yzw * 0.010);
		c *= 1.0 + 0.05 * sin(a) * ripple;
		albedo += w.z * c;
	}
	if (w.w > 0.003) {
		// layers that are bent a little
		float layer = p.y * 1.55 + 0.09 * p.x + 1.3 * big.x + 0.35 * wide.x;
		vec4 bands = noised(vec3(layer * 1.3, 0.5, 0.5)), thin = noised(vec3(layer * 6.0, 3.5, 0.5));
		vec3 c = mix(vec3(0.155, 0.145, 0.135), vec3(0.30, 0.275, 0.24), 0.5 + 0.5 * bands.x);
		c = mix(c, vec3(0.27, 0.20, 0.14), smoothstep(0.3, 0.9, wide.x) * 0.5); // rust
		float side = 1.0 - flatN.y * flatN.y;
		c *= 0.92 + 0.14 * thin.x * middle * side + 0.18 * mid.x + 0.22 * small.x + 0.16 * tiny.x;
		// broken surface: ridges of several sizes, dark where they are deep
		vec4 r1 = noised(vec3(p.x, p.y * 1.6, p.z) * 1.3 + 0.5 * wide.xyz), r2 = noised(vec3(p.x, p.y * 1.4, p.z) * 3.7 + 0.4 * mid.xyz);
		float deep = (1.0 - abs(r1.x)) * 0.6 + (1.0 - abs(r2.x)) * 0.4;
		c *= mix(1.0, 1.25 - 0.75 * pow(deep, 3.0), middle);
		vec3 broken = (r1.yzw * sign(r1.x) * 0.10 + r2.yzw * sign(r2.x) * 0.05) * middle;
		if (fine > 0.0) {
			vec4 grain = noised(p * 51.0);
			c *= 1.0 + 0.22 * grain.x * fine;
			slope += w.w * grain.yzw * 0.007 * fine;
		}
		// lichen and moss where it is flat
		c = mix(c, vec3(0.105, 0.115, 0.04), smoothstep(0.62, 0.9, flatN.y) * smoothstep(-0.1, 0.5, mid.x + 0.5 * wide.x) * 0.65);
		slope += w.w * (wide.yzw * 0.22 + mid.yzw * 0.17 * middle + small.yzw * 0.07 + tiny.yzw * 0.012 + vec3(0.0, thin.y * 0.10 * side * middle, 0.0) + broken);
		albedo += w.w * c;
		gloss += w.w * 0.10;
	}
	n = normalize(n - (slope - dot(slope, flatN) * flatN));

	// dark and shiny where water has been
	vec2 water = waterOver(p.xz);
	float wet = smoothstep(0.22, -0.02, p.y - water.y + 0.10 * mid.x) * smoothstep(3.0, 2.0, water.y - p.y - max(water.x - water.y, 0.0));
	if (water.x > p.y) wet = 1.0;
	albedo = mix(albedo, albedo * albedo * 0.7 + albedo * 0.38, wet);
	gloss = mix(gloss, 0.75, wet * 0.8);
	n = normalize(mix(n, flatN, wet * 0.35));

	outColor = vec4(fog(illuminate(albedo, p, n, open, gloss, wet), p), 1.0);
}
