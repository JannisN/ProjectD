module mc.world;

// Blocks, chunks, terrain generation and the world container. Used by server and client.

import functions;
import utils;
import core.stdc.math : floorf, sqrtf, fabsf;
import core.stdc.string : memset;

enum int chunkSize = 16; // x and z
enum int chunkHeight = 64; // y
enum int chunkVolume = chunkSize * chunkHeight * chunkSize;
enum int seaLevel = 22;

enum Block : ubyte {
	air,
	grass,
	dirt,
	stone,
	wood,
	leaves,
	sand,
	planks,
	lamp, // emits light
	// redstone: see redstone.d. The state is part of the block id.
	redstoneBlock, // constant power source
	leverOff,
	leverOn, // power source
	wireOff,
	wireOn, // carries power (strength 15 decreasing by 1 per block)
	redstoneLampOff,
	redstoneLampOn, // lit when powered
	inverterOn, // powered output (to all sides except below) while the block below is not powered
	inverterOff,
	count // keep last
}

bool isSolid(ubyte block) {
	return block != Block.air;
}

// albedo of the blocks, for emissive blocks the color of the emission
static immutable float[3][Block.count] blockColors = [
	[0.0f, 0.0f, 0.0f], // air
	[0.30f, 0.65f, 0.20f], // grass
	[0.45f, 0.30f, 0.17f], // dirt
	[0.50f, 0.50f, 0.52f], // stone
	[0.40f, 0.27f, 0.12f], // wood
	[0.15f, 0.45f, 0.12f], // leaves
	[0.85f, 0.80f, 0.55f], // sand
	[0.75f, 0.58f, 0.33f], // planks
	[1.00f, 0.82f, 0.50f], // lamp
	[0.65f, 0.05f, 0.05f], // redstone block
	[0.35f, 0.30f, 0.25f], // lever off
	[0.25f, 0.80f, 0.20f], // lever on
	[0.28f, 0.06f, 0.06f], // wire off
	[0.55f, 0.03f, 0.02f], // wire on
	[0.40f, 0.33f, 0.22f], // redstone lamp off
	[1.00f, 0.78f, 0.45f], // redstone lamp on
	[0.55f, 0.04f, 0.02f], // inverter on
	[0.30f, 0.12f, 0.12f], // inverter off
];

static immutable bool[Block.count] blockEmissive = [
	false, false, false, false, false, false, false, false,
	true, // lamp
	false, // redstone block
	false, true, // lever
	false, true, // wire
	false, true, // redstone lamp
	true, false, // inverter
];

static immutable string[Block.count] blockNames = ["air", "grass", "dirt", "stone", "wood", "leaves", "sand", "planks", "lamp",
	"redstone block", "lever", "lever (on)", "redstone wire", "redstone wire (on)", "redstone lamp", "redstone lamp (on)", "inverter (on)", "inverter"];

// the blocks the player can choose from (always the "off" variant of redstone parts)
static immutable ubyte[13] hotbarBlocks = [Block.grass, Block.dirt, Block.stone, Block.wood, Block.leaves, Block.sand, Block.planks, Block.lamp,
	Block.redstoneBlock, Block.leverOff, Block.wireOff, Block.redstoneLampOff, Block.inverterOff];

int floorDiv(int a, int b) {
	int q = a / b;
	if ((a % b != 0) && ((a < 0) != (b < 0))) {
		q--;
	}
	return q;
}

int floorMod(int a, int b) {
	return a - floorDiv(a, b) * b;
}

int blockIndex(int x, int y, int z) {
	return (y * chunkSize + z) * chunkSize + x;
}

struct Chunk {
	int cx, cz;
	// the mesh has to be rebuilt (only used by the client)
	bool meshDirty = true;
	// renderer data (client only), owned by the renderer
	void* mesh;
	ubyte[chunkVolume] blocks;

	ubyte get(int x, int y, int z) {
		return blocks[blockIndex(x, y, z)];
	}
	void set(int x, int y, int z, ubyte block) {
		blocks[blockIndex(x, y, z)] = block;
	}
}

// ---- terrain ----

uint hash2(int x, int z, uint seed) {
	uint h = cast(uint) x * 374761393u + cast(uint) z * 668265263u + seed * 2246822519u;
	h = (h ^ (h >> 13)) * 1274126177u;
	h = h ^ (h >> 16);
	h *= 2654435761u;
	return h ^ (h >> 15);
}

private float hashFloat(int x, int z, uint seed) {
	return (hash2(x, z, seed) & 0xffffff) / cast(float) 0x1000000;
}

float valueNoise(float x, float z, uint seed) {
	int x0 = cast(int) floorf(x);
	int z0 = cast(int) floorf(z);
	float fx = x - x0;
	float fz = z - z0;
	fx = fx * fx * (3 - 2 * fx);
	fz = fz * fz * (3 - 2 * fz);
	float a = hashFloat(x0, z0, seed);
	float b = hashFloat(x0 + 1, z0, seed);
	float c = hashFloat(x0, z0 + 1, seed);
	float d = hashFloat(x0 + 1, z0 + 1, seed);
	float top = a + (b - a) * fx;
	float bottom = c + (d - c) * fx;
	return top + (bottom - top) * fz;
}

int terrainHeight(int wx, int wz, uint seed) {
	float amplitude = 1.0f;
	float frequency = 1.0f / 48.0f;
	float sum = 0;
	float norm = 0;
	foreach (octave; 0 .. 4) {
		sum += amplitude * valueNoise(wx * frequency, wz * frequency, seed + octave * 101);
		norm += amplitude;
		amplitude *= 0.5f;
		frequency *= 2.0f;
	}
	float n = sum / norm; // 0..1
	int h = cast(int) (12 + n * 34);
	if (h < 2) h = 2;
	if (h > chunkHeight - 12) h = chunkHeight - 12;
	return h;
}

void generateChunk(ref Chunk chunk, uint seed) {
	memset(chunk.blocks.ptr, 0, chunkVolume);
	foreach (z; 0 .. chunkSize) {
		foreach (x; 0 .. chunkSize) {
			int wx = chunk.cx * chunkSize + x;
			int wz = chunk.cz * chunkSize + z;
			int h = terrainHeight(wx, wz, seed);
			foreach (y; 0 .. h + 1) {
				ubyte b;
				if (y == 0) b = Block.stone;
				else if (y < h - 3) b = Block.stone;
				else if (y < h) b = h <= seaLevel + 1 ? Block.sand : Block.dirt;
				else b = h <= seaLevel + 1 ? Block.sand : Block.grass;
				chunk.set(x, y, z, b);
			}
			// trees only inside of the chunk, so no neighbour chunk has to be changed
			if (x >= 2 && x < chunkSize - 2 && z >= 2 && z < chunkSize - 2 && h > seaLevel + 1 && hash2(wx, wz, seed + 7) % 70 == 0) {
				int trunk = 4 + hash2(wx, wz, seed + 9) % 2;
				foreach (t; 1 .. trunk + 1) {
					chunk.set(x, h + t, z, Block.wood);
				}
				int top = h + trunk;
				foreach (dy; -2 .. 3) {
					foreach (dz; -2 .. 3) {
						foreach (dx; -2 .. 3) {
							if (dx * dx + dy * dy + dz * dz > 5) continue;
							int yy = top + dy;
							if (yy >= chunkHeight) continue;
							if (chunk.get(x + dx, yy, z + dz) == Block.air) {
								chunk.set(x + dx, yy, z + dz, Block.leaves);
							}
						}
					}
				}
			}
		}
	}
}

// ---- world ----

ulong chunkKey(int cx, int cz) {
	return (cast(ulong) cast(uint) cx << 32) | cast(uint) cz;
}

// all chunks that are loaded, open addressing hash table
struct World {
	Vector!(Chunk*) table; // null = free
	size_t count;

	@disable this(ref return scope World rhs);
	~this() {
		foreach (c; table) {
			if (c !is null) {
				free(c);
			}
		}
	}

	private size_t slotOf(int cx, int cz, size_t capacity) {
		return hash2(cx, cz, 12345) & (capacity - 1);
	}
	Chunk* find(int cx, int cz) {
		if (table.length == 0) return null;
		size_t slot = slotOf(cx, cz, table.length);
		while (table[slot] !is null) {
			if (table[slot].cx == cx && table[slot].cz == cz) {
				return table[slot];
			}
			slot = (slot + 1) & (table.length - 1);
		}
		return null;
	}
	private void insert(Chunk* chunk) {
		size_t slot = slotOf(chunk.cx, chunk.cz, table.length);
		while (table[slot] !is null) {
			slot = (slot + 1) & (table.length - 1);
		}
		table[slot] = chunk;
	}
	// returns the chunk, a new empty one (air) is created if it does not exist
	Chunk* getOrCreate(int cx, int cz) {
		Chunk* existing = find(cx, cz);
		if (existing !is null) return existing;
		if ((count + 1) * 2 > table.length) {
			Vector!(Chunk*) old = Vector!(Chunk*)(table.length);
			foreach (i, c; table) old[i] = c;
			size_t newCapacity = table.length == 0 ? 256 : table.length * 2;
			table.renew(newCapacity);
			foreach (c; old) {
				if (c !is null) insert(c);
			}
		}
		Chunk* chunk = cast(Chunk*) malloc(Chunk.sizeof);
		memset(chunk, 0, Chunk.sizeof);
		chunk.cx = cx;
		chunk.cz = cz;
		chunk.meshDirty = true;
		insert(chunk);
		count++;
		return chunk;
	}
	ubyte getBlock(int x, int y, int z) {
		if (y < 0 || y >= chunkHeight) return Block.air;
		Chunk* c = find(floorDiv(x, chunkSize), floorDiv(z, chunkSize));
		if (c is null) return Block.air;
		return c.get(floorMod(x, chunkSize), y, floorMod(z, chunkSize));
	}
	// false if the chunk is not loaded or y is out of range
	bool setBlock(int x, int y, int z, ubyte block) {
		if (y < 0 || y >= chunkHeight) return false;
		int cx = floorDiv(x, chunkSize);
		int cz = floorDiv(z, chunkSize);
		Chunk* c = find(cx, cz);
		if (c is null) return false;
		int lx = floorMod(x, chunkSize);
		int lz = floorMod(z, chunkSize);
		c.set(lx, y, lz, block);
		markDirty(cx, cz);
		// the faces of the neighbours at the border change too
		if (lx == 0) markDirty(cx - 1, cz);
		if (lx == chunkSize - 1) markDirty(cx + 1, cz);
		if (lz == 0) markDirty(cx, cz - 1);
		if (lz == chunkSize - 1) markDirty(cx, cz + 1);
		return true;
	}
	void markDirty(int cx, int cz) {
		Chunk* c = find(cx, cz);
		if (c !is null) c.meshDirty = true;
	}
}

// ---- raycast / collision ----

struct RayHit {
	bool hit;
	int x, y, z; // block that was hit
	int px, py, pz; // block in front of it (where a block would be placed)
	float distance;
}

// voxel traversal (Amanatides & Woo)
RayHit raycast(ref World world, float ox, float oy, float oz, float dx, float dy, float dz, float maxDistance) {
	RayHit result;
	int x = cast(int) floorf(ox);
	int y = cast(int) floorf(oy);
	int z = cast(int) floorf(oz);
	int stepX = dx > 0 ? 1 : -1;
	int stepY = dy > 0 ? 1 : -1;
	int stepZ = dz > 0 ? 1 : -1;
	enum float big = 1e30f;
	float tDeltaX = fabsf(dx) < 1e-8f ? big : fabsf(1.0f / dx);
	float tDeltaY = fabsf(dy) < 1e-8f ? big : fabsf(1.0f / dy);
	float tDeltaZ = fabsf(dz) < 1e-8f ? big : fabsf(1.0f / dz);
	float tMaxX = fabsf(dx) < 1e-8f ? big : ((dx > 0 ? (x + 1 - ox) : (ox - x)) * tDeltaX);
	float tMaxY = fabsf(dy) < 1e-8f ? big : ((dy > 0 ? (y + 1 - oy) : (oy - y)) * tDeltaY);
	float tMaxZ = fabsf(dz) < 1e-8f ? big : ((dz > 0 ? (z + 1 - oz) : (oz - z)) * tDeltaZ);
	int px = x, py = y, pz = z;
	float t = 0;
	while (t <= maxDistance) {
		if (isSolid(world.getBlock(x, y, z))) {
			result.hit = true;
			result.x = x; result.y = y; result.z = z;
			result.px = px; result.py = py; result.pz = pz;
			result.distance = t;
			return result;
		}
		px = x; py = y; pz = z;
		if (tMaxX < tMaxY && tMaxX < tMaxZ) {
			x += stepX; t = tMaxX; tMaxX += tDeltaX;
		} else if (tMaxY < tMaxZ) {
			y += stepY; t = tMaxY; tMaxY += tDeltaY;
		} else {
			z += stepZ; t = tMaxZ; tMaxZ += tDeltaZ;
		}
	}
	return result;
}

enum float playerRadius = 0.3f;
enum float playerHeight = 1.8f;
enum float playerEye = 1.62f;

// does the player (feet position) intersect a solid block
bool playerCollides(ref World world, float x, float y, float z) {
	int x0 = cast(int) floorf(x - playerRadius);
	int x1 = cast(int) floorf(x + playerRadius);
	int y0 = cast(int) floorf(y);
	int y1 = cast(int) floorf(y + playerHeight);
	int z0 = cast(int) floorf(z - playerRadius);
	int z1 = cast(int) floorf(z + playerRadius);
	foreach (by; y0 .. y1 + 1) {
		foreach (bz; z0 .. z1 + 1) {
			foreach (bx; x0 .. x1 + 1) {
				if (isSolid(world.getBlock(bx, by, bz))) return true;
			}
		}
	}
	return false;
}

// moves axis by axis, returns true in onGround if the player stands on something
void moveWithCollision(ref World world, ref float x, ref float y, ref float z, float dx, float dy, float dz, ref bool onGround) {
	if (!playerCollides(world, x + dx, y, z)) x += dx;
	if (!playerCollides(world, x, y, z + dz)) z += dz;
	onGround = false;
	if (!playerCollides(world, x, y + dy, z)) {
		y += dy;
	} else if (dy < 0) {
		onGround = true;
	}
}
