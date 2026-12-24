// after common.glsl: studio and floor
in vec2 uv;
uniform vec3 cameraRight;
uniform vec3 cameraUp;
uniform vec3 cameraBack;
uniform vec2 tanHalfFov;
uniform mat4 viewProjection;
out vec4 fragColor;

float line(float x, float width) {
	float d = abs(fract(x - 0.5) - 0.5), w = fwidth(x);
	return smoothstep(width + w, width, d) * min(1.0, 0.25 / w);
}
void main() {
	vec2 p = uv * 2.0 - 1.0;
	vec3 d = normalize(cameraRight * p.x * tanHalfFov.x + cameraUp * p.y * tanHalfFov.y - cameraBack);
	vec3 color = environment(d);
	gl_FragDepth = 0.0;
	if (d.y < -0.0005) {
		float t = -cameraPosition.y / d.y;
		vec3 q = cameraPosition + d * t;
		vec2 border = abs(q.xz) - tank.xz;
		bool inside = max(border.x, border.y) < 0.0;
		vec3 albedo = inside ? vec3(0.62, 0.65, 0.68) : vec3(0.50, 0.50, 0.51);
		// one tile = half a meter
		float grid = max(line(q.x * 2.0, 0.012), line(q.z * 2.0, 0.012));
		float big = max(line(q.x * 0.5, 0.006), line(q.z * 0.5, 0.006));
		albedo *= 1.0 - (inside ? 0.22 : 0.10) * grid - 0.12 * big;
		// tank casts a bit of dirt into its corners
		float wall = inside ? min(-border.x, -border.y) : length(max(border, 0.0));
		float occlusion = inside ? 0.82 + 0.18 * smoothstep(0.0, 0.5, wall) : 0.75 + 0.25 * smoothstep(0.0, 0.8, wall);
		vec3 floorColor = shade(albedo, 0.35, q, vec3(0, 1, 0), occlusion);
		float fade = exp(-max(t - 12.0, 0.0) * 0.035);
		color = mix(environment(normalize(vec3(d.x, 0.0, d.z))), floorColor, fade);
		vec4 clip = viewProjection * vec4(q, 1.0);
		gl_FragDepth = clip.z / clip.w * 0.5 + 0.5;
	}
	fragColor = vec4(color, 1.0);
}
