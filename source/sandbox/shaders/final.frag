#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// from light to the colors of the screen

layout(set = 0, binding = 13) uniform sampler2D picture; // from temporal.frag
layout(set = 0, binding = 7) uniform sampler2D glow; // the picture in smaller and smaller sizes
layout(location = 0) flat in float exposure;
layout(location = 0) out vec4 outColor;

// light that is scattered in the lens: all sizes together, four samples hide the pixels of the small ones
vec3 scattered(vec2 uv) {
	vec3 sum = vec3(0.0);
	for (int i = 1; i < 6; i++) {
		vec2 o = exp2(float(i)) / frame.screen.xy;
		for (int k = 0; k < 4; k++) {
			vec2 q = clamp(uv + o * (vec2(k & 1, k >> 1) * 2.0 - 1.0), o, 1.0 - o);
			sum += min(textureLod(glow, q * frame.water.zw, float(i)).rgb, vec3(12.0));
		}
	}
	return sum / 20.0;
}
// the curve of the film industry ("ACES", fitted by Stephen Hill)
vec3 film(vec3 c) {
	const mat3 to = mat3(0.59719, 0.07600, 0.02840, 0.35458, 0.90834, 0.13383, 0.04823, 0.01566, 0.83777);
	const mat3 from = mat3(1.60475, -0.10208, -0.00327, -0.53108, 1.10813, -0.07276, -0.07367, -0.00605, 1.07602);
	c = to * c;
	c = (c * (c + 0.0245786) - 0.000090537) / (c * (0.983729 * c + 0.4329510) + 0.238081);
	return clamp(from * c, 0.0, 1.0);
}
vec3 at(vec2 uv) { return textureLod(picture, inImage(uv), 0.0).rgb; }

void main() {
	vec2 uv = gl_FragCoord.xy / vec2(textureSize(picture, 0)), size = 1.0 / frame.screen.xy;
	vec3 c = at(uv);
	// a bit sharper, but no borders brighter or darker than what is there
	vec3 a = at(uv + vec2(size.x, 0.0)), b = at(uv - vec2(size.x, 0.0)), d = at(uv + vec2(0.0, size.y)), e = at(uv - vec2(0.0, size.y));
	vec3 low = min(c, min(min(a, b), min(d, e))), high = max(c, max(max(a, b), max(d, e)));
	c = clamp(c + (c * 4.0 - a - b - d - e) * 0.16, low, high);
	vec3 wide = scattered(uv);
	c = mix(c, wide, 0.035) + max(wide - 1.2, 0.0) * 0.06;
	vec2 q = uv - 0.5;
	c *= exposure * (1.0 - 0.45 * dot(q, q));
	c = film(c * 1.25);
	c = mix(12.92 * c, 1.055 * pow(c, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, c));
	// (hides the steps between the 256 shades)
	outColor = vec4(c + (hash(vec3(gl_FragCoord.xy, fract(frame.camera.w))) - 0.5) / 255.0, 1.0);
}
