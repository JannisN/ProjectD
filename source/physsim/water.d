module physsim.water;

// Water: APIC particles (Jiang et al. 2015) on a staggered grid, pressure from a variational solve that includes
// the rigid and soft bodies (Batty et al. 2007), conjugate gradients with an incomplete Cholesky preconditioner
// (Bridson), and a second solve that keeps the particles evenly distributed (Kugelstadt et al. 2019).
// The formulas are in documentation/physics.md.

import object;
import physsim.math;
import physsim.shapes;
import physsim.world;
import physsim.soft;

private alias float4 = __vector(float[4]);

enum float waterDensity = 1000;
enum int particlesPerCell = 8;
enum int maxWater = 56_000;
// cells 1 .. n are inside of the tank, 0 and n + 1 are a border
enum int nx = 42, ny = 26, nz = 28;
enum float h = 2 * tankX / nx; // size of a cell, 2 tankZ / nz is the same
enum float inverseH = 1 / h;
enum int sx = nx + 4, sy = ny + 3, sz = nz + 3;
enum int gridSize = sx * sy * sz;
private immutable int[3] stride = [1, sx, sx * sy];

struct Drop { // 64 bytes
	Vec3 position; // in cells, (1, 1, 1) is the lower corner of the tank
	float foam = 0;
	Vec3 velocity; // m/s
	Vec3[3] affine; // gradients of the three components of the velocity, m/s per cell
}

List!Drop drops;
private List!Drop sorted;
int maxIterations = 24;
int lastIterations;
float lastResidual = 0; // of the pressure, relative

// sealed = a body covers the center, but water is behind one of its faces: has a pressure like water
private enum Cell : ubyte { air, fluid, solid, sealed }
private struct Node { float momentum = 0, weight = 0; }

private Node*[3] nodes; // of the particles
private float*[3] velocity; // component a at the lower face of a cell in direction a
private float*[3] open; // part of the face that is not solid
private ubyte*[3] known; // face has a velocity
private Cell* cells;
private int* unknown; // number of the fluid cell in the linear system, or -1
private float* lastPressure;
private float* fill; // part of the volume around the center that is water or solid
private float*[3] steepness; // 1, or 1 / distance of the surface if one side of the face is air
private float* solidPart; // part of the volume around the center that is solid
private short* owner; // rigid body in or next to the cell, -1 = none
private int* cellStart;
private int[3] low, high; // first and last cell that is used

private T* allocate(T)(int count, T value) {
	T* p = cast(T*)malloc(count * T.sizeof);
	p[0 .. count] = value;
	return p;
}

void clearWater() {
	if (cells is null) {
		foreach (a; 0 .. 3) {
			nodes[a] = allocate(gridSize + 4, Node.init);
			velocity[a] = allocate(gridSize + 4, 0.0f);
			open[a] = allocate(gridSize, 1.0f);
			steepness[a] = allocate(gridSize, 1.0f);
			known[a] = allocate(gridSize, cast(ubyte)0);
			softPart[a] = allocate(gridSize, 0.0f);
			softTetrahedron[a] = allocate(gridSize, -1);
		}
		cells = allocate(gridSize, Cell.air);
		unknown = allocate(gridSize, -1);
		lastPressure = allocate(gridSize, 0.0f);
		solidPart = allocate(gridSize, 0.0f);
		fill = allocate(gridSize, 0.0f);
		owner = allocate(gridSize, cast(short)-1);
		cellStart = allocate(gridSize + 1, 0);
	}
	drops.clear();
	lastPressure[0 .. gridSize] = 0;
}

Vec3 toCells(Vec3 world) { return (world + Vec3(tankX, 0, tankZ)) * inverseH + Vec3(1, 1, 1); }
Vec3 toMeters(Vec3 p) { return (p - Vec3(1, 1, 1)) * h - Vec3(tankX, 0, tankZ); }

bool addDrop(Vec3 world, Vec3 speed) {
	if (drops.length >= maxWater) return false;
	drops.put(newDrop(world, speed));
	return true;
}
// for the hose: takes a drop from somewhere else if there are too many
void addOrMoveDrop(Vec3 world, Vec3 speed) {
	if (!addDrop(world, speed)) drops[cast(int)random(0, drops.length - 1)] = newDrop(world, speed);
}
private Drop newDrop(Vec3 world, Vec3 speed) {
	Drop d;
	d.position = keepInside(toCells(world));
	d.velocity = speed;
	return d;
}

// fills a box with resting water, without the places where bodies are
void fillWater(Vec3 from, Vec3 to) {
	Vec3 a = toCells(from), b = toCells(to);
	enum float d = 0.5f; // two particles per direction and cell
	for (float z = a.z + d / 2; z < b.z; z += d) for (float y = a.y + d / 2; y < b.y; y += d) for (float x = a.x + d / 2; x < b.x; x += d) {
		Vec3 p = toMeters(Vec3(x + random(-0.12, 0.12), y + random(-0.12, 0.12), z + random(-0.12, 0.12)));
		bool free = true;
		foreach (ref o; bodies[]) {
			Vec3 n;
			if (o.shape.kind != ShapeKind.halfSpace && (p - o.position).lengthSquared < square(o.shape.radius) && signedDistance(o.shape, o.toLocal(p), n) < 0) free = false;
		}
		foreach (ref s; softs[]) {
			if (p.x > s.low.x && p.y > s.low.y && p.z > s.low.z && p.x < s.high.x && p.y < s.high.y && p.z < s.high.z) free = false;
		}
		if (free) addDrop(p, Vec3(0, 0, 0));
	}
}

pragma(inline, true)
private int indexOf(int x, int y, int z) { return x + sx * (y + sy * z); }

private Vec3 keepInside(Vec3 p) {
	enum float border = 0.02f;
	return Vec3(clamp(p.x, 1 + border, nx + 1 - border), clamp(p.y, 1 + border, ny + 1 - border), clamp(p.z, 1 + border, nz + 1 - border));
}

// ---- one step -----------------------------------------------------------------------------------

// Has to be called before the bodies move: it changes their velocities by the pressure of this step.
void stepWater(float dt) {
	if (drops.length == 0) return;
	sortDrops();
	toGrid();
	markCells();
	applyGravity(dt);
	voxelize(dt);
	findSurface();
	numberCells();
	solvePressure(dt);
	spreadVelocity();
	correctDensity();
	moveDrops(dt);
}

// Particles of the same cell are next to each other in memory, the grid is much faster this way.
private void sortDrops() {
	cellStart[0 .. gridSize + 1] = 0;
	low = [nx, ny, nz];
	high = [1, 1, 1];
	foreach (ref d; drops[]) {
		int x = cast(int)d.position.x, y = cast(int)d.position.y, z = cast(int)d.position.z;
		cellStart[indexOf(x, y, z) + 1]++;
		low = [min(low[0], x), min(low[1], y), min(low[2], z)];
		high = [max(high[0], x), max(high[1], y), max(high[2], z)];
	}
	foreach (i; 1 .. gridSize + 1) cellStart[i] += cellStart[i - 1];
	sorted.resize(drops.length);
	foreach (ref d; drops[]) {
		sorted.data[cellStart[indexOf(cast(int)d.position.x, cast(int)d.position.y, cast(int)d.position.z)]++] = d;
	}
	List!Drop t = drops;
	drops = sorted;
	sorted = t;
	// three more cells around the water, the velocity is continued there
	low = [max(low[0] - 3, 1), max(low[1] - 3, 1), max(low[2] - 3, 1)];
	high = [min(high[0] + 3, nx), min(high[1] + 3, ny), min(high[2] + 3, nz)];
}

// Particles to grid. Velocity component a belongs to the centers of the faces in direction a.
private void toGrid() {
	foreach (a; 0 .. 3) nodes[a][0 .. gridSize] = Node.init;
	foreach (ref d; drops[]) {
		static foreach (a; 0 .. 3) {{
			Vec3 p = d.position - Vec3(a == 0 ? 0 : 0.5f, a == 1 ? 0 : 0.5f, a == 2 ? 0 : 0.5f);
			int x = cast(int)p.x, y = cast(int)p.y, z = cast(int)p.z;
			float fx = p.x - x, fy = p.y - y, fz = p.z - z;
			Vec3 c = d.affine[a];
			// velocity at the first of the eight nodes
			float v = d.velocity[a] - c.x * fx - c.y * fy - c.z * fz;
			float4 vs = v, xs = c.x, ys = c.y, zs = c.z, f = fx;
			float4 value = vs * cast(float4)[1.0f, 0.0f, 1.0f, 0.0f] + xs * cast(float4)[0.0f, 0.0f, 1.0f, 0.0f] + cast(float4)[0.0f, 1.0f, 0.0f, 1.0f];
			float4 stepY = ys * cast(float4)[1.0f, 0.0f, 1.0f, 0.0f], stepZ = zs * cast(float4)[1.0f, 0.0f, 1.0f, 0.0f];
			float4 wx = f * cast(float4)[-1.0f, -1.0f, 1.0f, 1.0f] + cast(float4)[1.0f, 1.0f, 0.0f, 0.0f];
			Node* n = nodes[a] + indexOf(x, y, z);
			void add(Node* to, float w, float4 value) {
				import ldc.simd : loadUnaligned, storeUnaligned;
				float4 old = loadUnaligned!float4(cast(float*)to);
				storeUnaligned!float4(old + wx * w * value, cast(float*)to);
			}
			add(n, (1 - fy) * (1 - fz), value);
			add(n + stride[1], fy * (1 - fz), value + stepY);
			add(n + stride[2], (1 - fy) * fz, value + stepZ);
			add(n + stride[1] + stride[2], fy * fz, value + stepY + stepZ);
		}}
	}
	foreach (a; 0 .. 3) {
		foreach (z; low[2] - 1 .. high[2] + 2) foreach (y; low[1] - 1 .. high[1] + 2) {
			int row = indexOf(0, y, z);
			foreach (i; row + low[0] - 1 .. row + high[0] + 2) {
				Node n = nodes[a][i];
				known[a][i] = n.weight > 1e-6f;
				velocity[a][i] = n.weight > 1e-6f ? n.momentum / n.weight : 0;
			}
		}
	}
}

private void markCells() {
	cells[0 .. gridSize] = Cell.air;
	// cellStart was moved by the sorting: now it is the end of the cell
	foreach (z; 1 .. nz + 1) foreach (y; 1 .. ny + 1) {
		int i = indexOf(1, y, z);
		foreach (x; 0 .. nx) if (cellStart[i + x] > cellStart[i + x - 1]) cells[i + x] = Cell.fluid;
	}
	foreach (a; 0 .. 3) open[a][0 .. gridSize] = 1;
	solidPart[0 .. gridSize] = 0;
	owner[0 .. gridSize] = -1;
	// glass and floor, the top is open for pressure but closed for particles
	foreach (z; 0 .. sz) foreach (y; 0 .. sy) {
		open[0][indexOf(1, y, z)] = 0;
		open[0][indexOf(nx + 1, y, z)] = 0;
	}
	foreach (z; 0 .. sz) foreach (x; 0 .. sx) {
		open[1][indexOf(x, 1, z)] = 0;
		open[1][indexOf(x, ny + 1, z)] = 0;
	}
	foreach (y; 0 .. sy) foreach (x; 0 .. sx) {
		open[2][indexOf(x, y, 1)] = 0;
		open[2][indexOf(x, y, nz + 1)] = 0;
	}
}

private void applyGravity(float dt) {
	foreach (i; stride[2] * (low[2] - 1) .. stride[2] * (high[2] + 2)) velocity[1][i] += gravity * dt * known[1][i];
}

// ---- bodies in the grid -------------------------------------------------------------------------

// Everything that the pressure can push: a rigid body, or a soft body, which counts as rigid in the linear system
private struct Obstacle {
	int rigid = -1, soft = -1;
	float inverseMass = 0;
	Sym3 inverseInertia;
	Vec3 center;
	Vec3 push, twist; // impulse of the pressure, and then the change of the velocity
	int first, last; // faces
	float wet = 0;
}
private struct SolidFace {
	int cell; // the face is the lower one of this cell in this direction
	int axis;
	int lower, upper; // unknowns on both sides, the last one is always 0
	float part = 0;
	float speed = 0; // of the body along the axis before the pressure
	Vec3 arm;
	int tetrahedron = -1;
}
private List!Obstacle obstacles;
private List!SolidFace solidFaces;
private float*[3] softPart;
private int*[3] softTetrahedron;
private List!int touched;

private Vec3 faceCenter(int axis_, int x, int y, int z) {
	return toMeters(Vec3(x + (axis_ == 0 ? 0 : 0.5f), y + (axis_ == 1 ? 0 : 0.5f), z + (axis_ == 2 ? 0 : 0.5f)));
}

private void voxelize(float dt) {
	obstacles.clear();
	solidFaces.clear();
	float limit = 3 * abs(gravity) * dt + 0.05f;
	foreach (int bi, ref b; bodies[]) {
		if (b.shape.kind == ShapeKind.halfSpace) continue;
		Vec3 r = Vec3(1, 1, 1) * (b.shape.radius * inverseH + 1), c = toCells(b.position);
		int[3] from = void, to = void;
		if (!cellRange(c - r, c + r, from, to)) continue;
		Obstacle o;
		o.rigid = bi;
		o.center = b.position;
		o.inverseMass = b.inverseMass;
		o.inverseInertia = b.inverseInertiaWorld;
		o.first = solidFaces.length;
		// Where the body goes without the water: like in the last step. Then a body that rests on something is not
		// taken for a falling one.
		Vec3 speed = b.velocity + limitLength(b.velocityChange, limit), spin = b.spin + limitLength(b.spinChange, limit * 4);
		Quaternion inverse = b.rotation.inverse;
		Vec3 n;
		foreach (z; from[2] .. to[2] + 1) foreach (y; from[1] .. to[1] + 1) foreach (x; from[0] .. to[0] + 1) {
			int i = indexOf(x, y, z);
			Vec3 center = toMeters(Vec3(x + 0.5f, y + 0.5f, z + 0.5f)) - b.position;
			float reach = b.shape.radius + h;
			if (center.lengthSquared > reach * reach) continue;
			float d = signedDistance(b.shape, inverse.rotate(center), n);
			if (d > h) continue;
			owner[i] = cast(short)bi;
			float volume = clamp(0.5f - d * inverseH, 0, 1);
			solidPart[i] = min(solidPart[i] + volume, 1);
			if (d < 0 && cells[i] == Cell.air) cells[i] = Cell.solid;
			foreach (a; 0 .. 3) {
				Vec3 arm = faceCenter(a, x, y, z) - b.position;
				float part = clamp(0.5f - signedDistance(b.shape, inverse.rotate(arm), n) * inverseH, 0, 1);
				if (part > 0) addSolidFace(i, a, part, dot(axis(a), speed + cross(spin, arm)), arm, -1);
			}
		}
		o.last = solidFaces.length;
		if (o.last > o.first) obstacles.put(o);
	}
	foreach (int si, ref s; softs[]) voxelizeSoft(si, s, limit);
}

// How full the cells are, and where the surface is between water and air.
private void findSurface() {
	// Average of the particle weights of the six faces. Next to a wall a part of the weights lies behind it, a
	// quarter in the direction of the wall and an eighth in the others.
	foreach (z; low[2] .. high[2] + 1) foreach (y; low[1] .. high[1] + 1) {
		int row = indexOf(0, y, z);
		float roomY = (y == 1 || y == ny) ? 0.125f : 0, roomZ = (z == 1 || z == nz) ? 0.125f : 0;
		foreach (x; low[0] .. high[0] + 1) {
			int c = row + x;
			float roomX = (x == 1 || x == nx) ? 0.125f : 0;
			float d = (nodes[0][c].weight + nodes[0][c + 1].weight) / ((1 - 2 * roomX) * (1 - roomY) * (1 - roomZ))
				+ (nodes[1][c].weight + nodes[1][c + sx].weight) / ((1 - roomX) * (1 - 2 * roomY) * (1 - roomZ))
				+ (nodes[2][c].weight + nodes[2][c + sx * sy].weight) / ((1 - roomX) * (1 - roomY) * (1 - 2 * roomZ));
			fill[c] = d * (1.0f / (6 * particlesPerCell)) + solidPart[c];
		}
	}
	foreach (ref f; solidFaces[]) {
		int u = f.cell, l = f.cell - stride[f.axis];
		if (open[f.axis][u] < 0.02f) continue;
		if (cells[u] == Cell.solid && cells[l] == Cell.fluid) cells[u] = Cell.sealed;
		else if (cells[l] == Cell.solid && cells[u] == Cell.fluid) cells[l] = Cell.sealed;
	}
	foreach (ref f; solidFaces[]) {
		if (cells[f.cell] == Cell.solid || cells[f.cell - stride[f.axis]] == Cell.solid) {
			f.part += open[f.axis][f.cell];
			open[f.axis][f.cell] = 0;
		}
	}
	foreach (a; 0 .. 3) {
		foreach (z; low[2] .. high[2] + 2) foreach (y; low[1] .. high[1] + 2) {
			int row = indexOf(0, y, z);
			foreach (i; row + low[0] .. row + high[0] + 2) {
				int l = i - stride[a];
				bool airAbove = cells[i] == Cell.air, airBelow = cells[l] == Cell.air;
				float s = 1;
				if (airAbove != airBelow) {
					// ghost fluid method: the pressure is 0 where the filling is one half
					float water = airAbove ? fill[l] : fill[i], air = airAbove ? fill[i] : fill[l];
					float distance = water - air > 0.01f ? (water - 0.5f) / (water - air) : 1;
					s = 1 / clamp(distance, 0.2f, 1);
				}
				steepness[a][i] = s;
			}
		}
	}
}

private bool cellRange(Vec3 from, Vec3 to, out int[3] first, out int[3] last) {
	first = [max(cast(int)floor(from.x), low[0]), max(cast(int)floor(from.y), low[1]), max(cast(int)floor(from.z), low[2])];
	last = [min(cast(int)floor(to.x), high[0]), min(cast(int)floor(to.y), high[1]), min(cast(int)floor(to.z), high[2])];
	return first[0] <= last[0] && first[1] <= last[1] && first[2] <= last[2];
}

private void addSolidFace(int cell, int axis_, float part, float speed, Vec3 arm, int tetrahedron) {
	float* free = &open[axis_][cell];
	part = min(part, *free);
	if (part <= 0) return;
	*free -= part;
	SolidFace f;
	f.cell = cell;
	f.axis = axis_;
	f.part = part;
	f.speed = speed;
	f.arm = arm;
	f.tetrahedron = tetrahedron;
	solidFaces.put(f);
}

// Four points on every face are tested against the tetrahedra.
private void voxelizeSoft(int si, ref SoftBody s, float limit) {
	int[3] from = void, to = void;
	if (!cellRange(toCells(s.low) - Vec3(1, 1, 1), toCells(s.high) + Vec3(1, 1, 1), from, to)) return;
	Obstacle o;
	o.soft = si;
	Sym3 inertia;
	foreach (ref p; particles.data[s.firstVertex .. s.firstVertex + s.vertexCount]) o.center += p.position * (p.mass / s.mass);
	foreach (ref p; particles.data[s.firstVertex .. s.firstVertex + s.vertexCount]) {
		Vec3 r = p.position - o.center;
		inertia.addDiagonal(r.lengthSquared * p.mass);
		inertia.addOuter(r, -p.mass);
	}
	if (!s.pinned) {
		o.inverseMass = 1 / s.mass;
		o.inverseInertia = inertia.inverse;
	}
	o.first = solidFaces.length;
	foreach (a; 0 .. 3) {
		touched.clear();
		int b = (a + 1) % 3, c = (a + 2) % 3;
		foreach (int ti, ref t; tetrahedra.data[s.firstTetrahedron .. s.firstTetrahedron + s.tetrahedronCount]) {
			// coordinates in which the points are at whole numbers: x = cell, y and z = half cells - 1/4
			Vec3[4] p = void;
			Vec3 small = Vec3(1e9, 1e9, 1e9), large = -small;
			foreach (k; 0 .. 4) {
				Vec3 q = toCells(particles.data[t.vertex[k]].position);
				p[k] = Vec3(q[a], q[b] * 2 - 0.5f, q[c] * 2 - 0.5f);
				small = minimum(small, p[k]);
				large = maximum(large, p[k]);
			}
			int x0 = max(cast(int)floor(small.x) + 1, low[a]), x1 = min(cast(int)floor(large.x), high[a]);
			int y0 = max(cast(int)floor(small.y) + 1, low[b] * 2), y1 = min(cast(int)floor(large.y), high[b] * 2 + 1);
			int z0 = max(cast(int)floor(small.z) + 1, low[c] * 2), z1 = min(cast(int)floor(large.z), high[c] * 2 + 1);
			if (x0 > x1 || y0 > y1 || z0 > z1) continue;
			Vec3 e1 = p[1] - p[0], e2 = p[2] - p[0], e3 = p[3] - p[0];
			Vec3 g1 = cross(e2, e3), g2 = cross(e3, e1), g3 = cross(e1, e2);
			float volume = dot(e1, g1);
			if (abs(volume) < 1e-9f) continue;
			g1 *= 1 / volume; g2 *= 1 / volume; g3 *= 1 / volume;
			foreach (z; z0 .. z1 + 1) foreach (y; y0 .. y1 + 1) foreach (x; x0 .. x1 + 1) {
				Vec3 q = Vec3(x, y, z) - p[0];
				float w1 = dot(g1, q), w2 = dot(g2, q), w3 = dot(g3, q);
				if (w1 < 0 || w2 < 0 || w3 < 0 || w1 + w2 + w3 > 1) continue;
				int i = x * stride[a] + (y >> 1) * stride[b] + (z >> 1) * stride[c];
				if (softPart[a][i] == 0) touched.put(i);
				softPart[a][i] += 0.25f;
				softTetrahedron[a][i] = s.firstTetrahedron + ti;
			}
		}
		foreach (i; touched[]) {
			float part = min(softPart[a][i], 1);
			int z = i / stride[2], y = i / sx % sy, x = i % sx;
			Vec3 center = faceCenter(a, x, y, z);
			int t = softTetrahedron[a][i];
			float[4] w = weightsIn(tetrahedra[t], center);
			float speed = 0;
			foreach (k, v; tetrahedra[t].vertex) {
				Particle* p = &particles[v];
				speed += (p.velocity + limitLength(p.velocityChange, limit))[a] * w[k];
			}
			addSolidFace(i, a, part, speed, center - o.center, t);
			// a third of the volume of the cells on both sides per direction
			solidPart[i] = min(solidPart[i] + part / 6, 1);
			solidPart[i - stride[a]] = min(solidPart[i - stride[a]] + part / 6, 1);
			softPart[a][i] = 0;
		}
	}
	o.last = solidFaces.length;
	foreach (ref f; solidFaces.data[o.first .. o.last]) {
		foreach (i; [f.cell, f.cell - stride[f.axis]]) {
			if (solidPart[i] > 0.6f && cells[i] == Cell.air) cells[i] = Cell.solid;
		}
	}
	if (o.last > o.first) obstacles.put(o);
}
// barycentric coordinates, inside of the tetrahedron
private float[4] weightsIn(ref Tetrahedron t, Vec3 p) {
	Vec3 a = particles[t.vertex[0]].position;
	Vec3 e1 = particles[t.vertex[1]].position - a, e2 = particles[t.vertex[2]].position - a, e3 = particles[t.vertex[3]].position - a, q = p - a;
	float volume = dot(e1, cross(e2, e3));
	float[4] w = [0.25f, 0.25f, 0.25f, 0.25f];
	if (abs(volume) < 1e-12f) return w;
	w[1] = max(dot(q, cross(e2, e3)) / volume, 0);
	w[2] = max(dot(q, cross(e3, e1)) / volume, 0);
	w[3] = max(dot(q, cross(e1, e2)) / volume, 0);
	w[0] = max(1 - w[1] - w[2] - w[3], 0);
	float sum = 1 / (w[0] + w[1] + w[2] + w[3]);
	foreach (ref v; w) v *= sum;
	return w;
}

// ---- pressure -------------------------------------------------------------------------------------

// one row of the matrix: diagonal, and the open parts of the faces to the six neighbors
private struct Row {
	int cell;
	int[3] lower, upper; // unknown of the neighbors, the last one (always 0) for air and walls
	float[3] lowerOpen = 0, upperOpen = 0;
	float diagonal = 0;
	float precondition = 0;
}
private List!Row rows;
private List!float pressure, residual, search, product, auxiliary;

private void numberCells() {
	unknown[0 .. gridSize] = -1;
	rows.clear();
	foreach (z; low[2] .. high[2] + 1) foreach (y; low[1] .. high[1] + 1) {
		int i = indexOf(low[0], y, z);
		foreach (k; 0 .. high[0] - low[0] + 1) {
			if (cells[i + k] != Cell.fluid && cells[i + k] != Cell.sealed) continue;
			unknown[i + k] = rows.length;
			Row r;
			r.cell = i + k;
			rows.put(r);
		}
	}
	int none = rows.length;
	foreach (ref r; rows[]) {
		foreach (a; 0 .. 3) {
			int l = r.cell - stride[a], u = r.cell + stride[a];
			float ol = open[a][r.cell], ou = open[a][u];
			r.lower[a] = unknown[l] >= 0 ? unknown[l] : none;
			r.upper[a] = unknown[u] >= 0 ? unknown[u] : none;
			r.diagonal += ol * steepness[a][r.cell] + ou * steepness[a][u];
			r.lowerOpen[a] = unknown[l] >= 0 ? ol : 0;
			r.upperOpen[a] = unknown[u] >= 0 ? ou : 0;
		}
	}
	foreach (ref f; solidFaces[]) {
		int u = unknown[f.cell], l = unknown[f.cell - stride[f.axis]];
		f.upper = u >= 0 ? u : none;
		f.lower = l >= 0 ? l : none;
	}
	// modified incomplete Cholesky decomposition, level 0
	enum float tuning = 0.97f, safety = 0.25f;
	foreach (ref r; rows[]) {
		if (r.diagonal < 1e-4f) { r.diagonal = 0; r.precondition = 0; continue; }
		float e = r.diagonal;
		foreach (a; 0 .. 3) {
			if (r.lowerOpen[a] == 0) continue;
			Row* l = &rows.data[r.lower[a]];
			float p2 = l.precondition * l.precondition, c = r.lowerOpen[a];
			e -= c * c * p2;
			e -= tuning * c * (l.upperOpen[0] + l.upperOpen[1] + l.upperOpen[2] - c) * p2;
		}
		if (e < safety * r.diagonal) e = r.diagonal;
		r.precondition = 1 / sqrt(e);
	}
	foreach (list; [&pressure, &residual, &search, &product, &auxiliary]) {
		list.resize(none + 1);
		list.data[none] = 0;
	}
}

// solves L L^T z = r
private void applyPreconditioner(float* r, float* z) {
	int n = rows.length;
	float* q = auxiliary.data;
	foreach (i; 0 .. n) {
		const Row* w = &rows.data[i];
		float t = r[i];
		static foreach (a; 0 .. 3) t += w.lowerOpen[a] * rows.data[w.lower[a] < n ? w.lower[a] : i].precondition * q[w.lower[a]];
		q[i] = t * w.precondition;
	}
	z[n] = 0;
	foreach_reverse (i; 0 .. n) {
		const Row* w = &rows.data[i];
		float t = q[i];
		static foreach (a; 0 .. 3) t += w.upperOpen[a] * w.precondition * z[w.upper[a]];
		z[i] = t * w.precondition;
	}
}

// fluid volume of a cell in kg: change of velocity * mass = impulse
private enum float cellMass = waterDensity * h * h * h;

// y = A x. Water: differences of the pressure accelerate the water in the open part of the faces.
// Bodies: the pressure on all their faces gives an impulse, the new velocity moves water at all their faces.
private void multiply(float* x, float* y, bool withBodies) {
	foreach (i, ref r; rows[]) {
		float s = r.diagonal * x[i];
		static foreach (a; 0 .. 3) s -= r.lowerOpen[a] * x[r.lower[a]] + r.upperOpen[a] * x[r.upper[a]];
		y[i] = s;
	}
	if (withBodies) foreach (ref o; obstacles[]) {
		if (o.inverseMass == 0) continue;
		pushObstacle(o, x);
		foreach (ref f; solidFaces.data[o.first .. o.last]) {
			float v = (o.push + cross(o.twist, f.arm))[f.axis] * f.part;
			y[f.lower] += v;
			y[f.upper] -= v;
		}
	}
	y[rows.length] = 0;
}
// change of the velocity of a body by the pressure x
private void pushObstacle(ref Obstacle o, float* x) {
	o.push = o.twist = Vec3(0, 0, 0);
	foreach (ref f; solidFaces.data[o.first .. o.last]) {
		Vec3 impulse = axis(f.axis) * (f.part * (x[f.lower] - x[f.upper]));
		o.push += impulse;
		o.twist += cross(f.arm, impulse);
	}
	o.push *= cellMass * o.inverseMass;
	o.twist = o.inverseInertia * (o.twist * cellMass);
}

private float dotProduct(float* a, float* b, int n) {
	import ldc.simd : loadUnaligned;
	float4 sum = 0;
	int i = 0;
	for (; i + 4 <= n; i += 4) sum += loadUnaligned!float4(a + i) * loadUnaligned!float4(b + i);
	float s = sum.array[0] + sum.array[1] + sum.array[2] + sum.array[3];
	for (; i < n; i++) s += a[i] * b[i];
	return s;
}

// Preconditioned conjugate gradients for A x = b. b is in residual and x has the first guess.
private int conjugateGradients(float* x, bool withBodies, float tolerance, int limit) {
	int n = rows.length;
	float* r = residual.data, s = search.data, q = product.data;
	float largest = 0;
	foreach (i; 0 .. n) largest = max(largest, abs(r[i]));
	multiply(x, q, withBodies);
	float error = 0;
	foreach (i; 0 .. n) {
		if (rows.data[i].precondition == 0) { r[i] = 0; x[i] = 0; continue; }
		r[i] -= q[i];
		error = max(error, abs(r[i]));
	}
	float goal = max(tolerance * largest, 1e-6f);
	if (error <= goal) {
		if (withBodies) lastResidual = error / max(largest, 1e-9f);
		return 0;
	}
	applyPreconditioner(r, s);
	float rho = dotProduct(r, s, n);
	List!float* z = &preconditioned;
	z.resize(n + 1);
	int iteration = 0;
	while (iteration < limit) {
		iteration++;
		s[n] = 0;
		multiply(s, q, withBodies);
		float sq = dotProduct(s, q, n);
		if (sq <= 1e-20f) break;
		float alpha = rho / sq;
		error = 0;
		foreach (i; 0 .. n) {
			x[i] += alpha * s[i];
			r[i] -= alpha * q[i];
			error = max(error, abs(r[i]));
		}
		if (error <= goal) break;
		applyPreconditioner(r, z.data);
		float next = dotProduct(r, z.data, n), beta = next / rho;
		rho = next;
		foreach (i; 0 .. n) s[i] = z.data[i] + beta * s[i];
	}
	if (withBodies) lastResidual = error / max(largest, 1e-9f);
	return iteration;
}
private List!float preconditioned;

// The unknown is pressure * dt / (density * h), so that differences are changes of the velocity.
private void solvePressure(float dt) {
	int n = rows.length;
	foreach (i, ref r; rows[]) {
		float divergence = 0;
		foreach (a; 0 .. 3) {
			int u = r.cell + stride[a];
			divergence += open[a][u] * velocity[a][u] - open[a][r.cell] * velocity[a][r.cell];
		}
		residual[i] = -divergence;
		pressure[i] = lastPressure[r.cell];
	}
	foreach (ref o; obstacles[]) {
		foreach (ref f; solidFaces.data[o.first .. o.last]) {
			residual[f.lower] -= f.part * f.speed;
			residual[f.upper] += f.part * f.speed;
		}
	}
	residual[n] = 0;
	lastIterations = conjugateGradients(pressure.data, true, 2e-3f, maxIterations);
	lastPressure[0 .. gridSize] = 0;
	foreach (i, ref r; rows[]) lastPressure[r.cell] = pressure[i];

	// new velocity of the water next to water
	foreach (a; 0 .. 3) {
		// everything else is continued from there, also behind the walls
		known[a][stride[2] * (low[2] - 1) .. stride[2] * (high[2] + 2)] = 0;
		foreach (z; low[2] .. high[2] + 2) foreach (y; low[1] .. high[1] + 2) {
			int row = indexOf(0, y, z);
			foreach (i; row + low[0] .. row + high[0] + 2) {
				int l = i - stride[a];
				bool wet = unknown[i] >= 0 || unknown[l] >= 0;
				if (!wet || open[a][i] <= 0) continue;
				velocity[a][i] -= (lastPressure[i] - lastPressure[l]) * steepness[a][i];
				known[a][i] = 1;
			}
		}
	}
	foreach (ref o; obstacles[]) pushBody(o);
	foreach (a; 0 .. 3) closeWalls(a);
}

// gives the impulse of the pressure to the real bodies
private void pushBody(ref Obstacle o) {
	float* x = pressure.data;
	if (o.inverseMass > 0) pushObstacle(o, x);
	float wet = 0, all = 0;
	foreach (ref f; solidFaces.data[o.first .. o.last]) {
		all += f.part;
		if (f.lower < rows.length || f.upper < rows.length) wet += f.part;
		// water that flows through a mostly solid face moves with the body
		float v = f.speed + (o.push + cross(o.twist, f.arm))[f.axis];
		if (f.part > 0.5f) {
			velocity[f.axis][f.cell] = v;
			known[f.axis][f.cell] = 1;
		}
		if (o.soft < 0) continue;
		float impulse = f.part * (x[f.lower] - x[f.upper]) * cellMass;
		if (impulse == 0) continue;
		Tetrahedron* t = &tetrahedra[f.tetrahedron];
		float[4] w = weightsIn(*t, o.center + f.arm);
		foreach (k, v2; t.vertex) {
			Particle* p = &particles[v2];
			float change = clamp(impulse * w[k] * p.inverseMass, -3, 3);
			if (f.axis == 0) p.velocity.x += change;
			else if (f.axis == 1) p.velocity.y += change;
			else p.velocity.z += change;
		}
	}
	o.wet = all > 0 ? wet / all : 0;
	if (o.rigid >= 0 && o.inverseMass > 0 && wet > 0) {
		Body* b = &bodies[o.rigid];
		b.velocity += o.push;
		b.spin += o.twist;
		// friction of the water, which the pressure does not have
		b.velocity += (sample(toCells(b.position)) - b.velocity) * (0.02f * o.wet);
		b.spin *= 1 - 0.03f * o.wet;
	}
}

private void closeWalls(int a) {
	immutable int[3] count = [nx, ny, nz];
	int b = (a + 1) % 3, c = (a + 2) % 3;
	foreach (y; 1 .. count[b] + 1) foreach (z; 1 .. count[c] + 1) {
		int i = y * stride[b] + z * stride[c];
		foreach (x; [1, count[a] + 1]) {
			velocity[a][i + x * stride[a]] = 0;
			known[a][i + x * stride[a]] = 1;
		}
	}
}

// Continues the velocity into the air and along the walls: average of the known neighbors, three times.
private void spreadVelocity() {
	foreach (a; 0 .. 3) {
		float* v = velocity[a];
		ubyte* k = known[a];
		// average of the neighbors with a velocity from an earlier layer
		void average(int i, ubyte layer) {
			float sum = 0;
			int count = 0;
			static foreach (d; 0 .. 3) static foreach (side; [-1, 1]) {{
				int j = i + side * (d == 0 ? 1 : d == 1 ? sx : sx * sy);
				if (j >= 0 && j < gridSize && k[j] && k[j] <= layer) { sum += v[j]; count++; }
			}}
			if (count == 0) return;
			v[i] = sum / count;
			k[i] = cast(ubyte)(layer + 1);
			touched.put(i);
		}
		touched.clear();
		foreach (z; low[2] - 1 .. high[2] + 2) foreach (y; low[1] - 1 .. high[1] + 2) {
			int row = indexOf(0, y, z);
			foreach (i; row + low[0] - 1 .. row + high[0] + 2) if (!k[i]) average(i, 1);
		}
		// after that only around the new ones
		int first = 0;
		foreach (ubyte layer; 2 .. 4) {
			int last = touched.length;
			foreach (n; first .. last) {
				int c = touched[n], cx = c % sx, cy = c / sx % sy, cz = c / (sx * sy);
				if (cx >= low[0] && !k[c - 1]) average(c - 1, layer);
				if (cx <= high[0] && !k[c + 1]) average(c + 1, layer);
				if (cy >= low[1] && !k[c - sx]) average(c - sx, layer);
				if (cy <= high[1] && !k[c + sx]) average(c + sx, layer);
				if (cz >= low[2] && !k[c - sx * sy]) average(c - sx * sy, layer);
				if (cz <= high[2] && !k[c + sx * sy]) average(c + sx * sy, layer);
			}
			first = last;
		}
	}
}

// ---- back to the particles ------------------------------------------------------------------------

// Value and gradient (per cell) of one component of a field on the faces. With a second field also its value.
pragma(inline, true)
private float interpolate(int a, bool two = false)(float* field, Vec3 position, ref Vec3 gradient, float* field2 = null, float* value2 = null) {
	import ldc.simd : loadUnaligned;
	Vec3 p = position - Vec3(a == 0 ? 0 : 0.5f, a == 1 ? 0 : 0.5f, a == 2 ? 0 : 0.5f);
	int x = cast(int)p.x, y = cast(int)p.y, z = cast(int)p.z;
	float fx = p.x - x, fy = p.y - y, fz = p.z - z;
	int i = indexOf(x, y, z);
	float* n = field + i;
	// rows of four values, only the first two are used; first in the direction z, then y, then x
	float4 r0 = loadUnaligned!float4(n), r1 = loadUnaligned!float4(n + stride[1]);
	float4 r2 = loadUnaligned!float4(n + stride[2]), r3 = loadUnaligned!float4(n + stride[1] + stride[2]);
	float4 dz0 = r2 - r0, dz1 = r3 - r1;
	float4 a0 = r0 + dz0 * fz, a1 = r1 + dz1 * fz;
	float4 dy = a1 - a0, dz = dz0 + (dz1 - dz0) * fy, v = a0 + dy * fy;
	float v0 = v.array[0], slope = v.array[1] - v0;
	gradient.x = slope;
	gradient.y = dy.array[0] + (dy.array[1] - dy.array[0]) * fx;
	gradient.z = dz.array[0] + (dz.array[1] - dz.array[0]) * fx;
	static if (two) {
		float* m = field2 + i;
		float4 b0 = loadUnaligned!float4(m), b1 = loadUnaligned!float4(m + stride[1]);
		b0 += (loadUnaligned!float4(m + stride[2]) - b0) * fz;
		b1 += (loadUnaligned!float4(m + stride[1] + stride[2]) - b1) * fz;
		b0 += (b1 - b0) * fy;
		*value2 = b0.array[0] + (b0.array[1] - b0.array[0]) * fx;
	}
	return v0 + slope * fx;
}
Vec3 sample(Vec3 position) {
	Vec3 p = keepInside(position), g;
	return Vec3(interpolate!0(velocity[0], p, g), interpolate!1(velocity[1], p, g), interpolate!2(velocity[2], p, g));
}

// Particles drift together because of small errors, which looks like the water loses volume. The same linear
// system as for the pressure gives a displacement whose divergence is the error of the density.
private void correctDensity() {
	int n = rows.length;
	foreach (i, ref r; rows[]) {
		int c = r.cell;
		float d = cells[c] == Cell.sealed ? 0 : fill[c] - 1;
		bool surface = false;
		foreach (a; 0 .. 3) surface |= cells[c - stride[a]] == Cell.air && open[a][c] > 0 || cells[c + stride[a]] == Cell.air && open[a][c + stride[a]] > 0;
		// at the surface less particles are normal
		residual[i] = clamp(d, surface ? 0 : -0.5f, 0.5f) * 0.5f;
		pressure[i] = 0;
	}
	conjugateGradients(pressure.data, false, 0.05f, 12);
	foreach (a; 0 .. 3) {
		displacement[a] = cast(float*)nodes[a]; // reuses the memory of toGrid
		displacement[a][0 .. gridSize] = 0;
	}
	foreach (i, ref r; rows[]) {
		foreach (a; 0 .. 3) {
			int u = r.cell + stride[a];
			displacement[a][r.cell] = open[a][r.cell] > 0 ? (pressure[r.lower[a]] - pressure[i]) * steepness[a][r.cell] : 0;
			if (r.upper[a] == n) displacement[a][u] = open[a][u] > 0 ? pressure[i] * steepness[a][u] : 0;
		}
	}
}
private float*[3] displacement;

// Grid to particles, and the movement.
private void moveDrops(float dt) {
	enum float limit = 14; // m/s, a bit more than one cell per step
	float scale = dt * inverseH;
	foreach (ref d; drops[]) {
		Vec3 velocity_, correction;
		velocity_.x = interpolate!(0, true)(velocity[0], d.position, d.affine[0], displacement[0], &correction.x);
		velocity_.y = interpolate!(1, true)(velocity[1], d.position, d.affine[1], displacement[1], &correction.y);
		velocity_.z = interpolate!(2, true)(velocity[2], d.position, d.affine[2], displacement[2], &correction.z);
		d.velocity = limitLength(velocity_, limit);
		// foam where the velocity changes quickly, disappears within a second or two
		float change = d.affine[0].lengthSquared + d.affine[1].lengthSquared + d.affine[2].lengthSquared;
		float grow = clamp((change - 6) * 0.08f, 0, 1) * clamp(d.velocity.lengthSquared * 0.12f - 0.1f, 0, 1);
		d.foam = clamp(d.foam * (1 - 1.3f * dt) - 0.1f * dt + grow * 6 * dt, 0, 1);

		// midpoint rule, the velocity in the middle of the way comes from the gradients
		Vec3 half = d.velocity * (scale * 0.5f);
		Vec3 v = d.velocity + Vec3(dot(d.affine[0], half), dot(d.affine[1], half), dot(d.affine[2], half));
		Vec3 p = keepInside(d.position + limitLength(v * scale, 1.2f) + limitLength(correction, 0.3f));
		int c = indexOf(cast(int)p.x, cast(int)p.y, cast(int)p.z);
		if (owner[c] >= 0) {
			// out of the rigid body
			Body* b = &bodies.data[owner[c]];
			Vec3 world = toMeters(p), n;
			float distance = signedDistance(b.shape, b.toLocal(world), n);
			enum float skin = 0.02f;
			if (distance < skin) {
				n = b.rotation.rotate(n);
				p = keepInside(p + n * ((skin - max(distance, -h)) * inverseH));
				float into = dot(d.velocity - b.velocityAt(world), n);
				if (into < 0) d.velocity -= n * into;
			}
		} else if (solidPart[c] > 0.5f && cells[c] != Cell.air) {
			// out of the soft body, towards less solid volume
			Vec3 n = Vec3(solidPart[c - 1] - solidPart[c + 1], solidPart[c - sx] - solidPart[c + sx], solidPart[c - sx * sy] - solidPart[c + sx * sy]);
			p = keepInside(p + normalize(n) * 0.15f);
		}
		d.position = p;
	}
}

void blastWater(Vec3 center, float radius, float speed) {
	foreach (ref d; drops[]) {
		Vec3 r = toMeters(d.position) - center;
		float l = r.length;
		if (l < radius) d.velocity += r * (speed * (1 - l / radius) / max(l, 0.1f));
	}
}

// ---- drawing ----------------------------------------------------------------------------------------

struct DropPoint { Vec3 position; float radius = 0, foam = 0, speed = 0; }

// Points for drawing, part of a step before the end of the last one. The first ones can be at the surface, the
// others are inside of the water. Returns the number of the first ones.
int collectDrops(ref List!DropPoint points, float part, float stepTime) {
	points.resize(drops.length);
	int first = 0, last = drops.length;
	foreach (z; low[2] .. high[2] + 1) foreach (y; low[1] .. high[1] + 1) {
		int row = indexOf(0, y, z);
		foreach (c; row + low[0] .. row + high[0] + 1) unknown[c] = isInside(c);
	}
	float back = (1 - part) * stepTime;
	foreach (ref d; drops[]) {
		int c = indexOf(cast(int)d.position.x, cast(int)d.position.y, cast(int)d.position.z);
		DropPoint* p = unknown[c] == 1 ? &points.data[--last] : &points.data[first++];
		p.position = toMeters(d.position) - d.velocity * back;
		p.radius = 0.05f + 0.085f * clamp(fill[c] * 1.6f, 0, 1); // single drops are smaller
		p.foam = d.foam;
		p.speed = d.velocity.length;
	}
	return first;
}
private bool isInside(int c) {
	static foreach (z; -1 .. 2) static foreach (y; -1 .. 2) static foreach (x; -1 .. 2) {
		if (cells[c + x + sx * (y + sy * z)] != Cell.fluid) return false;
	}
	return true;
}
