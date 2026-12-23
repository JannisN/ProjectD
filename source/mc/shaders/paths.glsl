// The two parts of the light. They only depend on the place, the pixel, the number of the frame and the world, so
// that gradient.comp can repeat them.

// one ray for the sun or one lamp, whichever is chosen. The result has more noise than two rays, for bounces
vec3 oneLight(vec3 x, vec3 n) {
	vec3 sunDir = normalize(frame.sun.xyz), lightDir = mainLightDirection(sunDir);
	vec3 sun = mainLightColor(sunDir) * max(dot(n, lightDir), 0.0);
	Reservoir r = chooseLamp(x, n, 8u, vec2(nextFloat(), nextFloat()));
	vec3 lamp = lampLight(x, n, r);
	float a = luminance(sun), b = luminance(lamp), choice = nextFloat() * (a + b);
	vec2 u = vec2(nextFloat(), nextFloat());
	if (a + b <= 0.0) return vec3(0.0);
	if (choice < a) return occluded(x + n * rayOffset, sunSample(lightDir, u), frame.limits.x) ? vec3(0.0) : sun * ((a + b) / a);
	return lampVisible(x, n, lightPoint(lights[r.light], r.point)) ? lamp * ((a + b) / b) : vec3(0.0);
}

// 1: the sun (or moon) shines on it
float sunLight(ivec2 pixel, uint number, vec3 x, vec3 n, out vec3 light) {
	vec3 sunDir = normalize(frame.sun.xyz);
	vec3 dir = sunSample(mainLightDirection(sunDir), noisePair(pixel, number, 0u));
	float nl = dot(n, dir);
	light = vec3(0.0);
	if (nl <= 0.0 || occluded(x + n * rayOffset, dir, frame.limits.x)) return 0.0;
	light = nl * mainLightColor(sunDir);
	return 1.0;
}

Reservoir firstChoice(ivec2 pixel, uint number, vec3 x, vec3 n) {
	return chooseLamp(x, n, 16u, noisePair(pixel, number, 1u));
}

const float brightest = 20.0; // a single sample may not be brighter

vec3 limited(vec3 light) {
	float l = luminance(light);
	return l > brightest ? light * (brightest / l) : light;
}

// what arrives from the thing that a ray from x has hit, or from the sky. The path ends there: the light on the thing is
// read from the cache, or if there is nothing yet only its direct light is calculated
vec3 lightFrom(vec3 x, vec3 dir, Hit h, vec3 y) {
	// the sky without the sun, which is aimed at
	if (!h.hit) return skyColor(dir, normalize(frame.sun.xyz));
	if (h.emissive) return isListed(x, y) ? vec3(0.0) : h.albedo * 9.0;
	vec3 light;
	if (!feature(useCache) || !readCache(y, h.normal, light)) light = oneLight(y, h.normal);
	return h.albedo * light;
}

// one ray in a random direction
vec3 indirectLight(ivec2 pixel, uint number, vec3 x, vec3 n) {
	vec3 from = x + n * rayOffset, dir = cosineSample(n, noisePair(pixel, number, 2u));
	Hit h = trace(from, dir);
	vec3 y = from + dir * h.t;
	if (!h.hit || h.emissive || !feature(useCache) || h.t >= cellSizeAt(y)) return limited(lightFrom(x, dir, h, y));
	// in corners the cells of the cache would be visible, there the path goes on for one more
	vec3 light = oneLight(y, h.normal);
	from = y + h.normal * rayOffset;
	dir = cosineSample(h.normal, vec2(nextFloat(), nextFloat()));
	Hit next = trace(from, dir);
	return limited(h.albedo * (light + lightFrom(y, dir, next, from + dir * next.t)));
}
