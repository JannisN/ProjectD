// after common.glsl
in vec3 position;
in vec3 normal;
in vec3 objectPosition;
uniform vec3 color;
uniform float gloss;
uniform float glow;
out vec4 fragColor;
void main() {
	vec3 n = normalize(normal);
	vec3 c = shade(color, gloss, position, n) + color * glow;
	if (gloss > 2.0) {
		// gems: a bit of light from the inside
		vec3 view = normalize(cameraPosition - position);
		c += color * (0.35 + 0.9 * pow(max(dot(n, view), 0.0), 3.0));
	}
	fragColor = finishColor(c, position);
}
