#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "light.glsl"

// Light of the sun that haze scatters towards the camera: follows the view and asks the shadow map at some places.
// The noise between the pixels vanishes in temporal.frag.

layout(set = 0, binding = 4) uniform sampler2D sceneDepth;
layout(location = 0) out vec4 outColor;

void main() {
	vec2 q = gl_FragCoord.xy / frame.screen.xy * 2.0 - 1.0;
	vec3 d = frame.right.xyz * q.x - frame.up.xyz * q.y + frame.forward.xyz;
	bool under = frame.water.x > 0.5;
	float far = min(distanceOf(texelFetch(sceneDepth, ivec2(gl_FragCoord.xy), 0).x), (under ? 16.0 : 60.0) / length(d)), l = length(d);
	if (!under && d.y < 0.0) far = min(far, min(frame.water.y - frame.camera.y, 0.0) / d.y); // (the sea is not in the depth)
	int steps = under ? 20 : 12;
	float start = hash(vec3(gl_FragCoord.xy, 11.0 + fract(frame.camera.w * 6.1)));
	vec3 sum = vec3(0.0);
	float s = dot(d / l, frame.sun.xyz);
	for (int i = 0; i < steps; i++) {
		float x = (float(i) + start) / float(steps);
		x *= x; // more of them near the camera
		vec3 p = frame.camera.xyz + d * x * far;
		float part = 2.0 * sqrt(x) / float(steps) * far * l, lit = 1.0;
		for (int k = 0; k < 3; k++) {
			vec3 m = (frame.shadow[k] * vec4(p, 1.0)).xyz;
			if (max(abs(m.x * 3.0 - float(k) - 0.5), abs(m.y - 0.5)) > 0.49) continue;
			lit = textureLod(shadowMap, m, 0.0);
			break;
		}
		if (under) {
			float deep = max(waterOver(p.xz).x - p.y, 0.0), beam = noise(vec3((p.xz - frame.sun.xz / frame.sun.y * p.y) * 2.3, frame.camera.w * 0.5));
			sum += part * lit * smoothstep(0.35, 0.85, beam) * exp(-(deep + x * far * l) * vec3(0.30, 0.09, 0.08)) * vec3(0.011, 0.023, 0.023);
		} else {
			float low = exp(-max(p.y - 14.0, 0.0) * 0.05); // the haze lies in the valleys
			sum += part * lit * low * vec3(0.0012);
		}
	}
	const float g = 0.72;
	float phase = under ? 0.6 + 0.6 * max(s, 0.0) : (1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * s, 1.5) * 0.55 + 0.12;
	outColor = vec4(sum * sunLight * phase, 1.0);
}
