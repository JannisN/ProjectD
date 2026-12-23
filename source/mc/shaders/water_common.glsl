// What the two passes over the water share (water_absorb.frag and water.frag): waves, mirror and how much
// gets through. Like in the path tracer the water has no color of its own: what is below it is filtered,
// red light is lost first, and the surface mirrors the sky.

#include "raster_common.glsl"

// smooth random values on a grid and their derivative: x = value, yz = d/dp
vec3 waveNoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	vec2 du = 30.0 * f * f * (f * (f - 2.0) + 1.0);
	float a = skyHash(vec3(i, 3.0)), b = skyHash(vec3(i + vec2(1, 0), 3.0));
	float c = skyHash(vec3(i + vec2(0, 1), 3.0)), d = skyHash(vec3(i + vec2(1, 1), 3.0));
	float k = a - b - c + d;
	return vec3(a + (b - a) * u.x + (c - a) * u.y + k * u.x * u.y, du * (vec2(b - a, c - a) + k * u.yx));
}

// Slope of the surface. Layers of noise, each turned and drifting its own way, so that nothing repeats.
// pixel: size of a pixel on the water, waves smaller than that fade out instead of flickering
vec2 waveSlope(vec2 p, float time, float pixel) {
	// patches with more and less wind
	float wind = 0.35 + 1.3 * skyNoise(p * 0.045 + time * vec2(0.031, 0.017));
	const mat2 turn = mat2(0.737, 0.676, -0.676, 0.737);
	mat2 m = mat2(1.0);
	vec2 slope = vec2(0.0);
	float frequency = 0.23, steepness = 0.05, speed = 0.35;
	for (int i = 0; i < 5; i++) {
		// long swell is not affected by the gusts
		float a = steepness * (i < 2 ? 1.0 : wind) * (1.0 - smoothstep(0.25, 0.7, pixel * frequency));
		vec3 noise = waveNoise(m * p * frequency + vec2(time * speed, time * speed * 0.37) + float(i) * 17.3);
		// the derivative back into world coordinates
		slope += a * (noise.yz * m);
		m = turn * m;
		frequency *= 1.93;
		speed *= 1.25;
		steepness *= i < 2 ? 0.95 : 0.8;
	}
	return slope;
}

struct Water {
	vec3 normal;
	vec3 view; // towards the camera
	float fresnel; // part that is mirrored
	float path; // blocks that the light travels through the water
	bool fromBelow;
};

Water waterSurface() {
	Water w;
	vec3 toCam = pc.camPos.xyz - vWorld;
	w.view = normalize(toCam);
	vec3 n = faceNormal(toCam);
	vec2 footprint = fwidth(vWorld.xz);
	w.fromBelow = n.y < -0.9;
	if (abs(n.y) > 0.9) {
		vec2 slope = waveSlope(vWorld.xz, pc.camPos.w, max(footprint.x, footprint.y));
		n = normalize(vec3(-slope.x, sign(n.y), -slope.y));
	}
	w.normal = n;
	w.fresnel = 0.02 + 0.83 * pow(1.0 - clamp(dot(w.view, n), 0.0, 1.0), 5.0);
	// the mesher stores -(1 + depth of the water below) in the place of the ambient occlusion
	float depth = max(-vAo - 1.0, 0.0);
	// the ray is bent towards the vertical in the water
	float steepness = sqrt(1.0 - (1.0 - w.view.y * w.view.y) / 1.77);
	w.path = w.fromBelow ? 0.0 : min(depth / steepness, 30.0);
	return w;
}

// which part of the light from below comes out, per color
vec3 transmittance(Water w) {
	if (w.fromBelow) return vec3(0.85, 0.93, 0.97);
	// the same colors as in pathtrace.comp
	return vec3(0.55, 0.75, 0.85) * exp(-w.path * vec3(0.22, 0.09, 0.06));
}
