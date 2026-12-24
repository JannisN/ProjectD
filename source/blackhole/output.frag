#version 300 es
// adds the bloom, tone mapping, srgb
precision highp float;
in vec2 uv;
out vec4 fragColor;
uniform sampler2D scene;
uniform sampler2D bloom;
uniform float bloomAmount;
uniform float bloomScale;
uniform float exposure;
vec3 aces(vec3 x) {
	return clamp(x * (2.51 * x + 0.03) / (x * (2.43 * x + 0.59) + 0.14), 0.0, 1.0);
}
void main() {
	vec3 color = mix(texture(scene, uv).rgb, texture(bloom, uv).rgb * bloomScale, bloomAmount);
	color = aces(color * exposure);
	color = mix(12.92 * color, 1.055 * pow(color, vec3(1.0 / 2.4)) - 0.055, step(0.0031308, color));
	// dithering against banding in the dark areas
	float dither = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
	fragColor = vec4(color + (dither - 0.5) / 255.0, 1);
}
