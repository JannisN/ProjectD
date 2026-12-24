// after common.glsl
in vec3 position;
in vec3 normal;
uniform vec3 color;
out vec4 fragColor;
void main() {
	fragColor = vec4(shade(color, 1.0, position, normalize(normal), 1.0), 1.0);
}
