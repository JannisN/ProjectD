// after common.glsl
in vec3 position;
in vec3 normal;
in vec3 objectPosition;
flat in vec3 scale;
flat in vec4 look; // color, ShapeKind
out vec4 fragColor;
void main() {
	vec3 n = normalize(normal);
	vec3 albedo = look.rgb;
	vec3 o = objectPosition;
	int kind = int(look.w + 0.5);
	if (kind == 0) {
		// beach ball, so that the rotation is visible
		float band = smoothstep(0.30, 0.31, abs(o.y));
		float half_ = smoothstep(-0.01, 0.01, o.x * o.z);
		albedo = mix(albedo, vec3(0.93, 0.92, 0.88), band * half_ * 0.85);
	} else if (kind == 1) {
		// lighter edges, the same width for every size
		vec3 e = (1.0 - abs(o)) * scale;
		float a = min(e.x, e.y), b = max(e.x, e.y);
		float second = min(max(a, min(b, e.z)), 1.0); // the middle value = distance to the closest edge
		albedo *= 1.0 + 0.35 * smoothstep(0.022, 0.012, second);
	} else if (kind == 2) {
		float r = length(o.xz);
		if (abs(o.y) > 0.999) albedo = mix(albedo, vec3(0.93, 0.92, 0.88), smoothstep(0.62, 0.6, r) * step(0.0, o.x * o.z) * 0.85);
	}
	fragColor = vec4(shade(albedo, 0.9, position, n, 0.75 + 0.25 * smoothstep(-0.2, 0.5, position.y)), 1.0);
}
