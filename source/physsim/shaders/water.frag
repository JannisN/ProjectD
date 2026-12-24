// after common.glsl: puts the water over the image of the scene
in vec2 uv;
uniform sampler2D scene;
uniform sampler2D sceneDepth;
uniform sampler2D surface;
uniform sampler2D thickness;
uniform vec3 cameraRight;
uniform vec3 cameraUp;
uniform vec3 cameraBack;
uniform vec2 tanHalfFov;
out vec4 fragColor;

// distance along the view direction, near = 0.1, far = 200
float sceneDistance(vec2 p) {
	float d = texture(sceneDepth, p).r * 2.0 - 1.0;
	return 40.0 / (d * 199.9 + 200.1);
}
// slopes of small waves, too fine for the grid of the simulation, only for the look
vec2 ripples(vec2 p) {
	vec2 sum = vec2(0.0);
	float angle = 0.4, k = 5.0;
	for (int i = 0; i < 6; i++) {
		vec2 d = vec2(cos(angle), sin(angle));
		sum += d * cos(dot(d, p) * k + time * sqrt(9.81 * k) * 0.6 + sum.x * 2.0);
		angle += 2.4;
		k *= 1.45;
	}
	return sum;
}
void main() {
	vec3 color = texture(scene, uv).rgb;
	vec4 s = texture(surface, uv);
	float behind = sceneDistance(uv);
	fragColor = vec4(color, 1.0);
	if (s.w < 0.01) return;
	s.xyz /= s.w;
	if (s.z > behind) return;
	vec2 p = (uv * 2.0 - 1.0) * tanHalfFov;
	vec3 d = cameraRight * p.x + cameraUp * p.y - cameraBack;
	vec3 position = cameraPosition + d * s.z;
	float scaleToMeters = length(d);
	d /= scaleToMeters;
	vec3 n = normalize(cameraRight * s.x + cameraUp * s.y + cameraBack * sqrt(max(1.0 - dot(s.xy, s.xy), 0.0)));
	float top = smoothstep(0.7, 0.95, n.y);
	vec2 r = ripples(position.xz) * 0.022 * top;
	n = normalize(n + vec3(r.x, 0.0, r.y));

	vec4 particles = texture(thickness, uv);
	float way = min(particles.x, (behind - s.z) * scaleToMeters);
	// refraction: what is behind the water is taken from a shifted place
	vec3 bent = refract(d, n, 1.0 / 1.33);
	vec3 straight = d;
	vec3 shift = (bent - straight) * min(way, 1.2);
	vec2 offset = vec2(dot(shift, cameraRight), dot(shift, cameraUp)) / (s.z * tanHalfFov) * 0.5;
	vec2 q = clamp(uv + offset * 0.6, 0.001, 0.999);
	float there = sceneDistance(q);
	if (there < s.z) { q = uv; there = behind; } // something in front of the water
	way = min(max(particles.x, 0.03), (there - s.z) * scaleToMeters);
	vec3 seen = texture(scene, q).rgb;

	// Beer-Lambert: red disappears first. A bit of light is scattered back.
	vec3 through = exp(-vec3(0.62, 0.17, 0.10) * way);
	float light = 0.45 + 0.55 * sunlight(position, n);
	vec3 deep = vec3(0.03, 0.24, 0.37) * light;
	vec3 water = seen * through + deep * (1.0 - exp(-0.38 * way));

	float cosine = clamp(-dot(d, n), 0.0, 1.0);
	float fresnel = 0.02 + 0.98 * pow(1.0 - cosine, 4.0);
	water = mix(water, environment(reflect(d, n)), fresnel * smoothstep(0.0, 0.1, way));
	float white = 1.0 - exp(-1.1 * particles.y);
	vec3 foam = vec3(0.86, 0.90, 0.93) * (ambient(n) + sunColor * max(dot(n, sunDirection) * 0.6 + 0.3, 0.0) * light);
	water = mix(water, foam, white * 0.8);
	fragColor.rgb = mix(color, water, s.w);
}
