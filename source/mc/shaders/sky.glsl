// Sky, sun / moon and tone mapping, shared by the rasterizer and the path tracer so that both look alike.
// All colors are linear and unbounded until tonemap().

float dayFactor(vec3 sunDir) {
	return smoothstep(-0.12, 0.2, sunDir.y);
}

// the main light is the sun during the day and a dim moon at night
vec3 mainLightDirection(vec3 sunDir) {
	return sunDir.y >= 0.0 ? sunDir : -sunDir;
}
vec3 mainLightColor(vec3 sunDir) {
	float sun = smoothstep(0.0, 0.2, sunDir.y);
	float moon = smoothstep(0.0, 0.2, -sunDir.y);
	vec3 sunColor = mix(vec3(3.0, 1.9, 1.1), vec3(3.0, 2.85, 2.6), smoothstep(0.0, 0.5, sunDir.y));
	return sunColor * sun + vec3(0.25, 0.32, 0.5) * moon * 0.5;
}

// the light that the sky gives (without details, used to light the world)
vec3 skyColor(vec3 dir, vec3 sunDir) {
	float t = clamp(dir.y * 0.5 + 0.5, 0.0, 1.0);
	float day = dayFactor(sunDir);
	vec3 dayColor = mix(vec3(0.75, 0.85, 0.95), vec3(0.25, 0.45, 0.85), pow(t, 0.7));
	vec3 nightColor = mix(vec3(0.02, 0.03, 0.06), vec3(0.004, 0.008, 0.025), pow(t, 0.7));
	vec3 color = mix(nightColor, dayColor, day);
	// red glow around the sun when it is low
	float low = 1.0 - smoothstep(0.0, 0.45, abs(sunDir.y));
	color += vec3(1.0, 0.45, 0.15) * pow(max(dot(dir, sunDir), 0.0), 6.0) * low * 0.6 * smoothstep(-0.2, 0.1, sunDir.y);
	return color;
}

// ---- the sky that is seen ----

float skyHash(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}

float skyNoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = skyHash(vec3(i, 1.0)), b = skyHash(vec3(i + vec2(1, 0), 1.0));
	float c = skyHash(vec3(i + vec2(0, 1), 1.0)), d = skyHash(vec3(i + vec2(1, 1), 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float skyFbm(vec2 p) {
	float sum = 0.0, amplitude = 0.5;
	for (int i = 0; i < 5; i++) {
		sum += amplitude * skyNoise(p);
		p = mat2(1.6, 1.2, -1.2, 1.6) * p;
		amplitude *= 0.5;
	}
	return sum;
}

// the colors of the atmosphere: deep blue above, haze at the horizon, orange and purple at dusk
vec3 skyGradient(vec3 dir, vec3 sunDir) {
	float up = clamp(dir.y, 0.0, 1.0);
	float day = dayFactor(sunDir);
	vec3 dayColor = mix(vec3(0.36, 0.57, 0.86), vec3(0.025, 0.10, 0.50), pow(up, 0.5));
	vec3 nightColor = mix(vec3(0.012, 0.018, 0.045), vec3(0.0015, 0.003, 0.014), pow(up, 0.5));
	vec3 color = mix(nightColor, dayColor, day);
	float low = (1.0 - smoothstep(0.0, 0.5, abs(sunDir.y))) * smoothstep(-0.25, 0.05, sunDir.y);
	float towardsSun = 0.5 + 0.5 * dot(normalize(dir.xz + vec2(1e-5)), normalize(sunDir.xz + vec2(1e-5)));
	float horizon = pow(1.0 - up, 4.0);
	color = mix(color, vec3(1.25, 0.42, 0.10), low * horizon * pow(towardsSun, 2.0));
	color = mix(color, vec3(0.30, 0.13, 0.33), low * horizon * (1.0 - towardsSun) * 0.7);
	color += vec3(1.0, 0.5, 0.2) * pow(max(dot(dir, sunDir), 0.0), 8.0) * low * 0.7;
	// below the horizon
	return mix(color, color * 0.45, smoothstep(0.0, -0.25, dir.y));
}

// gradient with stars, moon and sun
vec3 skyView(vec3 dir, vec3 sunDir, float time) {
	vec3 color = skyGradient(dir, sunDir);
	float night = 1.0 - smoothstep(-0.15, 0.1, sunDir.y);
	if (night > 0.0 && dir.y > 0.0) {
		vec3 cell = floor(dir * 170.0);
		float h = skyHash(cell);
		if (h > 0.996) {
			float round_ = 1.0 - smoothstep(0.2, 0.6, length(fract(dir * 170.0) - 0.5));
			float twinkle = 0.7 + 0.3 * sin(time * 3.0 + h * 4000.0);
			color += mix(vec3(0.7, 0.8, 1.0), vec3(1.0, 0.85, 0.7), skyHash(cell + 7.0)) * (h - 0.996) * 600.0 * twinkle * night * round_;
		}
	}
	// sun
	float s = max(dot(dir, sunDir), 0.0);
	float sunUp = smoothstep(-0.08, 0.02, dir.y);
	vec3 sunTint = mix(vec3(1.0, 0.45, 0.12), vec3(1.0, 0.92, 0.75), smoothstep(0.0, 0.4, sunDir.y));
	color += sunTint * (smoothstep(0.99930, 0.99950, s) * 18.0 + pow(s, 600.0) * 0.9 + pow(s, 30.0) * 0.12) * sunUp;
	// moon, opposite to the sun
	float m = dot(dir, -sunDir);
	if (m > 0.9990) {
		vec3 right = normalize(cross(vec3(0, 0, 1), -sunDir));
		vec2 face = vec2(dot(dir, right), dot(dir, cross(-sunDir, right))) / 0.045;
		float disk = smoothstep(1.0, 0.92, length(face));
		float craters = 0.65 + 0.7 * skyFbm(face * 2.5 + 11.0);
		color = mix(color, vec3(0.85, 0.9, 1.0) * craters * 0.9, disk * night * sunUp);
	}
	color += vec3(0.25, 0.3, 0.45) * pow(max(m, 0.0), 200.0) * 0.15 * night * sunUp;

	return color;
}

// linear light to what the screen shows
vec3 tonemap(vec3 color) {
	vec3 mapped = color / (color + vec3(0.8));
	return clamp(pow(mapped * 1.35, vec3(1.0 / 2.2)), 0.0, 1.0);
}
