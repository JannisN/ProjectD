#version 300 es
// bloom: 3x3 tent filter, used for going down and up the chain of smaller images
precision highp float;
in vec2 uv;
out vec4 fragColor;
uniform sampler2D image;
uniform vec2 offset; // distance of the samples in uv space
uniform float strength;
void main() {
	vec3 sum = 4.0 * texture(image, uv).rgb;
	sum += 2.0 * texture(image, uv + vec2(offset.x, 0)).rgb;
	sum += 2.0 * texture(image, uv - vec2(offset.x, 0)).rgb;
	sum += 2.0 * texture(image, uv + vec2(0, offset.y)).rgb;
	sum += 2.0 * texture(image, uv - vec2(0, offset.y)).rgb;
	sum += texture(image, uv + offset).rgb;
	sum += texture(image, uv - offset).rgb;
	sum += texture(image, uv + vec2(offset.x, -offset.y)).rgb;
	sum += texture(image, uv + vec2(-offset.x, offset.y)).rgb;
	fragColor = vec4(sum / 16.0 * strength, 1);
}
