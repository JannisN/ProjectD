// shadows and the state of the ground, for fragment shaders

layout(set = 0, binding = 1, std430) readonly buffer Moisture { vec2 moisture[]; }; // level of the water, wet up to this height
layout(set = 0, binding = 2) uniform sampler2DShadow shadowMap;

// 1: the sun shines on it
float sunShadow(vec3 p, vec3 n) {
	for (int i = 0; i < 3; i++) {
		float texel = 1.0 / (frame.shadow[i][0].x == 0.0 ? 1.0 : length(vec3(frame.shadow[i][0].x, frame.shadow[i][1].x, frame.shadow[i][2].x))) / 2048.0 / 3.0;
		vec3 q = (frame.shadow[i] * vec4(p + n * texel * 2.5, 1.0)).xyz;
		vec2 inside = abs(vec2(q.x * 3.0 - float(i) - 0.5, q.y - 0.5));
		if (max(inside.x, inside.y) > 0.49) continue;
		vec2 size = vec2(1.0 / 6144.0, 1.0 / 2048.0);
		// turned from pixel to pixel, that hides the steps
		float angle = hash(vec3(gl_FragCoord.xy, 1.0)) * 6.283;
		mat2 turn = mat2(cos(angle), sin(angle), -sin(angle), cos(angle));
		const vec2 at[6] = vec2[6](vec2(0.2, 0.3), vec2(-0.7, 0.5), vec2(0.8, -0.4), vec2(-0.3, -0.9), vec2(0.6, 1.1), vec2(-1.2, -0.3));
		float sum = 0.0;
		for (int k = 0; k < 6; k++) sum += texture(shadowMap, vec3(q.xy + turn * at[k] * size * 1.3, q.z));
		return sum / 6.0;
	}
	return 1.0;
}

// interpolated between the columns; dry columns do not pull the level down
vec2 waterOver(vec2 p) {
	if (any(lessThan(p, vec2(0.0))) || any(greaterThan(p, vec2(worldSize)))) return vec2(frame.water.y, frame.water.y);
	vec2 f = clamp(p / voxel, vec2(0.0), vec2(columns - 1.001));
	ivec2 i = ivec2(f);
	vec2 u = f - vec2(i), sum = vec2(0.0), weight = vec2(1e-5);
	for (int k = 0; k < 4; k++) {
		ivec2 o = ivec2(k & 1, k >> 1);
		vec2 m = moisture[(i.y + o.y) * columns + i.x + o.x];
		float w = (o.x == 1 ? u.x : 1.0 - u.x) * (o.y == 1 ? u.y : 1.0 - u.y);
		vec2 known = vec2(greaterThan(m, vec2(-50.0))) * w;
		sum += m * known;
		weight += known;
	}
	return vec2(weight.x > 0.02 ? sum.x / weight.x : -100.0, weight.y > 0.02 ? sum.y / weight.y : -100.0);
}

// light that waves bundle on the ground
float caustics(vec3 p) {
	vec2 q = p.xz * 0.9 + p.y * 0.3;
	float t = frame.camera.w * 0.7;
	float a = noised(vec3(q * 1.1, t)).x, b = noised(vec3(q * 1.7 + 7.0, t * 1.2)).x;
	float c = (1.0 - abs(a)) * (1.0 - abs(b));
	return 0.6 + 1.7 * pow(c, 5.0);
}

// light of the sun and the sky on something with this normal. open: how much of the sky it sees
vec3 illuminate(vec3 albedo, vec3 p, vec3 n, float open, float gloss, float wet) {
	vec2 w = waterOver(p.xz);
	float direct = max(dot(n, frame.sun.xyz), 0.0);
	if (direct > 0.0) direct *= sunShadow(p, n);
	vec3 sun = sunLight * direct;
	vec3 sky = mix(vec3(0.15, 0.13, 0.10), vec3(0.36, 0.47, 0.66), n.y * 0.5 + 0.5) * open;
	float depth = w.x - p.y;
	if (depth > 0.0 && open > 0.1) {
		// under water: the light is filtered on its way down
		vec3 filtered = exp(-depth * vec3(0.30, 0.07, 0.055) * 1.3);
		sun *= filtered * mix(1.0, caustics(p), clamp(depth * 2.0, 0.0, 1.0) * exp(-depth * 0.25));
		sky *= filtered;
	}
	vec3 color = albedo * (sun + sky + sunLight * 0.05 * open);
	// shine
	vec3 toEye = normalize(frame.camera.xyz - p), h = normalize(toEye + frame.sun.xyz);
	float power = mix(12.0, 180.0, gloss), fresnel = 0.03 + 0.97 * pow(1.0 - max(dot(n, toEye), 0.0), 5.0);
	color += sun * gloss * (power + 8.0) / 25.0 * pow(max(dot(n, h), 0.0), power) * 0.06;
	if (depth < 0.0) color += skyGradient(reflect(-toEye, n)) * fresnel * wet * 0.4 * open;
	return color;
}
