#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "light.glsl"
#include "materials.glsl"
#include "field.glsl"

layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec3 worldNormal;
layout(location = 2) in vec4 color;
layout(location = 3) in vec3 localPosition; // in meters
layout(location = 4) in vec3 localNormal;
layout(location = 5) flat in vec3 size; // half of it
layout(location = 6) flat in vec3 axisX;
layout(location = 7) flat in vec3 axisY;
layout(location = 8) flat in float look; // 2 + material (see bodies.d) + a random number (0 .. 0.5), 1: plain, less: transparent

layout(location = 9) flat in int form; // 0: with straight edges, 1: round, 2: others

layout(location = 0) out vec4 outColor;

const int wood = 2, stone = 3, metal = 4, foam = 5, explosive = 6, bark = 7;

void main() {
	vec3 smoothN = normalize(worldNormal), p = localPosition, n = normalize(localNormal);
	vec3 dx = dFdx(p), dy = dFdy(p);
	vec3 paint = pow(color.rgb, vec3(1.9));
	paint = mix(paint, vec3(dot(paint, vec3(0.3, 0.6, 0.1))), 0.22) * 0.85;
	int material = look < 1.5 ? 0 : int(look);
	float random = fract(look) * 2.0;
	vec2 offset = vec2(random * 7.31, random * 3.77);
	float light = dot(paint, vec3(0.3, 0.6, 0.1)); // differs a bit from part to part, and shows what is held
	mat3 axes = mat3(axisX, axisY, cross(axisX, axisY));

	Material s = Material(vec3(0.0), 0.0, vec3(0.0), 0.0, 0.0);
	float metalness = 0.0;
	// Edges are never quite sharp: the normal turns there. Stone breaks off more than wood
	vec3 bevel = vec3(0.0);
	float worn = 0.0, gap = 0.0;
	if (form == 0 && material >= wood) {
		vec3 e = size - abs(p);
		float chips = noise(p * 14.0 + random * 9.0), width = material == stone ? 0.012 + 0.045 * chips * chips : material == wood ? 0.008 + 0.012 * chips : 0.012;
		vec3 t = (1.0 - smoothstep(vec3(0.0), vec3(width), e)) * (1.0 - smoothstep(0.6, 0.9, abs(n)));
		bevel = sign(p) * t * 0.9;
		worn = max(max(t.x, t.y), t.z);
		vec3 g = (1.0 - smoothstep(vec3(0.0), vec3(0.006), e)) * (1.0 - smoothstep(0.6, 0.9, abs(n)));
		gap = max(max(g.x, g.y), g.z) * clamp(1.5 - 120.0 * max(length(dx), length(dy)), 0.0, 1.0);
	}
	if (material == wood) {
		// The planks go along the longest side. Sides that are equal except for rounding must not take turns
		int along = size.x > max(size.y, size.z) * 1.01 ? 0 : size.z > max(size.x, size.y) * 1.01 ? 2 : size.y > max(size.x, size.z) * 1.01 ? 1 : 0;
		vec3 u = vec3(along == 0, along == 1, along == 2), v = u.zxy, w = u.yzx;
		float end = smoothstep(0.75, 0.80, abs(dot(n, u)));
		if (end < 1.0 && form == 1) {
			// a log with its bark
			vec3 around = normalize(n - dot(n, u) * u + 1e-5);
			project3(s, 1.0 - end, BARK, mapSize[BARK] * 0.8, vec3(dot(p, v), dot(p, u), dot(p, w)), vec3(dot(around, v), 0.0, dot(around, w)), vec3(dot(dx, v), dot(dx, u), dot(dx, w)), vec3(dot(dy, v), dot(dy, u), dot(dy, w)), 0.0, offset);
			s.slope = s.slope.x * v + s.slope.y * u + s.slope.z * w;
			s.albedo *= vec3(1.9, 1.75, 1.55);
		} else if (end < 1.0) {
			float top = smoothstep(0.45, 0.55, abs(dot(n, v)) / (abs(dot(n, v)) + abs(dot(n, w)) + 1e-4));
			if (top < 1.0) project(s, (1.0 - end) * (1.0 - top), PLANKS, mapSize[PLANKS], p, dx, dy, u, v, offset);
			if (top > 0.0) project(s, (1.0 - end) * top, PLANKS, mapSize[PLANKS], p, dx, dy, u, w, offset + vec2(0.31, 0.5));
		}
		if (end > 0.0) {
			// rings, squeezed a bit so that they are not perfect
			vec2 q = vec2(dot(p, v), dot(p, w)) + (vec2(random, fract(random * 9.0)) - 0.5) * 0.12;
			float r = length(q * vec2(1.0, 1.15)) + 0.012 * noise(vec3(q * 9.0, random * 5.0)), pixel = max(length(dx), length(dy));
			float fine = clamp(1.5 - pixel * 180.0, 0.0, 1.0), ring = 0.5 + 0.5 * sin(r * (560.0 + 90.0 * random) + 4.0 * noise(vec3(q * 5.0, 3.0)));
			float fibre = noise(vec3(q * 260.0, 1.0)), crack = smoothstep(0.93, 1.0, noise(vec3(atan(q.y, q.x) * 7.0, r * 3.0, random * 9.0)));
			s.albedo += end * vec3(0.30, 0.175, 0.085) * (0.75 + 0.35 * noise(vec3(q * 11.0, 5.0)) + fine * (0.16 * ring - 0.08 + 0.2 * fibre - 0.1)) * (1.0 - 0.6 * crack * fine);
			s.rough += end * 0.85;
			s.open += end;
		}
		s.albedo *= vec3(0.56, 0.64, 0.80) * light / 0.125;
		// rain and sun: grey and darker in places. (Belongs to the part, so it moves along)
		float old = noise(p * 1.7 + random * 25.0) * 0.7 + noise(p * 6.0 + random * 11.0) * 0.3;
		s.albedo = mix(s.albedo, vec3(dot(s.albedo, vec3(0.3, 0.6, 0.1))) * vec3(0.96, 0.95, 0.92), 0.25 + 0.45 * smoothstep(0.35, 0.75, old));
		s.albedo *= 1.0 - 0.30 * smoothstep(0.55, 0.30, old);
		s.albedo *= 1.0 + 0.25 * worn;
	} else if (material == stone) {
		project3(s, 1.0, SLATES, mapSize[SLATES], p, n, dx, dy, 0.0, offset);
		s.albedo = mix(s.albedo, vec3(dot(s.albedo, vec3(0.3, 0.6, 0.1))), 0.45) * light / 0.19;
	} else if (material == metal) {
		project3(s, 1.0, METAL, mapSize[METAL], p, n, dx, dy, 0.0, offset);
		// painted, the paint comes off at the edges and in spots
		vec3 edge = size - abs(p);
		float paintLoss = noise(p * 2.3 + random * 9.0) * 0.5 + noise(p * 9.0) * 0.3 + 0.35 * s.height;
		float second = min(max(edge.x, edge.y), min(max(edge.y, edge.z), max(edge.x, edge.z)));
		float rust = smoothstep(0.56, 0.66, paintLoss + 0.22 * smoothstep(0.05, 0.0, second));
		s.albedo = mix(paint * (0.85 + 0.3 * s.height), s.albedo * 1.25, rust);
		s.rough = mix(0.36 + 0.2 * noise(p * 31.0), s.rough, rust);
		s.slope *= mix(0.12, 1.0, rust);
		metalness = 0.55 * (1.0 - rust);
	} else if (material == bark) {
		// from the sides around the trunk. The random number is the height, so the pattern goes on in the next piece
		p.y += random;
		vec3 around = normalize(vec3(n.x, 0.0, n.z) + vec3(1e-4, 0.0, 0.0));
		if (abs(n.y) < 0.8) project3(s, 1.0, BARK, mapSize[BARK] * 0.8, p * vec3(1.0, 0.8, 1.0), around, dx, dy, 0.0, vec2(0.0));
		else {
			float r = length(p.xz);
			s.albedo = vec3(0.30, 0.20, 0.11) * (0.8 + 0.2 * sin(r * 420.0) + 0.2 * noise(p * 20.0));
			s.rough = 0.85;
			s.open = 1.0;
		}
		s.albedo *= 1.15;
		float moss = smoothstep(0.52, 0.75, noise(worldPosition * 2.1) + 0.25 * s.height) * smoothstep(-0.5, 0.6, -axes[0].x * n.x - n.z + 0.4);
		s.albedo = mix(s.albedo, vec3(0.075, 0.095, 0.030) * (0.5 + s.height), moss * 0.6);
	} else {
		s.albedo = paint;
		s.open = 1.0;
		vec4 bumps = noised(p * 45.0) + 0.6 * noised(p * 97.0);
		if (material == foam) {
			s.albedo *= 0.92 + 0.10 * bumps.x;
			s.rough = 0.75;
			s.slope = bumps.yzw * 0.03;
		} else if (material == explosive) {
			// a warning around the middle
			float stripe = step(0.5, fract((p.x + p.z) * 2.6 + p.y * 3.5));
			s.albedo = mix(vec3(0.33, 0.030, 0.018), mix(vec3(0.02), vec3(0.55, 0.36, 0.02), stripe), step(abs(p.y), size.y * 0.24));
			s.albedo *= 0.8 + 0.4 * noise(p * 13.0);
			s.rough = 0.38 + 0.2 * noise(p * 7.0);
			s.slope = noised(p * 11.0).yzw * 0.012;
		} else {
			s.albedo *= 0.62 + 0.3 * noise(p * 9.0) + 0.3 * noise(p * vec3(1.3, 4.0, 1.3));
			s.rough = 0.8;
		}
	}

	s.albedo *= 1.0 - 0.75 * gap;
	s.open *= 1.0 - 0.5 * gap;
	// Dirt that rain throws up from the ground, and less light between them
	float ground = material >= wood && material != bark ? smoothField(worldPosition).w : 1.0, open = 0.9;
	if (ground < 0.6) {
		float dirt = smoothstep(0.45, 0.02, ground + 0.25 * (noise(worldPosition * 7.0) - 0.4));
		s.albedo = mix(s.albedo, vec3(0.105, 0.078, 0.050) * (0.6 + 0.6 * s.height), 0.65 * dirt * (1.0 - 0.5 * metalness));
		s.rough = mix(s.rough, 0.95, dirt * 0.7);
		open *= mix(0.45, 1.0, smoothstep(0.0, 0.5, ground));
	}

	// what was in the water a moment ago is dark at the bottom
	vec2 water = waterOver(worldPosition.xz);
	float wet = smoothstep(0.1, -0.05, worldPosition.y - water.y + 0.05 * (s.height - 0.5));
	s.albedo *= mix(1.0, 0.55, wet * (1.0 - metalness));
	s.rough = mix(s.rough, 0.28, wet * 0.8);
	vec3 bumpy = normalize(bend(smoothN, axes * s.slope) + axes * bevel);
	outColor = vec4(fog(illuminate(min(s.albedo, vec3(0.85)), worldPosition, bumpy, smoothN, open, s.open, s.rough, metalness), worldPosition), min(color.a, 1.0));
}
