// Lamps, torches and everything else that glows, and how to choose one of them. lights.d makes the lists.
//
// The world around the camera is divided into cells of 8 x 8 x 8 blocks. Each has a list of the lights that are most
// important there. Light that is not in the list is still found when a ray hits it by chance, so nothing is lost.

struct Light {
	vec3 center; // of a box
	uint shape; // bits 0-5: faces that are not covered (+x -x +y -y +z -z), then 3 x 6 bits: half sizes in 1/64 blocks
	vec3 radiance;
	float power; // 0: does not exist any more
};
layout(set = 0, binding = 21, std430) readonly buffer Lights {
	Light lights[];
};
const int gridSize = 32, gridHeight = 8;
const uint cellLights = 32u;
layout(set = 0, binding = 22, std430) readonly buffer Cells {
	uint cells[]; // for each cell the number of lights, then two indices per element
};
const uint cellStride = 1u + cellLights / 2u;
const uint noLight = 0xffffffffu;

// where the list of a place begins, noLight: there is none
uint cellOf(vec3 x) {
	ivec3 c = ivec3(floor(x / 8.0));
	ivec3 d = c - frame.grid.xyz;
	if (!feature(useLamps) || any(lessThan(d, ivec3(0))) || d.x >= gridSize || d.y >= gridHeight || d.z >= gridSize) return noLight;
	return uint(((c.y * gridSize) + (c.z & (gridSize - 1))) * gridSize + (c.x & (gridSize - 1))) * cellStride;
}
uint cellCount(uint cell) {
	return cell == noLight ? 0u : cells[cell];
}
uint cellLight(uint cell, uint i) {
	uint two = cells[cell + 1u + i / 2u];
	return (i & 1u) == 0u ? two & 0xffffu : two >> 16;
}

vec3 halfSize(uint shape) {
	return vec3((shape >> 6) & 63u, (shape >> 12) & 63u, (shape >> 18) & 63u) / 64.0;
}

// is this point of a glowing surface on a light that is aimed at from x? Then it must not count a second time
bool isListed(vec3 x, vec3 y) {
	uint cell = cellOf(x), n = cellCount(cell);
	for (uint i = 0u; i < n; i++) {
		Light l = lights[cellLight(cell, i)];
		if (all(lessThan(abs(y - l.center), halfSize(l.shape) + 0.004))) return true;
	}
	return false;
}

// a point on a light. Which one is stored in 31 bits: face, and the position on it
struct LightPoint {
	vec3 y, n;
};
LightPoint lightPoint(Light l, uint point) {
	vec3 h = halfSize(l.shape);
	uint face = point >> 28;
	int axis = int(face >> 1), u = (axis + 1) % 3, v = (axis + 2) % 3;
	LightPoint p;
	p.n = vec3(0.0);
	p.n[axis] = (face & 1u) == 0u ? 1.0 : -1.0;
	p.y = l.center + p.n * h;
	p.y[u] += h[u] * (float(point & 0x3fffu) / 8191.5 - 1.0);
	p.y[v] += h[v] * (float((point >> 14) & 0x3fffu) / 8191.5 - 1.0);
	return p;
}

// Evenly distributed over the faces that can be seen from x. Returns their area, 0: none
float samplePoint(Light l, vec3 x, vec3 u, out uint point) {
	vec3 h = halfSize(l.shape), d = x - l.center;
	vec3 area = 4.0 * h.yzx * h.zxy;
	uvec3 faces = uvec3(d.x > 0.0 ? 0u : 1u, d.y > 0.0 ? 2u : 3u, d.z > 0.0 ? 4u : 5u);
	for (int i = 0; i < 3; i++) {
		if (abs(d[i]) <= h[i] || ((l.shape >> faces[i]) & 1u) == 0u) area[i] = 0.0;
	}
	float total = area.x + area.y + area.z, r = u.x * total;
	uint face = r < area.x ? faces.x : r < area.x + area.y ? faces.y : faces.z;
	if (area.z == 0.0 && face == faces.z) face = area.y > 0.0 ? faces.y : faces.x;
	point = face << 28 | uint(u.y * 16383.0 + 0.5) | uint(u.z * 16383.0 + 0.5) << 14;
	return total;
}

// the part of the light of y that arrives at x, if nothing is in the way: cos cos' / (pi r^2)
float geometryTerm(vec3 x, vec3 n, LightPoint p) {
	vec3 d = p.y - x;
	float r2 = max(dot(d, d), 1e-3);
	return max(dot(n, d), 0.0) * max(-dot(p.n, d), 0.0) / (PI * r2 * r2);
}

bool lampVisible(vec3 x, vec3 n, LightPoint p) {
	vec3 from = x + n * rayOffset;
	vec3 d = p.y + p.n * rayOffset - from;
	float r = length(d);
	return !occluded(from, d / r, r - 0.001);
}

// A sample that was chosen among many. weight replaces 1 / probability density
struct Reservoir {
	uint light;
	uint point;
	float weight;
	float confidence; // how many samples it stands for
};

// the brightness that a sample would have without shadows: what the choice is based on
float target(vec3 x, vec3 n, uint light, uint point) {
	Light l = lights[light];
	return l.power <= 0.0 ? 0.0 : luminance(l.radiance) * geometryTerm(x, n, lightPoint(l, point));
}

// Resampled importance sampling: draws a few candidates from the list and keeps one with a probability proportional
// to its brightness. The random number u.x spreads the candidates evenly over the list, u.y decides which one is kept.
// One number is enough for all these decisions: what is left of it after each is again evenly distributed. If it differs
// between neighbors (blue noise) they choose different lamps, and the filter has less to do
Reservoir chooseLamp(vec3 x, vec3 n, uint candidates, vec2 u) {
	Reservoir r = Reservoir(noLight, 0u, 0.0, 1.0);
	uint cell = cellOf(x), count = cellCount(cell);
	if (count == 0u) return r;
	float sum = 0.0, best = 0.0;
	for (uint i = 0u; i < candidates; i++) {
		uint light = cellLight(cell, min(uint((float(i) + u.x) / float(candidates) * float(count)), count - 1u));
		uint point;
		float area = samplePoint(lights[light], x, vec3(nextFloat(), nextFloat(), nextFloat()), point);
		if (area <= 0.0) continue;
		float brightness = target(x, n, light, point);
		// brightness / density, density = 1 / (count * area)
		float w = brightness * float(count) * area / float(candidates);
		if (w <= 0.0) continue;
		sum += w;
		float p = w / sum;
		bool keep = u.y < p;
		u.y = min(keep ? u.y / p : (u.y - p) / (1.0 - p), 0.999999);
		if (keep) {
			r.light = light;
			r.point = point;
			best = brightness;
		}
	}
	if (best > 0.0) r.weight = sum / best;
	return r;
}

// the light of the sample, without looking for shadows
vec3 lampLight(vec3 x, vec3 n, Reservoir r) {
	if (r.light == noLight) return vec3(0.0);
	return lights[r.light].radiance * (geometryTerm(x, n, lightPoint(lights[r.light], r.point)) * r.weight);
}
