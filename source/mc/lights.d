module mc.lights;

// The lamps of the path tracer. mesh.d finds the glowing parts of every chunk, here they get a number, and for every cell
// of 8 x 8 x 8 blocks around the camera a list of the most important ones is made. shaders/lights.glsl uses it to aim at them.

import functions;
import utils;
import mc.vmath;
import mc.world : floorDiv;
import core.stdc.string : memset, memcpy;

// a glowing box, the same layout as in shaders/lights.glsl
struct Light {
	float[3] center;
	uint shape; // bits 0-5: faces that are not covered (+x -x +y -y +z -z), then 3 x 6 bits: half sizes in 1/64 blocks
	float[3] radiance;
	float power = 0; // brightness * area of the faces, 0: does not exist
}
static assert(Light.sizeof == 32);

enum float emission = 9; // how much brighter than their color things glow, see the shaders

// lo, hi: in 1/16 blocks. Returns false if there is nothing to see or if it cannot be described
bool makeLight(ref Light l, Vec3 block, float[3] lo, float[3] hi, float[3] color, uint faces) {
	if (faces == 0) return false;
	float[3] at = [block.x, block.y, block.z], half;
	l.shape = faces;
	foreach (i; 0 .. 3) {
		// rounded up if it does not fit, then the points on the surface are a bit too far outside, but not hidden within it
		int steps = cast(int) ceilf((hi[i] - lo[i]) * 2 - 0.001f);
		if (steps < 0 || steps > 63) return false;
		half[i] = steps / 64.0f;
		l.shape |= steps << (6 + 6 * i);
		l.center[i] = at[i] + (lo[i] + hi[i]) / 32;
		l.radiance[i] = color[i] * emission;
	}
	float area = 0;
	foreach (f; 0 .. 6) {
		if (faces & (1 << f)) area += 4 * half[(f / 2 + 1) % 3] * half[(f / 2 + 2) % 3];
	}
	l.power = (0.2126f * l.radiance[0] + 0.7152f * l.radiance[1] + 0.0722f * l.radiance[2]) * area;
	return l.power > 0;
}

enum int gridSize = 32, gridHeight = 8, cellBlocks = 8; // cells, blocks
enum uint cellLights = 32;
enum uint cellStride = 1 + cellLights / 2;
enum uint cellElements = gridSize * gridHeight * gridSize * cellStride;
enum uint maxLights = 1 << 14; // (a cell stores them with 16 bits)
private enum float lightRange = 24; // blocks around a cell

private enum State : ubyte { free, used, removed, leaving, arriving }

struct LightGrid {
	Vector!Light lights; // A hash table: a light that is made again, because something else in its chunk has changed, gets the same number
	private Vector!State states;
	Vector!uint cells;
	bool changed; // both have to be uploaded
	bool lightsChanged; // since the last update, something was really added or removed
	private Vector!ubyte dirty; // cells
	private int originX, originZ; // the first cell
	private bool placed;
	private uint count;
	private Vector!uint pending, near, nearRow, nearColumn;
	private size_t pendingCount;

	@disable this(ref return scope LightGrid rhs);

	void initialize() {
		lights.resize(maxLights);
		states.resize(maxLights);
		cells.resize(cellElements);
		dirty.resize(gridSize * gridHeight * gridSize);
		pending.resize(256);
		near.resize(maxLights);
		nearRow.resize(maxLights);
		nearColumn.resize(maxLights);
		foreach (i; 0 .. maxLights) {
			lights[i] = Light.init;
			states[i] = State.free;
		}
		foreach (i; 0 .. cellElements) cells[i] = 0;
		foreach (i; 0 .. dirty.length) dirty[i] = 1;
		changed = true;
	}

	private static uint hash(ref const Light l) {
		uint h = l.shape;
		foreach (i; 0 .. 3) {
			h = (h ^ cast(uint) cast(int) (l.center[i] * 32)) * 0x9e3779b1u;
			h ^= h >> 15;
		}
		return h;
	}
	private static bool same(ref const Light a, ref const Light b) {
		if (a.shape != b.shape) return false;
		foreach (i; 0 .. 3) {
			if (a.center[i] != b.center[i] || a.radiance[i] != b.radiance[i]) return false;
		}
		return true;
	}

	private void note(uint slot) {
		if (pendingCount == pending.length) pending.resize(pendingCount * 2);
		pending[pendingCount++] = slot;
	}

	// lights beyond the capacity are left out, they are found by chance then
	void add(ref const Light l) {
		uint h = hash(l);
		uint place = uint.max;
		foreach (i; 0 .. 64) {
			uint slot = (h + i) & (maxLights - 1);
			State s = states[slot];
			if ((s == State.leaving || s == State.removed) && same(lights[slot], l)) {
				// it was only away for a moment
				if (s == State.removed) {
					place = slot;
					break;
				}
				states[slot] = State.used;
				return;
			}
			if (place == uint.max && (s == State.free || s == State.removed)) place = slot;
			if (s == State.free) break;
		}
		if (place == uint.max || count >= maxLights * 3 / 4) return;
		lights[place] = l;
		states[place] = State.arriving;
		count++;
		note(place);
	}

	void remove(ref const Light l) {
		uint h = hash(l);
		foreach (i; 0 .. 64) {
			uint slot = (h + i) & (maxLights - 1);
			State s = states[slot];
			if (s == State.free) return;
			if ((s == State.used || s == State.arriving) && same(lights[slot], l)) {
				states[slot] = State.leaving;
				note(slot);
				return;
			}
		}
	}

	// Before a frame: makes the lists of the cells again whose surroundings have changed
	void update(Vec3 camera) {
		int ox = floorDiv(cast(int) floorf(camera.x), cellBlocks) - gridSize / 2, oz = floorDiv(cast(int) floorf(camera.z), cellBlocks) - gridSize / 2;
		bool any;
		if (!placed || ox != originX || oz != originZ) {
			// the grid moves with the camera, the cells that come into it take the place of those that leave it
			foreach (z; 0 .. gridSize) {
				foreach (x; 0 .. gridSize) {
					int cx = ox + x, cz = oz + z;
					if (placed && cx >= originX && cx < originX + gridSize && cz >= originZ && cz < originZ + gridSize) continue;
					foreach (y; 0 .. gridHeight) dirty[index(cx, y, cz)] = 1;
				}
			}
			originX = ox;
			originZ = oz;
			placed = any = true;
		}
		foreach (slot; pending[0 .. pendingCount]) {
			State s = states[slot];
			if (s != State.leaving && s != State.arriving) continue; // came back
			if (s == State.leaving) {
				states[slot] = State.removed;
				count--;
			} else {
				states[slot] = State.used;
			}
			lightsChanged = any = true;
			markAround(lights[slot]);
			if (s == State.leaving) lights[slot].power = 0;
		}
		pendingCount = 0;
		if (!any) return;
		changed = true;
		size_t n = 0;
		foreach (i; 0 .. maxLights) {
			if (states[i] == State.used) near[n++] = cast(uint) i;
		}
		// Most lights are too far away for a cell: first those that are near enough to a row of cells are looked for, then
		// those of them that are near a column
		foreach (z; 0 .. gridSize) {
			size_t inRow = uint.max;
			foreach (x; 0 .. gridSize) {
				size_t inColumn = uint.max;
				foreach (y; 0 .. gridHeight) {
					uint cell = index(ox + x, y, oz + z);
					if (dirty[cell] == 0) continue;
					dirty[cell] = 0;
					if (inRow == uint.max) inRow = keepNear(near[0 .. n], nearRow[], 2, oz + z);
					if (inColumn == uint.max) inColumn = keepNear(nearRow[0 .. inRow], nearColumn[], 0, ox + x);
					fill(ox + x, y, oz + z, cells[].ptr + cell * cellStride, nearColumn[0 .. inColumn]);
				}
			}
		}
	}

	// the lights that are within reach of a cell along one axis
	private size_t keepNear(const(uint)[] from, uint[] to, int axis, int cell) {
		float lo = cell * cellBlocks - lightRange, hi = (cell + 1) * cellBlocks + lightRange;
		size_t n = 0;
		foreach (slot; from) {
			float at = lights[slot].center[axis];
			if (at > lo && at < hi) to[n++] = slot;
		}
		return n;
	}

	int firstX() const { return originX; }
	int firstZ() const { return originZ; }
	uint lightCount() const { return count; }

	private static uint index(int cx, int y, int cz) {
		return (y * gridSize + (cz & (gridSize - 1))) * gridSize + (cx & (gridSize - 1));
	}

	// distance (squared) of a light to a cell, 0: within
	private static float distanceTo(ref const Light l, int cx, int cy, int cz) {
		float[3] lo = [cx * cellBlocks, cy * cellBlocks, cz * cellBlocks];
		float sum = 0;
		foreach (i; 0 .. 3) {
			float d = l.center[i] < lo[i] ? lo[i] - l.center[i] : l.center[i] > lo[i] + cellBlocks ? l.center[i] - lo[i] - cellBlocks : 0;
			sum += d * d;
		}
		return sum;
	}

	private void markAround(ref const Light l) {
		enum int reach = cast(int) lightRange / cellBlocks + 1;
		int x = floorDiv(cast(int) floorf(l.center[0]), cellBlocks), y = floorDiv(cast(int) floorf(l.center[1]), cellBlocks), z = floorDiv(cast(int) floorf(l.center[2]), cellBlocks);
		foreach (cy; 0 .. gridHeight) {
			if (cy < y - reach || cy > y + reach) continue;
			foreach (cz; z - reach .. z + reach + 1) {
				if (cz < originZ || cz >= originZ + gridSize) continue;
				foreach (cx; x - reach .. x + reach + 1) {
					if (cx < originX || cx >= originX + gridSize) continue;
					if (distanceTo(l, cx, cy, cz) < lightRange * lightRange) dirty[index(cx, cy, cz)] = 1;
				}
			}
		}
	}

	// the most important lights for one cell, the best one first
	private void fill(int cx, int cy, int cz, uint* to, const(uint)[] candidates) {
		uint[cellLights] best;
		float[cellLights] value;
		uint n = 0;
		foreach (slot; candidates) {
			const(Light)* l = &lights[slot];
			float d = distanceTo(*l, cx, cy, cz);
			if (d >= lightRange * lightRange) continue;
			float v = l.power / (d < 16 ? 16 : d);
			if (n == cellLights && v <= value[n - 1]) continue;
			uint at = n < cellLights ? n++ : cellLights - 1;
			while (at > 0 && value[at - 1] < v) {
				value[at] = value[at - 1];
				best[at] = best[at - 1];
				at--;
			}
			value[at] = v;
			best[at] = slot;
		}
		to[0] = n;
		foreach (i; 0 .. (n + 1) / 2) to[1 + i] = best[i * 2] | (i * 2 + 1 < n ? best[i * 2 + 1] << 16 : 0);
	}
}

private import core.stdc.math : floorf, ceilf;
