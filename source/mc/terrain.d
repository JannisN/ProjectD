module mc.terrain;

// World generation: continents and oceans, hills and mountains, biomes, caves, water, trees and structures
// (structures.d). Every value only depends on the seed and the world coordinates.
//
// World files only have the changes of the players, so the landscape of an old file must never change. What is new
// since the first version (more biomes, rivers, caverns, ravines, plants, more ores and structures) only exists when
// generatorVersion is 2. After another change of the landscape raise newestGenerator and keep the old way too.

import mc.world;
import mc.structures : placeStructures, nearStructure;
import core.stdc.math : floorf, fabsf;
import core.stdc.string : memset;

enum int newestGenerator = 2;
__gshared int generatorVersion = newestGenerator; // of the world that is open, server.d reads it from the file

enum Biome {
	ocean,
	beach,
	plains,
	forest,
	desert,
	snow,
	// since version 2
	taiga,
	birchForest,
	swamp,
	meadow,
}

private float hashFloat(int x, int z, uint seed) {
	return (hash2(x, z, seed) & 0xffffff) / cast(float) 0x1000000;
}

private float smooth(float t) {
	return t * t * (3 - 2 * t);
}

private float lerp(float a, float b, float t) {
	return a + (b - a) * t;
}

private float step(float a, float b, float x) {
	float t = (x - a) / (b - a);
	return smooth(t < 0 ? 0 : (t > 1 ? 1 : t));
}

float valueNoise(float x, float z, uint seed) {
	int x0 = cast(int) floorf(x);
	int z0 = cast(int) floorf(z);
	float fx = smooth(x - x0);
	float fz = smooth(z - z0);
	float a = lerp(hashFloat(x0, z0, seed), hashFloat(x0 + 1, z0, seed), fx);
	float b = lerp(hashFloat(x0, z0 + 1, seed), hashFloat(x0 + 1, z0 + 1, seed), fx);
	return lerp(a, b, fz);
}

private float valueNoise3(float x, float y, float z, uint seed) {
	int y0 = cast(int) floorf(y);
	float fy = smooth(y - y0);
	float a = valueNoise(x, z, seed + cast(uint) y0 * 7919u);
	float b = valueNoise(x, z, seed + cast(uint) (y0 + 1) * 7919u);
	return lerp(a, b, fy);
}

// several octaves of noise, 0..1
private float fractal(int x, int z, float scale, int octaves, uint seed) {
	float amplitude = 1.0f, frequency = 1.0f / scale;
	float sum = 0, norm = 0;
	foreach (octave; 0 .. octaves) {
		sum += amplitude * valueNoise(x * frequency, z * frequency, seed + octave * 101);
		norm += amplitude;
		amplitude *= 0.5f;
		frequency *= 2.0f;
	}
	return sum / norm;
}

// y of the highest block of the ground
int terrainHeight(int wx, int wz, uint seed) {
	float continent = fractal(wx, wz, 220, 3, seed + 1000);
	float hills = fractal(wx, wz, 48, 4, seed);
	// below about 0.37 there is ocean, the coast is flat
	float land = step(0.37f, 0.45f, continent);
	float height = lerp(seaLevel - 12 + continent * 14, seaLevel + 3 + (continent - 0.45f) * 14, land);
	height += (hills - 0.5f) * lerp(5, 13, land);
	// mountain ranges: sharp ridges where the mountain noise is high
	float mountains = step(0.52f, 0.72f, fractal(wx, wz, 170, 2, seed + 2000)) * land;
	float ridge = 1 - fabsf(2 * fractal(wx, wz, 60, 3, seed + 3000) - 1);
	height += mountains * ridge * ridge * 30;
	if (generatorVersion > 1 && height > seaLevel - 3 && land > 0) {
		// rivers: winding lines where a noise field is at its middle, not through mountains
		float distance = fabsf(2 * fractal(wx, wz, 210, 3, seed + 8000) - 1);
		if (distance < 0.13f) height = lerp(height, seaLevel - 3, (1 - step(0.025f, 0.13f, distance)) * (1 - mountains) * land);
	}
	int h = cast(int) height;
	if (h < 4) h = 4;
	if (h > chunkHeight - 10) h = chunkHeight - 10;
	return h;
}

Biome biomeAt(int wx, int wz, int height, uint seed) {
	if (height < seaLevel) return Biome.ocean;
	if (height <= seaLevel + 1) return Biome.beach;
	float temperature = fractal(wx, wz, 260, 2, seed + 4000);
	float moisture = fractal(wx, wz, 190, 2, seed + 5000);
	if (generatorVersion > 1) {
		if (height > 44) return Biome.snow;
		if (temperature < 0.39f) return moisture > 0.48f ? Biome.taiga : Biome.snow;
		if (temperature > 0.57f && moisture < 0.48f) return Biome.desert;
		if (moisture > 0.55f && height <= seaLevel + 6) return Biome.swamp;
		if (moisture > 0.51f) return fractal(wx, wz, 120, 2, seed + 8100) > 0.54f ? Biome.birchForest : Biome.forest;
		return moisture < 0.42f ? Biome.meadow : Biome.plains;
	}
	if (temperature < 0.36f || height > 44) return Biome.snow;
	if (temperature > 0.58f && moisture < 0.48f) return Biome.desert;
	if (moisture > 0.53f) return Biome.forest;
	return Biome.plains;
}

// trees: at most one trunk per column, they may reach into neighbour chunks
private void placeTree(ref Chunk chunk, int wx, int wz, uint seed) {
	uint h = hash2(wx, wz, seed + 7);
	// cheap test first, the densest biome has one tree in 45 columns
	if (h % 1000 >= 22) return;
	int ground = terrainHeight(wx, wz, seed);
	Biome biome = biomeAt(wx, wz, ground, seed);
	uint density = biome == Biome.forest ? 22 : (biome == Biome.plains ? 3 : (biome == Biome.snow ? 4 : 0));
	if (h % 1000 >= density || ground > 46 || nearStructure(wx, wz, 3, seed)) return;
	int x = wx - chunk.cx * chunkSize, z = wz - chunk.cz * chunkSize;
	int trunk = 4 + (h >> 12) % 3;
	int top = ground + trunk;
	if (top + 3 >= chunkHeight) return;
	void put(int px, int py, int pz, ubyte block) {
		if (px < 0 || px >= chunkSize || pz < 0 || pz >= chunkSize || py < 0 || py >= chunkHeight) return;
		ubyte old = chunk.get(px, py, pz);
		if (old == Block.air || (block == Block.wood && old == Block.leaves)) chunk.set(px, py, pz, block);
	}
	// no trees over cave openings
	if (x >= 0 && x < chunkSize && z >= 0 && z < chunkSize && chunk.get(x, ground, z) == Block.air) return;
	foreach (t; 1 .. trunk + 1) put(x, ground + t, z, Block.wood);
	foreach (dy; -2 .. 3) {
		foreach (dz; -2 .. 3) {
			foreach (dx; -2 .. 3) {
				if (dx * dx + dy * dy + dz * dz > 5) continue;
				put(x + dx, top + dy, z + dz, Block.leaves);
			}
		}
	}
}

private bool isCold(int wx, int wz, uint seed) {
	return fractal(wx, wz, 260, 2, seed + 4000) < 0.39f;
}

enum TreeKind { oak, bigOak, birch, spruce, swampOak }

// The blocks of one tree. put gets the position relative to the trunk (y is absolute). more: random number that
// decides about the details. False if it would be too high
bool shapeTree(TreeKind kind, uint more, int wx, int ground, int wz, uint seed, scope void delegate(int x, int y, int z, ubyte block) put) {
	ubyte log = kind == TreeKind.birch ? Block.birchWood : kind == TreeKind.spruce ? Block.spruceWood : Block.wood;
	ubyte leaves = kind == TreeKind.birch ? Block.birchLeaves : kind == TreeKind.spruce ? Block.spruceLeaves : Block.leaves;
	// an ellipsoid of leaves with a ragged surface
	void crown(int cx, int cy, int cz, float radius, float height) {
		int r = cast(int) radius + 1, up = cast(int) height + 1;
		foreach (dy; -up .. up + 1) {
			foreach (dz; -r .. r + 1) {
				foreach (dx; -r .. r + 1) {
					float d = (dx * dx + dz * dz) / (radius * radius) + dy * dy / (height * height);
					if (d + (hash2(wx + cx + dx, wz + cz + dz, seed + dy * 31) % 100) * 0.003f <= 1.15f) put(cx + dx, cy + dy, cz + dz, leaves);
				}
			}
		}
	}
	int trunk;
	switch (kind) {
		case TreeKind.oak: trunk = 4 + more % 3; break;
		case TreeKind.birch: trunk = 6 + more % 3; break;
		case TreeKind.bigOak: trunk = 8 + more % 3; break;
		case TreeKind.spruce: trunk = 7 + more % 5; break;
		default: trunk = 4 + more % 2; break; // swampOak
	}
	int top = ground + trunk;
	if (top + 4 >= chunkHeight) return false;
	foreach (t; 1 .. trunk + 1) put(0, ground + t, 0, log);
	switch (kind) {
		case TreeKind.oak: crown(0, top, 0, 2.2f, 2.2f); break;
		case TreeKind.birch: crown(0, top - 1, 0, 1.9f, 2.9f); break;
		case TreeKind.swampOak: crown(0, top, 0, 3.4f, 1.5f); break;
		case TreeKind.bigOak:
			// two branches with crowns of their own
			foreach (i; 0 .. 2) {
				int side = (more + i * 2) & 3, height = top - 3 + i;
				foreach (k; 1 .. 3) put(sideSteps[side][0] * k, height + k / 2, sideSteps[side][1] * k, log);
				crown(sideSteps[side][0] * 2, height + 2, sideSteps[side][1] * 2, 2.1f, 1.7f);
			}
			crown(0, top, 0, 3.1f, 2.4f);
			break;
		default:
			// spruce, a cone of rings that get wider and narrower again
			put(0, top + 1, 0, leaves);
			put(0, top + 2, 0, leaves);
			foreach (i; 0 .. trunk - 2) {
				int radius = i == 0 ? 1 : 1 + (i % 2) + (i > 4 ? 1 : 0);
				foreach (dz; -radius .. radius + 1) {
					foreach (dx; -radius .. radius + 1) {
						if (dx * dx + dz * dz <= radius * radius + (radius > 1 ? 1 : 0)) put(dx, top - i, dz, leaves);
					}
				}
			}
			break;
	}
	return true;
}

// The trees of version 2. Like above, but with several shapes that reach up to four blocks far
private void placeTree2(ref Chunk chunk, int wx, int wz, uint seed) {
	uint h = hash2(wx, wz, seed + 7);
	if (h % 1000 >= 24) return;
	int ground = terrainHeight(wx, wz, seed);
	if (ground <= seaLevel + 1) return;
	Biome biome = biomeAt(wx, wz, ground, seed);
	uint density;
	switch (biome) {
		case Biome.forest: density = 20; break;
		case Biome.birchForest: density = 19; break;
		case Biome.taiga: density = 24; break;
		case Biome.swamp: density = 10; break;
		case Biome.plains: density = 3; break;
		case Biome.meadow, Biome.snow: density = 2; break;
		default: break;
	}
	if (h % 1000 >= density || ground > 46 || nearStructure(wx, wz, 4, seed)) return;
	// no trees over cave openings and in ponds
	if (isCave(wx, ground, wz, seed) || isPond(wx, wz, ground, seed) || ravineDepth(wx, wz, seed) > 0) return;
	uint pick = (h >> 12) % 100;
	TreeKind kind = TreeKind.oak;
	if (biome == Biome.taiga || biome == Biome.snow) kind = TreeKind.spruce;
	else if (biome == Biome.swamp) kind = TreeKind.swampOak;
	else if (biome == Biome.birchForest) kind = pick < 85 ? TreeKind.birch : TreeKind.oak;
	else if (pick < 10) kind = TreeKind.birch;
	else if (pick < 22) kind = TreeKind.bigOak;

	int cx = wx - chunk.cx * chunkSize, cz = wz - chunk.cz * chunkSize;
	void put(int x, int y, int z, ubyte block) {
		int px = cx + x, pz = cz + z;
		if (px < 0 || px >= chunkSize || pz < 0 || pz >= chunkSize || y < 0 || y >= chunkHeight) return;
		ubyte old = chunk.get(px, y, pz);
		if (old == Block.air || (isLog(block) && isLeaves(old))) chunk.set(px, y, pz, block);
	}
	shapeTree(kind, h >> 20, wx, ground, wz, seed, &put);
}

// a shallow pool in the swamp: the ground around it is not lower
private bool isPond(int wx, int wz, int height, uint seed) {
	if (height > seaLevel + 6 || height <= seaLevel + 1 || valueNoise(wx / 7.0f, wz / 7.0f, seed + 8300) < 0.56f) return false;
	return biomeAt(wx, wz, height, seed) == Biome.swamp && terrainHeight(wx - 1, wz, seed) >= height && terrainHeight(wx + 1, wz, seed) >= height
		&& terrainHeight(wx, wz - 1, seed) >= height && terrainHeight(wx, wz + 1, seed) >= height;
}

// ravines are long narrow gaps down to the caves. 0: there is none, up to 1 in its middle
private float ravineDepth(int wx, int wz, uint seed) {
	if (valueNoise(wx / 120.0f, wz / 120.0f, seed + 8250) < 0.62f) return 0;
	float d = fabsf(fractal(wx, wz, 90, 2, seed + 8200) - 0.5f);
	return d < 0.017f ? 1 - d / 0.017f : 0;
}

// large halls deep in the ground
private bool isCavern(int x, int y, int z, uint seed) {
	if (y > 20) return false;
	return valueNoise3(x / 26.0f, y / 11.0f, z / 26.0f, seed + 8400) > 0.72f + (y > 13 ? (y - 13) * 0.03f : 0);
}

// a rock that lies around, at most two blocks away from its middle
private void placeBoulder(ref Chunk chunk, int wx, int wz, uint seed) {
	uint h = hash2(wx, wz, seed + 8500);
	if (h % 1000 >= 2) return;
	int ground = terrainHeight(wx, wz, seed);
	Biome biome = biomeAt(wx, wz, ground, seed);
	if (biome != Biome.taiga && !(biome == Biome.plains && h % 1000 == 0)) return;
	if (ground > 46 || nearStructure(wx, wz, 3, seed) || ravineDepth(wx, wz, seed) > 0) return;
	float radius = 1.2f + (h >> 12) % 3 * 0.45f;
	foreach (dy; -2 .. 3) {
		foreach (dz; -2 .. 3) {
			foreach (dx; -2 .. 3) {
				int x = wx + dx - chunk.cx * chunkSize, z = wz + dz - chunk.cz * chunkSize;
				if (x < 0 || x >= chunkSize || z < 0 || z >= chunkSize || dx * dx + dz * dz + dy * dy > radius * radius) continue;
				chunk.set(x, ground + 1 + dy, z, hash2(wx + dx, wz + dz, h + dy) % 5 < 3 ? Block.mossyCobblestone : Block.cobblestone);
			}
		}
	}
}

// grass, flowers, mushrooms, cacti, pumpkins: one column each, on ground that nothing else is standing on
private void placePlant(ref Chunk chunk, int x, int z, int height, Biome biome, uint seed) {
	if (height + 4 >= chunkHeight) return;
	ubyte ground = chunk.get(x, height, z);
	if (chunk.get(x, height + 1, z) != Block.air) return;
	int wx = chunk.cx * chunkSize + x, wz = chunk.cz * chunkSize + z;
	uint h = hash2(wx, wz, seed + 8600), pick = h % 1000;
	if (ground == Block.sand) {
		if (biome != Biome.desert) return;
		if (pick < 5) {
			foreach (i; 0 .. 1 + (h >> 12) % 3) chunk.set(x, height + 1 + i, z, Block.cactus);
		} else if (pick < 14) {
			chunk.set(x, height + 1, z, Block.deadBush);
		}
		return;
	}
	if (ground == Block.snow && pick < 3) chunk.set(x, height + 1, z, Block.deadBush);
	if (ground != Block.grass) return;
	// grass grows in patches
	float patch_ = valueNoise(wx / 9.0f, wz / 9.0f, seed + 8700);
	uint grass, flowers, mushrooms;
	switch (biome) {
		case Biome.meadow: grass = 170; flowers = 80; break;
		case Biome.plains: grass = 130; flowers = 12; break;
		case Biome.forest, Biome.birchForest: grass = 60; flowers = 10; mushrooms = 5; break;
		case Biome.swamp: grass = 110; mushrooms = 18; break;
		case Biome.taiga: grass = 35; mushrooms = 8; break;
		default: break;
	}
	ubyte plant;
	if ((biome == Biome.plains || biome == Biome.forest) && valueNoise(wx / 5.0f, wz / 5.0f, seed + 8800) > 0.955f) {
		if ((h >> 10) % 4 == 0) plant = Block.pumpkin;
	} else if (pick < flowers) {
		// one kind in each place, some others in between
		float which = valueNoise(wx / 14.0f, wz / 14.0f, seed + 8900) + ((h >> 10) % 100) * 0.003f;
		plant = which < 0.5f ? Block.poppy : which < 0.75f ? Block.dandelion : Block.cornflower;
	} else if (pick < flowers + mushrooms) {
		plant = (h >> 10) & 1 ? Block.redMushroom : Block.brownMushroom;
	} else if (pick >= 400 && pick < 400 + grass * 2 * patch_) {
		plant = Block.tallGrass;
	}
	if (plant != 0) chunk.set(x, height + 1, z, plant);
}

// narrow tunnels where two 3d noise fields are both close to their middle
private bool isCave(int x, int y, int z, uint seed) {
	float a = valueNoise3(x / 22.0f, y / 13.0f, z / 22.0f, seed + 6000);
	if (fabsf(a - 0.5f) > 0.055f) return false;
	float b = valueNoise3(x / 22.0f, y / 13.0f, z / 22.0f, seed + 7000);
	return fabsf(b - 0.5f) <= 0.055f;
}

// Veins of ore in the stone. The world is divided into cubes of 8 blocks, every kind of ore can have one vein in
// a cube, which does not leave it, so chunks do not depend on each other
private void placeOres(ref Chunk chunk, uint seed) {
	struct Ore {
		ubyte block;
		int top; // only below this height
		uint chance; // of 100 cubes
		int size;
	}
	// (the first three are the ones of version 1)
	static immutable Ore[8] ores = [Ore(Block.coalOre, 48, 55, 9), Ore(Block.ironOre, 36, 45, 6), Ore(Block.redstoneOre, 18, 45, 6),
		Ore(Block.goldOre, 22, 24, 5), Ore(Block.diamondOre, 14, 17, 4), Ore(Block.gravel, 48, 22, 24), Ore(Block.clay, 40, 8, 20), Ore(Block.glowstone, 22, 14, 7)];
	enum int cube = 8;
	foreach (kind, ref ore; ores[0 .. generatorVersion == 1 ? 3 : ores.length]) {
		foreach (cy; 0 .. chunkHeight / cube) {
			if (cy * cube >= ore.top) break;
			foreach (i; 0 .. 4) {
				int x0 = (i & 1) * cube, z0 = (i >> 1) * cube;
				uint h = hash2(chunk.cx * 2 + (i & 1), chunk.cz * 2 + (i >> 1), seed + 9000 + cast(uint) kind * 64 + cy);
				if (h % 100 >= ore.chance) continue;
				// a short random walk
				h = h / 100 * 2654435761u + 12345;
				int x = 1 + (h >> 8) % 6, y = 1 + (h >> 12) % 6, z = 1 + (h >> 16) % 6;
				foreach (step; 0 .. ore.size * 2) {
					int by = cy * cube + y;
					if (by > 0 && by < ore.top && chunk.get(x0 + x, by, z0 + z) == Block.stone) chunk.set(x0 + x, by, z0 + z, ore.block);
					h = h * 1664525u + 1013904223u;
					int* axis = (h >> 24) % 3 == 0 ? &x : (h >> 24) % 3 == 1 ? &y : &z;
					*axis += ((h >> 20) & 1) ? 1 : -1;
					if (*axis < 0) *axis = 0;
					if (*axis > cube - 1) *axis = cube - 1;
				}
			}
		}
	}
}

void generateChunk(ref Chunk chunk, uint seed) {
	if (generatorVersion > 1) {
		generateChunk2(chunk, seed);
		return;
	}
	memset(chunk.blocks.ptr, 0, chunkVolume);
	int ox = chunk.cx * chunkSize, oz = chunk.cz * chunkSize;
	// heights of the chunk and a margin around it
	enum int margin = 3, side = chunkSize + 2 * margin;
	int[side * side] heights = void;
	foreach (z; 0 .. side) {
		foreach (x; 0 .. side) {
			heights[z * side + x] = terrainHeight(ox + x - margin, oz + z - margin, seed);
		}
	}
	foreach (z; 0 .. chunkSize) {
		foreach (x; 0 .. chunkSize) {
			int wx = ox + x, wz = oz + z;
			int center = (z + margin) * side + x + margin;
			int h = heights[center];
			Biome biome = biomeAt(wx, wz, h, seed);
			ubyte top = Block.grass, under = Block.dirt;
			if (biome == Biome.ocean || biome == Biome.beach || biome == Biome.desert) {
				top = under = Block.sand;
			} else if (biome == Biome.snow) {
				top = Block.snow;
			}
			if (h > 40 && biome != Biome.snow) top = under = Block.stone; // bare rock
			// caves must not open the floor or the side of a water body
			bool nearWater = h < seaLevel + 2
				|| heights[center - margin] < seaLevel || heights[center + margin] < seaLevel
				|| heights[center - margin * side] < seaLevel || heights[center + margin * side] < seaLevel;
			foreach (y; 0 .. h + 1) {
				ubyte b = y == h ? top : (y >= h - 3 ? under : Block.stone);
				bool carve = y > 1 && !(nearWater && (y > h - 5 || y <= seaLevel));
				if (carve && isCave(wx, y, wz, seed)) b = Block.air;
				chunk.set(x, y, z, b);
			}
			foreach (y; h + 1 .. seaLevel + 1) chunk.set(x, y, z, Block.water);
		}
	}
	placeOres(chunk, seed);
	// leaves reach two blocks far
	foreach (z; -2 .. chunkSize + 2) {
		foreach (x; -2 .. chunkSize + 2) {
			placeTree(chunk, ox + x, oz + z, seed);
		}
	}
	placeStructures(chunk, seed);
}

private void generateChunk2(ref Chunk chunk, uint seed) {
	memset(chunk.blocks.ptr, 0, chunkVolume);
	int ox = chunk.cx * chunkSize, oz = chunk.cz * chunkSize;
	enum int margin = 3, side = chunkSize + 2 * margin;
	int[side * side] heights = void;
	foreach (z; 0 .. side) {
		foreach (x; 0 .. side) heights[z * side + x] = terrainHeight(ox + x - margin, oz + z - margin, seed);
	}
	Biome[chunkSize * chunkSize] biomes = void;
	foreach (z; 0 .. chunkSize) {
		foreach (x; 0 .. chunkSize) {
			int wx = ox + x, wz = oz + z;
			int center = (z + margin) * side + x + margin;
			int h = heights[center];
			Biome biome = biomes[z * chunkSize + x] = biomeAt(wx, wz, h, seed);
			bool cold = isCold(wx, wz, seed);
			ubyte top = Block.grass, under = Block.dirt, deep = Block.stone;
			float mix = valueNoise(wx / 11.0f, wz / 11.0f, seed + 8450);
			if (biome == Biome.ocean) {
				top = under = mix > 0.68f ? Block.clay : mix < 0.3f ? Block.gravel : Block.sand;
			} else if (biome == Biome.beach) {
				top = under = mix < 0.25f ? Block.gravel : Block.sand;
			} else if (biome == Biome.desert) {
				top = under = Block.sand;
				deep = Block.sandstone; // for some blocks below the sand
			} else if (biome == Biome.snow || (biome == Biome.taiga && mix > 0.5f)) {
				top = Block.snow;
			}
			if (h > 40 && biome != Biome.snow) top = under = Block.stone; // bare rock
			bool pond = biome == Biome.swamp && isPond(wx, wz, h, seed);
			// caves must not open the floor or the side of a water body
			bool nearWater = h < seaLevel + 2
				|| heights[center - margin] < seaLevel || heights[center + margin] < seaLevel
				|| heights[center - margin * side] < seaLevel || heights[center + margin * side] < seaLevel;
			float ravine = nearWater || biome == Biome.swamp ? 0 : ravineDepth(wx, wz, seed);
			if (ravine > 0 && nearStructure(wx, wz, 2, seed)) ravine = 0;
			foreach (y; 0 .. h + 1) {
				ubyte b = y == h ? top : (y >= h - 3 ? under : y >= h - 9 ? deep : Block.stone);
				bool carve = y > 1 && !((nearWater || pond) && (y > h - 5 || (nearWater && y <= seaLevel)));
				if (carve) {
					// the walls of a ravine lean towards each other at the bottom
					bool open = ravine > 0 && y >= 8 && ravine > 0.75f - 0.75f * (y - 8) / (h - 7);
					// what is deep below is filled with lava
					if (open || isCave(wx, y, wz, seed) || isCavern(wx, y, wz, seed)) b = y <= 3 ? Block.lava : Block.air;
				}
				chunk.set(x, y, z, b);
			}
			if (pond) {
				chunk.set(x, h, z, Block.water);
				if (hash2(wx, wz, seed + 8650) % 9 == 0 && h + 1 < chunkHeight) chunk.set(x, h + 1, z, Block.lilyPad);
			}
			foreach (y; h + 1 .. seaLevel + 1) chunk.set(x, y, z, y == seaLevel && cold ? Block.ice : Block.water);
		}
	}
	placeOres(chunk, seed);
	foreach (z; -2 .. chunkSize + 2) {
		foreach (x; -2 .. chunkSize + 2) placeBoulder(chunk, ox + x, oz + z, seed);
	}
	foreach (z; -5 .. chunkSize + 5) {
		foreach (x; -5 .. chunkSize + 5) placeTree2(chunk, ox + x, oz + z, seed);
	}
	foreach (z; 0 .. chunkSize) {
		foreach (x; 0 .. chunkSize) placePlant(chunk, x, z, heights[(z + margin) * side + x + margin], biomes[z * chunkSize + x], seed);
	}
	placeStructures(chunk, seed);
}
