#version 300 es
// exposure, tone mapping (ACES fit by Narkowicz), gamma
precision highp float;
precision highp sampler2D;
in vec2 uv;
uniform sampler2D image;
out vec4 fragColor;
void main() {
	vec3 color = texture(image, uv).rgb * 0.62;
	color = color * (2.51 * color + 0.03) / (color * (2.43 * color + 0.59) + 0.14);
	color = pow(clamp(color, 0.0, 1.0), vec3(1.0 / 2.2));
	// a bit of noise against bands in the gradients
	float noise = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
	fragColor = vec4(color + (noise - 0.5) / 255.0, 1.0);
}
