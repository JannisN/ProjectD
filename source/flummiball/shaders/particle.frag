#version 300 es
precision highp float;
in vec2 corner;
in vec3 color;
out vec4 fragColor;
void main() {
	float r = length(corner);
	fragColor = vec4(color * (smoothstep(1.0, 0.0, r) + smoothstep(0.4, 0.0, r)), 0.0); // added to the image
}
