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
layout(location = 3) in float sea;

layout(location = 0) out vec4 outColor;

float viewDistance(vec2 uv) { return distanceOf(textureLod(sceneDepth, inImage(uv), 0.0).x); }

// slope of small waves
vec2 ripples(vec2 p, float t, float away, float rough) {
	vec2 s = vec2(0.0);
	s += noised(vec3(p * 0.9 + vec2(0.25, 0.15) * t, t * 0.45)).yw * 0.050;
	s += noised(vec3(p * 2.3 - vec2(0.30, 0.45) * t, t * 0.8)).yw * 0.026 * clamp(2.0 - away / 40.0, 0.0, 1.0);
	if (away < 25.0) s += noised(vec3(p * 6.1 + vec2(0.7, -0.4) * t, t * 1.5)).yw * 0.010 * clamp(2.0 - away / 12.5, 0.0, 1.0);
	return s * rough;
}

// Slope of waves that the wind makes: many with sharp crests, in directions around the one of the wind.
// seen: size of a pixel on the water. Waves that are too small for it are left out, lost: how steep they were
vec2 windWaves(vec2 p, float t, float seen, out float lost) {
	vec2 sum = vec2(0.0);
	lost = 0.0;
	float size = 5.6, angle = 0.55;
	p += 0.5 * vec2(noise(vec3(p * 0.21, 1.0)), noise(vec3(p * 0.21, 9.0)));
	for (int i = 0; i < 13; i++) {
		float k = 6.2832 / size, w = sqrt(9.81 * k);
		float a = angle + (fract(float(i) * 0.618 + 0.3) - 0.5) * 3.1;
		vec2 d = vec2(cos(a), sin(a));
		float x = dot(d, p) * k - w * t + float(i) * 2.1, crest = exp(1.6 * (sin(x) - 1.0));
		float there = smoothstep(2.0, 6.0, size / seen), steep = 0.105 * pow(size, 0.12);
		// every length comes in groups, and is pushed around by the longer ones, otherwise they would form a pattern
		if (there > 0.0) {
			float group = 0.25 + 1.5 * noise(vec3(p / size * 0.31 + float(i) * 5.3, t * 0.12)), push = crest * cos(x);
			sum += d * (steep * 1.6 * push * there * group);
			p += (d * push + vec2(-d.y, d.x) * (group - 1.0) * 0.8) * size * 0.11;
		}
		lost += steep * steep * 0.45 * (1.0 - there * there);
		size *= 0.735;
	}
	return sum;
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
			return mix(fallback, min(textureLod(sceneColor, inImage(uv), 0.0).rgb, vec3(6.0)), edge.x * edge.y);
		}
		before = t;
		t = t * 1.22 + 0.12;
	}
	return fallback;
}

// x: how early foam appears at a place, y: brightness of the bubbles
vec2 froth(vec2 q, float t, float away) {
	float bend = noise(vec3(q * 1.3, t * 0.2));
	float web = (1.0 - abs(noised(vec3(q * 2.4 + bend * 0.8, t * 0.35)).x)) * 0.5 + (1.0 - abs(noised(vec3(q * 6.3 + bend, t * 0.6)).x)) * 0.3 + noise(vec3(q * 1.1 + 3.0, t * 0.2)) * 0.2;
	float bubbles = away < 30.0 ? noise(vec3(q * 21.0, t * 0.8)) * 0.6 + noise(vec3(q * 47.0, t)) * 0.4 : 0.5;
	return vec2(web * 0.85 + bubbles * 0.15, mix(web, bubbles, 0.5));
}

void main() {
	vec3 p = worldPosition;
	vec3 toEye = frame.camera.xyz - p;
	float away = length(toEye);
	toEye /= away;
	vec3 bigWaves = swell(p.xz) * sea;
	vec3 plain = normalize(worldNormal / max(worldNormal.y, 0.05) - vec3(bigWaves.y, 0.0, bigWaves.z));
	vec2 velocity = state.zw;
	float speed = length(velocity), time = frame.camera.w;
	bool below = frame.water.x > 0.5 && dot(plain, toEye) < 0.0;

	// The waves move with the current. Two layers that start again in turns, otherwise they would be torn apart
	float phase = fract(time * 0.5), other = fract(time * 0.5 + 0.5);
	float rough = 0.55 + min(speed * 0.5, 1.2) + 0.7 * smoothstep(0.8, 0.4, abs(p.y - frame.water.y));
	vec2 s;
	if (speed > 0.08) s = mix(ripples(p.xz - velocity * phase * 2.0, time, away, rough), ripples(p.xz + 17.3 - velocity * other * 2.0, time, away, rough), abs(phase * 2.0 - 1.0));
	else s = ripples(p.xz, time, away, rough);
	// waves of the wind: strong on the sea, weak on the lake, in gusts
	float gusts = 0.45 + 1.1 * noise(vec3(p.xz * 0.045 - time * vec2(0.10, 0.06), time * 0.05)), wind = gusts * mix(0.22, 0.85, smoothstep(0.8, 0.4, abs(p.y - frame.water.y))) * smoothstep(1.0, 0.2, speed) * mix(0.3, 1.0, smoothstep(0.1, 2.0, state.x));
	float seen = away * 2.0 * length(frame.up.xyz) / frame.screen.y / clamp(sqrt(max(toEye.y, 0.0)), 0.12, 1.0), lost;
	s += windWaves(p.xz, time, seen, lost) * wind;
	lost *= wind * wind;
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
	vec3 through = textureLod(sceneColor, inImage(uv + offset), 0.0).rgb;
	if (below) {
		// from below: outside of a cone above the head the surface is a mirror
		float c = abs(dot(n, toEye));
		vec3 color = mix(waterFog * 1.6, through, smoothstep(0.60, 0.72, c));
		outColor = vec4(fog(color, p), 1.0);
		return;
	}
	// the ground ends with the simulated world, there it has to be too deep to be seen
	vec2 inside = min(p.xz, worldSize - p.xz);
	thick = min(thick + 40.0 * smoothstep(14.0, 1.0, min(inside.x, inside.y)), 60.0);
	vec3 clear = exp(-thick * vec3(0.46, 0.135, 0.125));
	vec3 scattered = vec3(0.014, 0.056, 0.058) * (0.35 + 1.0 * sunny) * open;
	vec3 color = through * clear + scattered * (1.0 - clear);

	// mirror
	if (dot(n, toEye) < 0.02) n = normalize(n + toEye * (0.02 - dot(n, toEye)));
	float fresnel = 0.02 + 0.98 * pow(1.0 - max(dot(n, toEye), 0.0), 5.0);
	vec3 r = reflect(-toEye, n);
	r.y = abs(r.y);
	fresnel /= 1.0 + 9.0 * lost; // (steep waves that are too small to be seen show their fronts)
	r.y += lost * 1.5;
	r = normalize(r);
	vec3 sky = skyMirror(r) * open;
	if (away < 90.0 && fresnel > 0.03) sky = reflection(p, r, sky);
	color = mix(color, sky, fresnel * (1.0 - 0.7 * falling));
	vec3 h = normalize(toEye + frame.sun.xyz);
	float width = 1.0 / (1.0 / 900.0 + lost * 1.2);
	color += sunLight * sunny * open * pow(max(dot(n, h), 0.0), width) * (width * 0.02) * (0.05 + fresnel);

	// foam: carried by the water, on the beach, and where it falls. Bubbles between the threads of a web
	float isSea = smoothstep(0.8, 0.4, abs(p.y - frame.water.y));
	float beach = isSea * smoothstep(0.55, 0.0, state.x) * (0.45 + 0.35 * sin(time * 1.1 + state.x * 9.0 + 3.0 * noise(vec3(p.xz * 0.3, 0.0))));
	float crest = isSea * smoothstep(0.13, 0.22, bigWaves.x) * 0.35 * step(3.0, state.x);
	float amount = clamp(state.y * 0.8 + beach + crest, 0.0, 0.92);
	float foam = 0.0, relief = 0.5;
	if (amount > 0.01) {
		vec2 f1 = froth(p.xz - velocity * phase * 2.0, time, away), f2 = froth(p.xz + 4.1 - velocity * other * 2.0, time, away);
		vec2 f = mix(f1, f2, abs(phase * 2.0 - 1.0));
		foam = smoothstep(1.0 - amount, 1.35 - amount * 0.75, f.x) * smoothstep(0.0, 0.05, amount);
		relief = f.y;
	}
	if (falling > 0.0) {
		// threads: long in the direction of the fall. (The coordinates must not turn with the surface, small turns
		// far away from the origin are large jumps)
		float s1 = noise(vec3(p.x * 4.0, p.y * 0.7 + time * 3.0, p.z * 4.0)), s2 = noise(vec3(p.x * 11.0, p.y * 1.5 + time * 5.5, p.z * 11.0)), s3 = away < 25.0 ? noise(vec3(p.x * 29.0, p.y * 3.5 + time * 11.0, p.z * 29.0)) : 0.5;
		float thread = s1 * 0.45 + s2 * 0.35 + s3 * 0.2;
		float f = falling * smoothstep(0.30, 0.68, thread + 0.2 * state.y);
		relief = mix(relief, s2 * 0.5 + s3 * 0.5, falling);
		foam = max(foam, f * 0.92);
	}
	vec3 white = vec3(0.80, 0.86, 0.89) * (sunLight * sunny * (0.35 + 0.3 * plain.y) * 0.5 + vec3(0.30, 0.38, 0.48)) * open * (0.55 + 0.75 * relief);
	color = mix(color, white, foam * (0.62 + 0.33 * relief));

	// thin water has no visible border
	color = mix(textureLod(sceneColor, inImage(uv), 0.0).rgb, color, smoothstep(0.0, 0.05, straight + foam * 0.02));
	float haze = 1.0 - exp(-pow(away / frame.sun.w, 2.0) * 1.6);
	outColor = vec4(mix(color, fog(color, p), clamp(haze * 4.0, 0.0, 1.0)), 1.0);
}
