// after water_ray.glsl: normal (x and y of the view), distance, coverage. All are 0 where no water is, so that
// the linear filter of the texture gives soft edges.
uniform sampler2D image;
out vec4 fragColor;
vec3 at(ivec2 p, float t) {
	return vec3(((vec2(p) + 0.5) / size * 2.0 - 1.0) * tanHalfFov, -1.0) * t;
}
vec3 slope(ivec2 p, ivec2 d, vec3 here, float side) {
	// only neighbors on the same side of the edge between glass and open surface
	float a = max(texelFetch(image, p + d, 0).r * side, 0.0), b = max(texelFetch(image, p - d, 0).r * side, 0.0);
	vec3 up = at(p + d, a) - here, down = here - at(p - d, b);
	if (a == 0.0) return b == 0.0 ? at(p + d, -here.z) - here : down;
	if (b == 0.0) return up;
	return abs(up.z) < abs(down.z) ? up : down; // the side without an edge
}
void main() {
	ivec2 p = ivec2(gl_FragCoord.xy);
	float t = texelFetch(image, p, 0).r;
	if (t == 0.0) { fragColor = vec4(0.0); return; }
	float side = sign(t);
	t = abs(t);
	vec3 here = at(p, t);
	vec3 n = normalize(cross(slope(p, ivec2(1, 0), here, side), slope(p, ivec2(0, 1), here, side)));
	fragColor = vec4(n.xy, t, 1.0);
}
