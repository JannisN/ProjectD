// after water_ray.glsl: distance of the closest sphere, negative where the water touches the glass
uniform vec3 cameraPosition;
flat in vec4 sphere;
flat in float white;
out vec4 fragColor;
void main() {
	vec3 d = ray(gl_FragCoord.xy);
	float a = dot(d, d), b = dot(d, sphere.xyz), c = dot(sphere.xyz, sphere.xyz) - sphere.w * sphere.w;
	float root = b * b - a * c;
	if (root < 0.0) discard;
	float t = (b - sqrt(root)) / a;
	// the spheres end at the glass, otherwise the wall of water would be bumpy
	const vec3 low = vec3(-4.8, 0.0, -3.2), high = vec3(4.8, 6.0, 3.2);
	vec3 t0 = (low - cameraPosition) / d, t1 = (high - cameraPosition) / d, enter = min(t0, t1);
	float wall = max(max(enter.x, enter.y), enter.z);
	bool glass = wall > 0.1 && t < wall + 0.05;
	if (glass) t = wall;
	if (t < 0.1) discard;
	fragColor = vec4(glass ? -t : t, 0.0, 0.0, 1.0);
	gl_FragDepth = 0.1 / t; // larger = closer
}
