module mc.mesh;

// Turns chunks into triangles. The same vertices are used for the rasterizer
// and as input for the bottom level acceleration structures of the ray tracer.

import functions;
import utils;
import mc.world;
import mc.models;
import mc.items;
import mc.redstone : isRedstonePart;
import mc.entity;
import mc.light;
import mc.lights : Light, makeLight;
import mc.list;
import mc.guns : isGun;
import mc.gun_models : meshCarriedGun;
import mc.vmath;
import core.stdc.string : memcpy;

struct Vertex {
	float x, y, z;
	float r, g, b; // negative: emissive
	// ambient occlusion (used by the rasterizer only, the path tracer computes it). < 0: water, -(1 + depth)
	float ao = 1.0f;
	// sky and block light (see light.d), 65535 = 15. Rasterizer only
	ushort sky = 65535;
	ushort blockLight = 0;
	// where the texture is looked up (shaders/detail.glsl) and which one. Filled in by VertexBuilder.push
	float tx = 0, ty = 0, tz = 0;
	uint material = 0;
}
static assert(Vertex.sizeof == 48);

// the same numbers as in shaders/detail.glsl
enum Material : uint {
	plain, grass, dirt, stone, cobble, wood, leaves, sand, planks, snow, cloth, skin, hair, metal, wool, coalOre, ironOre, redstoneOre,
	goldOre, diamondOre, stoneBricks, mossyStoneBricks, mossyCobble, bricks, sandstone, gravel, birchWood, hay, bookshelf, ice,
}

Material materialOf(ubyte block) {
	if (isDoor(block)) return Material.planks;
	if (isRail(block)) return Material.plain;
	switch (block) {
		case Block.grass: return Material.grass;
		case Block.dirt: return Material.dirt;
		case Block.stone: return Material.stone;
		case Block.cobblestone: return Material.cobble;
		case Block.wood: return Material.wood;
		case Block.leaves: return Material.leaves;
		case Block.sand: return Material.sand;
		case Block.planks: return Material.planks;
		case Block.snow: return Material.snow;
		case Block.coalOre: return Material.coalOre;
		case Block.ironOre: return Material.ironOre;
		case Block.redstoneOre: return Material.redstoneOre;
		case Block.craftingTable: return Material.planks;
		case Block.furnace: return Material.stone;
		case Block.redstoneBlock: return Material.metal;
		case Block.tnt, Block.tntPrimed, Block.tntFlash: return Material.cloth;
		case Block.goldOre: return Material.goldOre;
		case Block.diamondOre: return Material.diamondOre;
		case Block.stoneBricks: return Material.stoneBricks;
		case Block.mossyStoneBricks: return Material.mossyStoneBricks;
		case Block.mossyCobblestone: return Material.mossyCobble;
		case Block.bricks: return Material.bricks;
		case Block.sandstone: return Material.sandstone;
		case Block.gravel: return Material.gravel;
		case Block.obsidian: return Material.stone;
		case Block.ice: return Material.ice;
		case Block.ironBlock, Block.goldBlock, Block.diamondBlock: return Material.metal;
		case Block.birchWood: return Material.birchWood;
		case Block.spruceWood: return Material.wood;
		case Block.birchLeaves, Block.spruceLeaves: return Material.leaves;
		case Block.birchPlanks, Block.sprucePlanks, Block.treasureChest, Block.fence: return Material.planks;
		case Block.hay: return Material.hay;
		case Block.farmland: return Material.dirt;
		case Block.oakSapling, Block.birchSapling, Block.spruceSapling, Block.lilyPad: return Material.leaves;
		case Block.bookshelf: return Material.bookshelf;
		default:
			if (isWool(block) || isBed(block)) return Material.wool;
			if (isSlab(block) || isStairs(block)) return materialOf(wholeBlock(block));
			return Material.plain;
	}
}

struct VertexBuilder {
	Vertex* data;
	size_t length;
	size_t capacity;
	uint material; // of the vertices that are added

	@disable this(ref return scope VertexBuilder rhs);
	~this() {
		if (data !is null) free(data);
	}
	void clear() {
		length = 0;
	}
	void push(Vertex v) {
		if (length == capacity) {
			size_t n = capacity == 0 ? 4096 : capacity * 2;
			Vertex* d = cast(Vertex*) malloc(n * Vertex.sizeof);
			if (length > 0) memcpy(d, data, length * Vertex.sizeof);
			if (data !is null) free(data);
			data = d;
			capacity = n;
		}
		// the texture stays where the vertex was created, also if a model is turned afterwards
		v.tx = v.x;
		v.ty = v.y;
		v.tz = v.z;
		v.material = material;
		data[length++] = v;
	}
	const(Vertex)[] slice() {
		return data[0 .. length];
	}
}

// two triangles (counter clockwise seen from the front), corners a b c d clockwise seen from the front
void pushQuad(ref VertexBuilder out_, Vec3 a, Vec3 b, Vec3 c, Vec3 d, float r, float g, float bl) {
	out_.push(Vertex(a.x, a.y, a.z, r, g, bl));
	out_.push(Vertex(c.x, c.y, c.z, r, g, bl));
	out_.push(Vertex(b.x, b.y, b.z, r, g, bl));
	out_.push(Vertex(a.x, a.y, a.z, r, g, bl));
	out_.push(Vertex(d.x, d.y, d.z, r, g, bl));
	out_.push(Vertex(c.x, c.y, c.z, r, g, bl));
}

// axis aligned box
void pushBox(ref VertexBuilder out_, Vec3 lo, Vec3 hi, float r, float g, float b) {
	Vec3 p000 = Vec3(lo.x, lo.y, lo.z), p100 = Vec3(hi.x, lo.y, lo.z), p010 = Vec3(lo.x, hi.y, lo.z), p110 = Vec3(hi.x, hi.y, lo.z);
	Vec3 p001 = Vec3(lo.x, lo.y, hi.z), p101 = Vec3(hi.x, lo.y, hi.z), p011 = Vec3(lo.x, hi.y, hi.z), p111 = Vec3(hi.x, hi.y, hi.z);
	pushQuad(out_, p100, p101, p111, p110, r, g, b); // +x
	pushQuad(out_, p001, p000, p010, p011, r, g, b); // -x
	pushQuad(out_, p010, p110, p111, p011, r, g, b); // +y
	pushQuad(out_, p000, p001, p101, p100, r, g, b); // -y
	pushQuad(out_, p001, p011, p111, p101, r, g, b); // +z
	pushQuad(out_, p000, p100, p110, p010, r, g, b); // -z
}

// small color variation per block so that the surfaces are not flat
private float variation(int x, int y, int z) {
	uint h = hash2(x * 31 + y * 7, z, 777);
	return 0.92f + 0.16f * ((h & 1023) / 1023.0f);
}

// the six faces: normal n and tangents u, v with u x v = n, so that p00, p10, p11, p01 are counter clockwise seen from outside
private struct FaceDef {
	int[3] n, u, v;
}
private static immutable FaceDef[6] faces = [
	FaceDef([1, 0, 0], [0, 1, 0], [0, 0, 1]),
	FaceDef([-1, 0, 0], [0, 0, 1], [0, 1, 0]),
	FaceDef([0, 1, 0], [0, 0, 1], [1, 0, 0]),
	FaceDef([0, -1, 0], [1, 0, 0], [0, 0, 1]),
	FaceDef([0, 0, 1], [1, 0, 0], [0, 1, 0]),
	FaceDef([0, 0, -1], [0, 1, 0], [1, 0, 0]),
];

private static immutable float[4] aoLevels = [0.38f, 0.60f, 0.80f, 1.0f];

private ushort lightValue(int sum, int samples) {
	return cast(ushort) (sum * 65535 / (15 * samples));
}

// water surfaces are a bit below the top of the block
private enum float waterTop = 14.0f / 16.0f;

// how many blocks of water are on top of each other from y downwards
private int waterDepth(ref World world, int x, int y, int z) {
	int n = 0;
	while (n < 12 && world.getBlock(x, y - n, z) == Block.water) n++;
	return n;
}

private void meshWater(ref World world, ref LightEngine light, int lx, int y, int lz, int wx, int wz, ref VertexBuilder out_) {
	bool surface = world.getBlock(wx, y + 1, wz) != Block.water;
	// depth of the water at the corners of the top, the average of the four columns that meet there, so that
	// the color changes smoothly towards the shore
	float[4] depths = 1;
	if (surface) {
		foreach (i; 0 .. 4) {
			int sum = 0;
			foreach (j; 0 .. 4) sum += waterDepth(world, wx - 1 + (i & 1) + (j & 1), y, wz - 1 + (i >> 1) + (j >> 1));
			depths[i] = sum * 0.25f;
		}
	}
	float r = blockColors[Block.water][0], g = blockColors[Block.water][1], b = blockColors[Block.water][2];
	foreach (ref f; faces) {
		ubyte n = world.getBlock(wx + f.n[0], y + f.n[1], wz + f.n[2]);
		if (n == Block.water || isOpaqueCube(n) || (y == 0 && f.n[1] < 0)) continue;
		ushort sky = lightValue(light.skyAt(lx + f.n[0], y + f.n[1], lz + f.n[2]), 1);
		ushort glow = lightValue(light.blockAt(lx + f.n[0], y + f.n[1], lz + f.n[2]), 1);
		static immutable int[6] order = [0, 1, 2, 0, 2, 3];
		foreach (corner; order) {
			int su = (corner == 1 || corner == 2) ? 1 : 0;
			int sv = corner >= 2 ? 1 : 0;
			int oy = (f.n[1] > 0 ? 1 : 0) + su * f.u[1] + sv * f.v[1];
			float py = y + (oy == 1 && surface ? waterTop : cast(float) oy);
			float px = wx + (f.n[0] > 0 ? 1 : 0) + su * f.u[0] + sv * f.v[0];
			float pz = wz + (f.n[2] > 0 ? 1 : 0) + su * f.u[2] + sv * f.v[2];
			float depth = f.n[1] > 0 ? depths[(px > wx ? 1 : 0) + (pz > wz ? 2 : 0)] : 1;
			out_.push(Vertex(px, py, pz, r, g, b, -(1 + depth), sky, glow));
		}
	}
}

// are these four blocks the surface of a lake of lava, of which nothing but the top can be seen
private bool lavaSquare(ref World world, int x, int y, int z) {
	foreach (i; 0 .. 4) {
		int bx = x + (i & 1), bz = z + (i >> 1);
		if (world.getBlock(bx, y, bz) != Block.lava || isOpaqueCube(world.getBlock(bx, y + 1, bz))) return false;
		if (y > 0 && !isOpaqueCube(world.getBlock(bx, y - 1, bz))) return false;
		foreach (ref step; sideSteps) {
			if (!isOpaqueCube(world.getBlock(bx + step[0], y, bz + step[1]))) return false;
		}
	}
	return true;
}

// out_ gets the opaque triangles, water the transparent ones, lamps what glows (for the path tracer). Also updates the light
// of the chunk
void meshChunk(ref World world, Chunk* chunk, ref LightEngine light, ref VertexBuilder out_, ref VertexBuilder water, ref List!Light lamps) {
	out_.clear();
	water.clear();
	lamps.clear();
	light.compute(world, chunk);
	int ox = chunk.cx * chunkSize;
	int oz = chunk.cz * chunkSize;
	foreach (y; 0 .. chunkHeight) {
		foreach (z; 0 .. chunkSize) {
			foreach (x; 0 .. chunkSize) {
				ubyte b = chunk.get(x, y, z);
				if (b == Block.air) continue;
				int wx = ox + x, wz = oz + z;
				if (b == Block.water) {
					meshWater(world, light, x, y, z, wx, wz, water);
					continue;
				}
				if (hasModel(b)) {
					meshModel(world, light, b, wx, y, wz, x, z, out_, lamps);
					continue;
				}
				bool emissive = blockEmissive[b];
				out_.material = materialOf(b);
				float v = variation(wx, y, wz);
				float r = blockColors[b][0] * v, g = blockColors[b][1] * v, bl = blockColors[b][2] * v;
				// emissive blocks are marked with negative colors
				if (emissive) {
					r = -blockColors[b][0];
					g = -blockColors[b][1];
					bl = -blockColors[b][2];
				}
				uint open = 0; // faces that can be seen, only used for lamps
				foreach (side, ref f; faces) {
					int nx = wx + f.n[0], ny = y + f.n[1], nz = wz + f.n[2];
					if (isOpaqueCube(world.getBlock(nx, ny, nz))) continue;
					if (y == 0 && f.n[1] < 0) continue;
					open |= 1 << side;
					// corners p(su, sv) and their ambient occlusion
					float[4] ao;
					ushort[4] sky, glow;
					Vec3[4] p;
					int lx = x + f.n[0], lz = z + f.n[2];
					foreach (corner; 0 .. 4) {
						int su = (corner == 1 || corner == 2) ? 1 : 0;
						int sv = corner >= 2 ? 1 : 0;
						float px = wx + (f.n[0] > 0 ? 1 : 0) + su * f.u[0] + sv * f.v[0];
						float py = y + (f.n[1] > 0 ? 1 : 0) + su * f.u[1] + sv * f.v[1];
						float pz = wz + (f.n[2] > 0 ? 1 : 0) + su * f.u[2] + sv * f.v[2];
						p[corner] = Vec3(px, py, pz);
						if (emissive) {
							ao[corner] = 1.0f;
							sky[corner] = 65535;
							glow[corner] = 65535;
							continue;
						}
						int eu = su ? 1 : -1, ev = sv ? 1 : -1;
						bool s1 = isOpaqueCube(world.getBlock(nx + eu * f.u[0], ny + eu * f.u[1], nz + eu * f.u[2]));
						bool s2 = isOpaqueCube(world.getBlock(nx + ev * f.v[0], ny + ev * f.v[1], nz + ev * f.v[2]));
						bool c = isOpaqueCube(world.getBlock(nx + eu * f.u[0] + ev * f.v[0], ny + eu * f.u[1] + ev * f.v[1], nz + eu * f.u[2] + ev * f.v[2]));
						int level = (s1 && s2) ? 0 : 3 - ((s1 ? 1 : 0) + (s2 ? 1 : 0) + (c ? 1 : 0));
						ao[corner] = aoLevels[level];
						// smooth light: average of the open voxels that touch the corner
						int skySum = light.skyAt(lx, ny, lz), blockSum = light.blockAt(lx, ny, lz), samples = 1;
						void sample(int ox_, int oy_, int oz_) {
							if (blocksLight(world.getBlock(nx + ox_, ny + oy_, nz + oz_))) return;
							skySum += light.skyAt(lx + ox_, ny + oy_, lz + oz_);
							blockSum += light.blockAt(lx + ox_, ny + oy_, lz + oz_);
							samples++;
						}
						int[3] du, dv;
						du = [eu * f.u[0], eu * f.u[1], eu * f.u[2]];
						dv = [ev * f.v[0], ev * f.v[1], ev * f.v[2]];
						sample(du[0], du[1], du[2]);
						sample(dv[0], dv[1], dv[2]);
						if (!(s1 && s2)) sample(du[0] + dv[0], du[1] + dv[1], du[2] + dv[2]);
						sky[corner] = lightValue(skySum, samples);
						glow[corner] = lightValue(blockSum, samples);
					}
					// split along the diagonal that gives the smoother result
					int[6] order;
					if (ao[0] + ao[2] > ao[1] + ao[3]) {
						order = [0, 1, 2, 0, 2, 3];
					} else {
						order = [1, 2, 3, 1, 3, 0];
					}
					foreach (k; 0 .. 6) {
						int i = order[k];
						out_.push(Vertex(p[i].x, p[i].y, p[i].z, r, g, bl, ao[i], sky[i], glow[i]));
					}
				}
				if (emissive) {
					Light l;
					float size = 16;
					if (b == Block.lava && lavaSquare(world, wx & ~1, y, wz & ~1)) {
						// one lamp for four blocks of a lake
						if ((x & 1) || (z & 1)) continue;
						size = 31.5f; // (the largest that a lamp can be)
						open = 1 << 2;
					}
					if (makeLight(l, Vec3(wx, y, wz), [0, 0, 0], [size, 16, size], [-r, -g, -bl], open)) lamps.add(l);
				}
			}
		}
	}
}

// wires run to every redstone part, the other parts only reach out to wires. Panes of glass join, fences also reach to walls
private uint connectionsOf(ref World world, ubyte block, int x, int y, int z) {
	bool wire = block == Block.wireOff || block == Block.wireOn;
	bool connects(int nx, int ny, int nz) {
		ubyte n = world.getBlock(nx, ny, nz);
		if (block == Block.glass) return n == Block.glass;
		if (block == Block.fence) return n == Block.fence || (isOpaqueCube(n) && !isLeaves(n));
		return wire ? isRedstonePart(n) : n == Block.wireOff || n == Block.wireOn;
	}
	uint c = 0;
	if (connects(x - 1, y, z)) c |= connectWest;
	if (connects(x + 1, y, z)) c |= connectEast;
	if (connects(x, y, z - 1)) c |= connectNorth;
	if (connects(x, y, z + 1)) c |= connectSouth;
	if ((wire || block == Block.glass) && connects(x, y + 1, z)) c |= connectUp;
	if (block == Block.glass && connects(x, y - 1, z)) c |= connectDown;
	return c;
}

// the corners of the faces of a box (bit 0/1/2: x/y/z), clockwise seen from the front like in pushBox.
// Order: +x -x +y -y +z -z
private static immutable int[4][6] boxFaces = [
	[1, 5, 7, 3], [4, 0, 2, 6], [2, 3, 7, 6], [0, 4, 5, 1], [4, 6, 7, 5], [0, 1, 3, 2],
];

private void meshModel(ref World world, ref LightEngine light, ubyte block, int x, int y, int z, int lx, int lz, ref VertexBuilder out_, ref List!Light lamps) {
	ModelBox[maxModelBoxes] boxes;
	int count = blockModel(block, connectionsOf(world, block, x, y, z), boxes);
	float v = variation(x, y, z);
	bool solid = blocksLight(block);
	out_.material = materialOf(block);
	foreach (ref box; boxes[0 .. count]) {
		// emissive parts are marked with negative colors
		float k = box.emissive ? -1.0f : v;
		float r = box.color[0] * k, g = box.color[1] * k, b = box.color[2] * k;
		uint open = 0;
		foreach (f; 0 .. 6) {
			// faces on the border of the voxel are invisible if a full block is next to them
			int axis = f / 2;
			bool positive = (f & 1) == 0;
			if (!box.rotated() && (positive ? box.hi[axis] >= 16 : box.lo[axis] <= 0)) {
				int[3] n = [x, y, z];
				n[axis] += positive ? 1 : -1;
				if (isOpaqueCube(world.getBlock(n[0], n[1], n[2]))) continue;
			}
			open |= 1 << f;
			Vec3[4] p;
			foreach (i; 0 .. 4) {
				float[3] c = box.corner(boxFaces[f][i]);
				p[i] = Vec3(x + c[0], y + c[1], z + c[2]);
			}
			// lit by the voxel in front of the face or its own one
			int[3] d = [0, 0, 0];
			d[axis] = positive ? 1 : -1;
			int sky = light.skyAt(lx + d[0], y + d[1], lz + d[2]), glow = light.blockAt(lx + d[0], y + d[1], lz + d[2]);
			if (light.skyAt(lx, y, lz) > sky) sky = light.skyAt(lx, y, lz);
			if (light.blockAt(lx, y, lz) > glow) glow = light.blockAt(lx, y, lz);
			// the voxel of a slab or of stairs is dark, the light comes from above into its open half
			if (solid) {
				if (light.skyAt(lx, y + 1, lz) > sky) sky = light.skyAt(lx, y + 1, lz);
				if (light.blockAt(lx, y + 1, lz) > glow) glow = light.blockAt(lx, y + 1, lz);
			}
			size_t first = out_.length;
			pushQuad(out_, p[0], p[1], p[2], p[3], r, g, b);
			foreach (i; first .. out_.length) {
				out_.data[i].sky = lightValue(sky, 1);
				out_.data[i].blockLight = lightValue(glow, 1);
			}
		}
		// (what is turned is only found by chance)
		Light l;
		if (box.emissive && !box.rotated() && makeLight(l, Vec3(x, y, z), box.lo, box.hi, box.color, open)) lamps.add(l);
	}
}

// a box of a model in its own coordinates (facing -z, feet at 0), turned by angle around the x axis
// through the joint at height pivot
private void limb(ref VertexBuilder out_, Material material, Vec3 lo, Vec3 hi, float[3] color, float pivot = 0, float angle = 0) {
	import core.stdc.math : sinf, cosf;
	out_.material = material;
	size_t start = out_.length;
	pushBox(out_, lo, hi, color[0], color[1], color[2]);
	if (angle == 0) return;
	float s = sinf(angle), c = cosf(angle);
	foreach (i; start .. out_.length) {
		Vertex* v = &out_.data[i];
		float y = v.y - pivot, z = v.z;
		v.y = pivot + y * c - z * s;
		v.z = y * s + z * c;
	}
}

private void cow(ref VertexBuilder out_, uint look, float phase, float swing) {
	enum float[3] white = [0.88f, 0.86f, 0.82f], pink = [0.85f, 0.58f, 0.52f], horn = [0.82f, 0.78f, 0.66f], black = [0.05f, 0.05f, 0.05f];
	static immutable float[3][3] coats = [[0.32f, 0.19f, 0.10f], [0.12f, 0.11f, 0.11f], [0.55f, 0.34f, 0.18f]];
	float[3] coat = coats[look % 3];
	legs(out_, Material.skin, coat, 0.33f, -0.36f, 0.42f, 0.19f, 0.55f, phase, swing);
	limb(out_, Material.skin, Vec3(-0.36f, 0.52f, -0.52f), Vec3(0.36f, 1.16f, 0.60f), coat);
	// patches
	limb(out_, Material.skin, Vec3(-0.365f, 0.72f, -0.10f), Vec3(0.365f, 1.165f, 0.26f), white);
	limb(out_, Material.skin, Vec3(-0.365f, 0.515f, -0.46f), Vec3(0.365f, 0.70f, -0.16f), white);
	limb(out_, Material.skin, Vec3(-0.12f, 0.44f, 0.26f), Vec3(0.12f, 0.52f, 0.50f), pink);
	limb(out_, Material.skin, Vec3(-0.21f, 0.92f, -0.86f), Vec3(0.21f, 1.32f, -0.48f), coat);
	limb(out_, Material.skin, Vec3(-0.07f, 1.02f, -0.865f), Vec3(0.07f, 1.325f, -0.60f), white);
	limb(out_, Material.skin, Vec3(-0.16f, 0.90f, -0.90f), Vec3(0.16f, 1.04f, -0.80f), pink);
	foreach (x; cast(float[2]) [-0.27f, 0.20f]) limb(out_, Material.plain, Vec3(x, 1.24f, -0.68f), Vec3(x + 0.07f, 1.42f, -0.61f), horn);
	foreach (x; cast(float[2]) [-0.19f, 0.11f]) limb(out_, Material.plain, Vec3(x, 1.14f, -0.865f), Vec3(x + 0.08f, 1.21f, -0.86f), black);
	limb(out_, Material.hair, Vec3(-0.03f, 0.62f, 0.60f), Vec3(0.03f, 1.10f, 0.65f), coat);
}

private void skeleton(ref VertexBuilder out_, float phase, float swing) {
	import core.stdc.math : sinf;
	enum float[3] bone = [0.80f, 0.79f, 0.72f], dark = [0.10f, 0.09f, 0.09f], wood = [0.42f, 0.26f, 0.12f], cord = [0.85f, 0.85f, 0.86f];
	float a = sinf(phase) * 0.75f * swing;
	foreach (side; 0 .. 2) {
		float x = side == 0 ? -0.17f : 0.07f;
		limb(out_, Material.plain, Vec3(x, 0, -0.05f), Vec3(x + 0.10f, 0.75f, 0.05f), bone, 0.75f, side == 0 ? a : -a);
	}
	limb(out_, Material.plain, Vec3(-0.18f, 0.72f, -0.08f), Vec3(0.18f, 0.82f, 0.08f), bone);
	limb(out_, Material.plain, Vec3(-0.05f, 0.82f, -0.04f), Vec3(0.05f, 1.38f, 0.05f), bone);
	// ribs
	foreach (i; 0 .. 4) limb(out_, Material.plain, Vec3(-0.21f, 0.92f + i * 0.12f, -0.11f), Vec3(0.21f, 0.98f + i * 0.12f, 0.11f), bone);
	foreach (side; 0 .. 2) {
		float x = side == 0 ? -0.33f : 0.23f;
		limb(out_, Material.plain, Vec3(x, 0.70f, -0.05f), Vec3(x + 0.10f, 1.36f, 0.05f), bone, 1.30f, 1.45f + (side == 0 ? a : -a) * 0.08f);
	}
	limb(out_, Material.plain, Vec3(-0.21f, 1.38f, -0.21f), Vec3(0.21f, 1.80f, 0.21f), bone);
	foreach (x; cast(float[2]) [-0.14f, 0.04f]) limb(out_, Material.plain, Vec3(x, 1.57f, -0.215f), Vec3(x + 0.10f, 1.65f, -0.21f), dark);
	limb(out_, Material.plain, Vec3(-0.12f, 1.43f, -0.215f), Vec3(0.12f, 1.47f, -0.21f), dark);
	limb(out_, Material.plain, Vec3(-0.03f, 1.50f, -0.215f), Vec3(0.03f, 1.54f, -0.21f), dark);
	// the bow, upright in front of the hands
	foreach (i; 0 .. 5) {
		float y = 0.93f + i * 0.15f, z = -0.80f + (i == 2 ? 0 : i == 1 || i == 3 ? 0.04f : 0.12f);
		limb(out_, Material.plain, Vec3(0.25f, y, z), Vec3(0.29f, y + 0.16f, z + 0.05f), wood);
	}
	limb(out_, Material.plain, Vec3(0.265f, 0.95f, -0.64f), Vec3(0.275f, 1.66f, -0.63f), cord);
}

private void spider(ref VertexBuilder out_, float phase, float swing) {
	import core.stdc.math : sinf;
	enum float[3] body_ = [0.13f, 0.11f, 0.10f], leg = [0.18f, 0.14f, 0.12f], eye = [0.75f, 0.05f, 0.04f];
	limb(out_, Material.wool, Vec3(-0.34f, 0.30f, 0.12f), Vec3(0.34f, 0.80f, 0.86f), body_);
	limb(out_, Material.wool, Vec3(-0.20f, 0.34f, -0.22f), Vec3(0.20f, 0.66f, 0.14f), leg);
	limb(out_, Material.wool, Vec3(-0.24f, 0.32f, -0.62f), Vec3(0.24f, 0.74f, -0.20f), body_);
	foreach (i; 0 .. 4) {
		float x = -0.19f + i * 0.10f;
		limb(out_, Material.plain, Vec3(x, 0.55f, -0.63f), Vec3(x + 0.07f, 0.62f, -0.62f), eye);
		if (i == 1 || i == 2) limb(out_, Material.plain, Vec3(x, 0.66f, -0.63f), Vec3(x + 0.05f, 0.70f, -0.62f), eye);
	}
	// four legs on each side: up to the knee and down again
	foreach (i; 0 .. 8) {
		float side = i < 4 ? -1 : 1, z = -0.17f + (i & 3) * 0.10f, spread = ((i & 3) - 1.5f) * 0.26f;
		float step = sinf(phase * 2 + i * 1.7f) * 0.10f * swing;
		void part(float x0, float x1, float y0, float y1, float dz) {
			float a = side < 0 ? -x1 : x0, b = side < 0 ? -x0 : x1;
			limb(out_, Material.plain, Vec3(a, y0, z + dz), Vec3(b, y1, z + dz + 0.07f), leg);
		}
		part(0.18f, 0.48f, 0.48f, 0.56f, spread * 0.4f + step * 0.5f);
		part(0.45f, 0.72f, 0.55f, 0.63f, spread * 0.8f + step);
		part(0.69f, 0.76f, 0.24f, 0.60f, spread * 1.1f + step);
		part(0.74f, 0.81f, 0.0f, 0.28f, spread * 1.3f + step);
	}
}

private void creeper(ref VertexBuilder out_, float phase, float swing) {
	import core.stdc.math : sinf;
	enum float[3] green = [0.26f, 0.60f, 0.22f], dark = [0.17f, 0.42f, 0.15f], black = [0.03f, 0.04f, 0.03f];
	float a = sinf(phase * 1.4f) * 0.6f * swing;
	foreach (i; 0 .. 4) {
		float x = (i & 1) ? 0.01f : -0.23f, z = (i & 2) ? 0.10f : -0.32f;
		size_t start = out_.length;
		limb(out_, Material.leaves, Vec3(x, 0, -0.11f), Vec3(x + 0.22f, 0.34f, 0.11f), dark, 0.34f, ((i & 1) ^ (i >> 1)) ? a : -a);
		foreach (k; start .. out_.length) out_.data[k].z += z + 0.11f;
	}
	limb(out_, Material.leaves, Vec3(-0.22f, 0.32f, -0.13f), Vec3(0.22f, 1.10f, 0.13f), green);
	limb(out_, Material.leaves, Vec3(-0.25f, 1.10f, -0.25f), Vec3(0.25f, 1.60f, 0.25f), green);
	foreach (x; cast(float[2]) [-0.18f, 0.06f]) limb(out_, Material.plain, Vec3(x, 1.36f, -0.256f), Vec3(x + 0.12f, 1.48f, -0.25f), black);
	limb(out_, Material.plain, Vec3(-0.06f, 1.20f, -0.256f), Vec3(0.06f, 1.38f, -0.25f), black);
	foreach (x; cast(float[2]) [-0.12f, 0.06f]) limb(out_, Material.plain, Vec3(x, 1.15f, -0.256f), Vec3(x + 0.06f, 1.30f, -0.25f), black);
}

private void arrow(ref VertexBuilder out_) {
	enum float[3] wood = [0.50f, 0.34f, 0.16f], iron = [0.60f, 0.60f, 0.63f], feather = [0.92f, 0.92f, 0.93f];
	limb(out_, Material.plain, Vec3(-0.015f, -0.015f, -0.30f), Vec3(0.015f, 0.015f, 0.32f), wood);
	limb(out_, Material.plain, Vec3(-0.035f, -0.035f, -0.40f), Vec3(0.035f, 0.035f, -0.30f), iron);
	limb(out_, Material.plain, Vec3(-0.07f, -0.006f, 0.18f), Vec3(0.07f, 0.006f, 0.32f), feather);
	limb(out_, Material.plain, Vec3(-0.006f, -0.07f, 0.18f), Vec3(0.006f, 0.07f, 0.32f), feather);
}

private void human(ref VertexBuilder out_, uint look, float phase, float swing, bool zombie = false) {
	import core.stdc.math : sinf;
	static immutable float[3][4] skins = [[0.87f, 0.68f, 0.52f], [0.72f, 0.50f, 0.33f], [0.45f, 0.29f, 0.18f], [0.93f, 0.76f, 0.63f]];
	static immutable float[3][6] shirts = [[0.70f, 0.12f, 0.10f], [0.10f, 0.45f, 0.20f], [0.12f, 0.25f, 0.65f], [0.85f, 0.65f, 0.10f], [0.55f, 0.20f, 0.55f], [0.85f, 0.85f, 0.82f]];
	static immutable float[3][4] trousers = [[0.12f, 0.17f, 0.40f], [0.20f, 0.20f, 0.22f], [0.35f, 0.25f, 0.14f], [0.45f, 0.42f, 0.32f]];
	static immutable float[3][4] hairs = [[0.10f, 0.07f, 0.04f], [0.35f, 0.18f, 0.06f], [0.80f, 0.60f, 0.22f], [0.45f, 0.45f, 0.46f]];
	float[3] skin = skins[look % 4], shirt = shirts[(look >> 4) % 6], pants = trousers[(look >> 8) % 4], hair = hairs[(look >> 12) % 4];
	enum float[3] shoe = [0.13f, 0.09f, 0.06f], mouth = [0.45f, 0.18f, 0.15f];
	float[3] white = [0.92f, 0.92f, 0.92f], eye = [0.10f, 0.14f, 0.30f];
	if (zombie) {
		skin = [0.30f, 0.50f, 0.26f];
		shirt = [0.13f, 0.38f, 0.40f];
		pants = [0.20f, 0.18f, 0.38f];
		hair = [0.16f, 0.28f, 0.14f];
		white = [0.05f, 0.05f, 0.05f];
		eye = [0.45f, 0.05f, 0.04f];
	}
	float a = sinf(phase) * 0.75f * swing;
	// legs, one forward and one back
	foreach (side; 0 .. 2) {
		float x = side == 0 ? -0.23f : 0.01f, angle = side == 0 ? a : -a;
		limb(out_, Material.cloth, Vec3(x, 0.12f, -0.11f), Vec3(x + 0.22f, 0.75f, 0.11f), pants, 0.75f, angle);
		limb(out_, Material.plain, Vec3(x - 0.005f, 0.0f, -0.14f), Vec3(x + 0.225f, 0.12f, 0.115f), shoe, 0.75f, angle);
	}
	limb(out_, Material.cloth, Vec3(-0.24f, 0.75f, -0.13f), Vec3(0.24f, 1.38f, 0.13f), shirt);
	// arms swing against the legs: sleeve and hand
	foreach (side; 0 .. 2) {
		float x = side == 0 ? -0.40f : 0.24f, angle = side == 0 ? -a : a;
		if (zombie) angle = 1.45f + angle * 0.12f; // stretched out to the front
		limb(out_, Material.cloth, Vec3(x, 1.00f, -0.09f), Vec3(x + 0.16f, 1.38f, 0.09f), shirt, 1.30f, angle);
		limb(out_, Material.skin, Vec3(x + 0.01f, 0.73f, -0.08f), Vec3(x + 0.15f, 1.00f, 0.08f), skin, 1.30f, angle);
	}
	// head, hair on top and at the back, face in front
	limb(out_, Material.skin, Vec3(-0.22f, 1.38f, -0.22f), Vec3(0.22f, 1.80f, 0.22f), skin);
	limb(out_, Material.hair, Vec3(-0.235f, 1.72f, -0.235f), Vec3(0.235f, 1.84f, 0.235f), hair);
	limb(out_, Material.hair, Vec3(-0.235f, 1.46f, 0.12f), Vec3(0.235f, 1.72f, 0.235f), hair);
	foreach (side; 0 .. 2) {
		float x = side == 0 ? -0.14f : 0.04f;
		limb(out_, Material.plain, Vec3(x, 1.57f, -0.225f), Vec3(x + 0.10f, 1.63f, -0.22f), white);
		limb(out_, Material.plain, Vec3(x + (side == 0 ? 0.05f : 0.0f), 1.57f, -0.23f), Vec3(x + (side == 0 ? 0.10f : 0.05f), 1.63f, -0.225f), eye);
	}
	limb(out_, Material.plain, Vec3(-0.07f, 1.46f, -0.225f), Vec3(0.07f, 1.49f, -0.22f), mouth);
}

// four legs that move in pairs, from the ground up to height
private void legs(ref VertexBuilder out_, Material material, float[3] color, float x, float front, float back, float width, float height, float phase, float swing) {
	import core.stdc.math : sinf;
	float a = sinf(phase * 1.4f) * 0.6f * swing;
	foreach (i; 0 .. 4) {
		float px = (i & 1) ? x - width : -x, pz = (i & 2) ? back : front;
		float angle = ((i & 1) ^ (i >> 1)) ? a : -a;
		// swinging around the hip, which is at z = pz
		size_t start = out_.length;
		limb(out_, material, Vec3(px, 0, -width * 0.5f), Vec3(px + width, height, width * 0.5f), color, height, angle);
		foreach (k; start .. out_.length) out_.data[k].z += pz;
	}
}

private void sheep(ref VertexBuilder out_, uint look, float phase, float swing) {
	static immutable float[3][4] wools = [[0.90f, 0.90f, 0.86f], [0.88f, 0.86f, 0.80f], [0.30f, 0.25f, 0.22f], [0.62f, 0.60f, 0.58f]];
	float[3] wool = wools[look % 8 < 5 ? 0 : (look % 8) - 4];
	enum float[3] skin = [0.62f, 0.48f, 0.38f], black = [0.05f, 0.05f, 0.05f];
	legs(out_, Material.skin, skin, 0.27f, -0.27f, 0.30f, 0.16f, 0.45f, phase, swing);
	limb(out_, Material.wool, Vec3(-0.34f, 0.40f, -0.42f), Vec3(0.34f, 1.00f, 0.50f), wool);
	limb(out_, Material.skin, Vec3(-0.18f, 0.72f, -0.72f), Vec3(0.18f, 1.10f, -0.42f), skin);
	limb(out_, Material.wool, Vec3(-0.20f, 0.98f, -0.66f), Vec3(0.20f, 1.16f, -0.40f), wool);
	foreach (x; cast(float[2]) [-0.14f, 0.07f]) limb(out_, Material.plain, Vec3(x, 0.94f, -0.725f), Vec3(x + 0.07f, 1.00f, -0.72f), black);
}

private void pig(ref VertexBuilder out_, float phase, float swing) {
	enum float[3] pink = [0.93f, 0.60f, 0.58f], dark = [0.75f, 0.40f, 0.42f], black = [0.08f, 0.04f, 0.04f];
	legs(out_, Material.skin, dark, 0.27f, -0.27f, 0.28f, 0.17f, 0.32f, phase, swing);
	limb(out_, Material.skin, Vec3(-0.31f, 0.28f, -0.42f), Vec3(0.31f, 0.80f, 0.46f), pink);
	limb(out_, Material.skin, Vec3(-0.25f, 0.42f, -0.76f), Vec3(0.25f, 0.92f, -0.42f), pink);
	limb(out_, Material.skin, Vec3(-0.13f, 0.50f, -0.83f), Vec3(0.13f, 0.66f, -0.76f), dark);
	foreach (x; cast(float[2]) [-0.19f, 0.11f]) {
		limb(out_, Material.plain, Vec3(x, 0.72f, -0.765f), Vec3(x + 0.08f, 0.79f, -0.76f), black);
		limb(out_, Material.skin, Vec3(x - 0.02f, 0.92f, -0.60f), Vec3(x + 0.10f, 1.00f, -0.50f), dark);
	}
	limb(out_, Material.skin, Vec3(-0.04f, 0.62f, 0.46f), Vec3(0.04f, 0.70f, 0.56f), dark);
}

private void chicken(ref VertexBuilder out_, float phase, float swing) {
	import core.stdc.math : sinf, fabsf;
	enum float[3] white = [0.94f, 0.94f, 0.90f], yellow = [0.95f, 0.65f, 0.10f], red = [0.80f, 0.10f, 0.08f], black = [0.05f, 0.05f, 0.05f];
	float a = sinf(phase * 2.2f) * 0.8f * swing;
	foreach (side; 0 .. 2) {
		float x = side == 0 ? -0.11f : 0.05f;
		limb(out_, Material.plain, Vec3(x, 0.0f, -0.03f), Vec3(x + 0.06f, 0.27f, 0.03f), yellow, 0.27f, side == 0 ? a : -a);
		float w = side == 0 ? -0.23f : 0.17f;
		float flap = fabsf(sinf(phase * 3)) * 0.05f * swing;
		limb(out_, Material.wool, Vec3(w - (side == 0 ? flap : 0), 0.33f + flap, -0.12f), Vec3(w + 0.06f + (side == 1 ? flap : 0), 0.52f + flap, 0.18f), white);
	}
	limb(out_, Material.wool, Vec3(-0.17f, 0.25f, -0.18f), Vec3(0.17f, 0.55f, 0.24f), white);
	limb(out_, Material.wool, Vec3(-0.10f, 0.45f, -0.30f), Vec3(0.10f, 0.75f, -0.12f), white);
	limb(out_, Material.plain, Vec3(-0.07f, 0.55f, -0.40f), Vec3(0.07f, 0.62f, -0.30f), yellow);
	limb(out_, Material.plain, Vec3(-0.03f, 0.48f, -0.34f), Vec3(0.03f, 0.55f, -0.30f), red);
	limb(out_, Material.plain, Vec3(-0.03f, 0.75f, -0.26f), Vec3(0.03f, 0.81f, -0.16f), red);
	foreach (x; cast(float[2]) [-0.105f, 0.085f]) limb(out_, Material.plain, Vec3(x, 0.65f, -0.25f), Vec3(x + 0.02f, 0.69f, -0.21f), black);
}

// an open box on wheels
private void minecart(ref VertexBuilder out_) {
	enum float[3] light = [0.55f, 0.56f, 0.60f], dark = [0.28f, 0.28f, 0.31f], wheel = [0.16f, 0.16f, 0.18f];
	enum float w = 0.42f, l = 0.55f, t = 0.06f;
	limb(out_, Material.metal, Vec3(-w, 0.10f, -l), Vec3(w, 0.18f, l), dark);
	limb(out_, Material.metal, Vec3(-w, 0.18f, -l), Vec3(-w + t, 0.62f, l), light);
	limb(out_, Material.metal, Vec3(w - t, 0.18f, -l), Vec3(w, 0.62f, l), light);
	limb(out_, Material.metal, Vec3(-w + t, 0.18f, -l), Vec3(w - t, 0.62f, -l + t), light);
	limb(out_, Material.metal, Vec3(-w + t, 0.18f, l - t), Vec3(w - t, 0.62f, l), light);
	// a rim around the top and bands at the corners
	limb(out_, Material.metal, Vec3(-w - 0.02f, 0.62f, -l - 0.02f), Vec3(-w + t, 0.67f, l + 0.02f), dark);
	limb(out_, Material.metal, Vec3(w - t, 0.62f, -l - 0.02f), Vec3(w + 0.02f, 0.67f, l + 0.02f), dark);
	limb(out_, Material.metal, Vec3(-w + t, 0.62f, -l - 0.02f), Vec3(w - t, 0.67f, -l + t), dark);
	limb(out_, Material.metal, Vec3(-w + t, 0.62f, l - t), Vec3(w - t, 0.67f, l + 0.02f), dark);
	foreach (i; 0 .. 4) {
		float x = (i & 1) ? w - 0.10f : -w + 0.02f, z = (i & 2) ? 0.34f : -0.34f;
		limb(out_, Material.metal, Vec3(x, -0.02f, z - 0.09f), Vec3(x + 0.08f, 0.16f, z + 0.09f), wheel);
	}
}

// a small copy of a block, or the picture of the item with some thickness
private void droppedItem(ref VertexBuilder out_, ubyte item) {
	if (isBlockItem(item)) {
		enum float size = 0.25f;
		out_.material = materialOf(item);
		size_t start = out_.length;
		if (hasModel(item)) {
			ModelBox[maxModelBoxes] boxes;
			int count = blockModel(item, item == Block.wireOff ? connectWest | connectEast | connectNorth | connectSouth : item == Block.fence ? connectWest | connectEast : 0, boxes);
			foreach (ref box; boxes[0 .. count]) {
				float k = box.emissive ? -1.0f : 1.0f;
				foreach (f; 0 .. 6) {
					Vec3[4] p;
					foreach (i; 0 .. 4) {
						float[3] c = box.corner(boxFaces[f][i]);
						p[i] = Vec3(c[0], c[1], c[2]);
					}
					pushQuad(out_, p[0], p[1], p[2], p[3], box.color[0] * k, box.color[1] * k, box.color[2] * k);
				}
			}
		} else {
			float k = blockEmissive[item] ? -1.0f : 1.0f;
			pushBox(out_, Vec3(0, 0, 0), Vec3(1, 1, 1), blockColors[item][0] * k, blockColors[item][1] * k, blockColors[item][2] * k);
		}
		foreach (ref v; out_.data[start .. out_.length]) {
			v.x = (v.x - 0.5f) * size;
			v.y *= size;
			v.z = (v.z - 0.5f) * size;
		}
		return;
	}
	enum float pixel = 0.4f / 16;
	foreach (y; 0 .. 16) {
		// neighbouring pixels of about the same color become one box
		int start = 0;
		uint current = itemPixel(item, 0, y);
		foreach (x; 1 .. 17) {
			uint c = x < 16 ? itemPixel(item, x, y) : 0;
			if (x < 16 && ((c ^ current) & 0xffc0c0c0) == 0) continue;
			if (current != 0) {
				float[3] color;
				foreach (i; 0 .. 3) {
					float v = ((current >> (8 * i)) & 255) / 255.0f;
					color[i] = v * v; // about linear
				}
				limb(out_, Material.plain, Vec3((start - 8) * pixel, (15 - y) * pixel, -pixel * 0.5f), Vec3((x - 8) * pixel, (16 - y) * pixel, pixel * 0.5f), color);
			}
			start = x;
			current = c;
		}
	}
}

// the model of an entity, see entity.d. phase and swing animate the steps, pitch: nose up (minecarts), sky, glow:
// light where it is (0..15), hurt: it was just hit and is drawn in red
void meshEntity(ref VertexBuilder out_, ubyte kind, uint look, float x, float y, float z, float yaw, float pitch, float phase, float swing, int sky, int glow, bool hurt = false) {
	import core.stdc.math : sinf, cosf;
	size_t start = out_.length;
	switch (kind) {
		case EntityKind.human: human(out_, look, phase, swing); break;
		case EntityKind.sheep: sheep(out_, look, phase, swing); break;
		case EntityKind.pig: pig(out_, phase, swing); break;
		case EntityKind.chicken: chicken(out_, phase, swing); break;
		case EntityKind.zombie: human(out_, look, phase, swing, true); break;
		case EntityKind.cow: cow(out_, look, phase, swing); break;
		case EntityKind.skeleton: skeleton(out_, phase, swing); break;
		case EntityKind.spider: spider(out_, phase, swing); break;
		case EntityKind.creeper: creeper(out_, phase, swing); break;
		case EntityKind.arrow: arrow(out_); break;
		case EntityKind.minecart: minecart(out_); break;
		case EntityKind.item:
			if (!isItem(cast(ubyte) look)) return;
			droppedItem(out_, cast(ubyte) look);
			break;
		default: return;
	}
	if (pitch != 0) {
		float s = sinf(pitch), c = cosf(pitch);
		foreach (ref v; out_.data[start .. out_.length]) {
			float vy = v.y, vz = v.z;
			v.y = vy * c - vz * s;
			v.z = vy * s + vz * c;
		}
	}
	if (hurt) {
		foreach (ref v; out_.data[start .. out_.length]) {
			v.r = v.r * 0.4f + 0.6f;
			v.g *= 0.35f;
			v.b *= 0.35f;
		}
	}
	place(out_, start, x, y, z, yaw, sky, glow);
}

// turns the vertices of a model to where it faces and puts it into the world
private void place(ref VertexBuilder out_, size_t start, float x, float y, float z, float yaw, int sky, int glow) {
	import core.stdc.math : sinf, cosf;
	float s = sinf(yaw), c = cosf(yaw);
	foreach (i; start .. out_.length) {
		Vertex* v = &out_.data[i];
		float lx = v.x, lz = v.z;
		v.x = x + lx * c + lz * s;
		v.z = z - lx * s + lz * c;
		v.y = y + v.y;
		v.sky = lightValue(sky, 1);
		v.blockLight = lightValue(glow, 1);
	}
}

// a simple player model: legs, body, head
// sky, glow: light where the player stands (0..15). item: in the hand, only guns are shown
void meshPlayer(ref VertexBuilder out_, float x, float y, float z, float yaw, uint id, int sky, int glow, bool sitting = false,
		ubyte item = 0, float pitch = 0, bool flash = false) {
	// build in local space (facing -z) and rotate around y
	out_.material = Material.cloth;
	float cr = 0.3f + 0.5f * ((id * 37) % 11) / 10.0f;
	float cg = 0.3f + 0.5f * ((id * 53) % 7) / 6.0f;
	float cb = 0.3f + 0.5f * ((id * 91) % 5) / 4.0f;
	size_t start = out_.length;
	if (sitting) pushBox(out_, Vec3(-0.25f, 0.70f, -0.46f), Vec3(0.25f, 0.95f, 0.15f), 0.2f, 0.25f, 0.6f); // legs to the front
	else pushBox(out_, Vec3(-0.25f, 0.0f, -0.15f), Vec3(0.25f, 0.75f, 0.15f), 0.2f, 0.25f, 0.6f); // legs
	pushBox(out_, Vec3(-0.25f, 0.75f, -0.15f), Vec3(0.25f, 1.35f, 0.15f), cr, cg, cb); // body
	pushBox(out_, Vec3(-0.25f, 1.35f, -0.25f), Vec3(0.25f, 1.85f, 0.25f), 0.85f, 0.7f, 0.55f); // head
	pushBox(out_, Vec3(-0.12f, 1.55f, -0.30f), Vec3(0.12f, 1.65f, -0.25f), 0.1f, 0.1f, 0.1f); // face marker
	if (isGun(item)) meshCarriedGun(out_, item, pitch, flash);
	place(out_, start, x, y, z, yaw, sky, glow);
}
