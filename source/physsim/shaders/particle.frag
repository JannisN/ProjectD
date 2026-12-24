// after common.glsl: a ball inside of a point, with the depth of the scene
flat in vec3 center;
flat in vec3 albedo;
flat in float sun;
uniform vec3 cameraRight;
uniform vec3 cameraUp;
uniform vec3 cameraBack;
uniform vec2 tanHalfFov;
uniform vec2 size; // of the target in pixels
uniform float radius;
out vec4 fragColor;
void main() {
	vec2 p = (gl_FragCoord.xy / size * 2.0 - 1.0) * tanHalfFov;
	vec3 d = cameraRight * p.x + cameraUp * p.y - cameraBack;
	float a = dot(d, d), b = dot(d, center), c = dot(center, center) - radius * radius;
	float root = b * b - a * c;
	if (root < 0.0) discard;
	float t = (b - sqrt(root)) / a; // distance along the view direction
	if (t < 0.1) discard;
	vec3 n = (d * t - center) / radius;
	vec3 halfway = normalize(sunDirection - normalize(d));
	vec3 light = ambient(n) + sunColor * sun * max(dot(n, sunDirection), 0.0);
	fragColor = vec4(albedo * light + sunColor * sun * pow(max(dot(n, halfway), 0.0), 60.0) * 0.25, 1.0);
	// same as the projection with near = 0.1, far = 200, larger = closer
	gl_FragDepth = (40.0 / t - 0.2) / 399.8;
}
