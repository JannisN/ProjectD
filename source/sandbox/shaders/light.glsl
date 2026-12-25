// shadows and the state of the ground, for fragment shaders

#include "columns.glsl"
layout(set = 0, binding = 2) uniform sampler2DShadow shadowMap;
layout(set = 0, binding = 11) uniform sampler2D shadowDepths; // the same without comparing

// clouds between here and the sun
float cloudShadow(vec3 p) {
	vec2 q = p.xz + frame.sun.xz / max(frame.sun.y, 0.1) * (cloudBottom + 150.0 - p.y);
	return 1.0 - 0.72 * smoothstep(0.51, 0.62, cloudCover(q));
}
float mapShadow(vec3 p, vec3 n) {
	for (int i = 0; i < 3; i++) {
		float texel = 1.0 / (frame.shadow[i][0].x == 0.0 ? 1.0 : length(vec3(frame.shadow[i][0].x, frame.shadow[i][1].x, frame.shadow[i][2].x))) / 2048.0 / 3.0;
		vec3 q = (frame.shadow[i] * vec4(p + n * texel * 2.5, 1.0)).xyz;
		vec2 inside = abs(vec2(q.x * 3.0 - float(i) - 0.5, q.y - 0.5));
		if (max(inside.x, inside.y) > 0.49) continue;
		float angle = hash(vec3(gl_FragCoord.xy, fract(frame.camera.w * 7.3))) * 6.283;
		// what is between here and the sun, and how far away? The shadow of something distant is softer
		vec2 meter = vec2(1.0 / 6144.0, 1.0 / 2048.0) / texel; // in the atlas
		float widest = 0.30, blockers = 0.0, depth = 0.0;
		for (int k = 0; k < 8; k++) {
			float r = sqrt((float(k) + 0.5) / 8.0), t = angle + float(k) * 2.4;
			float d = textureLod(shadowDepths, q.xy + vec2(cos(t), sin(t)) * r * widest * meter, 0.0).x;
			if (d < q.z) { depth += d; blockers += 1.0; }
		}
		if (blockers == 0.0) return 1.0;
		float soft = clamp((q.z - depth / blockers) * 320.0 * 0.014, texel * 1.2, widest), sum = 0.0;
		for (int k = 0; k < 10; k++) {
			float r = sqrt((float(k) + 0.5) / 10.0), t = angle + float(k) * 2.4;
			sum += texture(shadowMap, vec3(q.xy + vec2(cos(t), sin(t)) * r * soft * meter, q.z));
		}
		return sum / 10.0;
	}
	return 1.0;
}

// 1: the sun shines on it
float sunShadow(vec3 p, vec3 n) { return mapShadow(p, n) * cloudShadow(p); }

// Level of the water and how far up the ground is wet. Both are smooth surfaces through the nine columns around a point
// (quadratic B-spline like in surface.vert), so their borders do not show the grid.
vec2 waterOver(vec2 p) {
	if (any(lessThan(p, vec2(0.0))) || any(greaterThan(p, vec2(worldSize)))) return vec2(frame.water.y, frame.water.y + 0.1);
	vec2 f = p / voxel;
	ivec2 middle = ivec2(floor(f + 0.5));
	vec2 u = f - vec2(middle);
	vec2 w[3] = vec2[3](0.5 * (0.5 - u) * (0.5 - u), 0.75 - u * u, 0.5 * (0.5 + u) * (0.5 + u));
	float level = 0.0, levels = 0.0, wet = 0.0, wets = 0.0, average = 0.0;
	vec2 dry[9];
	for (int i = 0; i < 9; i++) {
		ivec2 k = ivec2(i % 3, i / 3), c = clamp(middle + k - 1, ivec2(0), ivec2(columns - 1));
		Column o = column[c.y * columns + c.x];
		float a = w[k.x].x * w[k.y].y;
		if (o.surface > -50.0) { level += a * o.surface; levels += a; }
		dry[i] = vec2(0.0);
		if (o.wet > -50.0) { wet += a * o.wet; wets += a; average += o.wet; }
		else dry[i] = vec2(a, o.bottom - 0.25);
	}
	level = levels > 0.02 ? level / levels : -100.0;
	if (wets < 1e-4) return vec2(level, -100.0);
	// dry columns: a bit below the ground, but not above the wet place next to it
	int count = 0;
	for (int i = 0; i < 9; i++) count += dry[i].x == 0.0 ? 1 : 0;
	average /= float(max(count, 1));
	for (int i = 0; i < 9; i++) wet += dry[i].x * min(dry[i].y, average);
	return vec2(level, wet);
}
// 0 .. 1. ragged: moves the border up and down, in meters
float wetness(vec3 p, vec2 water, float ragged) {
	return smoothstep(0.16, -0.06, p.y - water.y + ragged) * smoothstep(3.0, 2.0, water.y - p.y - max(water.x - water.y, 0.0));
}

// light that waves bundle on the ground
float caustics(vec3 p) {
	vec2 q = p.xz * 0.9 + p.y * 0.3;
	float t = frame.camera.w * 0.7;
	float a = noised(vec3(q * 1.1, t)).x, b = noised(vec3(q * 1.7 + 7.0, t * 1.2)).x;
	float c = (1.0 - abs(a)) * (1.0 - abs(b));
	return 0.6 + 1.7 * pow(c, 5.0);
}

// Light of the sun and the sky on something. n: with the small bumps, smoothN: without. open: how much of the sky it sees,
// near: the same for the small bumps (ambient occlusion of the photo), sunny: 0 in the shadow of small bumps
vec3 illuminate(vec3 albedo, vec3 p, vec3 n, vec3 smoothN, float open, float near, float rough, float metal, float sunny) {
	vec2 w = waterOver(p.xz);
	vec3 toEye = normalize(frame.camera.xyz - p), h = normalize(toEye + frame.sun.xyz);
	float nl = max(dot(n, frame.sun.xyz), 0.0), nv = max(dot(n, toEye), 0.03);
	float direct = sunny * nl * smoothstep(-0.05, 0.12, dot(smoothN, frame.sun.xyz));
	if (direct > 0.0) direct *= sunShadow(p, smoothN) * clamp(nl + 2.0 * near * near - 0.6, 0.0, 1.0); // (small bumps cast shadows, too)
	vec3 sun = sunLight * direct;
	vec3 sky = mix(vec3(0.15, 0.13, 0.10), vec3(0.36, 0.47, 0.66), n.y * 0.5 + 0.5) * open * near;
	vec3 bounce = sunLight * 0.05 * open * near;
	float depth = w.x - p.y;
	if (depth > 0.0 && open > 0.1) {
		// under water: the light is filtered on its way down
		vec3 filtered = exp(-depth * vec3(0.30, 0.07, 0.055) * 1.3);
		sun *= filtered * mix(1.0, caustics(p), clamp(depth * 2.0, 0.0, 1.0) * exp(-depth * 0.25));
		sky *= filtered;
	}
	vec3 mirror = mix(vec3(0.04), albedo, metal);
	vec3 color = albedo * (1.0 - metal) * (sun + sky + bounce);
	// shine of the sun: "GGX" with the visibility of Schlick and Smith
	rough = clamp(rough, 0.08, 1.0);
	float a = rough * rough, a2 = a * a, nh = max(dot(n, h), 0.0), k = (rough + 1.0) * (rough + 1.0) / 8.0;
	float around = nh * nh * (a2 - 1.0) + 1.0;
	vec3 fresnel = mirror + (1.0 - mirror) * pow(1.0 - max(dot(toEye, h), 0.0), 5.0);
	color += sun * fresnel * min(a2 / (around * around), 60.0) / (4.0 * mix(nv, 1.0, k) * mix(nl, 1.0, k));
	// and of the sky (the approximation of Brian Karis)
	if (depth < 0.0) {
		vec4 r = rough * vec4(-1.0, -0.0275, -0.572, 0.022) + vec4(1.0, 0.0425, 1.04, -0.04);
		float t = min(r.x * r.x, exp2(-9.28 * nv)) * r.x + r.y;
		vec3 d = reflect(-toEye, n);
		vec3 seen = mix(vec3(0.13, 0.12, 0.10), skyGradient(normalize(vec3(d.x, max(d.y, 0.0) + 0.6 * a, d.z))), smoothstep(-0.1 - a, 0.1 + a, d.y));
		color += seen * (mirror * (t * -1.04 + r.z) + t * 1.04 + r.w) * open * near;
	}
	return color;
}
vec3 illuminate(vec3 albedo, vec3 p, vec3 n, vec3 smoothN, float open, float near, float rough, float metal) {
	return illuminate(albedo, p, n, smoothN, open, near, rough, metal, 1.0);
}
