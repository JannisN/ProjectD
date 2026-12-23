module mc.mesh;

// Turns chunks into triangles. The same vertices are used for the rasterizer
// and as input for the bottom level acceleration structures of the ray tracer.

import functions;
import utils;
import mc.world;
import mc.vmath;
import core.stdc.string : memcpy;

struct Vertex {
	float x, y, z;
	float r, g, b; // negative: emissive
	float ao = 1.0f; // ambient occlusion (used by the rasterizer only, the path tracer computes it)
	float pad = 0.0f;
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

void meshChunk(ref World world, Chunk* chunk, ref VertexBuilder out_) {
	out_.clear();
	int ox = chunk.cx * chunkSize;
	int oz = chunk.cz * chunkSize;
	foreach (y; 0 .. chunkHeight) {
		foreach (z; 0 .. chunkSize) {
			foreach (x; 0 .. chunkSize) {
				ubyte b = chunk.get(x, y, z);
				if (b == Block.air) continue;
				int wx = ox + x, wz = oz + z;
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
					if (isSolid(world.getBlock(nx, ny, nz))) continue;
					if (y == 0 && f.n[1] < 0) continue;
					// corners p(su, sv) and their ambient occlusion
					float[4] ao;
					Vec3[4] p;
					foreach (corner; 0 .. 4) {
						int su = (corner == 1 || corner == 2) ? 1 : 0;
						int sv = corner >= 2 ? 1 : 0;
						float px = wx + (f.n[0] > 0 ? 1 : 0) + su * f.u[0] + sv * f.v[0];
						float py = y + (f.n[1] > 0 ? 1 : 0) + su * f.u[1] + sv * f.v[1];
						float pz = wz + (f.n[2] > 0 ? 1 : 0) + su * f.u[2] + sv * f.v[2];
						p[corner] = Vec3(px, py, pz);
						if (emissive) {
							ao[corner] = 1.0f;
							continue;
						}
						int eu = su ? 1 : -1, ev = sv ? 1 : -1;
						bool s1 = isSolid(world.getBlock(nx + eu * f.u[0], ny + eu * f.u[1], nz + eu * f.u[2]));
						bool s2 = isSolid(world.getBlock(nx + ev * f.v[0], ny + ev * f.v[1], nz + ev * f.v[2]));
						bool c = isSolid(world.getBlock(nx + eu * f.u[0] + ev * f.v[0], ny + eu * f.u[1] + ev * f.v[1], nz + eu * f.u[2] + ev * f.v[2]));
						int level = (s1 && s2) ? 0 : 3 - ((s1 ? 1 : 0) + (s2 ? 1 : 0) + (c ? 1 : 0));
						ao[corner] = aoLevels[level];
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
						out_.push(Vertex(p[i].x, p[i].y, p[i].z, r, g, bl, ao[i], 0.0f));
					}
				}
			}
		}
	}
}

// a simple player model: legs, body, head
void meshPlayer(ref VertexBuilder out_, float x, float y, float z, float yaw, uint id) {
	import core.stdc.math : sinf, cosf;
	// build in local space (facing -z) and rotate around y
	float s = sinf(yaw), c = cosf(yaw);
	float cr = 0.3f + 0.5f * ((id * 37) % 11) / 10.0f;
	float cg = 0.3f + 0.5f * ((id * 53) % 7) / 6.0f;
	float cb = 0.3f + 0.5f * ((id * 91) % 5) / 4.0f;
	size_t start = out_.length;
	pushBox(out_, Vec3(-0.25f, 0.0f, -0.15f), Vec3(0.25f, 0.75f, 0.15f), 0.2f, 0.25f, 0.6f); // legs
	pushBox(out_, Vec3(-0.25f, 0.75f, -0.15f), Vec3(0.25f, 1.35f, 0.15f), cr, cg, cb); // body
	pushBox(out_, Vec3(-0.25f, 1.35f, -0.25f), Vec3(0.25f, 1.85f, 0.25f), 0.85f, 0.7f, 0.55f); // head
	pushBox(out_, Vec3(-0.12f, 1.55f, -0.30f), Vec3(0.12f, 1.65f, -0.25f), 0.1f, 0.1f, 0.1f); // face marker
	foreach (i; start .. out_.length) {
		Vertex* v = &out_.data[i];
		float lx = v.x, lz = v.z;
		v.x = x + lx * c + lz * s;
		v.z = z - lx * s + lz * c;
		v.y = y + v.y;
	}
}
