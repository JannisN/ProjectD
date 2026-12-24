// after common.glsl: a bit of light goes through jelly
in vec3 position;
in vec3 normal;
in vec3 color;
out vec4 fragColor;
void main() {
	vec3 n = normalize(normal), view = normalize(cameraPosition - position);
	vec3 c = shade(color * 0.8, 1.4, position, n, 0.75 + 0.25 * smoothstep(-0.2, 0.5, position.y));
	float wrap = max(dot(n, sunDirection) * 0.5 + 0.5, 0.0);
	float behind = pow(max(dot(-view, normalize(sunDirection + n * 0.4)), 0.0), 3.0);
	float thin = pow(1.0 - max(dot(n, view), 0.0), 2.0);
	c += color * color * sunColor * (0.16 * wrap + 0.35 * behind + 0.12 * thin);
	fragColor = vec4(c, 1.0);
}
