module mc.world;

// Blocks, chunks and the world container. Used by server and client.

import functions;
import utils;
import mc.models : hasModel, hasCollision, selectionBounds;
import core.stdc.math : floorf, fabsf;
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
	// (new blocks go at the end, the ids are stored in world files)
	water, // not solid, see through
	snow,
	cobblestone,
	// pistons: retracted, extended and the head, by the direction they push to
	pistonDown, pistonUp, pistonNorth, pistonSouth, pistonWest, pistonEast,
	pistonOnDown, pistonOnUp, pistonOnNorth, pistonOnSouth, pistonOnWest, pistonOnEast,
	pistonHeadDown, pistonHeadUp, pistonHeadNorth, pistonHeadSouth, pistonHeadWest, pistonHeadEast,
	// doors: two blocks high. The name says on which side of the block the closed door is
	doorNorth, doorNorthUpper, doorNorthOpen, doorNorthOpenUpper,
	doorEast, doorEastUpper, doorEastOpen, doorEastOpenUpper,
	doorSouth, doorSouthUpper, doorSouthOpen, doorSouthOpenUpper,
	doorWest, doorWestUpper, doorWestOpen, doorWestOpenUpper,
	tnt, tntPrimed, tntFlash, // a lit fuse alternates between the last two
	// sticky pistons pull the block in front of them back, same order as the pistons above
	stickyPistonDown, stickyPistonUp, stickyPistonNorth, stickyPistonSouth, stickyPistonWest, stickyPistonEast,
	stickyPistonOnDown, stickyPistonOnUp, stickyPistonOnNorth, stickyPistonOnSouth, stickyPistonOnWest, stickyPistonOnEast,
	stickyPistonHeadDown, stickyPistonHeadUp, stickyPistonHeadNorth, stickyPistonHeadSouth, stickyPistonHeadWest, stickyPistonHeadEast,
	torch,
	// rails: straight, uphill towards a direction, and curves that connect two directions
	railNorthSouth, railEastWest, railUpEast, railUpWest, railUpNorth, railUpSouth, railSouthEast, railSouthWest, railNorthWest, railNorthEast,
	// powered rails have no curves
	poweredRailNorthSouth, poweredRailEastWest, poweredRailUpEast, poweredRailUpWest, poweredRailUpNorth, poweredRailUpSouth,
	poweredRailOnNorthSouth, poweredRailOnEastWest, poweredRailOnUpEast, poweredRailOnUpWest, poweredRailOnUpNorth, poweredRailOnUpSouth,
	coalOre, ironOre, redstoneOre,
	craftingTable, furnace, // recipes that need them work close to them, see items.d
	count // keep last, below 200 (items.d continues there)
}

// it can be aimed at and broken
bool isSolid(ubyte block) {
	return block != Block.air && block != Block.water;
}

// fills its whole voxel: hides the faces of its neighbours
bool isOpaqueCube(ubyte block) {
	return block != Block.air && block != Block.water && !hasModel(block);
}

// stops light completely (leaves let a little through)
bool blocksLight(ubyte block) {
	if (block == Block.leaves) return false;
	return isOpaqueCube(block) || isPiston(block) || isTnt(block) || block == Block.redstoneBlock || block == Block.redstoneLampOff || block == Block.redstoneLampOn;
}

// light level that a block sends out, 0..15
ubyte lightEmission(ubyte block) {
	switch (block) {
		case Block.lamp, Block.redstoneLampOn: return 15;
		case Block.inverterOn: return 7;
		case Block.torch: return 14;
		case Block.furnace: return 7;
		default: return 0;
	}
}

// directions of pistons: down, up, north, south, west, east
static immutable int[3][6] directions = [[0, -1, 0], [0, 1, 0], [0, 0, -1], [0, 0, 1], [-1, 0, 0], [1, 0, 0]];

enum PistonPart { base, extended, head }

bool isStickyPiston(ubyte b) { return b >= Block.stickyPistonDown && b <= Block.stickyPistonHeadEast; }
// a piston block of any kind
bool isPistonBlock(ubyte b) { return (b >= Block.pistonDown && b <= Block.pistonHeadEast) || isStickyPiston(b); }
ubyte pistonBlock(PistonPart part, int facing, bool sticky) {
	return cast(ubyte) ((sticky ? Block.stickyPistonDown : Block.pistonDown) + part * 6 + facing);
}
// of any piston block
int pistonFacing(ubyte b) { return (b - (isStickyPiston(b) ? Block.stickyPistonDown : Block.pistonDown)) % 6; }
private PistonPart pistonPart(ubyte b) {
	return cast(PistonPart) ((b - (isStickyPiston(b) ? Block.stickyPistonDown : Block.pistonDown)) / 6);
}
bool isPiston(ubyte b) { return isPistonBlock(b) && pistonPart(b) == PistonPart.base; }
bool isPistonOn(ubyte b) { return isPistonBlock(b) && pistonPart(b) == PistonPart.extended; }
bool isPistonHead(ubyte b) { return isPistonBlock(b) && pistonPart(b) == PistonPart.head; }

bool isDoor(ubyte b) { return b >= Block.doorNorth && b <= Block.doorWestOpenUpper; }
// 0 north, 1 east, 2 south, 3 west: the side of the closed door
int doorFacing(ubyte b) { return (b - Block.doorNorth) / 4; }
bool doorOpen(ubyte b) { return ((b - Block.doorNorth) & 2) != 0; }
bool doorUpper(ubyte b) { return ((b - Block.doorNorth) & 1) != 0; }
ubyte makeDoor(int facing, bool open, bool upper) {
	return cast(ubyte) (Block.doorNorth + facing * 4 + (open ? 2 : 0) + (upper ? 1 : 0));
}

bool isTnt(ubyte b) { return b >= Block.tnt && b <= Block.tntFlash; }

bool isRail(ubyte b) { return b >= Block.railNorthSouth && b <= Block.poweredRailOnUpSouth; }
bool isPoweredRail(ubyte b) { return b >= Block.poweredRailNorthSouth && b <= Block.poweredRailOnUpSouth; }
bool railIsOn(ubyte b) { return b >= Block.poweredRailOnNorthSouth && b <= Block.poweredRailOnUpSouth; }

// needs a block with collision below it
bool needsGround(ubyte b) { return b == Block.torch || isRail(b); }

// drops down if there is nothing below it
bool isFalling(ubyte b) { return b == Block.sand; }

// the block after turning it by quarter turns (north to east), for rotated structures
ubyte rotateBlock(ubyte b, int turns) {
	if (turns == 0) return b;
	if (isDoor(b)) return makeDoor((doorFacing(b) + turns) & 3, doorOpen(b), doorUpper(b));
	if (isPistonBlock(b)) {
		static immutable int[4] clockwise = [2, 5, 3, 4]; // north, east, south, west
		int facing = pistonFacing(b);
		foreach (i; 0 .. 4) {
			if (clockwise[i] == facing) return cast(ubyte) (b - facing + clockwise[(i + turns) & 3]);
		}
	}
	if (isRail(b)) {
		// what the shapes become after a quarter turn
		static immutable int[10] turned = [1, 0, 5, 4, 2, 3, 7, 8, 9, 6];
		int first = railIsOn(b) ? Block.poweredRailOnNorthSouth : isPoweredRail(b) ? Block.poweredRailNorthSouth : Block.railNorthSouth;
		int shape = b - first;
		foreach (i; 0 .. turns & 3) shape = turned[shape];
		return cast(ubyte) (first + shape);
	}
	return b;
}

// albedo of the blocks, for emissive blocks the color of the emission
private float[3][Block.count] makeColors() {
	float[3][Block.count] c;
	foreach (ref e; c) e = [0.6f, 0.45f, 0.25f]; // wooden things: pistons and doors
	c[Block.air] = [0.0f, 0.0f, 0.0f];
	c[Block.grass] = [0.30f, 0.65f, 0.20f];
	c[Block.dirt] = [0.45f, 0.30f, 0.17f];
	c[Block.stone] = [0.50f, 0.50f, 0.52f];
	c[Block.wood] = [0.40f, 0.27f, 0.12f];
	c[Block.leaves] = [0.15f, 0.45f, 0.12f];
	c[Block.sand] = [0.85f, 0.80f, 0.55f];
	c[Block.planks] = [0.75f, 0.58f, 0.33f];
	c[Block.lamp] = [1.00f, 0.82f, 0.50f];
	c[Block.redstoneBlock] = [0.65f, 0.05f, 0.05f];
	c[Block.leverOff] = [0.35f, 0.30f, 0.25f];
	c[Block.leverOn] = [0.25f, 0.80f, 0.20f];
	c[Block.wireOff] = [0.28f, 0.06f, 0.06f];
	c[Block.wireOn] = [0.55f, 0.03f, 0.02f];
	c[Block.redstoneLampOff] = [0.40f, 0.33f, 0.22f];
	c[Block.redstoneLampOn] = [1.00f, 0.78f, 0.45f];
	c[Block.inverterOn] = [0.55f, 0.04f, 0.02f];
	c[Block.inverterOff] = [0.30f, 0.12f, 0.12f];
	c[Block.water] = [0.15f, 0.35f, 0.70f];
	c[Block.snow] = [0.92f, 0.94f, 0.97f];
	c[Block.cobblestone] = [0.42f, 0.42f, 0.42f];
	c[Block.tnt] = [0.75f, 0.10f, 0.07f];
	c[Block.tntPrimed] = [0.75f, 0.10f, 0.07f];
	c[Block.tntFlash] = [0.95f, 0.95f, 0.95f];
	c[Block.torch] = [1.00f, 0.70f, 0.25f];
	foreach (b; Block.railNorthSouth .. Block.poweredRailOnUpSouth + 1) c[b] = [0.45f, 0.42f, 0.40f];
	c[Block.coalOre] = c[Block.ironOre] = c[Block.redstoneOre] = [0.50f, 0.50f, 0.52f];
	c[Block.craftingTable] = [0.62f, 0.44f, 0.24f];
	c[Block.furnace] = [0.40f, 0.40f, 0.41f];
	return c;
}
static immutable float[3][Block.count] blockColors = makeColors();

private bool[Block.count] makeEmissive() {
	bool[Block.count] e;
	e[Block.lamp] = e[Block.leverOn] = e[Block.wireOn] = e[Block.redstoneLampOn] = e[Block.inverterOn] = e[Block.tntFlash] = true;
	return e;
}
static immutable bool[Block.count] blockEmissive = makeEmissive();

private string[Block.count] makeNames() {
	string[Block.count] n;
	static immutable string[21] simple = ["air", "grass", "dirt", "stone", "wood", "leaves", "sand", "planks", "lamp",
		"redstone block", "lever", "lever (on)", "redstone wire", "redstone wire (on)", "redstone lamp", "redstone lamp (on)", "inverter (on)", "inverter",
		"water", "snow", "cobblestone"];
	foreach (i; 0 .. 21) n[i] = simple[i];
	foreach (b; 21 .. cast(int) Block.count) {
		ubyte u = cast(ubyte) b;
		n[b] = isPiston(u) ? (isStickyPiston(u) ? "sticky piston" : "piston") : isPistonOn(u) ? "piston (extended)" : isPistonHead(u) ? "piston head"
			: isDoor(u) ? (doorOpen(u) ? "door (open)" : "door") : u == Block.tnt ? "tnt" : u == Block.torch ? "torch"
			: isTnt(u) ? "tnt (lit)" : isRail(u) ? (isPoweredRail(u) ? (railIsOn(u) ? "powered rail (on)" : "powered rail") : "rail")
			: u == Block.coalOre ? "coal ore" : u == Block.ironOre ? "iron ore" : u == Block.redstoneOre ? "redstone ore"
			: u == Block.craftingTable ? "crafting table" : "furnace";
	}
	return n;
}
static immutable string[Block.count] blockNames = makeNames();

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
	void* waterMesh;
	ubyte[chunkVolume] blocks;
	// sky light << 4 | block light (client only, see light.d)
	ubyte[chunkVolume] light;

	ubyte get(int x, int y, int z) {
		return blocks[blockIndex(x, y, z)];
	}
	void set(int x, int y, int z, ubyte block) {
		blocks[blockIndex(x, y, z)] = block;
	}
}

// ---- random numbers (the terrain generation is in terrain.d) ----

uint hash2(int x, int z, uint seed) {
	uint h = cast(uint) x * 374761393u + cast(uint) z * 668265263u + seed * 2246822519u;
	h = (h ^ (h >> 13)) * 1274126177u;
	h = h ^ (h >> 16);
	h *= 2654435761u;
	return h ^ (h >> 15);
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
		ubyte old = c.get(lx, y, lz);
		c.set(lx, y, lz, block);
		markDirty(cx, cz);
		// light reaches up to 15 blocks far
		if (blocksLight(old) != blocksLight(block) || lightEmission(old) != lightEmission(block)
				|| (old == Block.water) != (block == Block.water)) {
			markNeighbours(cx, cz);
			return true;
		}
		// the faces of the neighbours at the border change too
		if (lx == 0) markDirty(cx - 1, cz);
		if (lx == chunkSize - 1) markDirty(cx + 1, cz);
		if (lz == 0) markDirty(cx, cz - 1);
		if (lz == chunkSize - 1) markDirty(cx, cz + 1);
		return true;
	}
	void markNeighbours(int cx, int cz) {
		foreach (dz; -1 .. 2) {
			foreach (dx; -1 .. 2) markDirty(cx + dx, cz + dz);
		}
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

// intersection of a ray with a box, t is where it enters and axis the side it enters through (-1: starts inside)
private bool rayBox(ref const float[3] o, ref const float[3] d, ref const float[3] lo, ref const float[3] hi, ref float t, ref int axis) {
	float near = 0, far = 1e30f;
	axis = -1;
	foreach (i; 0 .. 3) {
		if (fabsf(d[i]) < 1e-8f) {
			if (o[i] < lo[i] || o[i] > hi[i]) return false;
			continue;
		}
		float a = (lo[i] - o[i]) / d[i], b = (hi[i] - o[i]) / d[i];
		if (a > b) {
			float swap = a;
			a = b;
			b = swap;
		}
		if (a > near) {
			near = a;
			axis = i;
		}
		if (b < far) far = b;
	}
	t = near;
	return near <= far;
}

// voxel traversal (Amanatides & Woo), blocks with a custom model are hit where their selection box is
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
		ubyte block = world.getBlock(x, y, z);
		if (hasModel(block)) {
			float[3] o, d, lo, hi;
			o = [ox - x, oy - y, oz - z];
			d = [dx, dy, dz];
			selectionBounds(block, lo, hi);
			float entry;
			int axis;
			if (rayBox(o, d, lo, hi, entry, axis) && entry <= maxDistance) {
				result.hit = true;
				result.x = x; result.y = y; result.z = z;
				// a new block goes on the side of the model that was hit
				result.px = x - (axis == 0 ? stepX : 0);
				result.py = y - (axis == 1 ? stepY : 0);
				result.pz = z - (axis == 2 ? stepZ : 0);
				result.distance = entry;
				return result;
			}
		} else if (isSolid(block)) {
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

// does a box that stands at (x, y, z), by default the player, intersect a block with collision
bool playerCollides(ref World world, float x, float y, float z, float radius = playerRadius, float height = playerHeight) {
	int x0 = cast(int) floorf(x - radius);
	int x1 = cast(int) floorf(x + radius);
	int y0 = cast(int) floorf(y);
	int y1 = cast(int) floorf(y + height);
	int z0 = cast(int) floorf(z - radius);
	int z1 = cast(int) floorf(z + radius);
	foreach (by; y0 .. y1 + 1) {
		foreach (bz; z0 .. z1 + 1) {
			foreach (bx; x0 .. x1 + 1) {
				ubyte block = world.getBlock(bx, by, bz);
				if (!hasCollision(block)) continue;
				if (!isDoor(block)) return true;
				// doors are thin
				float[3] lo, hi;
				selectionBounds(block, lo, hi);
				if (x + radius > bx + lo[0] && x - radius < bx + hi[0] && y + height > by + lo[1] && y < by + hi[1]
						&& z + radius > bz + lo[2] && z - radius < bz + hi[2]) return true;
			}
		}
	}
	return false;
}

// moves axis by axis, returns true in onGround if the player stands on something
void moveWithCollision(ref World world, ref float x, ref float y, ref float z, float dx, float dy, float dz, ref bool onGround,
		float radius = playerRadius, float height = playerHeight) {
	if (!playerCollides(world, x + dx, y, z, radius, height)) x += dx;
	if (!playerCollides(world, x, y, z + dz, radius, height)) z += dz;
	onGround = false;
	if (!playerCollides(world, x, y + dy, z, radius, height)) {
		y += dy;
	} else if (dy < 0) {
		onGround = true;
	}
}
