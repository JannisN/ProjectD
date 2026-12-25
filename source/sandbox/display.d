module sandbox.display;

// What is drawn of the terrain. The simulation changes the distances in steps, sometimes by a lot at once. The picture
// follows them within a fraction of a second (shown), so holes grow, slides glide and nothing jumps. The mesh lies on a
// smooth surface through the distances, a quadratic B-spline of the 27 nodes around a point. Near the camera the
// graphics card divides the triangles and does the same for the new points (terrain.tese). Nothing here has an effect on
// the simulation.

import object;
import sandbox.math;
import sandbox.terrain;
import sandbox.water : Moisture, moisture, columnCount;

__gshared float* shown; // distances like field in terrain.d
private __gshared ubyte* cellLight; // light from the sky for the cells of the surface, 0: not known
private __gshared bool[chunkCount] moving;
__gshared ubyte[chunkCount] meshDirty; // 1: has to be meshed, 2: and all of its light computed
private __gshared uint round;

struct NodeBox {
	int x0, y0, z0, x1, y1, z1; // the last ones are not included
	bool empty() const { return x0 >= x1; }
}
__gshared List!NodeBox fieldChanges; // parts of shown that the graphics card does not have yet

extern(C) private double exp(double);

private void allocate() {
	enum size_t nodes = cast(size_t)sizeX * sizeY * sizeZ;
	shown = cast(float*)malloc(nodes * float.sizeof);
	cellLight = cast(ubyte*)malloc(nodes);
}

// the simulated world is shown as it is
void showAll() {
	if (shown is null) allocate();
	enum size_t nodes = cast(size_t)sizeX * sizeY * sizeZ;
	memcpy(shown, field, nodes * float.sizeof);
	foreach (i; 0 .. nodes) cellLight[i] = 0;
	chunkDirty[] = false;
	moving[] = false;
	meshDirty[] = 2;
	fieldChanges.clear();
	fieldChanges.put(NodeBox(0, 0, 0, sizeX, sizeY, sizeZ));
}

// Has to be called before every picture. seconds: since the last one
void followTerrain(float seconds) {
	round++;
	int dirty = 0;
	foreach (c; 0 .. chunkCount) dirty += chunkDirty[c];
	if (shown is null || dirty > 60) { // a new world
		showAll();
		return;
	}
	float part = 1 - cast(float)exp(-11.0 * seconds);
	foreach (c; 0 .. chunkCount) {
		if (chunkDirty[c]) {
			chunkDirty[c] = false;
			moving[c] = true;
			if (!meshDirty[c]) meshDirty[c] = 1; // (perhaps only the grass changes)
		}
		if (moving[c]) follow(c, part);
	}
}

private void follow(int chunk, float part) {
	int x0 = chunk % chunksX * chunkSize, y0 = chunk / chunksX % chunksY * chunkSize, z0 = chunk / (chunksX * chunksY) * chunkSize;
	NodeBox b = NodeBox(sizeX, sizeY, sizeZ, 0, 0, 0);
	bool still = true;
	foreach (z; z0 .. z0 + chunkSize) foreach (x; x0 .. x0 + chunkSize) {
		float* to = shown + nodeIndex(x, y0, z);
		const(float)* from = field + nodeIndex(x, y0, z);
		float most = 0;
		foreach (y; 0 .. chunkSize) most = max(most, abs(from[y] - to[y]));
		if (most == 0) continue;
		if (most < 0.006f) {
			foreach (y; 0 .. chunkSize) to[y] = from[y];
		} else {
			still = false;
			foreach (y; 0 .. chunkSize) to[y] += (from[y] - to[y]) * part;
		}
		b.x0 = min(b.x0, x); b.x1 = max(b.x1, x + 1);
		b.z0 = min(b.z0, z); b.z1 = max(b.z1, z + 1);
	}
	if (still) {
		moving[chunk] = false;
		meshDirty[chunk] = 2;
	}
	if (b.empty) return;
	b.y0 = y0;
	b.y1 = y0 + chunkSize;
	fieldChanges.put(b);
	// the surface of the neighbours reads some nodes of this chunk
	int c(int v, int n) { return clamp(v >= 0 ? v / chunkSize : 0, 0, n - 1); }
	foreach (z; c(b.z0 - 2, chunksZ) .. c(b.z1 + 1, chunksZ) + 1)
		foreach (y; c(b.y0 - 2, chunksY) .. c(b.y1 + 1, chunksY) + 1)
			foreach (x; c(b.x0 - 2, chunksX) .. c(b.x1 + 1, chunksX) + 1) {
				ubyte* m = &meshDirty[(z * chunksY + y) * chunksX + x];
				if (!*m) *m = 1;
			}
}

// ---- the smooth surface ---------------------------------------------------------------------

// distance and its gradient, the same as smoothField() in field.glsl
float smoothField(Vec3 p, out Vec3 gradient) {
	float[3] f = [p.x / voxel, p.y / voxel, p.z / voxel];
	static immutable int[3] sizes = [sizeX, sizeY, sizeZ];
	int[3] m = void;
	float[3][3] w = void, d = void;
	foreach (i; 0 .. 3) {
		m[i] = clamp(cast(int)floor(f[i] + 0.5f), 1, sizes[i] - 2);
		float u = clamp(f[i] - m[i], -0.5f, 0.5f);
		w[i] = [0.5f * (0.5f - u) * (0.5f - u), 0.75f - u * u, 0.5f * (0.5f + u) * (0.5f + u)];
		d[i] = [u - 0.5f, -2 * u, u + 0.5f];
	}
	float value = 0;
	gradient = Vec3(0, 0, 0);
	foreach (z; 0 .. 3) foreach (x; 0 .. 3) {
		const(float)* n = shown + nodeIndex(m[0] + x - 1, m[1] - 1, m[2] + z - 1);
		float line = n[0] * w[1][0] + n[1] * w[1][1] + n[2] * w[1][2], slope = n[0] * d[1][0] + n[1] * d[1][1] + n[2] * d[1][2];
		value += line * w[0][x] * w[2][z];
		gradient += Vec3(line * d[0][x] * w[2][z], slope * w[0][x] * w[2][z], line * w[0][x] * d[2][z]);
	}
	gradient *= 1 / voxel;
	return value;
}

private float shownDistance(Vec3 p) {
	float fx = clamp(p.x / voxel, 0, sizeX - 1.001f), fy = p.y / voxel, fz = clamp(p.z / voxel, 0, sizeZ - 1.001f);
	if (fy < 0) return -maxDistance;
	if (fy >= sizeY - 1) return maxDistance;
	int x = cast(int)fx, y = cast(int)fy, z = cast(int)fz;
	float u = fx - x, v = fy - y, w = fz - z;
	const(float)* a = shown + nodeIndex(x, y, z);
	const(float)* b = a + sizeY, c = a + sizeY * sizeX, d = c + sizeY;
	return mix(mix(mix(a[0], a[1], v), mix(b[0], b[1], v), u), mix(mix(c[0], c[1], v), mix(d[0], d[1], v), u), w);
}

// How much light from the sky reaches a point of the surface: near things from the distances, far ones with some rays
private float openness(Vec3 p, Vec3 n) {
	float near = 1;
	static immutable float[3] at = [0.4f, 0.9f, 1.8f];
	foreach (d; at) near -= max(0, d - max(shownDistance(p + n * d), 0)) / d * 0.3f;
	static immutable Vec3[5] rays = [Vec3(0, 1, 0), Vec3(0.7f, 0.7f, 0.1f), Vec3(-0.7f, 0.7f, -0.1f), Vec3(-0.1f, 0.7f, 0.7f), Vec3(0.1f, 0.7f, -0.7f)];
	Vec3 start = p + n * 0.5f;
	float open = 0;
	foreach (r; rays) {
		float t = 0.4f;
		bool free = true;
		foreach (i; 0 .. 7) {
			if (shownDistance(start + r * t) < 0) { free = false; break; }
			t *= 1.65f;
		}
		open += free ? 0.2f : 0;
	}
	return max(near, 0.15f) * (0.12f + 0.88f * open);
}

private float hash(int x, int z, uint seed) {
	uint h = cast(uint)x * 374_761_393u + cast(uint)z * 668_265_263u + seed * 2_246_822_519u;
	h = (h ^ (h >> 13)) * 1_274_126_177u;
	return ((h ^ (h >> 16)) & 0xffffff) * (2.0f / 0xffffff) - 1;
}

private enum int around = chunkSize + 1; // with the cells of the neighbours at the lower side
private __gshared int[around * around * around] vertexOf;

// "surface nets": one vertex per cell that the surface goes through
void meshChunk(int chunk, ref Mesh mesh, bool allLight = true) {
	mesh.clear();
	int x0 = chunk % chunksX * chunkSize, y0 = chunk / chunksX % chunksY * chunkSize, z0 = chunk / (chunksX * chunksY) * chunkSize;
	enum int right = sizeY, back = sizeY * sizeX;
	static immutable int[8] corner = [0, 1, right, right + 1, back, back + 1, back + right, back + right + 1];
	static immutable ubyte[2][12] edges = [[0, 1], [2, 3], [4, 5], [6, 7], [0, 2], [1, 3], [4, 6], [5, 7], [0, 4], [1, 5], [2, 6], [3, 7]];
	static immutable Vec3[8] offset = [Vec3(0, 0, 0), Vec3(0, 1, 0), Vec3(1, 0, 0), Vec3(1, 1, 0), Vec3(0, 0, 1), Vec3(0, 1, 1), Vec3(1, 0, 1), Vec3(1, 1, 1)];
	int slot(int x, int y, int z) { return ((z - z0 + 1) * around + x - x0 + 1) * around + y - y0 + 1; }

	// vertices, also of the neighbouring cells that the quads of this chunk need
	foreach (z; max(z0 - 1, 0) .. min(z0 + chunkSize, sizeZ - 1)) foreach (x; max(x0 - 1, 0) .. min(x0 + chunkSize, sizeX - 1)) {
		foreach (y; max(y0 - 1, 0) .. min(y0 + chunkSize, sizeY - 1)) {
			const(float)* f = shown + nodeIndex(x, y, z);
			uint mask = 0;
			static foreach (i; 0 .. 8) mask |= (f[corner[i]] < 0) << i;
			if (mask == 0 || mask == 255) continue;
			Vec3 sum;
			int count = 0;
			foreach (ref e; edges) {
				if (((mask >> e[0]) & 1) == ((mask >> e[1]) & 1)) continue;
				float a = f[corner[e[0]]], b = f[corner[e[1]]];
				sum += mix(offset[e[0]], offset[e[1]], a / (a - b));
				count++;
			}
			Vec3 p = (Vec3(x, y, z) + sum * (1.0f / count)) * voxel, n, begin = p;
			// onto the smooth surface
			foreach (i; 0 .. 2) {
				float d = smoothField(p, n);
				p += n * -clamp(d / max(n.lengthSquared, 0.1f), -0.2f, 0.2f);
			}
			if ((p - begin).lengthSquared > 0.09f) p = begin; // (thin walls, where it does not exist)
			n = normalize(n);

			// the kinds of ground, from the nodes around that are not air
			float[4] kinds = 0;
			float all = 0;
			int mx = clamp(cast(int)(p.x / voxel + 0.5f), 1, sizeX - 2), my = clamp(cast(int)(p.y / voxel + 0.5f), 1, sizeY - 2), mz = clamp(cast(int)(p.z / voxel + 0.5f), 1, sizeZ - 2);
			foreach (k; mz - 1 .. mz + 2) foreach (i; mx - 1 .. mx + 2) foreach (j; my - 1 .. my + 2) {
				size_t node = nodeIndex(i, j, k);
				if (shown[node] >= 0) continue;
				float weight = max(1.5f - abs(p.x / voxel - i), 0.02f) * max(1.5f - abs(p.y / voxel - j), 0.02f) * max(1.5f - abs(p.z / voxel - k), 0.02f);
				kinds[ground[node]] += weight;
				all += weight;
			}
			all = all > 0 ? 1 / all : 0;
			uint weights = 0;
			foreach (i; 0 .. 4) weights |= cast(uint)(kinds[i] * all * 255) << (8 * i);

			// a part of the light is computed again in every picture while the ground moves
			ubyte* known = cellLight + nodeIndex(x, y, z);
			if (*known == 0 || allLight) *known = cast(ubyte)(openness(p, n) * 254 + 1);
			else if (((x * 5 + y * 3 + z + round) & 7) == 0) *known = cast(ubyte)((*known + openness(p, n) * 254 + 1) * 0.5f);
			float light = *known / 255.0f;
			vertexOf[slot(x, y, z)] = mesh.vertices.length;
			mesh.vertices.put(Vertex(p, n * light, weights));
			if (kinds[Ground.grass] * all > 0.62f && n.y > 0.72f && x >= x0 && y >= y0 && z >= z0 && (isCovered is null || !isCovered(p))) {
				foreach (i; 0 .. 7) {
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
			const(float)* f = shown + nodeIndex(x, y, z);
			bool inside = f[0] < 0;
			if ((f[1] < 0) != inside && x > 0 && z > 0)
				quad(vertexOf[slot(x, y, z)], vertexOf[slot(x, y, z - 1)], vertexOf[slot(x - 1, y, z - 1)], vertexOf[slot(x - 1, y, z)], !inside);
			if ((f[right] < 0) != inside && y > 0 && z > 0)
				quad(vertexOf[slot(x, y, z)], vertexOf[slot(x, y - 1, z)], vertexOf[slot(x, y - 1, z - 1)], vertexOf[slot(x, y, z - 1)], !inside);
			if ((f[back] < 0) != inside && x > 0 && y > 0)
				quad(vertexOf[slot(x, y, z)], vertexOf[slot(x - 1, y, z)], vertexOf[slot(x - 1, y - 1, z)], vertexOf[slot(x, y - 1, z)], !inside);
		}
	}
	// mixes the tufts, a part of them is drawn far away
	uint seed = 1;
	foreach_reverse (i; 1 .. mesh.tufts.length) {
		seed = seed * 1_664_525 + 1_013_904_223;
		int j = (seed >> 8) % (i + 1);
		Tuft s = mesh.tufts[i];
		mesh.tufts[i] = mesh.tufts[j];
		mesh.tufts[j] = s;
	}
}

// ---- wet ground -------------------------------------------------------------------------------

private __gshared Moisture[] shownMoisture;

// The water of the simulation, but the ground does not get wet at once when water comes to a column
Moisture[] followMoisture(float seconds) {
	bool first = shownMoisture.ptr is null;
	if (first) shownMoisture = (cast(Moisture*)malloc(columnCount * Moisture.sizeof))[0 .. columnCount];
	float part = 1 - cast(float)exp(-4.0 * seconds);
	foreach (i; 0 .. columnCount) {
		Moisture m = moisture.ptr[i];
		if (!first) {
			float dry = m.bottom - 0.25f, before = clamp(shownMoisture.ptr[i].wet, dry, m.bottom + 30);
			m.wet = m.wet > dry || before > dry + 0.01f ? before + (max(m.wet, dry) - before) * part : -100;
		}
		shownMoisture.ptr[i] = m;
	}
	return shownMoisture;
}
