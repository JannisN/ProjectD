module mc.terrain;

// World generation: continents and oceans, hills and mountains, biomes, caves, water, trees and structures
// (structures.d). Every value only depends on the seed and the world coordinates.

import mc.world;
import mc.structures : placeStructures, nearStructure;
import core.stdc.math : floorf, fabsf;
import core.stdc.string : memset;

enum Biome {
	ocean,
	beach,
	plains,
	forest,
	desert,
	snow,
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

// narrow tunnels where two 3d noise fields are both close to their middle
private bool isCave(int x, int y, int z, uint seed) {
	float a = valueNoise3(x / 22.0f, y / 13.0f, z / 22.0f, seed + 6000);
	if (fabsf(a - 0.5f) > 0.055f) return false;
	float b = valueNoise3(x / 22.0f, y / 13.0f, z / 22.0f, seed + 7000);
	return fabsf(b - 0.5f) <= 0.055f;
}

void generateChunk(ref Chunk chunk, uint seed) {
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
	// leaves reach two blocks far
	foreach (z; -2 .. chunkSize + 2) {
		foreach (x; -2 .. chunkSize + 2) {
			placeTree(chunk, ox + x, oz + z, seed);
		}
	}
	placeStructures(chunk, seed);
}
