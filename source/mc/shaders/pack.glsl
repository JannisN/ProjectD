// how the images store things

// flags of a pixel
const uint flagMoving = 1u; // not a block

// a direction as a point of a square (octahedron unfolded)
vec2 packNormal(vec3 n) {
	n /= abs(n.x) + abs(n.y) + abs(n.z);
	vec2 folded = (1.0 - abs(n.yx)) * vec2(n.x >= 0.0 ? 1.0 : -1.0, n.y >= 0.0 ? 1.0 : -1.0);
	return n.z >= 0.0 ? n.xy : folded;
}
vec3 unpackNormal(vec2 p) {
	vec3 n = vec3(p, 1.0 - abs(p.x) - abs(p.y));
	float t = max(-n.z, 0.0);
	n.xy += vec2(n.x >= 0.0 ? -t : t, n.y >= 0.0 ? -t : t);
	return normalize(n);
}

// a color without an upper limit in 32 bits: 9 bits each and a common exponent
uint packColor(vec3 c) {
	c = clamp(c, 0.0, 65000.0);
	float most = max(c.r, max(c.g, c.b));
	int e = max(-16, (floatBitsToInt(most) >> 23) - 127) + 16;
	float unit = exp2(float(e - 24));
	if (floor(most / unit + 0.5) >= 512.0) {
		unit *= 2.0;
		e++;
	}
	uvec3 m = uvec3(c / unit + 0.5);
	return m.r | m.g << 9 | m.b << 18 | uint(e) << 27;
}
vec3 unpackColor(uint p) {
	return vec3(p & 511u, (p >> 9) & 511u, (p >> 18) & 511u) * exp2(float(p >> 27) - 24.0);
}

// distance and direction of a water surface, 0: there is none. All of them are flat and along the axes
float packWater(float distance, vec3 n) {
	vec3 a = abs(n);
	float axis = a.x > a.y && a.x > a.z ? 0.0 : a.y > a.z ? 1.0 : 2.0;
	return floor(distance * 1024.0) * 4.0 + axis + 1.0;
}
// dir: of the camera ray
float unpackWater(float p, vec3 dir, out vec3 n) {
	float d = floor((p - 1.0) / 4.0);
	int axis = int(p - 1.0 - d * 4.0 + 0.5);
	n = vec3(0.0);
	n[axis] = dir[axis] > 0.0 ? -1.0 : 1.0;
	return d / 1024.0;
}
