// which materials the terrain has at a point, for its shape (terrain.tese) and its color (terrain.frag)

#include "materials.glsl"

const int groundLayers = 6;
// height of the relief in meters
const float relief[6] = float[6](0.060, 0.085, 0.025, 0.170, 0.150, 0.075);
// how much higher a layer lies than the ones next to it
const float lift[6] = float[6](0.030, 0.0, 0.0, 0.0, 0.0, 0.015);

// kinds: how much grass, soil, sand and rock the vertices have
void groundWeights(vec3 p, vec3 n, vec4 kinds, out float w[6]) {
	float wide = noised(p * 0.45 + 5.0).x, mid = noised(p * 1.9 + 11.0).x;
	// ragged borders
	vec4 k = pow(max(kinds * (1.0 + 0.45 * vec4(mid, -mid, wide, -wide)), 0.0), vec4(2.0));
	k /= max(k.x + k.y + k.z + k.w, 1e-5);
	// grass does not hold on steep places
	float bare = smoothstep(0.82, 0.66, n.y + 0.08 * mid) * k.x;
	k.x -= bare;
	k.y += bare;
	float flatness = smoothstep(0.80, 0.93, n.y);
	// gravel lies on flat rock, and in some places on the soil
	float gravel = flatness * smoothstep(0.0, 0.35, wide + 0.35 * mid), some = flatness * smoothstep(0.30, 0.55, wide - 0.4 * mid);
	// layers of stone show at the sides
	float cliff = max(smoothstep(-0.25, 0.25, noised(p * vec3(0.16, 0.3, 0.16) + 2.0).x + 0.4 * wide), smoothstep(0.70, 0.84, n.y + 0.06 * mid));
	w[GRASS] = k.x;
	w[SOIL] = k.y * (1.0 - some);
	w[SAND] = k.z;
	w[ROCK] = k.w * (1.0 - gravel) * (1.0 - cliff);
	w[CLIFF] = k.w * (1.0 - gravel) * cliff;
	w[PEBBLES] = k.w * gravel + k.y * some;
}
// Broken stone: every cell of a jittered grid is a piece of a tilted plane, with soft edges. Gradient and height in cells
vec4 facets(vec3 p, float tilt) {
	vec3 i = floor(p - 0.5), all = vec3(0.0), slope = vec3(0.0);
	float sum = 0.0, height = 0.0;
	for (int k = 0; k < 8; k++) {
		vec3 c = i + vec3(k & 1, k >> 1 & 1, k >> 2);
		float a = hash(c), b = hash(c + 17.0), d = hash(c + 41.0);
		vec3 r = vec3(a, b, d) * 2.0 - 1.0, o = p - (c + 0.5 + 0.3 * r.yzx), g = r.zxy * tilt;
		float w = exp(-20.0 * dot(o, o)), h = dot(g, o) + (fract(a * 7.0 + d) - 0.5) * 0.45 * tilt;
		vec3 dw = -40.0 * w * o;
		sum += w;
		all += dw;
		height += w * h;
		slope += w * g + dw * h;
	}
	height /= sum;
	return vec4((slope - height * all) / sum, height);
}
// The shape of the ground between the grid of the simulation and the photos, gradient and height in meters
vec4 roughShape(vec3 p, float w[6], float fine) {
	float stone = w[ROCK] + w[CLIFF], soil = w[SOIL];
	vec4 r = vec4(0.0);
	if (stone > 0.02) {
		const vec3 flatter = vec3(1.0, 1.5, 1.0); // pieces are wider than high
		vec4 a = facets(p * flatter / 0.85, 0.42);
		r += stone * vec4(a.xyz * flatter, a.w * 0.85);
		if (fine > 0.0) {
			vec4 b = facets(p * flatter / 0.24 + 7.0, 0.42);
			r += stone * fine * vec4(b.xyz * flatter, b.w * 0.24);
		}
	}
	if (soil > 0.02 && fine > 0.0) {
		vec4 b = facets(p / 0.17 + 3.0, 0.5); // clods
		r += soil * fine * vec4(b.xyz, b.w * 0.17);
	}
	return r;
}

// Two versions of every photo in patches, so that nobody sees that they repeat. x: how much of the second one
float version(vec3 p) { return smoothstep(-0.12, 0.12, noised(p * 0.55 + 23.0).x + 0.3 * noised(p * 2.3).x); }
// (the layers of stone stay level)
float turnOf(int layer, bool second) { return second ? (layer == ROCK ? 3.14159 : 2.0) : 0.0; }
const vec2 secondOffset = vec2(0.37, 0.71);
