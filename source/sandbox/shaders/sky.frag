#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

layout(location = 0) in vec3 direction;
layout(location = 0) out vec4 outColor;

const float bottom = cloudBottom, top = cloudTop;

// clouds are higher in the middle and flat below
float cloud(vec3 p, int octaves) {
	float h = (p.y - bottom) / (top - bottom);
	if (h < 0.0 || h > 1.0) return 0.0;
	float cover = cloudCover(p.xz);
	p.xz += frame.camera.w * vec2(9.0, 4.0);
	float shape = smoothstep(0.50, 0.66, cover) * 1.15 - 0.30 - h * h * 0.75 - smoothstep(0.12, 0.0, h) * 0.5;
	if (shape < -0.25) return 0.0;
	float fine = 0.0, a = 0.5;
	vec3 q = p * 0.0042;
	for (int i = 0; i < octaves; i++) {
		fine += a * abs(noised(q).x);
		q = q.zxy * 2.23 + 5.1;
		a *= 0.52;
	}
	return clamp((shape + 0.30 - fine * 1.0) * 3.2, 0.0, 1.0);
}

void main() {
	vec3 d = normalize(direction);
	if (frame.water.x > 0.5) {
		outColor = vec4(waterFog, 1.0);
		return;
	}
	vec3 color = skyColor(d);
	// thin ice clouds, very high
	if (d.y > 0.03) {
		vec2 p = d.xz / (d.y + 0.10);
		float a = noise(vec3(p * vec2(1.2, 3.4) + 0.6 * noise(vec3(p * 1.5, 2.0)), 4.0)), b = noise(vec3(p * vec2(4.0, 13.0) + a * 2.0, 8.0));
		color = mix(color, vec3(0.95, 0.97, 1.0), smoothstep(0.45, 1.0, a * 0.7 + b * 0.35) * 0.16 * smoothstep(0.03, 0.3, d.y));
	}
	if (d.y > 0.045) {
		const int steps = 22;
		float from = bottom / d.y, to = min(top / d.y, from + 5000.0), part = (to - from) / float(steps);
		float t = from + part * hash(vec3(gl_FragCoord.xy, fract(frame.camera.w * 3.7))), through = 1.0;
		float s = dot(d, frame.sun.xyz), forward = 0.35 + 1.6 * pow(max(s, 0.0), 8.0) + 5.0 * pow(max(s, 0.0), 60.0);
		vec3 sum = vec3(0.0);
		for (int i = 0; i < steps && through > 0.03; i++, t += part) {
			vec3 p = d * t;
			float density = cloud(p, 4);
			if (density <= 0.0) continue;
			float above = cloud(p + frame.sun.xyz * 60.0, 3) * 90.0 + cloud(p + frame.sun.xyz * 190.0, 2) * 190.0;
			float lit = 0.75 * exp(-above * 0.016) + 0.25 * exp(-above * 0.0035), powder = 1.0 - 0.6 * exp(-density * 5.0);
			vec3 light = sunLight * lit * powder * forward * 1.15 + mix(vec3(0.46, 0.51, 0.58), vec3(0.62, 0.72, 0.90), clamp((p.y - bottom) / (top - bottom), 0.0, 1.0)) * 0.62;
			float hides = 1.0 - exp(-density * part * 0.013);
			sum += through * hides * light;
			through *= 1.0 - hides;
		}
		// they vanish in the haze
		float haze = exp(-from / 9000.0) * smoothstep(0.045, 0.12, d.y);
		color = mix(color, sum + color * through, haze);
	}
	outColor = vec4(color, 1.0);
}
