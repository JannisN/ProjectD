module sandbox.terrain;

// The terrain is a field of signed distances (meters, negative = inside the ground) on a regular grid, so it can have
// tunnels and overhangs. Tools, explosions, impacts and flowing water change it. The surface is meshed chunk by chunk
// with "surface nets": one vertex per cell that the surface goes through.
// x and z go along the ground, y is up. The nodes of a vertical column are neighbours in memory.

import object;
import sandbox.math;

enum float voxel = 0.5f; // meters between two nodes
enum int sizeX = 256, sizeY = 96, sizeZ = 256; // nodes
enum float worldX = (sizeX - 1) * voxel, worldY = (sizeY - 1) * voxel, worldZ = (sizeZ - 1) * voxel;
enum float maxDistance = 2; // distances are cut off there
enum int bedrock = 2; // nodes at the bottom that cannot be changed
enum float seaLevel = 12;

enum int chunkSize = 32; // cells
enum int chunksX = sizeX / chunkSize, chunksY = sizeY / chunkSize, chunksZ = sizeZ / chunkSize;
enum int chunkCount = chunksX * chunksY * chunksZ;

enum Ground : ubyte { grass, soil, sand, rock }
immutable string[4] groundNames = ["Grass", "Soil", "Sand", "Rock"];
immutable float[4] hardness = [1, 1, 0.7f, 3]; // how hard it is to dig
immutable Vec3[4] groundColors = [Vec3(0.23f, 0.36f, 0.12f), Vec3(0.33f, 0.23f, 0.15f), Vec3(0.72f, 0.62f, 0.42f), Vec3(0.40f, 0.39f, 0.38f)];

__gshared float* field;
__gshared ubyte* ground;
__gshared bool[chunkCount] chunkDirty; // has to be meshed again

// Changed parts of the terrain, water and structures react to them. Emptied by the game after every step.
struct Edit {
	Vec3 low, high;
	bool sliding; // made by a landslide, which knows itself where it goes on
}
__gshared List!Edit edits;

pragma(inline, true) {
	size_t nodeIndex(int x, int y, int z) { return (cast(size_t)z * sizeX + x) * sizeY + y; }
	bool insideWorld(Vec3 p) { return p.x >= 0 && p.z >= 0 && p.x <= worldX && p.z <= worldZ && p.y >= 0 && p.y <= worldY; }
}

uint packColor(Vec3 c, float a = 1) {
	uint channel(float v) { return cast(uint)(clamp(v, 0, 1) * 255 + 0.5f); }
	return channel(c.x) | channel(c.y) << 8 | channel(c.z) << 16 | channel(a) << 24;
}

// ---- noise --------------------------------------------------------------------------------

private float hash(int x, int z, uint seed) {
	uint h = cast(uint)x * 0x8da6b343 ^ cast(uint)z * 0xd8163841 ^ seed * 0xcb1ab31f;
	h ^= h >> 15; h *= 0x2c1b3c6d; h ^= h >> 12; h *= 0x297a2d39; h ^= h >> 15;
	return (h & 0xFFFFFF) / 8_388_608.0f - 1;
}
private float noise(float x, float z, uint seed) {
	float fx = floor(x), fz = floor(z);
	int ix = cast(int)fx, iz = cast(int)fz;
	float u = x - fx, v = z - fz;
	u = u * u * u * (u * (u * 6 - 15) + 10);
	v = v * v * v * (v * (v * 6 - 15) + 10);
	return mix(mix(hash(ix, iz, seed), hash(ix + 1, iz, seed), u), mix(hash(ix, iz + 1, seed), hash(ix + 1, iz + 1, seed), u), v);
}
float fractalNoise(float x, float z, int octaves, uint seed) {
	float sum = 0, amplitude = 1;
	foreach (i; 0 .. octaves) {
		sum += noise(x, z, seed + i) * amplitude;
		amplitude *= 0.5f;
		x *= 2.03f;
		z *= 2.03f;
	}
	return sum;
}

// ---- generation ---------------------------------------------------------------------------

// where things are on the generated island
enum Vec3 lakeCenter = Vec3(52, 0, 66);
enum float lakeLevel = 16.6f;
enum Vec3 springPlace = Vec3(84, 0, 46);
enum Vec3 spawnPlace = Vec3(58, 0, 88);
// the stream that leaves the lake: over an edge at the third point into a pool, then to the sea. y is its bed
immutable Vec3[7] outflow = [Vec3(45, 16.1f, 60), Vec3(39, lakeLevel - 0.22f, 56), Vec3(31.5f, 16.2f, 53), Vec3(30.2f, 11.9f, 52.4f),
	Vec3(27, 11.7f, 51), Vec3(21, 11.8f, 50), Vec3(10, 9.5f, 48)];

// distance to a line of points in the plane and how far along it is (segment + part)
private float toLine(const Vec3[] line, float x, float z, out float along) {
	float nearest = 1e9f;
	foreach (i; 0 .. line.length - 1) {
		Vec3 a = line[i], b = line[i + 1];
		float t = clamp(((x - a.x) * (b.x - a.x) + (z - a.z) * (b.z - a.z)) / (square(b.x - a.x) + square(b.z - a.z)), 0, 1);
		float o = sqrt(square(x - mix(a.x, b.x, t)) + square(z - mix(a.z, b.z, t)));
		if (o < nearest) { nearest = o; along = i + t; }
	}
	return nearest;
}

private float bump(float x, float z, float cx, float cz, float radius) {
	return exp(-(square(x - cx) + square(z - cz)) / square(radius));
}
extern(C) private double exp(double);
private float exp(float x) { return cast(float)exp(cast(double)x); }

// sharp ridges instead of round hills, 0 .. 1
private float ridges(float x, float z, int octaves, uint seed) {
	float sum = 0, amplitude = 0.5f, before = 1;
	foreach (i; 0 .. octaves) {
		float n = 1 - abs(noise(x, z, seed + i));
		n *= n;
		sum += n * amplitude * before;
		before = min(n * 1.4f, 1);
		amplitude *= 0.5f;
		x *= 2.07f;
		z *= 2.07f;
	}
	return sum;
}
private float noise3(Vec3 p, uint seed) {
	float f = floor(p.y);
	float t = p.y - f;
	t = t * t * (3 - 2 * t);
	return mix(noise(p.x, p.z, seed + cast(int)f * 131), noise(p.x, p.z, seed + (cast(int)f + 1) * 131), t);
}

private float rawHeight(float x, float z) {
	float u = (x - worldX / 2) / (worldX / 2), v = (z - worldZ / 2) / (worldZ / 2);
	float r = sqrt(u * u + v * v) + 0.10f * fractalNoise(x * 0.03f, z * 0.03f, 3, 11);
	float land = smoothstep(0.92f, 0.62f, r);
	float h = mix(4, 18, land);
	h += land * 1.6f * fractalNoise(x * 0.035f, z * 0.035f, 4, 5);
	float mountain = bump(x, z, 92, 38, 21);
	h += land * mountain * (11 + 17 * ridges(x * 0.045f + 3, z * 0.045f, 4, 23));
	h -= 7.5f * bump(x, z, lakeCenter.x, lakeCenter.z, 13); // lake
	h -= land * 1.2f * bump(x, z, 74, 55, 9); // the brook goes from the spring to the lake
	// a flat beach
	if (h > seaLevel - 1.5f && h < seaLevel + 2.2f) {
		float t = (h - (seaLevel - 1.5f)) / 3.7f;
		h = seaLevel - 1.5f + 3.7f * mix(t, t * t * (3 - 2 * t) * 0.35f + t * t * t * 0.65f, 0.55f);
	}
	return clamp(h, 2, worldY - 6);
}

private __gshared ubyte[] stony; // 1: rock in the canyon, 2: the bed of a stream
private __gshared float[] heights; // of the generated island, it is always the same

// Rain drops run down the slopes, take ground with them where they are fast and leave it where they slow down.
// That makes valleys, ridges and fans at the foot of the slopes.
private void rain(float[] h, int drops) {
	enum int reach = 3;
	float rough(int x, int z) { return h[z * sizeX + x]; }
	foreach (n; 0 .. drops) {
		float x = (hash(n, 1, 901) * 0.5f + 0.5f) * (sizeX - 8) + 4, z = (hash(n, 2, 902) * 0.5f + 0.5f) * (sizeZ - 8) + 4;
		float dx = 0, dz = 0, speed = 1, water = 1, load = 0;
		foreach (life; 0 .. 45) {
			int ix = cast(int)x, iz = cast(int)z;
			float u = x - ix, v = z - iz;
			float a = rough(ix, iz), b = rough(ix + 1, iz), c = rough(ix, iz + 1), d = rough(ix + 1, iz + 1);
			float gx = (b - a) * (1 - v) + (d - c) * v, gz = (c - a) * (1 - u) + (d - b) * u;
			float height = mix(mix(a, b, u), mix(c, d, u), v);
			dx = dx * 0.15f - gx * 0.85f;
			dz = dz * 0.15f - gz * 0.85f;
			float l = sqrt(dx * dx + dz * dz);
			if (l < 1e-5f) break;
			dx /= l;
			dz /= l;
			float nx = x + dx, nz = z + dz;
			if (nx < 4 || nz < 4 || nx > sizeX - 5 || nz > sizeZ - 5 || height < seaLevel + 0.6f) break;
			int jx = cast(int)nx, jz = cast(int)nz;
			float next = mix(mix(rough(jx, jz), rough(jx + 1, jz), nx - jx), mix(rough(jx, jz + 1), rough(jx + 1, jz + 1), nx - jx), nz - jz);
			float drop = height - next;
			float capacity = max(drop, 0.005f) * speed * water * 1.6f;
			if (load > capacity || drop < 0) {
				float leave = drop < 0 ? min(-drop, load) : (load - capacity) * 0.3f;
				load -= leave;
				h[iz * sizeX + ix] += leave * (1 - u) * (1 - v);
				h[iz * sizeX + ix + 1] += leave * u * (1 - v);
				h[(iz + 1) * sizeX + ix] += leave * (1 - u) * v;
				h[(iz + 1) * sizeX + ix + 1] += leave * u * v;
			} else {
				float take = min((capacity - load) * 0.2f, drop * 0.7f);
				// the shore of the lake stays closed
				take *= smoothstep(16, 26, sqrt(square(x * voxel - lakeCenter.x) + square(z * voxel - lakeCenter.z)));
				float sum = 0;
				foreach (kz; -reach .. reach + 1) foreach (kx; -reach .. reach + 1) sum += max(0, reach + 0.5f - sqrt(cast(float)(kx * kx + kz * kz)));
				foreach (kz; -reach .. reach + 1) foreach (kx; -reach .. reach + 1)
					h[(iz + kz) * sizeX + ix + kx] -= take * max(0, reach + 0.5f - sqrt(cast(float)(kx * kx + kz * kz))) / sum;
				load += take;
			}
			speed = sqrt(max(speed * speed * 0.9f + drop * 4, 0.01f));
			water *= 0.97f;
			x = nx;
			z = nz;
		}
	}
}

// slopes that are too steep for their ground slide down
private void settleHeights(float[] h, int passes) {
	foreach (n; 0 .. passes) foreach (k; 1 .. sizeZ - 1) foreach (i; 1 .. sizeX - 1) {
		// (from changing sides, else everything drifts)
		int x = n & 1 ? sizeX - 1 - i : i, z = n & 2 ? sizeZ - 1 - k : k;
		float* a = &h[z * sizeX + x];
		float mountain = bump(x * voxel, z * voxel, 92, 38, 21) * smoothstep(17, 21, *a);
		float limit = (*a < seaLevel + 1.8f ? 0.44f : 0.85f + 3 * mountain) * voxel;
		int[4] sides = [1, -1, sizeX, -sizeX];
		foreach (o; sides) {
			float excess = *a - a[o] - limit;
			if (excess <= 0) continue;
			*a -= excess * 0.25f;
			a[o] += excess * 0.25f;
		}
	}
}

private void makeHeights() {
	heights = (cast(float*)malloc(sizeX * sizeZ * float.sizeof))[0 .. sizeX * sizeZ];
	foreach (z; 0 .. sizeZ) foreach (x; 0 .. sizeX) heights[z * sizeX + x] = rawHeight(x * voxel, z * voxel);
	rain(heights, 60_000);
	settleHeights(heights, 450);
	stony = (cast(ubyte*)malloc(sizeX * sizeZ))[0 .. sizeX * sizeZ];
	stony[] = 0;
	// The brook finds its way from the spring to the lake down the slopes. Its bed only goes down
	__gshared List!Vec3 brook;
	brook.clear();
	float[] h_ = heights;
	Vec3 at = springPlace, going;
	float lowest = 1e9f;
	foreach (i; 0 .. 400) {
		int c = cast(int)(at.z / voxel) * sizeX + cast(int)(at.x / voxel);
		lowest = min(lowest - 0.01f, h_[c] - 0.45f);
		brook.put(Vec3(at.x, lowest, at.z));
		Vec3 lake = lakeCenter - at;
		if (lake.length < 11) break;
		// (over some meters, small bumps do not matter)
		Vec3 down = Vec3(h_[c - 5] - h_[c + 5], 0, h_[c - 5 * sizeX] - h_[c + 5 * sizeX]) * 0.2f;
		going = normalize(limitLength(down, 1) + normalize(lake) * 0.55f + going * 0.8f);
		at += going * 0.5f;
	}
	foreach (z; 0 .. sizeZ) foreach (x; 0 .. sizeX) {
		float* h = &heights[z * sizeX + x];
		float wx = x * voxel, wz = z * voxel;
		// layers of hard rock stick out of the mountain
		float m = bump(wx, wz, 92, 38, 21) * smoothstep(20, 24, *h);
		if (m > 0) {
			float tilt = *h + 0.06f * wx + 0.8f * noise(wx * 0.05f, wz * 0.05f, 61), step = 2.6f;
			float f = tilt / step - floor(tilt / step);
			*h += (smoothstep(0.25f, 0.75f, f) - f) * step * 0.6f * min(m * 2, 1);
		}
		// a closed shore of the lake
		float d = sqrt(square(wx - lakeCenter.x) + square(wz - lakeCenter.z));
		float rim = smoothstep(14, 17, d) * smoothstep(23, 19, d);
		if (*h < lakeLevel + 0.6f) *h = mix(*h, lakeLevel + 0.6f, rim);
		// the outflow
		float along, nearest = toLine(outflow, wx, wz, along);
		float bed = mix(outflow[min(cast(int)along, cast(int)outflow.length - 2)].y, outflow[min(cast(int)along + 1, cast(int)outflow.length - 1)].y, min(along - min(cast(int)along, cast(int)outflow.length - 2), 1));
		nearest += 0.35f * noise(wx * 0.5f, wz * 0.5f, 95);
		// (the banks of the pool are steep)
		float bank = bed + max(0, nearest - 1.0f) * (bed < 12.5f && wx > 24 ? 2.4f : 0.9f);
		*h = min(*h, bank);
		if (nearest < 1.6f && wx < 42) stony[z * sizeX + x] = 2;
		else if (nearest < 7 && wx < 34) stony[z * sizeX + x] = 1;
		float side = 1e9f, b = 0;
		foreach (ref p; brook[]) {
			float o = square(p.x - wx) + square(p.z - wz);
			if (o < side) { side = o; b = p.y; }
		}
		side = sqrt(side) + 0.3f * noise(wx * 0.6f, wz * 0.6f, 96);
		if (side < 4 && b > lakeLevel - 0.6f) {
			*h = min(*h, b + max(0, side - 0.7f) * 0.8f);
			if (side < 2.4f) *h = max(*h, b + 0.45f * smoothstep(0.8f, 1.6f, side)); // the water stays in it
			if (side < 1.1f) stony[z * sizeX + x] = 2;
		}
		if (wx > 31.5f && wx < 45 && nearest < 2) *h = max(*h, bed); // no holes in the bed above the edge
		*h = clamp(*h, 2, worldY - 6);
	}
}

float generatedHeight(float x, float z) {
	if (heights.ptr is null) makeHeights();
	float fx = clamp(x / voxel, 0, sizeX - 1.001f), fz = clamp(z / voxel, 0, sizeZ - 1.001f);
	int ix = cast(int)fx, iz = cast(int)fz;
	const(float)* h = &heights[iz * sizeX + ix];
	return mix(mix(h[0], h[1], fx - ix), mix(h[sizeX], h[sizeX + 1], fx - ix), fz - iz);
}

void generateTerrain() {
	if (field is null) {
		field = cast(float*)malloc(cast(size_t)sizeX * sizeY * sizeZ * float.sizeof);
		ground = cast(ubyte*)malloc(cast(size_t)sizeX * sizeY * sizeZ);
	}
	// where the rock comes to the surface, without sudden changes
	__gshared float[sizeX * sizeZ] rock, blurred;
	float slopeAt(float wx, float wz) {
		float dx = (generatedHeight(wx + 0.5f, wz) - generatedHeight(wx - 0.5f, wz)) / 2, dz = (generatedHeight(wx, wz + 0.5f) - generatedHeight(wx, wz - 0.5f)) / 2;
		return 1 / sqrt(1 + 4 * (dx * dx + dz * dz)); // vertical distance -> distance
	}
	foreach (z; 0 .. sizeZ) foreach (x; 0 .. sizeX) {
		float wx = x * voxel, wz = z * voxel, patches = noise(wx * 0.23f, wz * 0.23f, 78);
		int c = z * sizeX + x;
		rock[c] = max(smoothstep(0.80f, 0.70f, slopeAt(wx, wz) + 0.05f * patches), smoothstep(27, 31, generatedHeight(wx, wz) + 2 * patches));
		if (stony[c] == 1) rock[c] = 1;
	}
	foreach (pass; 0 .. 3) {
		blurred[] = rock[];
		foreach (z; 1 .. sizeZ - 1) foreach (x; 1 .. sizeX - 1) {
			float sum = 0;
			foreach (oz; -1 .. 2) foreach (ox; -1 .. 2) sum += blurred[(z + oz) * sizeX + x + ox];
			rock[z * sizeX + x] = sum / 9;
		}
	}
	foreach (z; 0 .. sizeZ) foreach (x; 0 .. sizeX) {
		float wx = x * voxel, wz = z * voxel;
		float h = generatedHeight(wx, wz), slope = slopeAt(wx, wz);
		float layer = 2.5f + 1.5f * noise(wx * 0.1f, wz * 0.1f, 77);
		float patches = noise(wx * 0.23f, wz * 0.23f, 78);
		float rocky = smoothstep(0.25f, 0.65f, rock[z * sizeX + x]);
		bool stream = stony[z * sizeX + x] == 2;
		if (stream) rocky = 0;
		layer *= 1 - rocky;
		foreach (y; 0 .. sizeY) {
			float d = (y * voxel - h) * slope;
			size_t i = nodeIndex(x, y, z);
			ubyte g = Ground.rock;
			if (d > -layer && rocky < 0.9f && !stream) g = h < seaLevel + 1.0f + 0.5f * patches ? Ground.sand : d > -0.55f ? Ground.grass : Ground.soil;
			// cracks and ledges
			if (rocky > 0 && abs(d) < 2.5f && y * voxel > seaLevel - 2) {
				Vec3 p = Vec3(wx, y * voxel, wz);
				d += rocky * (0.45f * noise3(Vec3(p.x * 0.45f, p.y * 0.9f, p.z * 0.45f), 301) + 0.22f * noise3(Vec3(p.x, p.y * 1.7f, p.z), 302));
			}
			field[i] = clamp(d, -maxDistance, maxDistance);
			ground[i] = g;
		}
	}
	// stones that stick out of the ground
	foreach (i; 0 .. 70) {
		float x = (hash(i, 5, 71) * 0.5f + 0.5f) * worldX, z = (hash(i, 6, 72) * 0.5f + 0.5f) * worldZ;
		float h = generatedHeight(x, z), size = 0.45f + 0.9f * square(hash(i, 7, 73));
		if (h < seaLevel - 1.5f || square(x - spawnPlace.x) + square(z - spawnPlace.z) < 80) continue;
		foreach (k; 0 .. 4) combine(Vec3(x + size * 0.5f * hash(i, k, 74), h - size * 0.2f + size * 0.3f * hash(i, k, 75), z + size * 0.5f * hash(i, k, 76)), size * (0.8f + 0.3f * hash(i, k, 77)), false, Ground.rock, false);
	}
	// a tunnel through the mountain
	Vec3 from = Vec3(62, 20.8f, 34), to = Vec3(108, 20.8f, 46);
	foreach (i; 0 .. 60) {
		float t = i / 59.0f;
		Vec3 p = mix(from, to, t);
		p.z += 5 * sinf(t * 5);
		p.y += 0.8f * sinf(t * 9);
		combine(p, 2.0f + 0.4f * sinf(t * 23), true, Ground.rock, false);
	}
	edits.clear();
	chunkDirty[] = true;
}

// ---- reading ------------------------------------------------------------------------------

// distance to the surface at any point, interpolated
float distanceAt(Vec3 p) {
	float fx = clamp(p.x / voxel, 0, sizeX - 1.001f), fy = p.y / voxel, fz = clamp(p.z / voxel, 0, sizeZ - 1.001f);
	if (fy < 0) return -maxDistance;
	if (fy >= sizeY - 1) return maxDistance;
	int x = cast(int)fx, y = cast(int)fy, z = cast(int)fz;
	float u = fx - x, v = fy - y, w = fz - z;
	const(float)* a = field + nodeIndex(x, y, z);
	const(float)* b = a + sizeY, c = a + sizeY * sizeX, d = c + sizeY;
	float near = mix(mix(a[0], a[1], v), mix(b[0], b[1], v), u);
	float far = mix(mix(c[0], c[1], v), mix(d[0], d[1], v), u);
	return mix(near, far, w);
}
// direction out of the ground
Vec3 normalAt(Vec3 p) {
	enum float e = 0.3f;
	Vec3 n = Vec3(
		distanceAt(p + Vec3(e, 0, 0)) - distanceAt(p - Vec3(e, 0, 0)),
		distanceAt(p + Vec3(0, e, 0)) - distanceAt(p - Vec3(0, e, 0)),
		distanceAt(p + Vec3(0, 0, e)) - distanceAt(p - Vec3(0, 0, e)));
	return n.lengthSquared > 1e-10f ? normalize(n) : Vec3(0, 1, 0);
}
// what the ground consists of at the solid node next to p
Ground groundAt(Vec3 p) {
	int x = clamp(cast(int)(p.x / voxel + 0.5f), 0, sizeX - 1), z = clamp(cast(int)(p.z / voxel + 0.5f), 0, sizeZ - 1);
	int y = clamp(cast(int)(p.y / voxel + 0.5f), 0, sizeY - 1);
	while (y > 0 && field[nodeIndex(x, y, z)] > 0 && y * voxel > p.y - 1.5f) y--;
	return cast(Ground)ground[nodeIndex(x, y, z)];
}
// height of the highest surface
float heightAt(float x, float z) {
	Vec3 p = Vec3(x, worldY - 0.01f, z);
	while (p.y > 0 && distanceAt(p) > 0) p.y -= 0.25f;
	float low = p.y, high = p.y + 0.25f;
	foreach (i; 0 .. 8) {
		p.y = (low + high) / 2;
		if (distanceAt(p) > 0) high = p.y;
		else low = p.y;
	}
	return high;
}

// distance along the ray, or a negative number
float raycastTerrain(Vec3 origin, Vec3 direction, float range) {
	float t = 0;
	if (distanceAt(origin) < 0) return 0;
	while (t < range) {
		Vec3 p = origin + direction * t;
		float d = distanceAt(p);
		if (d < 0) {
			float low = max(t - 0.25f, 0), high = t;
			foreach (i; 0 .. 10) {
				float m = (low + high) / 2;
				if (distanceAt(origin + direction * m) < 0) high = m;
				else low = m;
			}
			return high;
		}
		t += 0.25f;
	}
	return -1;
}

// ---- changing -----------------------------------------------------------------------------

struct NodeBox {
	int x0, y0, z0, x1, y1, z1; // the last ones are not included
}
private NodeBox nodesAround(Vec3 c, float r) {
	int low(float v) { return cast(int)floor((v - r) / voxel); }
	int high(float v) { return cast(int)floor((v + r) / voxel) + 2; }
	return NodeBox(clamp(low(c.x), 0, sizeX), clamp(low(c.y), bedrock, sizeY - 2), clamp(low(c.z), 0, sizeZ),
		clamp(high(c.x), 0, sizeX), clamp(high(c.y), bedrock, sizeY - 2), clamp(high(c.z), 0, sizeZ));
}

void changed(ref const NodeBox b, bool sliding = false) {
	if (b.x0 >= b.x1 || b.y0 >= b.y1 || b.z0 >= b.z1) return;
	markChunks(b);
	edits.put(Edit(Vec3(b.x0 - 1, b.y0 - 1, b.z0 - 1) * voxel, Vec3(b.x1, b.y1, b.z1) * voxel, sliding));
}
private void markChunks(ref const NodeBox b) {
	// the normals of the neighbours change as well
	int c(int v, int n) { return clamp(v >= 0 ? v / chunkSize : 0, 0, n - 1); }
	foreach (z; c(b.z0 - 2, chunksZ) .. c(b.z1 + 2, chunksZ) + 1)
		foreach (y; c(b.y0 - 2, chunksY) .. c(b.y1 + 2, chunksY) + 1)
			foreach (x; c(b.x0 - 2, chunksX) .. c(b.x1 + 2, chunksX) + 1) chunkDirty[(z * chunksY + y) * chunksX + x] = true;
}

// Removes or adds a ball. If it only partly works (rock is harder), hard ground stays outside of a smaller ball.
private void combine(Vec3 center, float radius, bool remove, Ground kind, bool careful) {
	NodeBox b = nodesAround(center, radius + maxDistance);
	bool any = false;
	foreach (z; b.z0 .. b.z1) foreach (x; b.x0 .. b.x1) {
		size_t column = nodeIndex(x, 0, z);
		float flat = square(x * voxel - center.x) + square(z * voxel - center.z);
		foreach (y; b.y0 .. b.y1) {
			float d = sqrt(flat + square(y * voxel - center.y));
			float* f = &field[column + y];
			if (remove) {
				float r = careful && ground[column + y] == Ground.rock ? radius * 0.6f : radius;
				float v = r - d;
				if (v > *f) {
					if (v > -0.7f && *f < -0.2f && ground[column + y] == Ground.grass) ground[column + y] = Ground.soil;
					*f = min(v, maxDistance);
					any = true;
				}
			} else {
				float v = d - radius;
				if (v < *f) {
					// the material belongs to the nodes that are new in the ground or right below the new surface
					if (*f > -0.3f && v < 0.5f) ground[column + y] = kind;
					*f = max(v, -maxDistance);
					any = true;
				}
			}
		}
	}
	if (any) changed(b);
}

void carve(Vec3 center, float radius, bool careful = false) { combine(center, radius, true, Ground.soil, careful); }
void deposit(Vec3 center, float radius, Ground kind) { combine(center, radius, false, kind, false); }

// moves the surface towards the average of its neighbours
void smoothGround(Vec3 center, float radius, float strength) {
	NodeBox b = nodesAround(center, radius);
	b.x0 = max(b.x0, 1); b.z0 = max(b.z0, 1);
	b.x1 = min(b.x1, sizeX - 1); b.z1 = min(b.z1, sizeZ - 1);
	foreach (z; b.z0 .. b.z1) foreach (x; b.x0 .. b.x1) foreach (y; b.y0 .. b.y1) {
		float d = (Vec3(x, y, z) * voxel - center).length / radius;
		if (d >= 1) continue;
		float* f = &field[nodeIndex(x, y, z)];
		float average = (f[1] + f[-1] + f[sizeY] + f[-sizeY] + f[sizeY * sizeX] + f[-sizeY * sizeX]) / 6;
		*f = mix(*f, average, strength * (1 - d * d));
	}
	changed(b);
}

// makes a horizontal plane at the height of center.y
void flatten(Vec3 center, float radius, float strength, Ground kind) {
	NodeBox b = nodesAround(center, radius);
	foreach (z; b.z0 .. b.z1) foreach (x; b.x0 .. b.x1) foreach (y; b.y0 .. b.y1) {
		Vec3 p = Vec3(x, y, z) * voxel - center;
		float d = sqrt(p.x * p.x + p.z * p.z) / radius;
		if (d >= 1) continue;
		float target = clamp(p.y, -maxDistance, maxDistance);
		size_t i = nodeIndex(x, y, z);
		float before = field[i];
		field[i] = mix(before, target, strength * (1 - d * d * d * d));
		if (before > 0 && field[i] <= 0) ground[i] = kind;
	}
	changed(b);
}

// An impact: a flat hole and a bit of a wall around it. normal points out of the ground
void crater(Vec3 hit, Vec3 normal, float radius, float depth) {
	// the ball that cuts a circle of this radius and depth out of the plane
	float ball = (radius * radius + depth * depth) / (2 * depth);
	Vec3 center = hit + normal * (ball - depth);
	NodeBox b = nodesAround(hit, radius * 1.8f + voxel);
	foreach (z; b.z0 .. b.z1) foreach (x; b.x0 .. b.x1) foreach (y; b.y0 .. b.y1) {
		Vec3 p = Vec3(x, y, z) * voxel;
		float* f = &field[nodeIndex(x, y, z)];
		Vec3 o = p - hit;
		float height = dot(o, normal), side = (o - normal * height).length / radius;
		if (side > 1 && side < 1.8f) *f -= depth * 0.25f * (1 - abs(side - 1.4f) / 0.4f) * max(0, 1 - abs(height) / (1.5f * voxel + depth));
		float v = ball - (p - center).length;
		if (v > *f) {
			if (v > -0.7f && *f < -0.1f && ground[nodeIndex(x, y, z)] == Ground.grass) ground[nodeIndex(x, y, z)] = Ground.soil;
			*f = min(v, maxDistance);
		}
	}
	changed(b);
}

// Lowers (positive) or raises the ground of a single column around the height y, for erosion.
void moveColumn(int x, int z, float y, float amount, Ground kind) {
	int node = cast(int)(y / voxel);
	NodeBox b = NodeBox(x, max(node - 3, bedrock), z, x + 1, min(node + 5, sizeY - 2), z + 1);
	foreach (n; b.y0 .. b.y1) {
		size_t i = nodeIndex(x, n, z);
		float before = field[i];
		field[i] = clamp(before + amount, -maxDistance, maxDistance);
		if (amount < 0 && field[i] < 0.3f && before > -0.3f) ground[i] = kind;
	}
	changed(b);
}

// ---- mesh ---------------------------------------------------------------------------------

struct Vertex {
	Vec3 position, normal; // terrain: the length of the normal is the light from the sky
	uint color; // terrain: how much grass, soil, sand, rock
}

// some blades of grass
struct Tuft {
	Vec3 position;
	uint data; // light, random numbers
}

struct Mesh {
	List!Vertex vertices;
	List!uint indices;
	List!Tuft tufts; // in a random order, so that a part of them can be drawn far away
	void clear() {
		tufts.clear();
		vertices.clear();
		indices.clear();
	}
}

// is something built here?
__gshared bool function(Vec3) isCovered;

// the chunks that touch this box have to be meshed again
void redraw(Vec3 low, Vec3 high) {
	NodeBox b = NodeBox(cast(int)(low.x / voxel), cast(int)(low.y / voxel), cast(int)(low.z / voxel), cast(int)(high.x / voxel) + 1, cast(int)(high.y / voxel) + 1, cast(int)(high.z / voxel) + 1);
	markChunks(b);
}

// How much light from the sky reaches a point of the surface: near things from the distances, far ones with some rays
private float openness(Vec3 p, Vec3 n) {
	float near = 1;
	static immutable float[3] at = [0.4f, 0.9f, 1.8f];
	foreach (d; at) near -= max(0, d - max(distanceAt(p + n * d), 0)) / d * 0.3f;
	static immutable Vec3[5] rays = [Vec3(0, 1, 0), Vec3(0.7f, 0.7f, 0.1f), Vec3(-0.7f, 0.7f, -0.1f), Vec3(-0.1f, 0.7f, 0.7f), Vec3(0.1f, 0.7f, -0.7f)];
	Vec3 start = p + n * 0.5f;
	float open = 0;
	foreach (r; rays) {
		float t = 0.4f;
		bool free = true;
		foreach (i; 0 .. 7) {
			if (distanceAt(start + r * t) < 0) { free = false; break; }
			t *= 1.65f;
		}
		open += free ? 0.2f : 0;
	}
	return max(near, 0.15f) * (0.12f + 0.88f * open);
}

private enum int around = chunkSize + 1; // with the cells of the neighbours at the lower side
private __gshared int[around * around * around] vertexOf;

void meshChunk(int chunk, ref Mesh mesh) {
	mesh.clear();
	scope(exit) {
		uint seed = 1;
		foreach_reverse (i; 1 .. mesh.tufts.length) {
			seed = seed * 1_664_525 + 1_013_904_223;
			int j = (seed >> 8) % (i + 1);
			Tuft s = mesh.tufts[i];
			mesh.tufts[i] = mesh.tufts[j];
			mesh.tufts[j] = s;
		}
	}
	int x0 = chunk % chunksX * chunkSize, y0 = chunk / chunksX % chunksY * chunkSize, z0 = chunk / (chunksX * chunksY) * chunkSize;
	enum int right = sizeY, back = sizeY * sizeX;
	static immutable int[8] corner = [0, 1, right, right + 1, back, back + 1, back + right, back + right + 1];
	static immutable ubyte[2][12] edges = [[0, 1], [2, 3], [4, 5], [6, 7], [0, 2], [1, 3], [4, 6], [5, 7], [0, 4], [1, 5], [2, 6], [3, 7]];
	static immutable Vec3[8] offset = [Vec3(0, 0, 0), Vec3(0, 1, 0), Vec3(1, 0, 0), Vec3(1, 1, 0), Vec3(0, 0, 1), Vec3(0, 1, 1), Vec3(1, 0, 1), Vec3(1, 1, 1)];
	int slot(int x, int y, int z) { return ((z - z0 + 1) * around + x - x0 + 1) * around + y - y0 + 1; }

	// vertices, also of the neighbouring cells that the quads of this chunk need
	foreach (z; max(z0 - 1, 0) .. min(z0 + chunkSize, sizeZ - 1)) foreach (x; max(x0 - 1, 0) .. min(x0 + chunkSize, sizeX - 1)) {
		foreach (y; max(y0 - 1, 0) .. min(y0 + chunkSize, sizeY - 1)) {
			const(float)* f = field + nodeIndex(x, y, z);
			uint mask = 0;
			static foreach (i; 0 .. 8) mask |= (f[corner[i]] < 0) << i;
			if (mask == 0 || mask == 255) continue;
			Vec3 sum;
			int[4] kinds = 0;
			int count = 0, solid = 0;
			foreach (ref e; edges) {
				if (((mask >> e[0]) & 1) == ((mask >> e[1]) & 1)) continue;
				float a = f[corner[e[0]]], b = f[corner[e[1]]];
				sum += mix(offset[e[0]], offset[e[1]], a / (a - b));
				count++;
			}
			const(ubyte)* g = ground + nodeIndex(x, y, z);
			foreach (i; 0 .. 8) {
				if (!(mask >> i & 1)) continue;
				kinds[g[corner[i]]]++;
				solid++;
			}
			Vec3 p = (Vec3(x, y, z) + sum * (1.0f / count)) * voxel;
			vertexOf[slot(x, y, z)] = mesh.vertices.length;
			Vec3 n = normalAt(p);
			float light = openness(p, n);
			uint weight(int k) { return cast(uint)(kinds[k] * 255 / solid) << (8 * k); }
			mesh.vertices.put(Vertex(p, n * light, weight(0) | weight(1) | weight(2) | weight(3)));
			if (kinds[Ground.grass] * 3 >= solid * 2 && n.y > 0.72f && x >= x0 && y >= y0 && z >= z0 && (isCovered is null || !isCovered(p))) {
				foreach (i; 0 .. 5) {
					float ox = hash(x, z, 501 + i) * 0.27f, oz = hash(x, z, 551 + i) * 0.27f;
					uint random = cast(uint)(hash(x, z, 601 + i) * 8_388_607 + 8_388_608);
					mesh.tufts.put(Tuft(p + Vec3(ox, -(n.x * ox + n.z * oz) / n.y - 0.02f, oz), cast(uint)(light * 255) | random << 8));
				}
			}
		}
	}
	void quad(int a, int b, int c, int d, bool flip) {
		if (flip) { int t = b; b = d; d = t; }
		mesh.indices.put(a); mesh.indices.put(b); mesh.indices.put(c);
		mesh.indices.put(a); mesh.indices.put(c); mesh.indices.put(d);
	}
	// a quad for every edge of the grid that goes through the surface
	foreach (z; z0 .. min(z0 + chunkSize, sizeZ - 1)) foreach (x; x0 .. min(x0 + chunkSize, sizeX - 1)) {
		foreach (y; y0 .. min(y0 + chunkSize, sizeY - 1)) {
			const(float)* f = field + nodeIndex(x, y, z);
			bool inside = f[0] < 0;
			if ((f[1] < 0) != inside && x > 0 && z > 0)
				quad(vertexOf[slot(x, y, z)], vertexOf[slot(x, y, z - 1)], vertexOf[slot(x - 1, y, z - 1)], vertexOf[slot(x - 1, y, z)], !inside);
			if ((f[right] < 0) != inside && y > 0 && z > 0)
				quad(vertexOf[slot(x, y, z)], vertexOf[slot(x, y - 1, z)], vertexOf[slot(x, y - 1, z - 1)], vertexOf[slot(x, y, z - 1)], !inside);
			if ((f[back] < 0) != inside && x > 0 && y > 0)
				quad(vertexOf[slot(x, y, z)], vertexOf[slot(x - 1, y, z)], vertexOf[slot(x - 1, y - 1, z)], vertexOf[slot(x, y - 1, z)], !inside);
		}
	}
}
