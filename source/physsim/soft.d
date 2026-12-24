module physsim.soft;

// Soft bodies: tetrahedra made of a stable Neo-Hookean material (Smith et al. 2018), moved by Vertex Block
// Descent (Chen et al. 2024) together with the rigid bodies in solver.d. This file has the construction,
// the elastic forces and the collision detection of the vertices.

import object;
import physsim.math;
import physsim.shapes;
import physsim.world;
import physsim.collision : contactMargin;
import ldc.simd : shufflevector;

private alias float4 = __vector(float[4]);
import physsim.solver : addContact, contactsOf, evaluate, ContactForce, grabForce, findOld, oldContact;

// a tetrahedron seen from one of its vertices
struct Corner {
	int[3] others; // the volume gradient points along (others[1] - others[0]) x (others[2] - others[0])
	// volume * mu * dot(gradient of this corner, gradient of the other) of the shape functions, the last one is the corner itself
	float[4] stretch;
}
struct Tetrahedron {
	int[4] vertex;
	Corner[4] corners;
	float volume = 0; // at rest
	float inverseVolume6 = 0; // 1 / (6 volume)
	float volumeStiffness = 0; // volume * lambda
	float restJ = 0; // 1 + mu / lambda
	float startJ = 1; // at the start of the step
	int soft;
}

struct SoftBody {
	int firstVertex, vertexCount;
	int firstTetrahedron, tetrahedronCount;
	int firstTriangle, triangleCount; // of the surface
	int firstEdge, edgeCount; // of the surface, for drawing
	Vec3 color;
	float friction = 0.7f;
	float damping = 0.1f; // of the elastic forces, in steps
	float innerFriction = 0.03f; // part of the deforming velocity that is lost in a step
	float mass = 0;
	bool pinned;
	Vec3 low, high;
}

struct Material {
	float density, young, poisson;
}
enum Material jelly = Material(700, 3e4, 0.44f), rubber = Material(900, 2e5, 0.42f);

List!SoftBody softs;
List!Tetrahedron tetrahedra;
List!(int[3]) triangles; // vertices, counter clockwise
List!(int[2]) edges;
List!Vec3 normals; // of all vertices, only useful at the surface
List!bool onSurface;
int softVersion; // changes with every new body

// tetrahedra of every vertex
struct VertexTetrahedron { int tetrahedron, corner; }
private List!VertexTetrahedron vertexTetrahedra;
private List!int vertexOffsets;

void clearSofts() {
	softs.clear();
	tetrahedra.clear();
	triangles.clear();
	edges.clear();
	normals.clear();
	onSurface.clear();
	particles.clear();
	softVersion++;
	connect();
}

// ---- construction ------------------------------------------------------------------------

private int begin(Vec3 color) {
	SoftBody s;
	s.firstVertex = particles.length;
	s.firstTetrahedron = tetrahedra.length;
	s.firstTriangle = triangles.length;
	s.firstEdge = edges.length;
	s.color = color;
	softs.put(s);
	return softs.length - 1;
}
private void putVertex(Vec3 p) {
	Particle v;
	v.position = v.start = v.target = p;
	v.soft = softs.length - 1;
	particles.put(v);
	normals.put(Vec3(0, 1, 0));
	onSurface.put(false);
}
// vertex numbers are relative to the body
private void putTetrahedron(int a, int b, int c, int d) {
	int first = softs[softs.length - 1].firstVertex;
	Tetrahedron t;
	t.vertex = [first + a, first + b, first + c, first + d];
	t.soft = softs.length - 1;
	tetrahedra.put(t);
}

private void finish(Material m) {
	SoftBody* s = &softs[softs.length - 1];
	s.vertexCount = particles.length - s.firstVertex;
	s.tetrahedronCount = tetrahedra.length - s.firstTetrahedron;
	float mu = m.young / (2 * (1 + m.poisson));
	float lambda = m.young * m.poisson / ((1 + m.poisson) * (1 - 2 * m.poisson));
	// for small deformations this energy behaves like linear elasticity with lambda - mu, so mu is added
	lambda += mu;
	foreach (ref t; tetrahedra.data[s.firstTetrahedron .. tetrahedra.length]) {
		Vec3 volumeGradient(int k) { return .volumeGradient(t, k); }
		Vec3 e1 = position(t, 1) - position(t, 0), e2 = position(t, 2) - position(t, 0), e3 = position(t, 3) - position(t, 0);
		t.volume = dot(e1, cross(e2, e3)) / 6;
		if (t.volume < 0) {
			int v = t.vertex[2]; t.vertex[2] = t.vertex[3]; t.vertex[3] = v;
			t.volume = -t.volume;
		}
		// the gradient of a shape function is the gradient of the volume / volume
		Vec3[4] g;
		foreach (k; 0 .. 4) g[k] = volumeGradient(k) * (1 / t.volume);
		foreach (i; 0 .. 4) {
			Corner* c = &t.corners[i];
			foreach (k; 0 .. 3) {
				c.others[k] = t.vertex[otherCorners[i][k]];
				c.stretch[k] = t.volume * mu * dot(g[i], g[otherCorners[i][k]]);
			}
			c.stretch[3] = t.volume * mu * dot(g[i], g[i]);
		}
		t.inverseVolume6 = 1 / (6 * t.volume);
		t.volumeStiffness = t.volume * lambda;
		t.restJ = 1 + mu / lambda;
		foreach (v; t.vertex) particles[v].mass += t.volume * m.density / 4;
	}
	foreach (ref p; particles.data[s.firstVertex .. particles.length]) {
		p.inverseMass = 1 / p.mass;
		s.mass += p.mass;
	}
	findSurface(*s);
	connect();
	softVersion++;
	updateNormals();
}
private Vec3 position(ref Tetrahedron t, int k) { return particles.data[t.vertex[k]].position; }

private immutable int[3][4] otherCorners = [[1, 3, 2], [0, 2, 3], [0, 3, 1], [0, 1, 2]];
// derivative of the volume of the tetrahedron by the position of vertex k
pragma(inline, true)
Vec3 volumeGradient(ref const Tetrahedron t, int k) {
	Vec3 a = particles.data[t.vertex[otherCorners[k][0]]].position;
	Vec3 b = particles.data[t.vertex[otherCorners[k][1]]].position;
	Vec3 c = particles.data[t.vertex[otherCorners[k][2]]].position;
	return cross(b - a, c - a) * (1.0f / 6);
}

// triangles that belong to only one tetrahedron
private void findSurface(ref SoftBody s) {
	int size = 64;
	while (size < s.tetrahedronCount * 8) size *= 2;
	static struct Face { int[3] sorted; int[3] vertex; int count; }
	Face* table = cast(Face*)malloc(size * Face.sizeof);
	table[0 .. size] = Face.init;
	immutable int[3][4] corners = [[1, 2, 3], [0, 3, 2], [0, 1, 3], [0, 2, 1]];
	foreach (ref t; tetrahedra.data[s.firstTetrahedron .. s.firstTetrahedron + s.tetrahedronCount]) {
		foreach (ref c; corners) {
			int a = t.vertex[c[0]], b = t.vertex[c[1]], d = t.vertex[c[2]];
			int low = min(a, min(b, d)), high = max(a, max(b, d)), middle = a + b + d - low - high;
			uint h = (low * 73_856_093u ^ middle * 19_349_663u ^ high * 83_492_791u) & (size - 1);
			while (table[h].count > 0 && (table[h].sorted[0] != low || table[h].sorted[1] != middle || table[h].sorted[2] != high)) h = (h + 1) & (size - 1);
			table[h].sorted = [low, middle, high];
			table[h].vertex = [a, b, d];
			table[h].count++;
		}
	}
	foreach (ref f; table[0 .. size]) {
		if (f.count != 1) continue;
		triangles.put(f.vertex);
		foreach (k; 0 .. 3) {
			onSurface[f.vertex[k]] = true;
			int a = f.vertex[k], b = f.vertex[(k + 1) % 3];
			if (a < b) edges.put([a, b]); // the neighbor has it the other way around
		}
	}
	free(table);
	s.triangleCount = triangles.length - s.firstTriangle;
	s.edgeCount = edges.length - s.firstEdge;
}

private void connect() {
	vertexOffsets.resize(particles.length + 2);
	vertexOffsets[][] = 0;
	foreach (ref t; tetrahedra[]) foreach (v; t.vertex) vertexOffsets[v + 2]++;
	foreach (i; 2 .. vertexOffsets.length) vertexOffsets[i] += vertexOffsets[i - 1];
	vertexTetrahedra.resize(tetrahedra.length * 4);
	foreach (int i, ref t; tetrahedra[]) foreach (int k, v; t.vertex) vertexTetrahedra[vertexOffsets[v + 1]++] = VertexTetrahedron(i, k);
}

// Grid of cells, point maps the coordinates (0 .. 1) to positions. With wrap the end in x is connected to the start.
private void lattice(int nx, int ny, int nz, bool wrap, scope Vec3 delegate(float u, float v, float w) point) {
	int columns = wrap ? nx : nx + 1;
	int index(int x, int y, int z) { return (x % columns) + columns * (y + (ny + 1) * z); }
	foreach (z; 0 .. nz + 1) foreach (y; 0 .. ny + 1) foreach (x; 0 .. columns) {
		putVertex(point(cast(float)x / nx, cast(float)y / ny, cast(float)z / nz));
	}
	// six tetrahedra per cell around the diagonal, fits to all neighbors
	immutable int[2][6] orders = [[1, 2], [2, 1], [1, 4], [4, 1], [2, 4], [4, 2]];
	foreach (z; 0 .. nz) foreach (y; 0 .. ny) foreach (x; 0 .. nx) {
		int corner(int bits) { return index(x + (bits & 1), y + (bits >> 1 & 1), z + (bits >> 2 & 1)); }
		foreach (o; orders) putTetrahedron(corner(0), corner(o[0]), corner(o[0] | o[1]), corner(7));
	}
}

int addSoftBox(Vec3 center, Vec3 half, int nx, int ny, int nz, Material m, Vec3 color, Quaternion q = Quaternion.init) {
	int s = begin(color);
	lattice(nx, ny, nz, false, (float u, float v, float w) => center + q.rotate(Vec3(u * 2 - 1, v * 2 - 1, w * 2 - 1) * half));
	finish(m);
	return s;
}

int addSoftRing(Vec3 center, float radius, float thickness, int segments, Material m, Vec3 color, Quaternion q = Quaternion.init) {
	int s = begin(color);
	lattice(segments, 2, 2, true, (float u, float v, float w) {
		// square cross section made round
		float a = v * 2 - 1, b = w * 2 - 1;
		float l = max(abs(a), abs(b)), r = sqrt(a * a + b * b);
		if (r > 0) { a *= l / r; b *= l / r; }
		float angle = u * 2 * pi;
		Vec3 outward = Vec3(cosf(angle), 0, sinf(angle));
		return center + q.rotate(outward * (radius + a * thickness) + Vec3(0, b * thickness, 0));
	});
	finish(m);
	return s;
}

// layers of a subdivided icosahedron around the center
int addSoftBall(Vec3 center, float radius, Material m, Vec3 color) {
	int s = begin(color);
	Hull* h = getShape(ShapeKind.icosahedron, Vec3(1, 1, 1)).hull;
	Vec3[42] points;
	int count = 12;
	points[0 .. 12] = h.vertices[0 .. 12];
	int[3][80] faces;
	int faceCount = 0;
	int middle(int a, int b) {
		Vec3 p = normalize(points[a] + points[b]);
		foreach (i; 0 .. count) if ((points[i] - p).lengthSquared < 1e-6f) return i;
		points[count] = p;
		return count++;
	}
	foreach (f; 0 .. 20) {
		int a = h.faces[f][0], b = h.faces[f][1], c = h.faces[f][2];
		int ab = middle(a, b), bc = middle(b, c), ca = middle(c, a);
		faces[faceCount++] = [a, ab, ca];
		faces[faceCount++] = [ab, b, bc];
		faces[faceCount++] = [ca, bc, c];
		faces[faceCount++] = [ab, bc, ca];
	}
	enum int layers = 3;
	immutable float[layers] radii = [1, 0.7f, 0.38f];
	foreach (l; 0 .. layers) foreach (p; points) putVertex(center + p * (radius * radii[l]));
	putVertex(center);
	foreach (ref f; faces) {
		// sorted, so that neighbors cut the side between them in the same way
		int a = min(f[0], min(f[1], f[2])), c = max(f[0], max(f[1], f[2])), b = f[0] + f[1] + f[2] - a - c;
		foreach (l; 0 .. layers - 1) {
			int o = l * 42, i = (l + 1) * 42;
			putTetrahedron(o + a, o + b, o + c, i + c);
			putTetrahedron(o + a, o + b, i + b, i + c);
			putTetrahedron(o + a, i + a, i + b, i + c);
		}
		int last = (layers - 1) * 42;
		putTetrahedron(last + a, last + b, last + c, layers * 42);
	}
	finish(m);
	return s;
}

// fixes the vertices for which test is true
void pin(int soft, scope bool delegate(Vec3) test) {
	SoftBody* s = &softs[soft];
	foreach (ref p; particles.data[s.firstVertex .. s.firstVertex + s.vertexCount]) {
		if (!test(p.position)) continue;
		p.inverseMass = 0;
		s.pinned = true;
	}
}

void updateNormals() {
	normals[][] = Vec3(0, 0, 0);
	foreach (ref t; triangles[]) {
		Vec3 a = particles[t[0]].position;
		Vec3 n = cross(particles[t[1]].position - a, particles[t[2]].position - a);
		foreach (v; t) normals[v] += n;
	}
	foreach (ref n; normals[]) n = normalize(n);
	foreach (ref s; softs[]) {
		s.low = Vec3(1e30f, 1e30f, 1e30f);
		s.high = -s.low;
		foreach (ref p; particles.data[s.firstVertex .. s.firstVertex + s.vertexCount]) {
			s.low = minimum(s.low, p.position);
			s.high = maximum(s.high, p.position);
		}
	}
}

// ---- movement ------------------------------------------------------------------------------

void predictParticles(float dt) {
	Vec3 g = Vec3(0, gravity, 0);
	foreach (ref p; particles[]) {
		p.start = p.target = p.position;
		if (p.inverseMass == 0) continue;
		p.target = p.start + (p.velocity + g * dt) * dt;
		float falling = gravity != 0 ? clamp(p.velocityChange.y / (gravity * dt), 0, 1) : 0;
		p.position = p.start + (p.velocity + g * (dt * falling)) * dt;
	}
	currents.resize(particles.length);
	moves.resize(particles.length);
	foreach (i; 0 .. particles.length) setCurrent(i);
	foreach (ref t; tetrahedra[]) {
		Vec3 a = particles[t.vertex[0]].start;
		t.startJ = dot(particles[t.vertex[1]].start - a, cross(particles[t.vertex[2]].start - a, particles[t.vertex[3]].start - a)) / (6 * t.volume);
	}
}

// One Newton step for the position of a vertex while everything else stands still.
void solveVertex(int index, float dt) {
	Particle* p = &particles.data[index];
	if (p.inverseMass == 0) return;
	Vec3 force; // minus the gradient of the energy
	float damping = softs.data[p.soft].damping;
	Sym3 hessian;
	// The formulas are in physics.md. Everything is relative to the vertex itself: a = x_a - x, b, c.
	float4 f4 = 0, outer1 = 0, outer2 = 0; // outer1 = xx yy zz, outer2 = xy yz zx
	float stretch = 0;
	float4 x = *cast(float4*)&currents.data[index], d4 = *cast(float4*)&moves.data[index];
	foreach (ref vt; vertexTetrahedra.data[vertexOffsets.data[index] .. vertexOffsets.data[index + 1]]) {
		const Tetrahedron* t = &tetrahedra.data[vt.tetrahedron];
		const Corner* c = &t.corners[vt.corner];
		float4 a = *cast(float4*)&currents.data[c.others[0]] - x;
		float4 b = *cast(float4*)&currents.data[c.others[1]] - x;
		float4 e = *cast(float4*)&currents.data[c.others[2]] - x;
		// mu / 2 * (|F|^2 - 3), with damping: the elastic forces of the movement since the start of the step
		float4 stretched = a * c.stretch[0] + b * c.stretch[1] + e * c.stretch[2];
		float4 moved = *cast(float4*)&moves.data[c.others[0]] * c.stretch[0] + *cast(float4*)&moves.data[c.others[1]] * c.stretch[1]
			+ *cast(float4*)&moves.data[c.others[2]] * c.stretch[2] + d4 * c.stretch[3];
		f4 -= stretched + moved * damping;
		stretch += c.stretch[3];
		// lambda / 2 * (J - restJ)^2, J is linear in the position of one vertex. gradient = (b - a) x (e - a) / 6V
		float4 u = b - a, v = e - a;
		float4 cross_ = shufflevector!(float4, 1, 2, 0, 3)(u, u) * shufflevector!(float4, 2, 0, 1, 3)(v, v)
			- shufflevector!(float4, 2, 0, 1, 3)(u, u) * shufflevector!(float4, 1, 2, 0, 3)(v, v);
		float4 g = cross_ * t.inverseVolume6;
		float4 ga = g * a;
		float j = -(ga.array[0] + ga.array[1] + ga.array[2]);
		f4 -= g * (t.volumeStiffness * (j - t.restJ + damping * (j - t.startJ)));
		float4 s = g * t.volumeStiffness;
		outer1 += s * g;
		outer2 += s * shufflevector!(float4, 1, 2, 0, 3)(g, g);
	}
	force = Vec3(f4.array[0], f4.array[1], f4.array[2]);
	hessian = Sym3(outer1.array[0] + stretch, outer1.array[1] + stretch, outer1.array[2] + stretch, outer2.array[0], outer2.array[2], outer2.array[1]);
	Sym3 h;
	h.add(hessian, 1 + damping);

	float inertial = p.mass / (dt * dt);
	force += (p.target - p.position) * inertial;
	h.addDiagonal(inertial);

	foreach (ref r; contactsOf(bodies.length + index)) {
		Contact* c = &contacts.data[r.contact];
		ContactForce f = evaluate(*c);
		if (f.normalStiffness <= 0) continue;
		float sign = r.part == 0 ? r.weight : -r.weight, square = r.weight * r.weight;
		h.addDiagonal(f.frictionStiffness * square);
		h.addOuter(c.normal, (f.normalStiffness - f.frictionStiffness) * square);
		force += f.total(*c) * sign;
	}
	foreach (ref g; grabs[]) {
		if (g.side.rigid >= 0 || g.side.vertex[0] != index) continue;
		float stiffness;
		force += grabForce(g, stiffness);
		h.addDiagonal(stiffness);
	}
	p.position += h.solve(force);
	setCurrent(index);
}

// copy of the positions and of the movement since the start of the step, aligned for simd
private struct Aligned { float x, y, z, w = 0; }
private List!Aligned currents, moves;
private void setCurrent(int i) {
	const Particle* p = &particles.data[i];
	currents.data[i] = Aligned(p.position.x, p.position.y, p.position.z);
	moves.data[i] = Aligned(p.position.x - p.start.x, p.position.y - p.start.y, p.position.z - p.start.z);
}

// Moves and turns the body as a whole. This does not change the elastic energy, so only inertia and contacts
// count. Without it a stiff body falls and turns much too slowly, because a vertex can not move away from its
// neighbors and information travels only a few tetrahedra per iteration.
void solveWhole(int index, float dt) {
	SoftBody* s = &softs.data[index];
	if (s.pinned) return;
	Particle[] list = particles.data[s.firstVertex .. s.firstVertex + s.vertexCount];
	float inertial = 1 / (dt * dt);
	Vec3 center, force;
	foreach (ref p; list) {
		center += p.position * p.mass;
		force += (p.target - p.position) * (p.mass * inertial);
	}
	center *= 1 / s.mass;
	Sym3 inertia;
	Vec3 torque;
	foreach (ref p; list) {
		Vec3 r = p.position - center;
		inertia.addDiagonal(r.lengthSquared * p.mass);
		inertia.addOuter(r, -p.mass);
		torque += cross(r, p.target - p.position) * (p.mass * inertial);
	}
	System6 m;
	m.a[0] = m.a[2] = m.a[5] = s.mass * inertial;
	m.a[9] = inertia.xx * inertial;
	m.a[13] = inertia.xy * inertial;
	m.a[14] = inertia.yy * inertial;
	m.a[18] = inertia.xz * inertial;
	m.a[19] = inertia.yz * inertial;
	m.a[20] = inertia.zz * inertial;
	m.b = [force.x, force.y, force.z, torque.x, torque.y, torque.z];
	foreach (ref r; contactsOf(bodies.length + particles.length + index)) {
		Contact* c = &contacts.data[r.contact];
		ContactForce f = evaluate(*c);
		if (f.normalStiffness <= 0) continue;
		float sign = r.part == 0 ? 1 : -1;
		Vec3 arm = (r.part == 0 ? c.a : c.b).world - center;
		m.addPoint(arm, c.normal, f.normalStiffness, f.frictionStiffness, f.total(*c) * sign);
	}
	foreach (ref g; grabs[]) {
		if (g.side.rigid >= 0 || particles[g.side.vertex[0]].soft != index) continue;
		float stiffness;
		Vec3 f = grabForce(g, stiffness), arm = g.side.world - center;
		foreach (k; 0 .. 3) m.addRow(axis(k), cross(arm, axis(k)), stiffness, f[k]);
	}
	Vec3 move, turn;
	m.solve(move, turn);
	Quaternion q = Quaternion.fromVector(limitLength(turn, 0.5f));
	foreach (i; s.firstVertex .. s.firstVertex + s.vertexCount) {
		Particle* p = &particles.data[i];
		p.position = center + move + q.rotate(p.position - center);
		setCurrent(i);
	}
}

void finishParticles(float dt) {
	foreach (ref p; particles[]) {
		if (p.inverseMass == 0) continue;
		Vec3 v = (p.position - p.start) * (1 / dt);
		p.velocityChange = v - p.velocity;
		p.velocity = limitLength(v * 0.9995f, 40);
	}
	foreach (ref s; softs[]) if (!s.pinned) dampDeformation(s);
	updateNormals();
}

// Velocities get closer to the ones of a rigid body with the same momentum and angular momentum (Mueller 2007).
private void dampDeformation(ref SoftBody s) {
	Particle[] list = particles.data[s.firstVertex .. s.firstVertex + s.vertexCount];
	Vec3 center, velocity, momentum;
	foreach (ref p; list) {
		center += p.position * (p.mass / s.mass);
		velocity += p.velocity * (p.mass / s.mass);
	}
	Sym3 inertia;
	foreach (ref p; list) {
		Vec3 r = p.position - center;
		inertia.addDiagonal(r.lengthSquared * p.mass);
		inertia.addOuter(r, -p.mass);
		momentum += cross(r, p.velocity) * p.mass;
	}
	Vec3 spin = inertia.solve(momentum);
	foreach (ref p; list) p.velocity += (velocity + cross(spin, p.position - center) - p.velocity) * s.innerFriction;
}

// ---- collisions ------------------------------------------------------------------------------

private bool overlap(Vec3 lowA, Vec3 highA, Vec3 lowB, Vec3 highB) {
	return lowA.x <= highB.x && lowB.x <= highA.x && lowA.y <= highB.y && lowB.y <= highA.y && lowA.z <= highB.z && lowB.z <= highA.z;
}
private bool within(Vec3 p, Vec3 low, Vec3 high) {
	return p.x >= low.x && p.y >= low.y && p.z >= low.z && p.x <= high.x && p.y <= high.y && p.z <= high.z;
}

private void put(uint key, Side a, Side b, Vec3 normal, float gap, float friction, float dt) {
	Contact c;
	c.key = key;
	c.a = a;
	c.b = b;
	c.normal = normal;
	c.gap = Vec3(gap, 0, 0);
	c.friction = friction;
	int old = findOld(key);
	addContact(c, old >= 0 ? oldContact(old) : null, dt);
}

void detectSoftCollisions(float dt) {
	Vec3 margin = Vec3(contactMargin, contactMargin, contactMargin);
	foreach (int si, ref s; softs[]) {
		Vec3 low = s.low - margin * 4, high = s.high + margin * 4;
		foreach (int bi, ref b; bodies[]) {
			if (!overlap(low, high, b.low, b.high)) continue;
			verticesAgainstBody(s, bi, b, dt);
			if (b.shape.kind != ShapeKind.halfSpace) bodyAgainstSoft(bi, b, si, s, dt);
		}
		foreach (int oi, ref o; softs[]) {
			if (oi != si && overlap(low, high, o.low, o.high)) verticesAgainstSoft(s, oi, o, dt);
		}
	}
}

private void verticesAgainstBody(ref SoftBody s, int bi, ref Body b, float dt) {
	bool plane = b.shape.kind == ShapeKind.halfSpace;
	Quaternion inverse = b.rotation.inverse;
	float friction = sqrt(s.friction * b.friction);
	foreach (i; s.firstVertex .. s.firstVertex + s.vertexCount) {
		if (!onSurface[i]) continue;
		Particle* p = &particles[i];
		float reach = contactMargin + (p.velocity - b.velocity).length * dt;
		Vec3 local = inverse.rotate(p.position - b.position), normal;
		if (!plane && local.lengthSquared > square(b.shape.radius + reach)) continue;
		float d = signedDistance(b.shape, local, normal);
		if (d > reach) continue;
		normal = b.rotation.rotate(normal);
		put(0x4000_0000 | i * maxBodies + bi, Side.ofVertex(i), Side.ofBody(bi, p.position - normal * d), normal, d, friction, dt);
	}
}

// closest point of a triangle as weights of the corners (Ericson, Real-Time Collision Detection 5.1.5)
private Vec3 closestOnTriangle(Vec3 p, Vec3 a, Vec3 b, Vec3 c) {
	Vec3 ab = b - a, ac = c - a, ap = p - a;
	float d1 = dot(ab, ap), d2 = dot(ac, ap);
	if (d1 <= 0 && d2 <= 0) return Vec3(1, 0, 0);
	Vec3 bp = p - b;
	float d3 = dot(ab, bp), d4 = dot(ac, bp);
	if (d3 >= 0 && d4 <= d3) return Vec3(0, 1, 0);
	float vc = d1 * d4 - d3 * d2;
	if (vc <= 0 && d1 >= 0 && d3 <= 0) { float v = d1 / (d1 - d3); return Vec3(1 - v, v, 0); }
	Vec3 cp = p - c;
	float d5 = dot(ab, cp), d6 = dot(ac, cp);
	if (d6 >= 0 && d5 <= d6) return Vec3(0, 0, 1);
	float vb = d5 * d2 - d1 * d6;
	if (vb <= 0 && d2 >= 0 && d6 <= 0) { float w = d2 / (d2 - d6); return Vec3(1 - w, 0, w); }
	float va = d3 * d6 - d5 * d4;
	if (va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0) { float w = (d4 - d3) / (d4 - d3 + d5 - d6); return Vec3(0, 1 - w, w); }
	float s = 1 / (va + vb + vc);
	return Vec3(va * s, vb * s, vc * s);
}

// Triangles of a soft body near a box
private List!int nearby;
private void collectTriangles(ref SoftBody s, Vec3 low, Vec3 high) {
	nearby.clear();
	foreach (i; s.firstTriangle .. s.firstTriangle + s.triangleCount) {
		Vec3 a = particles[triangles[i][0]].position, b = particles[triangles[i][1]].position, c = particles[triangles[i][2]].position;
		if (overlap(minimum(a, minimum(b, c)), maximum(a, maximum(b, c)), low, high)) nearby.put(i);
	}
}
// contact of a point with the closest one of these triangles, if the point is behind it or just in front of it
private void pointAgainstTriangles(uint key, Side point, Vec3 p, float reach, float friction, float dt) {
	enum float deepest = 0.3f;
	float best = square(deepest);
	int found = -1;
	Vec3 weights, closest;
	foreach (i; nearby[]) {
		int[3] t = triangles[i];
		Vec3 a = particles[t[0]].position, b = particles[t[1]].position, c = particles[t[2]].position;
		Vec3 w = closestOnTriangle(p, a, b, c);
		Vec3 q = a * w.x + b * w.y + c * w.z;
		float d = (q - p).lengthSquared;
		if (d < best) { best = d; found = i; weights = w; closest = q; }
	}
	if (found < 0) return;
	int[3] t = triangles[found];
	Vec3 corner = particles[t[0]].position;
	Vec3 normal = normalize(cross(particles[t[1]].position - corner, particles[t[2]].position - corner));
	if (min(weights.x, min(weights.y, weights.z)) < 1e-4f) {
		// on an edge or corner of the triangle, where the direction is between the ones of the neighbors
		normal = normalize(normals[t[0]] * weights.x + normals[t[1]] * weights.y + normals[t[2]] * weights.z);
	}
	float gap = dot(p - closest, normal);
	if (gap > reach) return;
	// beside the body, not in front of its surface
	if (best > square(contactMargin) && abs(gap) < 0.5f * sqrt(best)) return;
	Side side;
	side.count = 3;
	side.vertex = t;
	side.weight = [weights.x, weights.y, weights.z];
	put(key, point, side, normal, gap, friction, dt);
}

private void verticesAgainstSoft(ref SoftBody s, int oi, ref SoftBody o, float dt) {
	Vec3 margin = Vec3(1, 1, 1) * (contactMargin * 2);
	Vec3 low = maximum(s.low, o.low) - margin, high = minimum(s.high, o.high) + margin;
	collectTriangles(o, low, high);
	if (nearby.length == 0) return;
	float friction = sqrt(s.friction * o.friction);
	foreach (i; s.firstVertex .. s.firstVertex + s.vertexCount) {
		if (!onSurface[i] || !within(particles[i].position, low, high)) continue;
		pointAgainstTriangles(0xC000_0000 | i << 8 | oi, Side.ofVertex(i), particles[i].position, contactMargin, friction, dt);
	}
}

// Points on the surface of a rigid body against a soft body: corners and middles of edges, or directions of a ball
private void bodyAgainstSoft(int bi, ref Body b, int si, ref SoftBody s, float dt) {
	Vec3 margin = Vec3(1, 1, 1) * contactMargin;
	collectTriangles(s, maximum(b.low, s.low) - margin, minimum(b.high, s.high) + margin);
	if (nearby.length == 0) return;
	float friction = sqrt(s.friction * b.friction);
	int sample = 0;
	void test(Vec3 local) {
		Vec3 p = b.toWorld(local);
		uint key = 0x8000_0000 | (bi * 128 + sample) << 8 | si;
		sample++;
		if (within(p, s.low - margin, s.high + margin)) pointAgainstTriangles(key, Side.ofBody(bi, p), p, contactMargin, friction, dt);
	}
	if (b.shape.hull is null) {
		Hull* h = getShape(ShapeKind.icosahedron, Vec3(1, 1, 1)).hull;
		foreach (v; h.vertices[0 .. h.vertexCount]) test(v * b.shape.size.x);
		foreach (n; h.normals[0 .. h.faceCount]) test(n * b.shape.size.x);
	} else {
		Hull* h = b.shape.hull;
		foreach (v; h.vertices[0 .. h.vertexCount]) test(v);
		foreach (e; h.edges[0 .. h.edgeCount]) test((h.vertices[e[0]] + h.vertices[e[1]]) * 0.5f);
	}
}
