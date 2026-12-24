// after common.glsl, the bouncy ball: swirls of colored rubber below a clear, shiny surface
in vec3 position;
in vec3 normal;
in vec3 objectPosition;
out vec4 fragColor;
void main() {
	vec3 n = normalize(normal);
	vec3 p = normalize(objectPosition);
	vec3 view = normalize(cameraPosition - position);

	// the pattern turns around the y axis of the ball, so that the rotation is easy to see
	float twist = p.y * 2.8 + noise(p * 1.7) * 1.6;
	float angle = atan(p.z, p.x) + twist;
	float band = sin(angle * 2.0 + noise(p * 2.5 + 9.0) * 1.2);
	float w = fwidth(band) + 0.02;
	vec3 color = mix(vec3(0.02, 0.22, 0.75), vec3(1.0, 0.25, 0.03), smoothstep(-0.25 - w, -0.25 + w, band));
	color = mix(color, vec3(1.0, 0.8, 0.05), smoothstep(0.55 - w, 0.55 + w, band));
	color = mix(color, vec3(0.95), smoothstep(0.93 - w, 0.93 + w, abs(p.y)));

	float sun = max(dot(n, sunDirection), 0.0);
	if (sun > 0.0) sun *= sunlight(position, n);
	vec3 ambient = mix(skyBottom * 0.5 + skyHorizon * 0.3, skyTop * 0.4 + skyHorizon * 0.6, n.y * 0.5 + 0.5);
	// rubber lets some light through
	vec3 c = color * (sun * sunColor + ambient * 1.1 + sunColor * 0.12 * pow(max(dot(-view, sunDirection), 0.0), 2.0));
	float fresnel = 0.05 + 0.95 * pow(1.0 - max(dot(n, view), 0.0), 5.0);
	c += fresnel * sky(reflect(-view, n)) * 0.8;
	c += sunColor * sun * pow(max(dot(n, normalize(view + sunDirection)), 0.0), 250.0) * 2.0;
	fragColor = finishColor(c, position);
}
