// after common.glsl
in vec3 direction;
out vec4 fragColor;
void main() {
	vec3 d = normalize(direction);
	fragColor = finishColor(sky(d), cameraPosition + d); // too close for fog
}
