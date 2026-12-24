#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "light.glsl"

// The picture without water is known here: it is seen through the surface (bent and filtered) and mirrored in it.

layout(set = 0, binding = 3) uniform sampler2D sceneColor;
layout(set = 0, binding = 4) uniform sampler2D sceneDepth;

layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec3 worldNormal;
layout(location = 2) in vec4 state;

layout(location = 0) out vec4 outColor;

// distance along the direction of the camera
float viewDistance(vec2 uv) {
	float d = textureLod(sceneDepth, uv, 0.0).x;
	return frame.screen.z * frame.screen.w / ((frame.screen.w - frame.screen.z) * d + frame.screen.z);
}

// slope of small waves
vec2 ripples(vec2 p, float t, float away, float rough) {
	vec2 s = vec2(0.0);
	s += noised(vec3(p * 0.9 + vec2(0.25, 0.15) * t, t * 0.45)).yw * 0.050;
	s += noised(vec3(p * 2.3 - vec2(0.30, 0.45) * t, t * 0.8)).yw * 0.026 * clamp(2.0 - away / 40.0, 0.0, 1.0);
	if (away < 25.0) s += noised(vec3(p * 6.1 + vec2(0.7, -0.4) * t, t * 1.5)).yw * 0.010 * clamp(2.0 - away / 12.5, 0.0, 1.0);
	return s * rough;
}

vec3 reflection(vec3 p, vec3 r, vec3 fallback) {
	float jitter = hash(vec3(gl_FragCoord.xy, 3.0)), t = 0.15 + 0.2 * jitter, before = 0.0;
	for (int i = 0; i < 26; i++) {
		vec4 q = frame.viewProjection * vec4(p + r * t, 1.0);
		vec2 uv = q.xy / q.w * 0.5 + 0.5;
		if (q.w <= 0.0 || any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0)))) break;
		float behind = q.w - viewDistance(uv);
		if (behind > 0.0) {
			if (behind > 0.6 + (t - before) * 1.5) { before = t; t = t * 1.22 + 0.12; continue; } // passes behind something
			float low = before, high = t;
			for (int k = 0; k < 5; k++) {
				float m = 0.5 * (low + high);
				vec4 o = frame.viewProjection * vec4(p + r * m, 1.0);
				if (o.w > viewDistance(o.xy / o.w * 0.5 + 0.5)) high = m;
				else low = m;
			}
			q = frame.viewProjection * vec4(p + r * high, 1.0);
			uv = q.xy / q.w * 0.5 + 0.5;
			vec2 edge = smoothstep(vec2(0.0), vec2(0.08), uv) * smoothstep(vec2(1.0), vec2(0.92), uv);
			return mix(fallback, min(textureLod(sceneColor, uv, 0.0).rgb, vec3(6.0)), edge.x * edge.y);
		}
		before = t;
		t = t * 1.22 + 0.12;
	}
	return fallback;
}

void main() {
	vec3 p = worldPosition;
	vec3 toEye = frame.camera.xyz - p;
	float away = length(toEye);
	toEye /= away;
	vec3 plain = normalize(worldNormal);
	vec2 velocity = state.zw;
	float speed = length(velocity), time = frame.camera.w;
	bool below = frame.water.x > 0.5 && dot(plain, toEye) < 0.0;

	// The waves move with the current. Two layers that start again in turns, otherwise they would be torn apart
	float phase = fract(time * 0.5), other = fract(time * 0.5 + 0.5);
	float rough = 0.55 + min(speed * 0.5, 1.2) + 0.7 * smoothstep(0.8, 0.4, abs(p.y - frame.water.y));
	vec2 s;
	if (speed > 0.08) s = mix(ripples(p.xz - velocity * phase * 2.0, time, away, rough), ripples(p.xz + 17.3 - velocity * other * 2.0, time, away, rough), abs(phase * 2.0 - 1.0));
	else s = ripples(p.xz, time, away, rough);
	s *= clamp(state.x * 6.0, 0.25, 1.0);
	vec3 n = normalize(plain - vec3(s.x, 0.0, s.y));
	float falling = smoothstep(0.75, 0.4, plain.y);

	// in a cave the highest water of the column is another one
	float open = p.x > 0.0 && p.z > 0.0 && p.x < worldSize && p.z < worldSize && abs(waterOver(p.xz).x - p.y) > 1.2 && falling < 0.5 ? 0.12 : 1.0;
	float sunny = sunShadow(p, vec3(0.0, 1.0, 0.0));

	// what is behind the surface
	vec2 uv = gl_FragCoord.xy / frame.screen.xy;
	float here = dot(p - frame.camera.xyz, frame.forward.xyz), slant = away / here;
	float straight = max(viewDistance(uv) - here, 0.0) * slant;
	vec3 bend = n - plain;
	vec2 offset = vec2(dot(bend, normalize(frame.right.xyz)), -dot(bend, normalize(frame.up.xyz))) * 0.35 * min(straight, 1.5) / max(here, 0.5);
	float thick = (viewDistance(uv + offset) - here) * slant;
	if (thick < 0.0) { thick = straight; offset = vec2(0.0); }
	vec3 through = textureLod(sceneColor, uv + offset, 0.0).rgb;
	if (below) {
		// from below: outside of a cone above the head the surface is a mirror
		float c = abs(dot(n, toEye));
		vec3 color = mix(waterFog * 1.6, through, smoothstep(0.60, 0.72, c));
		outColor = vec4(fog(color, p), 1.0);
		return;
	}
	thick = min(thick, 60.0);
	vec3 clear = exp(-thick * vec3(0.42, 0.105, 0.085));
	vec3 scattered = vec3(0.010, 0.085, 0.095) * (0.35 + 1.0 * sunny) * open;
	vec3 color = through * clear + scattered * (1.0 - clear);

	// mirror
	if (dot(n, toEye) < 0.02) n = normalize(n + toEye * (0.02 - dot(n, toEye)));
	float fresnel = 0.02 + 0.98 * pow(1.0 - max(dot(n, toEye), 0.0), 5.0);
	vec3 r = reflect(-toEye, n);
	r.y = abs(r.y);
	vec3 sky = skyGradient(r) * open;
	if (away < 90.0 && fresnel > 0.03) sky = reflection(p, r, sky);
	color = mix(color, sky, fresnel * (1.0 - 0.7 * falling));
	vec3 h = normalize(toEye + frame.sun.xyz);
	float width = mix(900.0, 140.0, clamp(away / 90.0, 0.0, 1.0));
	color += sunLight * sunny * open * pow(max(dot(n, h), 0.0), width) * (width * 0.02) * (0.05 + fresnel);

	// foam: carried by the water, on the beach, and where it falls
	vec2 q = p.xz * 2.2;
	float a1 = noise(vec3(q - velocity * phase * 4.4, time * 0.3)) * 0.6 + noise(vec3(q * 3.1 - velocity * phase * 13.6, time * 0.5)) * 0.4;
	float a2 = noise(vec3(q + 9.0 - velocity * other * 4.4, time * 0.3)) * 0.6 + noise(vec3(q * 3.1 + 9.0 - velocity * other * 13.6, time * 0.5)) * 0.4;
	float web = mix(a1, a2, abs(phase * 2.0 - 1.0));
	float isSea = smoothstep(0.8, 0.4, abs(p.y - frame.water.y));
	float beach = isSea * smoothstep(0.55, 0.0, state.x) * (0.45 + 0.35 * sin(time * 1.1 + state.x * 9.0 + 3.0 * noise(vec3(p.xz * 0.3, 0.0))));
	float crest = isSea * smoothstep(0.13, 0.22, swell(p.xz).x) * 0.35 * step(3.0, state.x);
	float amount = clamp(state.y + beach + crest, 0.0, 1.0);
	float foam = smoothstep(1.0 - amount * 0.95, 1.25 - amount * 0.8, web + 0.12) * smoothstep(0.0, 0.05, amount);
	if (falling > 0.0) {
		float streak = noise(vec3(p.xz * 5.0, p.y * 0.9 + time * 5.0)) * 0.6 + noise(vec3(p.xz * 13.0, p.y * 2.0 + time * 8.0)) * 0.4;
		foam = max(foam, falling * smoothstep(0.25, 0.65, streak + 0.25 * state.y));
	}
	vec3 white = vec3(0.82, 0.87, 0.9) * (sunLight * sunny * (0.35 + 0.3 * plain.y) * 0.55 + vec3(0.30, 0.38, 0.48)) * open;
	color = mix(color, white, foam * 0.88);

	// thin water has no visible border
	color = mix(textureLod(sceneColor, uv, 0.0).rgb, color, smoothstep(0.0, 0.05, straight + foam * 0.02));
	float haze = 1.0 - exp(-pow(away / frame.sun.w, 2.0) * 1.6);
	outColor = vec4(mix(color, fog(color, p), clamp(haze * 4.0, 0.0, 1.0)), 1.0);
}
