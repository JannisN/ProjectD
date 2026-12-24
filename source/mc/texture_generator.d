module mc.texture_generator;

// Draws the textures of the blocks and creatures and saves them as images in textures/. This is only needed after
// changing something here (textures/build.sh runs it), the client contains the finished images.
// The formulas are explained in documentation/textures.md.
//
// There are three sets, every one has an image with colors and one with the normal map of the same size:
//    8 x   8 texels per block, only grain, the same for every material
//   16 x  16 texels, pixel art, a pattern per material
//  128 x 128 texels, detailed
// An image is a grid of tiles, one per layer. A tile covers several blocks, so that the same pattern does not
// return with every block, and continues at the opposite side without a seam: every random number is taken
// from a grid that starts again after the width of the tile.

import functions;
import utils;
import mc.mesh : Material;
import mc.textures;
import core.stdc.math : sinf, cosf, sqrtf, floorf, fabsf, expf, powf;
import core.stdc.stdio : FILE, fopen, fclose, fprintf;

private extern (C) int stbi_write_png(const(char)* file, int width, int height, int channels, const(void)* data, int stride);
private extern (C) extern __gshared int stbi_write_png_compression_level;

struct V2 {
	float x = 0, y = 0;
}
struct V3 {
	float x = 0, y = 0, z = 0;
}

private V3 mul(V3 a, float k) { return V3(a.x * k, a.y * k, a.z * k); }
private V3 mul(V3 a, V3 b) { return V3(a.x * b.x, a.y * b.y, a.z * b.z); }
private float mix(float a, float b, float t) { return a + (b - a) * t; }
private V3 mix(V3 a, V3 b, float t) { return V3(mix(a.x, b.x, t), mix(a.y, b.y, t), mix(a.z, b.z, t)); }
private float fract(float x) { return x - floorf(x); }
private float clamp01(float x) { return x < 0 ? 0 : x > 1 ? 1 : x; }
private float smoothstep(float a, float b, float x) {
	float t = clamp01((x - a) / (b - a));
	return t * t * (3 - 2 * t);
}
private float step(float edge, float x) { return x < edge ? 0 : 1; }
private float min(float a, float b) { return a < b ? a : b; }
private float max(float a, float b) { return a > b ? a : b; }

// ---- building blocks. All of them repeat after `blocks` blocks ----

private __gshared int blocks; // width of a tile
private __gshared uint seed; // of the layer

private int wrap(int a, int n) {
	int r = a % n;
	return r < 0 ? r + n : r;
}

// 0 .. 1
private float hash(int x, int y, uint which = 0) {
	uint h = (cast(uint) x * 374761393u + cast(uint) y * 668265263u) ^ ((seed * 101 + which) * 2246822519u);
	h = (h ^ (h >> 13)) * 1274126177u;
	h = (h ^ (h >> 16)) * 2654435761u;
	h ^= h >> 15;
	return (h & 0xffffff) / cast(float) 0x1000000;
}

// a random number for every square, n squares per block
private float squares(V2 p, int n, uint which = 0) {
	return hash(wrap(cast(int) floorf(p.x * n), n * blocks), wrap(cast(int) floorf(p.y * n), n * blocks), which);
}

// smooth noise with fx and fy random points per block. Together with the size of the tile this has to be a whole number
private float noise2(V2 p, float fx, float fy, uint which = 0) {
	int nx = cast(int) (fx * blocks + 0.5f), ny = cast(int) (fy * blocks + 0.5f);
	float x = p.x * nx / blocks, y = p.y * ny / blocks;
	int ix = cast(int) floorf(x), iy = cast(int) floorf(y);
	float u = x - ix, v = y - iy;
	u = u * u * (3 - 2 * u);
	v = v * v * (3 - 2 * v);
	float at(int dx, int dy) {
		return hash(wrap(ix + dx, nx), wrap(iy + dy, ny), which);
	}
	return mix(mix(at(0, 0), at(1, 0), u), mix(at(0, 1), at(1, 1), u), v);
}
private float noise(V2 p, float f, uint which = 0) {
	return noise2(p, f, f, which);
}

// several octaves of noise, 0 .. 1 with 0.5 on average
private float fbm2(V2 p, float fx, float fy, int octaves, uint which = 0) {
	float sum = 0.5f, amplitude = 0.5f;
	foreach (i; 0 .. octaves) {
		// (moved, so that the points of the octaves do not lie on top of each other)
		sum += amplitude * (noise2(V2(p.x + i * 0.137f, p.y + i * 0.271f), fx, fy, which + i * 13) - 0.5f);
		fx *= 2;
		fy *= 2;
		amplitude *= 0.55f;
	}
	return sum;
}
private float fbm(V2 p, float f, int octaves, uint which = 0) {
	return fbm2(p, f, f, octaves, which);
}

// Cells around random points, f per block. x = distance to the border of the cell, y = random number of the cell.
// bend moves the place (in cells)
private V2 cells2(V2 p, float fx, float fy, uint which = 0, float bendX = 0, float bendY = 0) {
	int nx = cast(int) (fx * blocks + 0.5f), ny = cast(int) (fy * blocks + 0.5f);
	float x = p.x * nx / blocks + bendX, y = p.y * ny / blocks + bendY;
	int ix = cast(int) floorf(x), iy = cast(int) floorf(y);
	float first = 8, second = 8, id = 0;
	foreach (dy; -1 .. 2) {
		foreach (dx; -1 .. 2) {
			int cx = wrap(ix + dx, nx), cy = wrap(iy + dy, ny);
			float ex = x - (ix + dx + 0.15f + 0.7f * hash(cx, cy, which)), ey = y - (iy + dy + 0.15f + 0.7f * hash(cx, cy, which + 3));
			float d = sqrtf(ex * ex + ey * ey);
			if (d < first) {
				second = first;
				first = d;
				id = hash(cx, cy, which + 7);
			} else if (d < second) {
				second = d;
			}
		}
	}
	return V2(second - first, id);
}
private V2 cells(V2 p, float f, uint which = 0) {
	return cells2(p, f, f, which);
}

// ---- blocks of walls ----

// Bricks in rows that are moved by half a brick, across and rows of them per block. x: distance to the joint in
// blocks, y: random number of the brick
private V2 brickAt(V2 p, int across, int rows) {
	int row = cast(int) floorf(p.y * rows);
	float along = p.x * across + (row & 1) * 0.5f;
	int column = cast(int) floorf(along);
	float u = along - column, v = p.y * rows - row;
	return V2(min(min(u, 1 - u) / across, min(v, 1 - v) / rows), hash(wrap(column, across * blocks), wrap(row, rows * blocks), 70));
}
private bool isBrick(Material m) {
	return m == Material.stoneBricks || m == Material.mossyStoneBricks || m == Material.bricks;
}
private V2 brickOf(Material m, V2 p) {
	return m == Material.bricks ? brickAt(p, 2, 4) : brickAt(p, 1, 2);
}
// 0 .. 1, where moss grows: in patches, more in the joints
private float mossAt(V2 p, float joint) {
	return smoothstep(0.52f, 0.62f, noise(p, 2, 80) * 0.6f + noise(p, 6, 81) * 0.4f + 0.1f * joint);
}
private enum V3 mossColor = V3(0.22f, 0.38f, 0.12f), mortar = V3(0.55f, 0.52f, 0.48f);

// books on two shelves. x: 0 shelf, 1 book, 2 dark gap above the books, y: random number of the book, z: 0 .. 1 across its back
private V3 bookAt(V2 p) {
	float shelf = p.y * 2, y = shelf - floorf(shelf);
	if (y < 0.14f) return V3(0, 0, 0);
	enum int perBlock = 7;
	float along = p.x * perBlock;
	int column = cast(int) floorf(along);
	float id = hash(wrap(column, perBlock * blocks), wrap(cast(int) floorf(shelf), 2 * blocks), 90);
	return V3(y > 0.72f + 0.2f * id ? 2 : 1, id, along - column);
}
private V3 bookColor(float id) {
	static immutable V3[6] colors = [V3(0.42f, 0.08f, 0.06f), V3(0.08f, 0.18f, 0.40f), V3(0.10f, 0.28f, 0.11f), V3(0.46f, 0.32f, 0.09f), V3(0.28f, 0.10f, 0.30f), V3(0.50f, 0.44f, 0.32f)];
	return colors[cast(int) (id * 5.999f)];
}
// the dark dashes of birch bark, 0 .. 1
private float dashAt(V2 p) {
	return smoothstep(0.70f, 0.78f, noise2(p, 3, 14, 95));
}
// layers of sandstone: height of the ledge at the top and bottom of a block
private float ledgeAt(V2 p) {
	float y = fract(p.y);
	return max(step(0.75f, y), 1 - step(0.25f, y));
}

// ---- 8 x 8 ----

private float grainHeight(V2 p) {
	return 0.045f * squares(p, 8);
}

private V3 grainColor(Material material, bool ore, V3 base, V2 p) {
	if (ore && squares(p, 8, 40) > 0.75f) base = oreColor(material);
	return mul(base, 0.86f + 0.24f * squares(p, 8));
}

// ---- 16 x 16 ----

// height of the surface in blocks. p: middle of a texel, in blocks
private float pixelHeight(Material material, bool top, V2 p) {
	float grain = squares(p, 16);
	switch (material) {
		case Material.cobble: return 0.075f * smoothstep(0, 0.35f, cells(p, 3).x) + 0.02f * grain;
		case Material.stone, Material.coalOre, Material.ironOre, Material.redstoneOre, Material.goldOre, Material.diamondOre: {
			float h = 0.06f * noise(p, 3) + 0.03f * noise(p, 9, 1);
			return isOre(material) ? h + 0.03f * step(0.80f, orePixel(p)) : h;
		}
		case Material.mossyCobble: return max(0.075f * smoothstep(0, 0.35f, cells(p, 3).x), 0.05f * mossAt(p, 0)) + 0.02f * grain;
		case Material.stoneBricks, Material.mossyStoneBricks, Material.bricks:
			return 0.05f * step(material == Material.bricks ? 0.035f : 0.045f, brickOf(material, p).x) + 0.02f * grain;
		case Material.sandstone: return top ? 0.015f * grain : 0.03f * ledgeAt(p) + 0.012f * grain;
		case Material.gravel: return 0.06f * smoothstep(0, 0.4f, cells(p, 6).x) + 0.02f * grain;
		case Material.birchWood: return top ? 0.02f * sinf(fromMiddle(p) * 50) : 0.02f * grain - 0.03f * step(0.5f, dashAt(p));
		case Material.hay: return 0.05f * squaresAlong(p, 16, 3);
		case Material.bookshelf: {
			V3 b = bookAt(p);
			return b.x == 0 ? 0.05f : b.x == 1 ? 0.03f + 0.015f * b.y : 0;
		}
		case Material.ice: return 0.012f * noise(p, 3);
		case Material.planks: {
			float across = fract(p.y * 4), along = alongBoard(p);
			return 0.04f * smoothstep(0, 0.33f, min(across, 1 - across)) * smoothstep(0, 0.08f, min(along, 1 - along)) + 0.012f * noise2(p, 4, 32);
		}
		case Material.wood:
			if (top) return 0.02f * sinf(fromMiddle(p) * 50);
			return 0.07f * noise2(p, 9, 1.75f) + 0.015f * grain;
		case Material.leaves: return 0.10f * noise(p, 7) + 0.03f * grain;
		case Material.dirt: return 0.035f * noise(p, 6) + 0.02f * grain;
		case Material.grass: return 0.03f * grain + 0.02f * noise(p, 5);
		case Material.sand: return 0.014f * sinf((p.x + 0.35f * noise(p, 2)) * 18.8496f) + 0.01f * grain;
		case Material.snow: return 0.04f * noise(p, 3);
		case Material.cloth: return 0.008f * grain + 0.012f * noise2(p, 8, 4);
		case Material.hair: return 0.025f * hash(wrap(cast(int) floorf(p.x * 16), 16 * blocks), wrap(cast(int) floorf(p.y * 4), 4 * blocks));
		case Material.wool: return 0.04f * smoothstep(0, 0.5f, cells(p, 6).x);
		case Material.metal: return 0.008f * noise(p, 12);
		case Material.skin: return 0.004f * grain;
		default: return 0.012f * grain;
	}
}

// a random number for every stalk, n per block, that ends after 1 / length blocks
private float squaresAlong(V2 p, int n, int length) {
	int column = wrap(cast(int) floorf(p.x * n), n * blocks);
	return hash(column, wrap(cast(int) floorf(p.y * length + hash(column, 0, 97)), length * blocks), 96);
}

private float orePixel(V2 p) {
	return noise(p, 5, 9) + 0.25f * squares(p, 16, 9);
}
// distance to the middle of the block
private float fromMiddle(V2 p) {
	float x = fract(p.x) - 0.5f, y = fract(p.y) - 0.5f;
	return sqrtf(x * x + y * y);
}
private int boardOf(V2 p) {
	return wrap(cast(int) floorf(p.y * 4), 4 * blocks);
}
// 0 .. 1 along a board, every board starts somewhere else
private float alongBoard(V2 p) {
	return fract(p.x + hash(boardOf(p), 0, 21) * 0.8f);
}

private V3 pixelColor(Material material, bool top, bool side, V3 base, V2 p) {
	float grain = squares(p, 16);
	switch (material) {
		case Material.cobble: {
			V2 c = cells(p, 3);
			return mul(base, c.x < 0.09f ? 0.6f : 0.82f + 0.38f * c.y + 0.1f * grain);
		}
		case Material.stone, Material.coalOre, Material.ironOre, Material.redstoneOre, Material.goldOre, Material.diamondOre: {
			if (isOre(material) && orePixel(p) > 0.80f) return mul(oreColor(material), 0.85f + 0.35f * grain);
			float crack = fabsf(noise(p, 3, 5) - 0.5f) < 0.035f ? 0.75f : 1;
			return mul(base, crack * (0.84f + 0.22f * noise(p, 5, 2) + 0.1f * grain));
		}
		case Material.mossyCobble: {
			V2 c = cells(p, 3);
			V3 stone = mul(base, c.x < 0.09f ? 0.6f : 0.82f + 0.38f * c.y + 0.1f * grain);
			return mossAt(p, c.x < 0.09f ? 1 : 0) > 0.5f ? mul(mossColor, 0.75f + 0.5f * grain) : stone;
		}
		case Material.stoneBricks, Material.mossyStoneBricks, Material.bricks: {
			V2 b = brickOf(material, p);
			bool joint = b.x < (material == Material.bricks ? 0.035f : 0.045f);
			if (material == Material.mossyStoneBricks && mossAt(p, joint ? 1 : 0) > 0.5f) return mul(mossColor, 0.75f + 0.5f * grain);
			if (joint) return material == Material.bricks ? mul(mortar, 0.85f + 0.25f * grain) : mul(base, 0.55f + 0.1f * grain);
			return mul(base, 0.80f + 0.24f * b.y + 0.16f * grain);
		}
		case Material.sandstone: {
			float shade = 0.92f + 0.12f * grain;
			if (!top) {
				float y = fract(p.y);
				if ((y > 0.68f && y < 0.75f) || (y > 0.18f && y < 0.25f)) shade *= 0.78f;
				else if (y > 0.25f && y < 0.68f) shade *= 0.90f + 0.1f * noise2(p, 2, 12, 71);
			}
			return mul(base, shade);
		}
		case Material.gravel: {
			V2 c = cells(p, 6);
			V3 stone = mul(base, c.x < 0.12f ? 0.6f : 0.72f + 0.56f * c.y + 0.12f * grain);
			return c.y > 0.7f ? mul(stone, V3(1.12f, 0.98f, 0.88f)) : stone;
		}
		case Material.birchWood: return mul(base, dashAt(p) > 0.5f ? 0.16f + 0.1f * grain : 0.88f + 0.16f * grain);
		case Material.hay: {
			float y = fract(p.y);
			if (!top && ((y > 0.18f && y < 0.26f) || (y > 0.74f && y < 0.82f))) return mul(V3(0.50f, 0.14f, 0.08f), 0.85f + 0.3f * grain);
			return mul(base, 0.68f + 0.5f * squaresAlong(p, 16, 3));
		}
		case Material.bookshelf: {
			V3 b = bookAt(p);
			if (b.x == 0) return mul(base, 0.75f + 0.2f * grain);
			if (b.x == 2) return mul(base, 0.16f);
			float back = p.y * 2 - floorf(p.y * 2);
			bool band = b.y > 0.4f && back > 0.52f && back < 0.64f;
			return mul(band ? V3(0.75f, 0.58f, 0.22f) : bookColor(b.y), b.z < 0.15f ? 0.5f : 0.85f + 0.25f * grain);
		}
		case Material.ice: return mul(base, (fabsf(noise(p, 2, 72) - 0.5f) < 0.03f ? 1.22f : 0.92f) + 0.08f * grain);
		case Material.planks: {
			float gap = fract(p.y * 4) < 0.2f || alongBoard(p) < 0.06f ? 0.68f : 1;
			return mul(base, gap * (0.88f + 0.2f * hash(boardOf(p), 1, 21) + 0.16f * (noise2(p, 3, 40) - 0.5f)));
		}
		case Material.wood:
			if (top) {
				float ring = 0.5f + 0.5f * sinf(fromMiddle(p) * 50);
				return fromMiddle(p) <= 0.42f ? mul(V3(0.62f, 0.46f, 0.25f), 0.8f + 0.3f * ring) : mul(base, 1.1f);
			}
			return mul(base, 0.65f + 0.65f * noise2(p, 9, 1.75f) + 0.1f * grain);
		case Material.leaves: {
			V3 c = mul(base, 0.6f + 0.8f * noise(p, 7) + 0.2f * grain);
			return grain >= 0.82f ? mul(c, V3(1.15f, 1.05f, 0.7f)) : c;
		}
		case Material.dirt: return earthPixel(base, grain);
		case Material.grass: {
			V3 green = mul(base, 0.8f + 0.3f * grain + 0.2f * noise(p, 4));
			if (!side) return green;
			// earth, the grass hangs over the edge
			float edge = 0.82f - 0.2f * hash(wrap(cast(int) floorf(p.x * 16), 16 * blocks), 0, 33);
			return fract(p.y) > edge ? green : earthPixel(baseColor(Material.dirt), grain);
		}
		case Material.sand: return mul(base, 0.92f + 0.14f * grain);
		case Material.snow: return mul(base, 0.96f + 0.06f * grain);
		case Material.cloth: return mul(base, 0.9f + 0.14f * grain);
		case Material.skin: return mul(base, 0.96f + 0.07f * grain);
		case Material.hair: return mul(base, 0.75f + 0.45f * hash(wrap(cast(int) floorf(p.x * 32), 32 * blocks), wrap(cast(int) floorf(p.y * 6), 6 * blocks)));
		case Material.wool: return mul(base, 0.88f + 0.18f * cells(p, 8).y);
		default: return mul(base, 0.9f + 0.18f * grain);
	}
}
private V3 earthPixel(V3 base, float grain) {
	V3 c = mul(base, 0.82f + 0.28f * grain);
	return grain > 0.93f ? mul(c, V3(1.3f, 1.3f, 1.35f)) : c;
}

// ---- 128 x 128 ----

// 0 in the middle of a crack, 1 beside it
private float crack(V2 p, float width) {
	V2 bent = V2(p.x + 0.17f * noise(p, 6, 50), p.y + 0.17f * noise(p, 6, 51));
	// they do not run all the way through
	float gap = smoothstep(0.35f, 0.6f, noise(p, 3.5f, 52));
	return max(smoothstep(0, width, fabsf(noise(bent, 2, 53) - 0.5f)), gap);
}

// Pointed leaves that lie on top of each other. x: height (0: a gap), y: random number of the leaf, z: distance to
// its middle vein
private V3 leafAt(V2 p, float f) {
	int n = cast(int) (f * blocks + 0.5f);
	float x = p.x * n / blocks, y = p.y * n / blocks;
	int ix = cast(int) floorf(x), iy = cast(int) floorf(y);
	V3 best = V3(0, 0, 1);
	float highest = -1;
	foreach (dy; -1 .. 2) {
		foreach (dx; -1 .. 2) {
			int cx = wrap(ix + dx, n), cy = wrap(iy + dy, n);
			float id = hash(cx, cy);
			if (id < highest) continue;
			float ex = x - (ix + dx) - 0.2f - 0.6f * hash(cx, cy, 1), ey = y - (iy + dy) - 0.2f - 0.6f * hash(cx, cy, 2);
			float turn = 6.2832f * hash(cx, cy, 3);
			float qx = cosf(turn) * ex + sinf(turn) * ey, qy = cosf(turn) * ey - sinf(turn) * ex;
			// the outline: two arcs
			float inside = 0.36f * (1 - qx * qx / 0.62f) - fabsf(qy);
			if (inside <= 0) continue;
			highest = id;
			best = V3(0.35f + 0.65f * id + 0.25f * smoothstep(0, 0.25f, inside), id, fabsf(qy));
		}
	}
	return best;
}

// One layer of grass blades along lines with this slope. The lines meet themselves again at the border if
// slope * across * blocks is a whole number
private float blades(V2 p, float slope, float across, uint which) {
	int nx = 5 * blocks, ny = cast(int) (across * blocks + 0.5f);
	float x = p.x * 5, y = (p.y + slope * p.x) * across;
	int ix = cast(int) floorf(x), iy = cast(int) floorf(y);
	float u = x - ix, v = y - iy;
	u = u * u * (3 - 2 * u);
	v = v * v * (3 - 2 * v);
	int shift = cast(int) floorf(slope * across * blocks + 0.5f); // of the rows after one width
	float at(int dx, int dy) {
		int cx = ix + dx, cy = iy + dy;
		if (cx >= nx) {
			cx -= nx;
			cy -= shift;
		}
		return hash(cx, wrap(cy, ny), which);
	}
	return mix(mix(at(0, 0), at(1, 0), u), mix(at(0, 1), at(1, 1), u), v);
}

// the pattern of a material, everything else follows from it. x: height in blocks, y and z: masks for the colors
private V3 finePattern(Material material, bool top, V2 p) {
	switch (material) {
		case Material.stone, Material.coalOre, Material.ironOre, Material.redstoneOre, Material.goldOre, Material.diamondOre: {
			float c = crack(p, 0.035f), rough = fbm(p, 3, 5);
			V3 r = V3(0.075f * rough - 0.035f * (1 - c), rough, c);
			if (isOre(material)) {
				// lumps that stick out
				float bend = 0.6f * noise(p, 6);
				V2 lump = cells2(p, 5, 5, 9, bend, bend);
				float ore = lump.y > 0.62f ? smoothstep(0.08f, 0.22f, lump.x) : 0;
				r.x += 0.045f * ore;
				if (ore > 0) r.z = -ore; // negative: ore
			}
			return r;
		}
		case Material.cobble: {
			float bend = 0.12f * noise(p, 9, 4);
			V2 c = cells2(p, 3, 3, 0, bend, bend);
			float dome = smoothstep(0, 0.45f, c.x);
			return V3(0.075f * dome * (2 - dome) + 0.03f * fbm(p, 12, 4), c.y, smoothstep(0.03f, 0.14f, c.x));
		}
		case Material.mossyCobble: {
			float bend = 0.12f * noise(p, 9, 4);
			V2 c = cells2(p, 3, 3, 0, bend, bend);
			float dome = smoothstep(0, 0.45f, c.x), moss = mossAt(p, 1 - smoothstep(0, 0.2f, c.x));
			float stone = 0.075f * dome * (2 - dome) + 0.03f * fbm(p, 12, 4);
			// negative: moss
			return V3(mix(stone, 0.055f + 0.05f * fbm(p, 24, 2, 82), moss), c.y, moss > 0.02f ? -moss : smoothstep(0.03f, 0.14f, c.x));
		}
		case Material.stoneBricks, Material.mossyStoneBricks, Material.bricks: {
			V2 b = brickOf(material, V2(p.x + 0.006f * (noise(p, 12, 73) - 0.5f), p.y + 0.006f * (noise(p, 12, 74) - 0.5f)));
			bool small = material == Material.bricks;
			float inside = smoothstep(small ? 0.012f : 0.010f, small ? 0.026f : 0.034f, b.x);
			float h = 0.04f * inside + 0.022f * fbm(p, 10, 4, 75);
			if (material == Material.mossyStoneBricks) {
				float moss = mossAt(p, 1 - inside);
				if (moss > 0.02f) return V3(mix(h, 0.045f + 0.04f * fbm(p, 24, 2, 82), moss), b.y, -moss);
			}
			return V3(h, b.y, inside);
		}
		case Material.sandstone: {
			float grains = fbm(p, 40, 2);
			if (top) return V3(0.01f * grains, grains, 1);
			float y = fract(p.y), wear = 0.015f * noise(p, 8, 76);
			float ledge = max(smoothstep(0.70f, 0.74f, y + wear), 1 - smoothstep(0.24f, 0.28f, y + wear));
			float layers = fbm2(p, 2, 18, 2, 77);
			return V3(0.03f * ledge + 0.012f * layers + 0.006f * grains, layers, 0.55f + 0.45f * ledge);
		}
		case Material.gravel: {
			float bend = 0.2f * noise(p, 12, 4);
			V2 c = cells2(p, 7, 7, 0, bend, bend);
			float dome = smoothstep(0, 0.5f, c.x);
			return V3(0.05f * dome * (2 - dome) + 0.01f * fbm(p, 30, 2, 5), c.y, smoothstep(0.02f, 0.2f, c.x));
		}
		case Material.birchWood: {
			if (top) return finePattern(Material.wood, true, p);
			float dash = dashAt(p), rough = fbm2(p, 4, 24, 3, 98);
			return V3(0.01f * rough - 0.014f * dash, rough, dash);
		}
		case Material.hay: {
			float stalk = fbm2(V2(p.x + 0.02f * noise(p, 5), p.y), 34, 2, 2, 99), y = fract(p.y);
			float band = top ? 0 : step(0.19f, y) * step(y, 0.25f) + step(0.75f, y) * step(y, 0.81f);
			return V3(0.05f * stalk * (1 - 0.7f * band), stalk, band);
		}
		case Material.bookshelf: {
			V3 b = bookAt(p);
			if (b.x == 0) return V3(0.05f + 0.006f * fbm2(p, 6, 40, 2), 0, 0);
			if (b.x == 2) return V3(0, b.y, 2);
			float round = 1 - (2 * b.z - 1) * (2 * b.z - 1);
			return V3(0.018f + 0.022f * round, b.y, 1);
		}
		case Material.ice: {
			float c = crack(p, 0.02f), soft = fbm(p, 2, 4, 78);
			return V3(0.01f * soft - 0.004f * (1 - c), soft, c);
		}
		case Material.planks: {
			int board = boardOf(p);
			float across = fract(p.y * 4), along = alongBoard(p);
			float gap = smoothstep(0, 0.05f, min(across, 1 - across)) * smoothstep(0, 0.012f, min(along, 1 - along));
			// the grain flows around a knot
			float kx = fract(p.x + hash(board, 0, 5)) - 0.5f, ky = (across - 0.5f) * 0.25f;
			float around = expf(-(kx * kx + ky * ky) * 260);
			float lane = (board + 0.5f) / 4;
			float grain = 0.5f + 0.5f * sinf((p.y + 0.02f * noise2(V2(p.x, lane), 3, 4)) * 150.796f + around * 9 + 5 * noise2(p, 1.5f, 14));
			return V3(0.03f * gap + 0.004f * grain + 0.006f * fbm2(p, 6, 40, 2), grain, gap);
		}
		case Material.wood: {
			if (top) {
				float r = fromMiddle(p) + 0.02f * noise(p, 5), ring = 0.5f + 0.5f * sinf(r * 110);
				return V3(0.006f * ring + 0.02f * step(0.43f, r), ring, r);
			}
			// deep furrows between long plates of bark
			float plate = smoothstep(0.02f, 0.35f, cells2(p, 6, 1.5f, 0, 0.7f * noise2(p, 3, 2.5f)).x);
			return V3(0.08f * plate + 0.03f * fbm2(p, 16, 6.5f, 3), plate, 0);
		}
		case Material.leaves: {
			V3 leaf = leafAt(p, 5.5f);
			return V3(0.07f * leaf.x - 0.008f * (1 - smoothstep(0, 0.04f, leaf.z)), leaf.y, leaf.x * (0.8f + 0.2f * smoothstep(0.01f, 0.04f, leaf.z)));
		}
		case Material.dirt: {
			V2 c = cells(p, 9, 6);
			float pebble = c.y > 0.8f ? smoothstep(0.1f, 0.35f, c.x) : 0, clump = fbm(p, 5, 5);
			return V3(0.07f * clump + 0.014f * pebble, clump, pebble);
		}
		case Material.grass: {
			// blades that lie across each other, the upper ones win
			float blade = max(max(blades(p, 0.5f, 42, 0), blades(V2(p.y, p.x), 0, 38, 1)), blades(p, -0.5f, 42, 2));
			float patch_ = fbm(p, 3, 3, 2);
			return V3(0.028f * blade + 0.03f * patch_, blade, patch_);
		}
		case Material.sand: {
			float ripple = 0.5f + 0.5f * sinf((p.x + 0.45f * noise(p, 1.5f) + 0.1f * p.y) * 31.4159f);
			float grains = fbm(p, 48, 1);
			return V3(0.012f * ripple * ripple + 0.007f * grains, ripple, grains);
		}
		case Material.snow: {
			float soft = fbm(p, 2.5f, 4);
			return V3(0.05f * soft, soft, squares(p, 128));
		}
		case Material.cloth: {
			// threads over and under each other
			float x = p.x * 40, y = p.y * 40;
			bool over = ((cast(int) floorf(x) + cast(int) floorf(y)) & 1) == 0;
			float thread = 1 - 2 * fabsf(fract(over ? x : y) - 0.5f), folds = fbm2(p, 7, 3.5f, 2);
			return V3(0.003f * thread + 0.02f * folds, thread, folds);
		}
		case Material.hair: {
			float strand = fbm2(V2(p.x + 0.02f * noise(p, 8), p.y), 55, 4.5f, 2);
			return V3(0.012f * strand, strand, 0);
		}
		case Material.wool: {
			// curls
			V2 c = cells(p, 11);
			float curl = 0.5f + 0.5f * sinf(c.x * 14), puff = smoothstep(0, 0.5f, c.x);
			return V3(0.035f * puff + 0.006f * curl, c.y, puff);
		}
		case Material.metal: {
			float scratch = fbm2(p, 3.5f, 60, 2);
			return V3(0.003f * scratch + 0.008f * fbm(p, 6, 2, 30), scratch, fbm(p, 4, 3, 3));
		}
		case Material.skin: {
			float pores = fbm(p, 50, 1);
			return V3(0.0015f * pores, pores, fbm(p, 6, 2, 30));
		}
		default: {
			float rough = fbm(p, 8, 4);
			return V3(0.02f * rough, rough, 0);
		}
	}
}

private V3 fineColor(Material material, bool top, bool side, V3 base, V2 p) {
	V3 m = finePattern(material, top, p);
	switch (material) {
		case Material.stone, Material.coalOre, Material.ironOre, Material.redstoneOre, Material.goldOre, Material.diamondOre: {
			V3 stone = mul(base, (0.55f + 0.8f * m.y) * mix(0.55f, 1, max(m.z, 0)));
			if (m.z < 0) stone = mix(mul(base, 0.55f + 0.8f * m.y), mul(oreColor(material), 0.75f + 0.6f * m.y), -m.z);
			return mul(stone, mix(V3(1, 1, 1), V3(1.05f, 1, 0.93f), noise(p, 1.5f, 8)));
		}
		case Material.cobble: {
			V3 stone = mul(mul(base, (0.72f + 0.5f * m.y) * (0.75f + 0.5f * fbm(p, 9, 4))), mix(V3(1.04f, 1, 0.95f), V3(0.94f, 0.99f, 1.05f), fract(m.y * 7)));
			return mix(mul(base, V3(0.42f, 0.40f, 0.37f)), stone, m.z);
		}
		case Material.mossyCobble, Material.mossyStoneBricks, Material.stoneBricks, Material.bricks: {
			float rough = fbm(p, 9, 4, 4);
			V3 joint = material == Material.bricks ? mul(mortar, 0.6f + 0.7f * rough) : mul(base, 0.35f + 0.3f * rough);
			V3 stone = mix(joint, mul(base, (0.72f + 0.36f * m.y) * (0.68f + 0.6f * rough)), max(m.z, 0));
			if (m.z >= 0) return stone;
			return mix(mul(base, 0.8f), mul(mossColor, 0.35f + 1.2f * fbm(p, 24, 2, 82)), -m.z);
		}
		case Material.sandstone: return mul(base, m.z * (0.78f + 0.4f * m.y));
		case Material.gravel: return mul(mul(base, (0.55f + 0.8f * m.y) * mix(0.35f, 1, m.z)), mix(V3(1.1f, 1, 0.9f), V3(0.94f, 1, 1.06f), fract(m.y * 7)));
		case Material.birchWood:
			if (top) return fineColor(Material.wood, true, side, baseColor(Material.wood), p);
			return mul(base, mix(0.78f + 0.4f * m.y, 0.12f + 0.15f * m.y, m.z));
		case Material.hay: return mix(mul(base, 0.35f + 1.15f * m.y), V3(0.46f, 0.12f, 0.07f), m.z);
		case Material.bookshelf: {
			if (m.z == 0) return mul(base, 0.6f + 0.6f * fbm2(p, 6, 40, 2));
			if (m.z == 2) return mul(base, 0.10f);
			float back = p.y * 2 - floorf(p.y * 2), across = bookAt(p).z;
			bool gold = m.y > 0.4f && ((back > 0.54f && back < 0.56f) || (back > 0.60f && back < 0.62f) || (back > 0.24f && back < 0.26f));
			float light = 0.25f + 0.85f * (1 - (2 * across - 1) * (2 * across - 1));
			return mul(gold ? V3(0.85f, 0.64f, 0.22f) : mul(bookColor(m.y), 0.8f + 0.4f * fbm(p, 30, 2)), light);
		}
		case Material.ice: return mix(mul(base, V3(1.35f, 1.22f, 1.08f)), mul(base, 0.84f + 0.26f * m.y), m.z);
		case Material.planks: {
			V3 wood = mul(mul(base, 0.80f + 0.28f * hash(boardOf(p), 1, 21)), mix(V3(0.80f, 0.74f, 0.66f), V3(1.08f, 1.08f, 1.08f), m.y));
			return mul(wood, mix(0.38f, 1, m.z));
		}
		case Material.wood:
			if (top) {
				V3 heart = mul(V3(0.64f, 0.47f, 0.26f), mix(V3(0.72f, 0.66f, 0.60f), V3(1.08f, 1.08f, 1.08f), m.y));
				return m.z < 0.43f ? heart : mul(base, 0.7f + 0.5f * fbm(p, 20, 2));
			}
			return mul(base, (0.42f + 0.75f * m.y) * (0.75f + 0.5f * fbm(p, 14, 3)));
		case Material.leaves:
			return mul(base, mix(V3(0.22f, 0.26f, 0.28f), mix(V3(0.85f, 0.95f, 0.8f), V3(1.5f, 1.3f, 0.9f), m.y * m.y), min(m.z, 1)));
		case Material.dirt: return earth(base, m);
		case Material.grass: {
			if (!side) {
				V3 green = mul(base, 0.18f + 0.88f * m.y + 0.42f * m.z);
				return mul(green, mix(V3(1, 1, 1), V3(1.25f, 1.06f, 0.75f), 0.7f * smoothstep(0.55f, 0.85f, m.z)));
			}
			// blades of grass hang over the edge, with a shadow below them
			V3 dirt = earth(baseColor(Material.dirt), finePattern(Material.dirt, false, p));
			float edge = 0.86f - 0.16f * noise2(V2(p.x, 0), 9, 1, 60) - 0.12f * hash(wrap(cast(int) floorf(p.x * 42), 42 * blocks), 2, 61);
			float y = fract(p.y);
			if (y > edge) return mul(base, 0.55f + 0.6f * noise2(p, 42, 5) + 0.15f * smoothstep(edge, 1, y));
			return mul(dirt, mix(0.6f, 1, smoothstep(0, 0.08f, edge - y)));
		}
		case Material.sand: return mul(base, 0.86f + 0.10f * m.y + 0.16f * (m.z - 0.5f) + 0.06f * noise(p, 3));
		case Material.snow: return mul(base, 0.93f + 0.1f * m.y + 0.13f * step(0.985f, m.z));
		case Material.cloth: return mul(base, 0.78f + 0.22f * m.y + 0.16f * m.z);
		case Material.hair: return mul(base, 0.5f + 1.0f * m.y);
		case Material.wool: return mul(base, 0.70f + 0.28f * m.z + 0.08f * m.y);
		case Material.metal: return mul(base, 0.82f + 0.22f * m.y + 0.16f * m.z);
		case Material.skin: return mul(base, 0.90f + 0.10f * m.y + 0.10f * m.z);
		default: return mul(base, 0.82f + 0.36f * m.y);
	}
}
private V3 earth(V3 base, V3 m) {
	return mix(mul(base, 0.55f + 0.9f * m.y), mul(base, V3(1.15f, 1.25f, 1.4f)), 0.75f * m.z);
}

// ---- colors ----

private bool isOre(Material m) {
	return (m >= Material.coalOre && m <= Material.redstoneOre) || m == Material.goldOre || m == Material.diamondOre;
}
private V3 oreColor(Material m) {
	return m == Material.coalOre ? V3(0.07f, 0.07f, 0.08f) : m == Material.ironOre ? V3(0.78f, 0.56f, 0.42f) : m == Material.goldOre ? V3(0.95f, 0.68f, 0.14f)
		: m == Material.diamondOre ? V3(0.28f, 0.82f, 0.80f) : V3(0.70f, 0.04f, 0.03f);
}

// The images have the colors of the usual block of a material. Where something has another color, the shader
// multiplies with its color / this one. Things that exist in all colors are grey
private V3 baseColor(Material m) {
	switch (m) {
		case Material.grass: return V3(0.30f, 0.65f, 0.20f);
		case Material.dirt: return V3(0.45f, 0.30f, 0.17f);
		case Material.stone, Material.coalOre, Material.ironOre, Material.redstoneOre, Material.goldOre, Material.diamondOre: return V3(0.50f, 0.50f, 0.52f);
		case Material.stoneBricks, Material.mossyStoneBricks: return V3(0.48f, 0.48f, 0.49f);
		case Material.bricks: return V3(0.58f, 0.27f, 0.20f);
		case Material.sandstone: return V3(0.80f, 0.71f, 0.46f);
		case Material.gravel: return V3(0.46f, 0.43f, 0.41f);
		case Material.birchWood: return V3(0.78f, 0.76f, 0.70f);
		case Material.hay: return V3(0.80f, 0.64f, 0.16f);
		case Material.ice: return V3(0.55f, 0.74f, 0.92f);
		case Material.cobble, Material.mossyCobble: return V3(0.42f, 0.42f, 0.42f);
		case Material.wood: return V3(0.40f, 0.27f, 0.12f);
		case Material.leaves: return V3(0.15f, 0.45f, 0.12f);
		case Material.sand: return V3(0.85f, 0.80f, 0.55f);
		case Material.planks, Material.bookshelf: return V3(0.75f, 0.58f, 0.33f);
		case Material.snow: return V3(0.80f, 0.817f, 0.843f); // darker than the block, to leave room for the glitter
		default: return V3(0.5f, 0.5f, 0.5f);
	}
}

// ---- images ----

private ubyte toByte(float v) {
	return cast(ubyte) (clamp01(v) * 255 + 0.5f);
}
private ubyte toSrgb(float v) {
	v = clamp01(v);
	return toByte(v <= 0.0031308f ? v * 12.92f : 1.055f * powf(v, 1 / 2.4f) - 0.055f);
}

private bool drawSet(int set, const(char)* colorFile, const(char)* normalFile) {
	int texels = textureTexels[set];
	blocks = textureBlocks[set];
	int size = texels * blocks;
	int width = size * textureColumns, height = size * textureRows;
	Vector!ubyte colors = Vector!ubyte(width * height * 3), normals = Vector!ubyte(width * height * 3);
	Vector!float heights = Vector!float(size * size);
	foreach (layer; 0 .. textureLayers) {
		Material material = layer < materialCount ? cast(Material) layer : layer == layerGrassSide ? Material.grass : Material.wood;
		bool side = layer == layerGrassSide, top = layer == layerWoodTop;
		V3 base = baseColor(material);
		// middle of a texel in blocks. The first row of an image is the top one
		V2 at(int x, int y) {
			return V2((x + 0.5f) / texels, blocks - (y + 0.5f) / texels);
		}
		int left = layer % textureColumns * size, above = layer / textureColumns * size;
		// the sides of the grass blocks are earth
		Material relief = side && set != 0 ? Material.dirt : material;
		foreach (y; 0 .. size) {
			foreach (x; 0 .. size) {
				V2 p = at(x, y);
				// (the cut wood keeps the pattern that it had when there were fewer materials)
				seed = side && set != 0 ? Material.dirt : side ? 18 : top ? 19 : layer;
				heights[y * size + x] = set == 0 ? grainHeight(p) : set == 1 ? pixelHeight(relief, top, p) : finePattern(relief, top, p).x;
				V3 c = set == 0 ? grainColor(material, isOre(material), base, p) : set == 1 ? pixelColor(material, top, side, base, p) : fineColor(material, top, side, base, p);
				size_t i = ((above + y) * width + left + x) * 3;
				colors[i] = toSrgb(c.x);
				colors[i + 1] = toSrgb(c.y);
				colors[i + 2] = toSrgb(c.z);
			}
		}
		// the slope is the difference between the neighbours of a texel
		foreach (y; 0 .. size) {
			foreach (x; 0 .. size) {
				float h(int dx, int dy) {
					return heights[wrap(y + dy, size) * size + wrap(x + dx, size)];
				}
				float su = (h(1, 0) - h(-1, 0)) * 0.5f * texels, sv = (h(0, -1) - h(0, 1)) * 0.5f * texels;
				float steep = sqrtf(su * su + sv * sv);
				if (steep > 1.2f) {
					su *= 1.2f / steep;
					sv *= 1.2f / steep;
				}
				float k = 1 / sqrtf(su * su + sv * sv + 1);
				size_t i = ((above + y) * width + left + x) * 3;
				normals[i] = toByte(0.5f - 0.5f * su * k);
				normals[i + 1] = toByte(0.5f - 0.5f * sv * k);
				normals[i + 2] = toByte(0.5f + 0.5f * k);
			}
		}
	}
	return stbi_write_png(colorFile, width, height, 3, colors.ptr, width * 3) != 0
		&& stbi_write_png(normalFile, width, height, 3, normals.ptr, width * 3) != 0;
}

// the numbers that the shaders need
private bool writeTable(const(char)* file) {
	FILE* f = fopen(file, "w");
	if (f is null) return false;
	fprintf(f, "// written by texture_generator.d\n");
	fprintf(f, "const int layerGrassSide = %d, layerWoodTop = %d;\n", layerGrassSide, layerWoodTop);
	fprintf(f, "// 1 / color that the images have for a block of the usual color, per material\n");
	fprintf(f, "const vec3 textureTint[%d] = vec3[%d](\n", materialCount, materialCount);
	foreach (i; 0 .. materialCount) {
		V3 c = baseColor(cast(Material) i);
		fprintf(f, "\tvec3(%.5f, %.5f, %.5f)%s\n", 1 / c.x, 1 / c.y, 1 / c.z, i + 1 < materialCount ? ",".ptr : "".ptr);
	}
	fprintf(f, ");\n");
	fclose(f);
	return true;
}

// started in the folder mc
int main() {
	stbi_write_png_compression_level = 9;
	bool ok = drawSet(0, "textures/color_8.png", "textures/normal_8.png") && drawSet(1, "textures/color_16.png", "textures/normal_16.png")
		&& drawSet(2, "textures/color_128.png", "textures/normal_128.png") && writeTable("shaders/texture_table.glsl");
	writeln(ok ? "wrote textures/ and shaders/texture_table.glsl" : "could not write the images, start this in the folder mc");
	return ok ? 0 : 1;
}
