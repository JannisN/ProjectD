// The radiance cache: how much light arrives at the faces of the blocks, averaged over time. A path that hits a face
// with an entry can end there, all further bounces are in it already.
//
// The key of an entry is the position in half blocks, the side of the block and the level (far away the cells are
// larger). Since the side belongs to it, light cannot leak through walls.

struct CacheEntry {
	uint sum[4]; // of this frame: light * 4096 per color, number of samples
	uvec2 light; // average as 3 half floats, number of samples it is made of
	uint check; // 0: free. Bits 0-11: chunk, the others belong to the key
	uint used; // frame number
};
layout(set = 0, binding = 23, std430) CACHE_ACCESS buffer Cache {
	CacheEntry cache[];
};
const uint cacheSize = 1u << 18;
const uint cacheTries = 4u;
const uint cacheNone = 0xffffffffu;
const float cacheEnough = 4.0; // samples that an entry needs

float cellSizeAt(vec3 x) {
	float d = distance(x, frame.pos.xyz);
	return d < 16.0 ? 0.5 : d < 32.0 ? 1.0 : d < 64.0 ? 2.0 : 4.0;
}

uint hashStep(uint h, uint v) {
	h = (h ^ v) * 0x9e3779b1u;
	return h ^ (h >> 15);
}

struct CacheKey {
	uint slot, check;
};
CacheKey cacheKey(vec3 x, vec3 n, float size) {
	vec3 a = abs(n);
	int axis = a.x > a.y && a.x > a.z ? 0 : a.y > a.z ? 1 : 2;
	// a bit inside of the block: the surface itself is often exactly on the border of a cell or of a chunk
	x[axis] -= sign(n[axis]) * 0.02;
	ivec3 c = ivec3(floor(x / size));
	c[axis] = int(floor(x[axis] * 2.0)); // along the normal always in half blocks
	uint side = uint(axis) * 2u + (n[axis] > 0.0 ? 0u : 1u);
	uint h = hashStep(hashStep(hashStep(side | uint(size * 2.0) << 3, uint(c.x)), uint(c.y)), uint(c.z));
	ivec2 chunk = ivec2(floor(x.xz / 16.0)) & 63;
	CacheKey k;
	k.slot = h & (cacheSize - 1u);
	h = hashStep(hashStep(h, uint(c.x) * 7919u + uint(c.z)), uint(c.y));
	k.check = uint(chunk.x) | uint(chunk.y) << 6 | h << 12;
	if (k.check == 0u) k.check = 1u << 31;
	return k;
}

uint findEntry(vec3 x, vec3 n, float size) {
	CacheKey k = cacheKey(x, n, size);
	for (uint i = 0u; i < cacheTries; i++) {
		uint at = (k.slot + i) & (cacheSize - 1u);
		if (cache[at].check == k.check) return at;
	}
	return cacheNone;
}

vec4 readEntry(uint at) {
	uvec2 p = cache[at].light;
	return vec4(unpackHalf2x16(p.x), unpackHalf2x16(p.y));
}

// Light that arrives at the surface. The place is moved at random within a cell, which hides the borders between them.
// Returns false if there is too little known about it
bool readCache(vec3 x, vec3 n, out vec3 light) {
	float size = cellSizeAt(x);
	vec3 t = tangentOf(n);
	vec3 moved = x + size * ((nextFloat() - 0.5) * t + (nextFloat() - 0.5) * cross(n, t));
	light = vec3(0.0);
	uint at = findEntry(moved, n, size);
	if (at != cacheNone) {
		vec4 e = readEntry(at);
		light = e.rgb;
		if (e.a >= cacheEnough) return true;
	}
	at = findEntry(x, n, size);
	if (at == cacheNone) return false;
	vec4 e = readEntry(at);
	light = e.rgb;
	return e.a >= cacheEnough;
}
