#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// Joins the new picture with the ones before. Every picture looks at slightly different places inside of the pixels
// (jitter in renderer.d), so together they have smooth edges and little noise.

layout(set = 0, binding = 5) uniform sampler2D picture;
layout(set = 0, binding = 12) uniform sampler2D past;
layout(set = 0, binding = 14) uniform sampler2D depths;
layout(location = 0) out vec4 outColor;

// (very bright pixels count less, otherwise they flicker)
vec3 pack(vec3 c) {
	if (any(isnan(c))) c = vec3(0.0); // (it would stay in the pictures forever)
	c = clamp(c, vec3(0.0), vec3(60.0));
	c /= 1.0 + max(c.r, max(c.g, c.b));
	return vec3(dot(c, vec3(0.25, 0.5, 0.25)), 0.5 * (c.r - c.b), dot(c, vec3(-0.25, 0.5, -0.25)));
}
vec3 unpack(vec3 c) {
	c = max(vec3(c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z), 0.0);
	return c / max(1.0 - max(c.r, max(c.g, c.b)), 0.01);
}

// bicubic with five samples (Jorge Jimenez): the picture does not get blurred when it is moved again and again
vec3 before(vec2 uv) {
	vec2 size = vec2(textureSize(past, 0)), used = frame.past.xy, limit = used - 0.6 / size;
	vec2 at = uv * used * size, middle = floor(at - 0.5) + 0.5, f = at - middle;
	vec2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1.0 + f * f * (-2.5 + 1.5 * f), w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f);
	vec2 w = w1 + w2, a = min((middle - 1.0) / size, limit), b = min((middle + w2 / w) / size, limit), c = min((middle + 2.0) / size, limit);
	vec4 sum = vec4(textureLod(past, vec2(b.x, a.y), 0.0).rgb, 1.0) * w.x * w0.y + vec4(textureLod(past, vec2(a.x, b.y), 0.0).rgb, 1.0) * w0.x * w.y
		+ vec4(textureLod(past, b, 0.0).rgb, 1.0) * w.x * w.y + vec4(textureLod(past, vec2(c.x, b.y), 0.0).rgb, 1.0) * w3.x * w.y
		+ vec4(textureLod(past, vec2(b.x, c.y), 0.0).rgb, 1.0) * w.x * w3.y;
	return max(sum.rgb / sum.a, 0.0);
}

void main() {
	ivec2 pixel = ivec2(gl_FragCoord.xy), last = ivec2(frame.screen.xy) - 1, nearest = pixel;
	float depth = 0.0;
	vec3 here = vec3(0.0), sum = vec3(0.0), squares = vec3(0.0);
	float water = texelFetch(picture, pixel, 0).a; // its waves do not stay where they are
	for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
		ivec2 q = clamp(pixel + ivec2(x, y), ivec2(0), last);
		vec3 c = pack(texelFetch(picture, q, 0).rgb);
		if (x == 0 && y == 0) here = c;
		sum += c;
		squares += c * c;
		float d = texelFetch(depths, q, 0).x;
		if (d > depth) { depth = d; nearest = q; } // the edges move with what is in front
	}
	if (frame.past.z < 0.5) { outColor = vec4(unpack(here), 1.0); return; }

	// where was this place in the last picture?
	vec2 uv = (vec2(pixel) + 0.5) / frame.screen.xy, n = (vec2(nearest) + 0.5) / frame.screen.xy * 2.0 - 1.0;
	vec3 p = frame.camera.xyz + (frame.right.xyz * n.x - frame.up.xyz * n.y + frame.forward.xyz) * distanceOf(depth);
	vec4 q = frame.before * vec4(p, 1.0);
	vec2 moved = (q.xy / q.w - n) * 0.5, there = uv + moved;
	if (q.w <= 0.0 || any(lessThan(there, vec2(0.0))) || any(greaterThan(there, vec2(1.0)))) { outColor = vec4(unpack(here), 1.0); return; }

	// what does not fit to the pixels around was something else that has moved away
	vec3 mean = sum / 9.0, spread = sqrt(max(squares / 9.0 - mean * mean, 0.0)) * 1.15 + 0.002;
	vec3 old = pack(before(there)), off = old - mean, ratio = abs(off) / spread;
	float most = max(ratio.x, max(ratio.y, ratio.z));
	if (most > 1.0) old = mean + off / most;
	float speed = length(moved * frame.screen.xy);
	outColor = vec4(unpack(mix(old, here, water > 0.5 ? 0.30 : mix(0.08, 0.20, clamp(speed / 12.0, 0.0, 1.0)))), 1.0);
}
