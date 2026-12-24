module sandbox.landslide;

// Loose ground does not stay where it is steeper than it can be: sand flows until it lies at its angle of repose,
// soil holds a small step but not a high wall. Roofs without enough support crumble and fill the cave below, until
// they hold or the surface sinks in. Rock stays, except if nothing connects it with the rest of the world.
// Only columns near a change are looked at. What goes away in one column arrives in another one.

import object;
import sandbox.math;
import sandbox.terrain;
import sandbox.effects;

// a piece of solid ground in a column
private struct Layer {
	float low, high;
}
private enum int maxLayers = 8;
private struct Column {
	int count;
	Layer[maxLayers] layers; // from below, the lowest one goes down to the bedrock
}

private enum int columnCount = sizeX * sizeZ;
private __gshared List!int waiting, working;
private __gshared bool[columnCount] isWaiting;
private __gshared int stepCount;
// where roofs have to be tested
private struct Area {
	int x0, z0, x1, z1;
}
private __gshared List!Area roofs, testedRoofs;
private enum int areaSize = 64;

// how steep it can be and the height of a step that holds
private immutable float[4] steepest = [1.25f, 1.25f, 0.66f, 1e6f];
private immutable float[4] stepHeight = [0.7f, 0.7f, 0.02f, 1e6f];

void resetLandslides() {
	waiting.clear();
	working.clear();
	isWaiting[] = false;
	roofs.clear();
}

int waitingColumns() { return waiting.length; }

private void wait(int x, int z) {
	if (x < 1 || z < 1 || x >= sizeX - 1 || z >= sizeZ - 1) return;
	int c = z * sizeX + x;
	if (isWaiting[c]) return;
	isWaiting[c] = true;
	waiting.put(c);
}
private void addRoofs(int x0, int z0, int x1, int z1) {
	// large areas in pieces
	if (x1 - x0 > areaSize) {
		addRoofs(x0, z0, x0 + areaSize, z1);
		addRoofs(x0 + areaSize, z0, x1, z1);
		return;
	}
	if (z1 - z0 > areaSize) {
		addRoofs(x0, z0, x1, z0 + areaSize);
		addRoofs(x0, z0 + areaSize, x1, z1);
		return;
	}
	Area a = Area(x0, z0, x1, z1);
	foreach (ref r; roofs[]) {
		Area u = Area(min(r.x0, x0), min(r.z0, z0), max(r.x1, x1), max(r.z1, z1));
		if (u.x1 - u.x0 > areaSize || u.z1 - u.z0 > areaSize) continue;
		r = u;
		return;
	}
	roofs.put(a);
}

// the ground in this box has changed
void loosen(Vec3 low, Vec3 high) {
	int x0 = cast(int)(low.x / voxel) - 2, x1 = cast(int)(high.x / voxel) + 2;
	int z0 = cast(int)(low.z / voxel) - 2, z1 = cast(int)(high.z / voxel) + 2;
	foreach (z; z0 .. z1 + 1) foreach (x; x0 .. x1 + 1) wait(x, z);
	addRoofs(x0, z0, x1, z1);
}

private void read(int c, out Column r) {
	const(float)* f = field + cast(size_t)c * sizeY;
	float start = 0;
	foreach (y; 1 .. sizeY) {
		bool below = f[y - 1] < 0, now = f[y] < 0;
		if (below == now) continue;
		float at = (y - 1 + f[y - 1] / (f[y - 1] - f[y])) * voxel;
		if (now) start = at;
		else if (r.count < maxLayers) r.layers[r.count++] = Layer(start, at);
	}
}
// the layer whose surface something lands on that comes from this height
private int floorAt(ref const Column c, float y) {
	foreach_reverse (i; 0 .. c.count) {
		if (c.layers[i].high <= y) return i;
		if (c.layers[i].low < y) return -1; // a wall
	}
	return -1;
}
private Ground kindAt(int c, float y) {
	size_t i = cast(size_t)c * sizeY + clamp(cast(int)(y / voxel - 0.01f), 0, sizeY - 1);
	return cast(Ground)ground[i];
}

// what has changed, in tiles
private enum int tileSize = 16, tilesX = sizeX / tileSize, tilesZ = sizeZ / tileSize;
private __gshared NodeBox[tilesX * tilesZ] tiles;
private __gshared bool[tilesX * tilesZ] tileUsed;
private void touch(int c, float low, float high) {
	int x = c % sizeX, z = c / sizeX, t = z / tileSize * tilesX + x / tileSize;
	int y0 = clamp(cast(int)(low / voxel) - 1, bedrock, sizeY - 2), y1 = clamp(cast(int)(high / voxel) + 2, bedrock, sizeY - 2);
	if (!tileUsed[t]) {
		tileUsed[t] = true;
		tiles[t] = NodeBox(x, y0, z, x + 1, y1, z + 1);
		return;
	}
	NodeBox* b = &tiles[t];
	b.x0 = min(b.x0, x); b.x1 = max(b.x1, x + 1);
	b.y0 = min(b.y0, y0); b.y1 = max(b.y1, y1);
	b.z0 = min(b.z0, z); b.z1 = max(b.z1, z + 1);
}

// moves the upper end of a layer
private void moveFloor(int c, ref Column col, int layer, float to, Ground kind) {
	float from = col.layers[layer].high;
	float ceiling = layer + 1 < col.count ? col.layers[layer + 1].low : 1e6f;
	to = clamp(to, bedrock * voxel + 0.6f, min(ceiling - 0.05f, (sizeY - 4) * voxel));
	int x = c % sizeX, z = c / sizeX;
	// the distance to a slope is shorter than the height above it
	float side(int other) {
		int at = floorAt(cachedColumn(other), to + 1.2f);
		return at < 0 ? to : clamp(cachedColumn(other).layers[at].high, to - 1, to + 1);
	}
	float dx = (side(c + 1) - side(c - 1)) / (2 * voxel), dz = (side(c + sizeX) - side(c - sizeX)) / (2 * voxel);
	float slope = 1 / sqrt(1 + dx * dx + dz * dz);
	float bottom = layer > 0 ? (to + col.layers[layer].low) / 2 : to - 4, top = min((to + ceiling) / 2, to + 5);
	float* f = field + cast(size_t)c * sizeY;
	ubyte* g = ground + cast(size_t)c * sizeY;
	foreach (y; max(cast(int)(bottom / voxel) + 1, bedrock) .. min(cast(int)(top / voxel) + 1, sizeY - 1)) {
		float d = y * voxel - to;
		if (f[y] > 0 && d <= 0) g[y] = kind;
		// (far below the surface other walls may be nearer)
		if (d > -1) f[y] = clamp(d * slope, -maxDistance, maxDistance);
		else f[y] = max(clamp(d * slope, -maxDistance, maxDistance), min(f[y], -0.25f));
	}
	// new ground covers the old one
	if (to > from) {
		int y = cast(int)(to / voxel);
		if (y >= 0 && y < sizeY) g[y] = kind;
	}
	col.layers[layer].high = to;
	touch(c, min(from, to) - 1, max(from, to) + 1);
}
// moves the lower end of a layer up
private void moveRoof(int c, ref Column col, int layer, float to) {
	float middle = (col.layers[layer - 1].high + to) / 2;
	float from = col.layers[layer].low;
	float* f = field + cast(size_t)c * sizeY;
	foreach (y; max(cast(int)(middle / voxel) + 1, bedrock) .. min(cast(int)(to / voxel) + 5, sizeY - 1)) {
		float d = to - y * voxel;
		if (d > 0) f[y] = min(d, maxDistance);
		else if (y * voxel < col.layers[layer].high) f[y] = max(f[y], d);
	}
	col.layers[layer].low = to;
	touch(c, from - 1, to + 1);
}
private void removeLayer(int c, ref Column col, int layer) {
	Layer l = col.layers[layer];
	float ceiling = layer + 1 < col.count ? col.layers[layer + 1].low : 1e6f, floor_ = col.layers[layer - 1].high;
	float* f = field + cast(size_t)c * sizeY;
	foreach (y; max(cast(int)((floor_ + l.low) / 2 / voxel), bedrock) .. min(cast(int)(l.high / voxel) + 5, sizeY - 1)) {
		float h = y * voxel;
		if (h > ceiling || h < floor_) continue;
		f[y] = max(f[y] > 0 ? f[y] : 0.05f, min(min(h - floor_, ceiling - h), maxDistance));
	}
	touch(c, l.low - 1, l.high + 1);
	foreach (i; layer .. col.count - 1) col.layers[i] = col.layers[i + 1];
	col.count--;
}

// columns that were read in this step
private __gshared Column[columnCount] cache;
private __gshared int[columnCount] cachedAt;
private __gshared int cacheTime;
private ref Column cachedColumn(int c) {
	if (cachedAt[c] != cacheTime) {
		cachedAt[c] = cacheTime;
		read(c, cache[c]);
	}
	return cache[c];
}

void slide() {
	stepCount++;
	if (stepCount % 2 != 0) return;
	cacheTime++;
	bool changedAnything = false;
	if (waiting.length > 0) {
		List!int t = working;
		working = waiting;
		waiting = t;
		waiting.clear();
		enum int most = 6000; // columns per step
		foreach (n; 0 .. working.length) {
			int c = working[n];
			isWaiting[c] = false;
		}
		foreach (n; 0 .. working.length) {
			// in changing directions, so that heaps get round
			int c = working[stepCount & 2 ? n : working.length - 1 - n];
			if (n >= most) wait(c % sizeX, c / sizeX);
			else changedAnything |= settle(c);
		}
	}
	if (roofs.length > 0 && stepCount % 6 == 0) {
		List!Area t = testedRoofs;
		testedRoofs = roofs;
		roofs = t;
		roofs.clear();
		foreach (ref a; testedRoofs[]) changedAnything |= crumble(a);
	}
	if (!changedAnything) return;
	foreach (t; 0 .. tilesX * tilesZ) {
		if (!tileUsed[t]) continue;
		tileUsed[t] = false;
		changed(tiles[t], true);
	}
}

private immutable int[8] sideX = [1, -1, 0, 0, 1, -1, 1, -1], sideZ = [0, 0, 1, -1, 1, -1, -1, 1];

private bool settle(int c) {
	int x = c % sizeX, z = c / sizeX;
	bool any = false;
	Column* col = &cachedColumn(c);
	foreach (layer; 0 .. col.count) {
		float h = col.layers[layer].high;
		Ground kind = kindAt(c, h);
		if (kind == Ground.rock) continue;
		// the steepest way down
		float most = 0.02f;
		int to = -1, toLayer = 0;
		foreach (k; 0 .. 8) {
			int nx = x + sideX[k], nz = z + sideZ[k];
			if (nx < 1 || nz < 1 || nx >= sizeX - 1 || nz >= sizeZ - 1) continue;
			int n = nz * sizeX + nx;
			const Column* other = &cachedColumn(n);
			int at = floorAt(*other, h);
			if (at < 0) continue;
			float length = k < 4 ? voxel : voxel * 1.414f;
			float drop = h - other.layers[at].high;
			if (drop < 0.03f) continue;
			float excess = drop - steepest[kind] * length - stepHeight[kind];
			// a wall as a whole can be too high even if every step of it holds
			int fx = x + sideX[k] * 4, fz = z + sideZ[k] * 4;
			if (excess < 0.3f && fx >= 0 && fz >= 0 && fx < sizeX && fz < sizeZ) {
				const Column* far = &cachedColumn(fz * sizeX + fx);
				int below = floorAt(*far, h);
				if (below >= 0) excess = max(excess, min((h - far.layers[below].high - steepest[kind] * length * 4 - stepHeight[kind]) * 0.5f, drop * 0.8f));
			}
			if (excess / length > most) {
				most = excess / length;
				to = n;
				toLayer = at;
			}
		}
		if (to < 0) continue;
		float amount = min(most * voxel * 0.4f, 0.2f);
		Column* target = &cachedColumn(to);
		float ceiling = toLayer + 1 < target.count ? target.layers[toLayer + 1].low : 1e6f;
		amount = min(amount, ceiling - target.layers[toLayer].high - 0.06f);
		if (layer > 0) amount = min(amount, h - col.layers[layer].low - 0.3f);
		amount = min(amount, h - (bedrock * voxel + 0.6f));
		if (amount < 0.004f) continue;
		Ground loose = kind == Ground.grass ? Ground.soil : kind;
		float landing = target.layers[toLayer].high;
		moveFloor(c, *col, layer, h - amount, loose);
		moveFloor(to, *target, toLayer, landing + amount, loose);
		if (kind == Ground.grass) ground[cast(size_t)c * sizeY + clamp(cast(int)((h - amount) / voxel), 0, sizeY - 1)] = Ground.soil;
		if (amount > 0.05f && random(0, 1) < 0.04f)
			burst(Vec3(x * voxel, h + 0.1f, z * voxel), 1, 0.4f, groundColors[loose], 0.08f, 1, 1, Vec3((to % sizeX - x) * 1.0f, 0, (to / sizeX - z) * 1.0f));
		any = true;
		addRoofs(x - 1, z - 1, x + 2, z + 2); // something may have leaned on it
		foreach (n; 0 .. 2) {
			int cx = n ? to % sizeX : x, cz = n ? to / sizeX : z;
			foreach (oz; -1 .. 2) foreach (ox; -1 .. 2) wait(cx + ox, cz + oz);
			foreach (k; 0 .. 8) wait(cx + sideX[k] * 4, cz + sideZ[k] * 4);
		}
	}
	return any;
}

// ---- roofs ----------------------------------------------------------------------------------

private enum int roofSize = 128; // columns, at most
private __gshared ushort[roofSize * roofSize * maxLayers] support; // steps to the nearest wall

private bool crumble(Area a) {
	enum int border = 14;
	int x0 = max(a.x0 - border, 1), z0 = max(a.z0 - border, 1), x1 = min(a.x1 + border, sizeX - 1), z1 = min(a.z1 + border, sizeZ - 1);
	x1 = min(x1, x0 + roofSize);
	z1 = min(z1, z0 + roofSize);
	int w = x1 - x0, d = z1 - z0;
	if (w <= 0 || d <= 0) return false;
	enum ushort none = ushort.max;
	__gshared List!int queue;
	queue.clear();
	int slot(int x, int z, int layer) { return ((z - z0) * roofSize + x - x0) * maxLayers + layer; }
	bool anyRoof = false;
	foreach (z; z0 .. z1) foreach (x; x0 .. x1) {
		const Column* c = &cachedColumn(z * sizeX + x);
		bool edge = x == x0 || z == z0 || x == x1 - 1 || z == z1 - 1;
		foreach (i; 0 .. c.count) {
			bool stands = i == 0 || edge;
			support[slot(x, z, i)] = stands ? 0 : none;
			anyRoof |= !stands;
			// (walls far away from every roof do not matter)
			if (stands) queue.put(slot(x, z, i));
		}
	}
	if (!anyRoof) return false;
	for (int n = 0; n < queue.length; n++) {
		int s = queue[n], layer = s % maxLayers, x = s / maxLayers % roofSize + x0, z = s / maxLayers / roofSize + z0;
		Layer l = cachedColumn(z * sizeX + x).layers[layer];
		foreach (k; 0 .. 4) {
			int nx = x + sideX[k], nz = z + sideZ[k];
			if (nx < x0 || nz < z0 || nx >= x1 || nz >= z1) continue;
			const Column* o = &cachedColumn(nz * sizeX + nx);
			foreach (i; 1 .. o.count) {
				int t = slot(nx, nz, i);
				if (support[t] != none) continue;
				if (min(l.high, o.layers[i].high) - max(l.low, o.layers[i].low) < 0.2f) continue;
				support[t] = cast(ushort)(support[s] + 1);
				queue.put(t);
			}
		}
	}
	bool any = false;
	foreach (z; z0 .. z1) foreach (x; x0 .. x1) {
		int c = z * sizeX + x;
		Column* col = &cachedColumn(c);
		// (from above, so that the numbers of the other layers stay valid)
		foreach_reverse (int i; 1 .. col.count) {
			ushort steps = support[slot(x, z, i)];
			Layer l = col.layers[i];
			float thick = l.high - l.low;
			Ground kind = cast(Ground)ground[cast(size_t)c * sizeY + clamp(cast(int)(l.low / voxel) + 1, 0, sizeY - 1)];
			if (kind == Ground.grass) kind = Ground.soil;
			// thicker roofs carry further
			float reach = kind == Ground.sand ? 1 : kind == Ground.soil ? 5 + min(thick * 1.5f, 5) : none - 1;
			if (kind != Ground.rock && l.low - col.layers[i - 1].high < 2 * voxel) {
				// loose ground fills a pore that is closed all around
				size_t n = nodeIndex(x, cast(int)(l.low / voxel), z);
				if (field[n] >= 0 && field[n + sizeY] < 0 && field[n - sizeY] < 0 && field[n + sizeY * sizeX] < 0 && field[n - sizeY * sizeX] < 0) {
					field[n] = -0.1f;
					ground[n] = kind;
					touch(c, l.low - 1, l.low + 1);
					any = true;
					continue;
				}
			}
			if (steps <= reach) continue;
			float below = col.layers[i - 1].high;
			// what hangs in the air comes down at once, a roof bit by bit
			float fall = min(steps == none ? 1.2f : 0.3f, thick);
			if (thick - fall < 0.35f) fall = thick;
			// loose ground takes the space of the cave
			fall = min(fall, max(l.low - below, 0.05f));
			if (random(0, 1) < 0.25f) burst(Vec3(x * voxel, l.low - 0.1f, z * voxel), 1, 0.5f, groundColors[kind], 0.16f, 1.5f);
			if (fall >= thick - 0.01f) removeLayer(c, *col, i);
			else moveRoof(c, *col, i, l.low + fall);
			moveFloor(c, *col, i - 1, below + fall, kind);
			any = true;
			foreach (oz; -1 .. 2) foreach (ox; -1 .. 2) wait(x + ox, z + oz);
			addRoofs(x - 1, z - 1, x + 2, z + 2);
		}
	}
	return any;
}
