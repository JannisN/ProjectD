module physsim.shapes;

// Shapes of the rigid bodies: convex polyhedra (Hull), balls and cylinders, with mass properties and distances.
// The center of mass is always the origin and the axes are the principal axes of inertia.

import object;
import physsim.math;

enum ShapeKind {
	ball, box, cylinder, octahedron, icosahedron,
	halfSpace // everything below the local plane y = 0, only for fixed bodies
}
enum int shapeKinds = ShapeKind.max + 1;

enum int maxHullVertices = 32;
enum int maxHullFaces = 20;
enum int maxFaceVertices = 16;
enum int maxHullEdges = 48;
enum int cylinderSides = 16;

struct Hull {
	int vertexCount, faceCount, edgeCount, directionCount;
	Vec3[maxHullVertices] vertices;
	Vec3[maxHullFaces] normals;
	float[maxHullFaces] distances; // of the planes to the origin
	int[maxHullFaces] faceSizes;
	ubyte[maxFaceVertices][maxHullFaces] faces; // vertices of the faces, counter clockwise
	ubyte[2][maxHullEdges] edges;
	ubyte[maxHullEdges] edgeDirection;
	Vec3[maxHullEdges] directions; // different directions of the edges, without the opposite ones
}

struct Shape {
	ShapeKind kind;
	Vec3 size; // half extents, for a cylinder radius, half height, radius
	Hull* hull; // null for balls and half spaces
	float volume = 0;
	Vec3 inertia; // for the mass 1
	float radius = 0; // bounding sphere
}

private List!(Shape*) shapes; // equal shapes are shared

Shape* getShape(ShapeKind kind, Vec3 size) {
	foreach (s; shapes[]) {
		if (s.kind == kind && s.size == size) return s;
	}
	Shape* s = cast(Shape*)malloc(Shape.sizeof);
	*s = Shape(kind, size);
	shapes.put(s);
	switch (kind) {
		case ShapeKind.ball:
			s.volume = 4.0f / 3 * pi * size.x * size.x * size.x;
			float i = 0.4f * size.x * size.x;
			s.inertia = Vec3(i, i, i);
			s.radius = size.x;
			break;
		case ShapeKind.halfSpace:
			s.radius = 1e6;
			break;
		default:
			s.hull = cast(Hull*)malloc(Hull.sizeof);
			*s.hull = Hull.init;
			unitVertices(kind, *s.hull);
			foreach (ref v; s.hull.vertices[0 .. s.hull.vertexCount]) {
				v = v * size;
				s.radius = max(s.radius, v.length);
			}
			buildFaces(*s.hull);
			massProperties(*s);
	}
	return s;
}

private void unitVertices(ShapeKind kind, ref Hull h) {
	void put(float x, float y, float z) { h.vertices[h.vertexCount++] = Vec3(x, y, z); }
	if (kind == ShapeKind.box) {
		foreach (i; 0 .. 8) put(i & 1 ? 1 : -1, i & 2 ? 1 : -1, i & 4 ? 1 : -1);
	} else if (kind == ShapeKind.cylinder) {
		foreach (i; 0 .. cylinderSides) {
			float a = 2 * pi * i / cylinderSides;
			put(cosf(a), -1, sinf(a));
			put(cosf(a), 1, sinf(a));
		}
	} else if (kind == ShapeKind.octahedron) {
		foreach (i; 0 .. 3) {
			foreach (s; 0 .. 2) h.vertices[h.vertexCount++] = axis(i) * (s ? 1 : -1);
		}
	} else {
		enum float golden = 1.61803399f, l = 1 / 1.90211303f;
		foreach (i; 0 .. 4) {
			float a = (i & 1 ? 1 : -1) * l, b = (i & 2 ? 1 : -1) * golden * l;
			put(0, a, b);
			put(a, b, 0);
			put(b, 0, a);
		}
	}
}

// Every plane through three vertices with all others on one side is a face. Slow, but only done once per shape.
private void buildFaces(ref Hull h) {
	int n = h.vertexCount;
	float size = 0;
	foreach (v; h.vertices[0 .. n]) size = max(size, v.length);
	float tolerance = size * 1e-4f;
	foreach (i; 0 .. n) foreach (j; i + 1 .. n) foreach (k; j + 1 .. n) {
		Vec3 normal = normalize(cross(h.vertices[j] - h.vertices[i], h.vertices[k] - h.vertices[i]));
		float d = dot(normal, h.vertices[i]);
		if (d < 0) { normal = -normal; d = -d; }
		bool outside = false;
		foreach (v; h.vertices[0 .. n]) outside |= dot(normal, v) > d + tolerance;
		foreach (f; 0 .. h.faceCount) outside |= dot(h.normals[f], normal) > 0.9999f;
		if (outside) continue;
		// sorted by the angle around the center
		int f = h.faceCount++;
		h.normals[f] = normal;
		h.distances[f] = d;
		ubyte[maxFaceVertices] members;
		int count = 0;
		Vec3 center;
		foreach (v; 0 .. n) {
			if (dot(normal, h.vertices[v]) > d - tolerance) {
				members[count++] = cast(ubyte)v;
				center += h.vertices[v];
			}
		}
		center *= 1.0f / count;
		// gift wrapping: the next vertex has all others on its left
		int current = members[0];
		foreach (m; 0 .. count) {
			h.faces[f][m] = cast(ubyte)current;
			int next = -1;
			foreach (c; members[0 .. count]) {
				if (c == current) continue;
				if (next < 0 || dot(normal, cross(h.vertices[next] - h.vertices[current], h.vertices[c] - h.vertices[current])) < 0) next = c;
			}
			current = next;
		}
		h.faceSizes[f] = count;
	}
	foreach (f; 0 .. h.faceCount) {
		foreach (m; 0 .. h.faceSizes[f]) {
			int a = h.faces[f][m], b = h.faces[f][(m + 1) % h.faceSizes[f]];
			if (a > b) continue; // the other face has it the other way around
			Vec3 direction = normalize(h.vertices[b] - h.vertices[a]);
			int d = 0;
			while (d < h.directionCount && abs(dot(h.directions[d], direction)) < 0.9999f) d++;
			if (d == h.directionCount) h.directions[h.directionCount++] = direction;
			h.edges[h.edgeCount] = [cast(ubyte)a, cast(ubyte)b];
			h.edgeDirection[h.edgeCount++] = cast(ubyte)d;
		}
	}
}

// Sum over the tetrahedra between the origin and the triangles of the surface.
private void massProperties(ref Shape s) {
	Hull* h = s.hull;
	Vec3 second; // integrals of x^2, y^2, z^2
	foreach (f; 0 .. h.faceCount) {
		Vec3 a = h.vertices[h.faces[f][0]];
		foreach (m; 1 .. h.faceSizes[f] - 1) {
			Vec3 b = h.vertices[h.faces[f][m]], c = h.vertices[h.faces[f][m + 1]];
			float v = dot(a, cross(b, c)) / 6;
			s.volume += v;
			second += (a * a + b * b + c * c + a * b + b * c + c * a) * (v / 10);
		}
	}
	s.inertia = Vec3(second.y + second.z, second.x + second.z, second.x + second.y) * (1 / s.volume);
}

// Distance of a local point to the surface, negative inside, and the direction to the outside.
float signedDistance(Shape* s, Vec3 p, out Vec3 normal) {
	if (s.kind == ShapeKind.halfSpace) {
		normal = Vec3(0, 1, 0);
		return p.y;
	}
	if (s.kind == ShapeKind.ball) {
		float l = p.length;
		normal = l > 1e-6f ? p * (1 / l) : Vec3(0, 1, 0);
		return l - s.size.x;
	}
	if (s.kind == ShapeKind.box) {
		Vec3 q = Vec3(abs(p.x), abs(p.y), abs(p.z)) - s.size;
		Vec3 sign = Vec3(p.x < 0 ? -1 : 1, p.y < 0 ? -1 : 1, p.z < 0 ? -1 : 1);
		if (q.x <= 0 && q.y <= 0 && q.z <= 0) {
			int i = q.x > q.y ? (q.x > q.z ? 0 : 2) : (q.y > q.z ? 1 : 2);
			normal = axis(i) * sign;
			return q[i];
		}
		Vec3 o = maximum(q, Vec3(0, 0, 0));
		float l = o.length;
		normal = o * (1 / l) * sign;
		return l;
	}
	if (s.kind == ShapeKind.cylinder) {
		float r = sqrt(p.x * p.x + p.z * p.z);
		Vec3 radial = r > 1e-6f ? Vec3(p.x / r, 0, p.z / r) : Vec3(1, 0, 0);
		Vec3 up = Vec3(0, p.y < 0 ? -1 : 1, 0);
		float dr = r - s.size.x, dy = abs(p.y) - s.size.y;
		if (dr <= 0 && dy <= 0) {
			normal = dr > dy ? radial : up;
			return max(dr, dy);
		}
		Vec3 o = radial * max(dr, 0) + up * max(dy, 0);
		float l = o.length;
		normal = o * (1 / l);
		return l;
	}
	// largest distance to a plane, exact inside and in front of the faces
	float best = -1e30f;
	foreach (f; 0 .. s.hull.faceCount) {
		float d = dot(s.hull.normals[f], p) - s.hull.distances[f];
		if (d > best) { best = d; normal = s.hull.normals[f]; }
	}
	return best;
}
