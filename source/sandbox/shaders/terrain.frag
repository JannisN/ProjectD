#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "light.glsl"
#include "ground.glsl"

layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec3 worldNormal; // its length is the light from the sky
layout(location = 2) in vec4 kinds;
layout(location = 3) in vec3 flatPosition; // without the relief: the materials belong to this place

layout(location = 0) out vec4 outColor;

// colors of the photos in this landscape
const vec3 tints[6] = vec3[6](vec3(0.30, 0.47, 0.32), vec3(0.62, 0.66, 0.80), vec3(1.18, 1.72, 2.45), vec3(0.85, 1.30, 2.3), vec3(0.92, 1.22, 1.65), vec3(0.85, 0.92, 1.05));

// Do the small bumps of the photo hide the sun? Follows the ray over the height map, on the side that p shows most
float bumpShadow(int layer, vec3 p, vec3 n, vec3 dx, vec3 dy, bool second) {
	vec3 sun = frame.sun.xyz, along = sun - dot(sun, n) * n, a = abs(n);
	float flatness = length(along), rise = dot(sun, n) / max(flatness, 0.05), size = mapSize[layer];
	if (rise < 0.03) return 1.0;
	along /= max(flatness, 0.05);
	float turn = turnOf(layer, second), c = cos(turn), d = sin(turn);
	vec2 offset = second ? secondOffset : vec2(0.0);
	// (the same axes as in project3)
	vec3 u = vec3(1, 0, 0), v = vec3(0, -1, 0);
	if (a.y > max(a.x, a.z)) v = vec3(0, 0, 1);
	else if (a.x > a.z) u = vec3(0, 0, 1);
	else offset += 0.5;
	vec3 s = c * u + d * v, t = c * v - d * u;
	vec2 at = vec2(dot(p, s), dot(p, t)) / size + offset, to = vec2(dot(along, s), dot(along, t)) / size;
	vec2 gx = vec2(dot(dx, s), dot(dx, t)) / size, gy = vec2(dot(dy, s), dot(dy, t)) / size;
	float high = relief[layer], here = textureGrad(colorMaps, vec3(at, layer), gx, gy).a * high;
	float reach = min((high - here) / rise, 0.16), hidden = 0.0, start = hash(vec3(gl_FragCoord.xy, 3.0 + fract(frame.camera.w * 5.1)));
	const int steps = 10;
	for (int i = 0; i < steps; i++) {
		float x = (float(i) + 0.2 + 0.8 * start) / float(steps);
		x *= x * reach;
		float above = textureGrad(colorMaps, vec3(at + to * x, layer), gx, gy).a * high - here - rise * x;
		hidden = max(hidden, above / (0.0015 + 0.10 * x)); // (the sun is not a point)
	}
	return 1.0 - clamp(hidden, 0.0, 1.0);
}

void main() {
	vec3 p = flatPosition, smoothN = normalize(worldNormal), dx = dFdx(p), dy = dFdy(p);
	float open = clamp(length(worldNormal), 0.0, 1.0), away = distance(p, frame.camera.xyz);
	float w[6];
	groundWeights(p, smoothN, kinds, w);
	float big = noised(p * 0.11).x, wide = noised(p * 0.45 + 5.0).x, mid = noised(p * 1.9 + 11.0).x;
	// far away larger copies of the photos cover the pattern of the small ones
	float second = version(p), far = smoothstep(14.0, 50.0, away) * 0.75;

	float fine = smoothstep(12.0, 7.0, away), close = smoothstep(6.0, 2.5, away);
	vec4 shape = away < 60.0 ? roughShape(p, w, fine) * smoothstep(60.0, 35.0, away) : vec4(0.0);

	vec3 dxReal = dFdx(worldPosition), dyReal = dFdy(worldPosition), realN = cross(dxReal, dyReal);
	float area = length(realN), before = length(cross(dx, dy));
	bool solid = area > 1e-10 && before > 1e-10;
	float stretched = solid ? smoothstep(1.7, 3.2, area / before) * fine : 0.0;
	vec3 steepN = solid ? realN / area : smoothN;
	float facing = dot(steepN, normalize(frame.camera.xyz - worldPosition));
	if (facing < 0.0) steepN = -steepN;

	Material layer[6];
	float value[6], top = 0.0;
	for (int i = 0; i < groundLayers; i++) {
		layer[i] = Material(vec3(0.0), 0.0, vec3(0.0), 0.0, 0.0);
		value[i] = 0.0;
		if (w[i] < 0.01) continue;
		float size = mapSize[i];
		if (far < 0.99) {
			if (second < 0.99) project3(layer[i], (1.0 - far) * (1.0 - second), i, size, p, smoothN, dx, dy, 0.0, vec2(0.0));
			if (second > 0.01) project3(layer[i], (1.0 - far) * second, i, size, p, smoothN, dx, dy, turnOf(i, true), secondOffset);
		}
		if (far > 0.01) project3(layer[i], far, i, size * 4.3, p, smoothN, dx, dy, i == ROCK ? 0.0 : 1.0, vec2(0.2));
		// what is higher lies on top
		value[i] = w[i] + 0.5 * layer[i].height * smoothstep(0.0, 0.2, w[i]);
		top = max(top, value[i]);
	}
	int main_ = 0;
	for (int i = 1; i < groundLayers; i++) if (value[i] > value[main_]) main_ = i;
	vec3 albedo = vec3(0.0), slope = vec3(0.0);
	float rough = 0.0, near = 0.0, height = 0.0, total = 0.0;
	for (int i = 0; i < groundLayers; i++) {
		float v = max(value[i] - top + 0.18, 0.0) * step(0.01, w[i]);
		if (v <= 0.0) continue;
		vec3 c = layer[i].albedo * tints[i];
		if (i == GRASS) {
			c = mix(c, vec3(dot(c, vec3(0.3, 0.6, 0.1))) * vec3(0.85, 1.15, 0.36), 0.35); // the photo has many dry leaves
			c *= mix(vec3(0.80, 0.92, 0.80), vec3(1.15, 1.08, 1.05), 0.5 + 0.5 * big);
			c = mix(c, c * vec3(1.55, 1.10, 1.05), smoothstep(0.25, 0.85, wide) * 0.5); // dry places
		} else if (i == SAND) {
			c *= 0.93 + 0.10 * wide;
		} else if (i == ROCK || i == CLIFF) {
			// layers, rust, and moss where it is flat
			c = mix(c, vec3(dot(c, vec3(0.3, 0.6, 0.1))) * vec3(1.06, 1.0, 0.92), 0.6);
			// dust and dirt in the cracks, worn edges
			c *= mix(vec3(0.50, 0.44, 0.38), vec3(1.0), smoothstep(0.05, 0.45, layer[i].height)) * (1.0 + 0.35 * smoothstep(0.65, 0.95, layer[i].height));
			float band = noised(vec3((p.y * 1.55 + 0.09 * p.x + 1.3 * big + 0.35 * wide) * 1.3, 0.5, 0.5)).x;
			c *= 1.0 + 0.28 * band;
			c = mix(c, c * vec3(1.15, 0.88, 0.68), smoothstep(0.2, 0.9, wide) * 0.6);
			c = mix(c, vec3(0.085, 0.100, 0.032) * (0.5 + layer[i].height), smoothstep(0.62, 0.92, smoothN.y) * smoothstep(-0.1, 0.5, mid + 0.5 * wide) * smoothstep(0.7, 0.3, layer[i].height) * 0.8);
		} else {
			c *= 0.95 + 0.16 * wide + 0.08 * mid;
		}
		albedo += v * c;
		slope += v * layer[i].slope;
		rough += v * layer[i].rough;
		near += v * layer[i].open;
		height += v * layer[i].height;
		total += v;
	}
	albedo = min(albedo / total, vec3(0.75));
	slope /= total;
	rough /= total;
	near /= total;
	height /= total;
	float smallSize = mapSize[main_] / 5.3; // (outside of the branch: the neighbours of a pixel need it too)
	if (close > 0.0) {
		// a small copy of the photo for what is too fine for the large one
		Material small = Material(vec3(0.0), 0.0, vec3(0.0), 0.0, 0.0);
		project3(small, 1.0, main_, smallSize, p, smoothN, dx, dy, main_ == ROCK ? 0.0 : 0.7, vec2(0.13));
		vec3 average = textureLod(colorMaps, vec3(0.5, 0.5, float(main_)), 10.0).rgb;
		float strength = close * (main_ == ROCK || main_ == CLIFF ? 0.85 : 0.5);
		albedo *= mix(vec3(1.0), clamp(small.albedo / average, 0.35, 2.0), strength);
		slope += small.slope * strength;
		near *= mix(1.0, small.open, 0.6 * close);
	}
	if (stretched > 0.0 && (main_ == ROCK || main_ == CLIFF)) {
		// the sides of the relief: the photo would be pulled apart there, so it is put on the real surface
		Material side = Material(vec3(0.0), 0.0, vec3(0.0), 0.0, 0.0);
		float seen = away * 2.0 * length(frame.up.xyz) / frame.screen.y / clamp(abs(facing), 0.3, 1.0);
		project3(side, 1.0, main_, mapSize[main_] * 0.6, worldPosition, steepN, seen, vec2(0.31));
		vec3 c = side.albedo * tints[main_];
		c = mix(c, vec3(dot(c, vec3(0.3, 0.6, 0.1))) * vec3(1.06, 1.0, 0.92), 0.6) * (0.55 + 0.5 * side.height);
		albedo = mix(albedo, c, stretched);
		slope = mix(slope, side.slope, stretched);
		rough = mix(rough, side.rough, stretched);
	}
	// the relief is higher than in the photo, so it is steeper and darker in the hollows
	slope = slope * mix(1.0, 1.5, fine) + shape.xyz;
	near *= mix(1.0, smoothstep(-0.25, 0.55, height), 0.6) * clamp(1.0 + shape.w * 5.0, 0.6, 1.0);
	near = 0.28 + 0.72 * near; // light that comes from the other side of a crack
	float sunny = 1.0;
	if (away < 14.0) sunny = mix(1.0, bumpShadow(main_, p, smoothN, dx, dy, second > 0.5), smoothstep(14.0, 8.0, away));

	// ripples of the wind and the waves on sand
	float ripple = w[SAND] * smoothstep(0.75, 0.95, smoothN.y) * clamp(1.6 - away / 60.0, 0.0, 1.0) * (0.4 + 0.6 * smoothstep(-0.3, 0.3, big));
	float a = dot(p.xz, vec2(9.0, 5.5)) + 2.6 * wide + 1.1 * mid;
	slope += vec3(9.0, 0.0, 5.5) * cos(a) * 0.014 * ripple;
	// larger unevenness that the mesh does not have
	slope += noised(p * 1.9 + 11.0).yzw * 0.05 * (1.0 - w[SAND]);

	rough = mix(rough, 1.0, 0.85 * w[GRASS]); // (blades in all directions do not mirror the sky)

	// Dark and shiny where water has been. It stays in the hollows for longer
	p = worldPosition;
	vec2 water = waterOver(p.xz);
	float wet = wetness(p, water, 0.07 * mid + 0.10 * (height - 0.5));
	wet = max(wet, smoothstep(-0.02, 0.03, water.x - p.y));
	// the sea makes the beach damp, further up than its waves reach now
	wet = max(wet, 0.85 * w[SAND] * smoothstep(0.42, 0.24, p.y - frame.water.y + 0.12 * wide + 0.05 * mid + 0.04 * big));
	albedo = mix(albedo, albedo * (0.36 + 0.5 * albedo), wet);
	rough = mix(rough, mix(0.22, 0.5, smoothstep(0.2, 0.7, height)) + 0.2 * w[GRASS], wet * 0.85);
	slope *= 1.0 - 0.45 * wet * smoothstep(0.7, 0.2, height);

	outColor = vec4(fog(illuminate(albedo, p, bend(smoothN, slope), smoothN, open, near, rough, 0.0, sunny), p), 1.0);
}
