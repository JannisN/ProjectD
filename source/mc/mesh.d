module mc.mesh;

// Turns chunks into triangles. The same vertices are used for the rasterizer
// and as input for the bottom level acceleration structures of the ray tracer.

import functions;
import utils;
import mc.world;
import mc.models;
import mc.entity;
import mc.light;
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
}
static assert(Vertex.sizeof == 32);

struct VertexBuilder {
	Vertex* data;
	size_t length;
	size_t capacity;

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

// out_ gets the opaque triangles, water the transparent ones. Also updates the light of the chunk
void meshChunk(ref World world, Chunk* chunk, ref LightEngine light, ref VertexBuilder out_, ref VertexBuilder water) {
	out_.clear();
	water.clear();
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
					meshModel(world, light, b, wx, y, wz, x, z, out_);
					continue;
				}
				bool emissive = blockEmissive[b];
				float v = variation(wx, y, wz);
				float r = blockColors[b][0] * v, g = blockColors[b][1] * v, bl = blockColors[b][2] * v;
				// emissive blocks are marked with negative colors
				if (emissive) {
					r = -blockColors[b][0];
					g = -blockColors[b][1];
					bl = -blockColors[b][2];
				}
				foreach (ref f; faces) {
					int nx = wx + f.n[0], ny = y + f.n[1], nz = wz + f.n[2];
					if (isOpaqueCube(world.getBlock(nx, ny, nz))) continue;
					if (y == 0 && f.n[1] < 0) continue;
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
			}
		}
	}
}

// wires run to every redstone part, the other parts only reach out to wires
private uint connectionsOf(ref World world, ubyte block, int x, int y, int z) {
	bool wire = block == Block.wireOff || block == Block.wireOn;
	bool connects(int nx, int ny, int nz) {
		ubyte n = world.getBlock(nx, ny, nz);
		// every redstone part has a model
		return wire ? hasModel(n) : n == Block.wireOff || n == Block.wireOn;
	}
	uint c = 0;
	if (connects(x - 1, y, z)) c |= connectWest;
	if (connects(x + 1, y, z)) c |= connectEast;
	if (connects(x, y, z - 1)) c |= connectNorth;
	if (connects(x, y, z + 1)) c |= connectSouth;
	if (wire && connects(x, y + 1, z)) c |= connectUp;
	return c;
}

// the corners of the faces of a box (bit 0/1/2: x/y/z), clockwise seen from the front like in pushBox.
// Order: +x -x +y -y +z -z
private static immutable int[4][6] boxFaces = [
	[1, 5, 7, 3], [4, 0, 2, 6], [2, 3, 7, 6], [0, 4, 5, 1], [4, 6, 7, 5], [0, 1, 3, 2],
];

private void meshModel(ref World world, ref LightEngine light, ubyte block, int x, int y, int z, int lx, int lz, ref VertexBuilder out_) {
	ModelBox[maxModelBoxes] boxes;
	int count = blockModel(block, connectionsOf(world, block, x, y, z), boxes);
	float v = variation(x, y, z);
	foreach (ref box; boxes[0 .. count]) {
		// emissive parts are marked with negative colors
		float k = box.emissive ? -1.0f : v;
		float r = box.color[0] * k, g = box.color[1] * k, b = box.color[2] * k;
		foreach (f; 0 .. 6) {
			// faces on the border of the voxel are invisible if a full block is next to them
			int axis = f / 2;
			bool positive = (f & 1) == 0;
			if (box.tiltSin == 0 && (positive ? box.hi[axis] >= 16 : box.lo[axis] <= 0)) {
				int[3] n = [x, y, z];
				n[axis] += positive ? 1 : -1;
				if (isOpaqueCube(world.getBlock(n[0], n[1], n[2]))) continue;
			}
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
			size_t first = out_.length;
			pushQuad(out_, p[0], p[1], p[2], p[3], r, g, b);
			foreach (i; first .. out_.length) {
				out_.data[i].sky = lightValue(sky, 1);
				out_.data[i].blockLight = lightValue(glow, 1);
			}
		}
	}
}

// a box of a model in its own coordinates (facing -z, feet at 0), turned by angle around the x axis
// through the joint at height pivot
private void limb(ref VertexBuilder out_, Vec3 lo, Vec3 hi, float[3] color, float pivot = 0, float angle = 0) {
	import core.stdc.math : sinf, cosf;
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

private void human(ref VertexBuilder out_, uint look, float phase, float swing) {
	import core.stdc.math : sinf;
	static immutable float[3][4] skins = [[0.87f, 0.68f, 0.52f], [0.72f, 0.50f, 0.33f], [0.45f, 0.29f, 0.18f], [0.93f, 0.76f, 0.63f]];
	static immutable float[3][6] shirts = [[0.70f, 0.12f, 0.10f], [0.10f, 0.45f, 0.20f], [0.12f, 0.25f, 0.65f], [0.85f, 0.65f, 0.10f], [0.55f, 0.20f, 0.55f], [0.85f, 0.85f, 0.82f]];
	static immutable float[3][4] trousers = [[0.12f, 0.17f, 0.40f], [0.20f, 0.20f, 0.22f], [0.35f, 0.25f, 0.14f], [0.45f, 0.42f, 0.32f]];
	static immutable float[3][4] hairs = [[0.10f, 0.07f, 0.04f], [0.35f, 0.18f, 0.06f], [0.80f, 0.60f, 0.22f], [0.45f, 0.45f, 0.46f]];
	float[3] skin = skins[look % 4], shirt = shirts[(look >> 4) % 6], pants = trousers[(look >> 8) % 4], hair = hairs[(look >> 12) % 4];
	enum float[3] shoe = [0.13f, 0.09f, 0.06f], white = [0.92f, 0.92f, 0.92f], eye = [0.10f, 0.14f, 0.30f], mouth = [0.45f, 0.18f, 0.15f];
	float a = sinf(phase) * 0.75f * swing;
	// legs, one forward and one back
	foreach (side; 0 .. 2) {
		float x = side == 0 ? -0.23f : 0.01f, angle = side == 0 ? a : -a;
		limb(out_, Vec3(x, 0.12f, -0.11f), Vec3(x + 0.22f, 0.75f, 0.11f), pants, 0.75f, angle);
		limb(out_, Vec3(x - 0.005f, 0.0f, -0.14f), Vec3(x + 0.225f, 0.12f, 0.115f), shoe, 0.75f, angle);
	}
	limb(out_, Vec3(-0.24f, 0.75f, -0.13f), Vec3(0.24f, 1.38f, 0.13f), shirt);
	// arms swing against the legs: sleeve and hand
	foreach (side; 0 .. 2) {
		float x = side == 0 ? -0.40f : 0.24f, angle = side == 0 ? -a : a;
		limb(out_, Vec3(x, 1.00f, -0.09f), Vec3(x + 0.16f, 1.38f, 0.09f), shirt, 1.30f, angle);
		limb(out_, Vec3(x + 0.01f, 0.73f, -0.08f), Vec3(x + 0.15f, 1.00f, 0.08f), skin, 1.30f, angle);
	}
	// head, hair on top and at the back, face in front
	limb(out_, Vec3(-0.22f, 1.38f, -0.22f), Vec3(0.22f, 1.80f, 0.22f), skin);
	limb(out_, Vec3(-0.235f, 1.72f, -0.235f), Vec3(0.235f, 1.84f, 0.235f), hair);
	limb(out_, Vec3(-0.235f, 1.46f, 0.12f), Vec3(0.235f, 1.72f, 0.235f), hair);
	foreach (side; 0 .. 2) {
		float x = side == 0 ? -0.14f : 0.04f;
		limb(out_, Vec3(x, 1.57f, -0.225f), Vec3(x + 0.10f, 1.63f, -0.22f), white);
		limb(out_, Vec3(x + (side == 0 ? 0.05f : 0.0f), 1.57f, -0.23f), Vec3(x + (side == 0 ? 0.10f : 0.05f), 1.63f, -0.225f), eye);
	}
	limb(out_, Vec3(-0.07f, 1.46f, -0.225f), Vec3(0.07f, 1.49f, -0.22f), mouth);
}

// the model of an entity, see entity.d. phase and swing animate the steps, sky, glow: light where it is (0..15)
void meshEntity(ref VertexBuilder out_, ubyte kind, uint look, float x, float y, float z, float yaw, float phase, float swing, int sky, int glow) {
	size_t start = out_.length;
	switch (kind) {
		case EntityKind.human: human(out_, look, phase, swing); break;
		default: return;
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
// sky, glow: light where the player stands (0..15)
void meshPlayer(ref VertexBuilder out_, float x, float y, float z, float yaw, uint id, int sky, int glow) {
	// build in local space (facing -z) and rotate around y
	float cr = 0.3f + 0.5f * ((id * 37) % 11) / 10.0f;
	float cg = 0.3f + 0.5f * ((id * 53) % 7) / 6.0f;
	float cb = 0.3f + 0.5f * ((id * 91) % 5) / 4.0f;
	size_t start = out_.length;
	pushBox(out_, Vec3(-0.25f, 0.0f, -0.15f), Vec3(0.25f, 0.75f, 0.15f), 0.2f, 0.25f, 0.6f); // legs
	pushBox(out_, Vec3(-0.25f, 0.75f, -0.15f), Vec3(0.25f, 1.35f, 0.15f), cr, cg, cb); // body
	pushBox(out_, Vec3(-0.25f, 1.35f, -0.25f), Vec3(0.25f, 1.85f, 0.25f), 0.85f, 0.7f, 0.55f); // head
	pushBox(out_, Vec3(-0.12f, 1.55f, -0.30f), Vec3(0.12f, 1.65f, -0.25f), 0.1f, 0.1f, 0.1f); // face marker
	place(out_, start, x, y, z, yaw, sky, glow);
}
