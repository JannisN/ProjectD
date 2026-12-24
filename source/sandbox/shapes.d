module sandbox.shapes;

// The convex shapes that bodies are made of. Every shape is stored once in the cube from -1 to 1 and scaled for its use.

import object;
import sandbox.math;

enum ShapeKind : ubyte { box, wedge, cylinder, rock, ball }

enum int maxHullVertices = 24;
enum int maxHullFaces = 20;
enum int maxFaceVertices = 12;
enum int maxHullEdges = 36;
enum int cylinderSides = 12;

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

// integrals over the shape
struct Moments {
	float volume = 0;
	Vec3 first;
	Sym3 second; // x x^T
}

__gshared Hull[ShapeKind.max] unitHulls; // not for the ball
__gshared Moments[ShapeKind.max + 1] unitMoments;

void initShapes() {
	foreach (int k; 0 .. ShapeKind.max) {
		Hull* h = &unitHulls[k];
		*h = Hull.init;
		unitVertices(cast(ShapeKind)k, *h);
		buildFaces(*h);
		unitMoments[k] = integrate(*h);
	}
	Moments* ball = &unitMoments[ShapeKind.ball];
	ball.volume = 4.0f / 3 * pi;
	ball.second = Sym3(ball.volume / 5, ball.volume / 5, ball.volume / 5);
}

private void unitVertices(ShapeKind kind, ref Hull h) {
	void put(float x, float y, float z) { h.vertices[h.vertexCount++] = Vec3(x, y, z); }
	if (kind == ShapeKind.box) {
		foreach (i; 0 .. 8) put(i & 1 ? 1 : -1, i & 2 ? 1 : -1, i & 4 ? 1 : -1);
	} else if (kind == ShapeKind.wedge) {
		// a ramp that rises towards +z
		foreach (i; 0 .. 2) {
			float x = i ? 1 : -1;
			put(x, -1, -1);
			put(x, -1, 1);
			put(x, 1, 1);
		}
	} else if (kind == ShapeKind.cylinder) {
		foreach (i; 0 .. cylinderSides) {
			float a = 2 * pi * i / cylinderSides;
			put(cosf(a), -1, sinf(a));
			put(cosf(a), 1, sinf(a));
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
	enum float tolerance = 1e-4f;
	foreach (i; 0 .. n) foreach (j; i + 1 .. n) foreach (k; j + 1 .. n) {
		Vec3 normal = normalize(cross(h.vertices[j] - h.vertices[i], h.vertices[k] - h.vertices[i]));
		float d = dot(normal, h.vertices[i]);
		bool above = false, below = false;
		foreach (v; h.vertices[0 .. n]) {
			above |= dot(normal, v) > d + tolerance;
			below |= dot(normal, v) < d - tolerance;
		}
		if (above && below) continue;
		if (above) { normal = -normal; d = -d; }
		bool known = false;
		foreach (f; 0 .. h.faceCount) known |= dot(h.normals[f], normal) > 0.9999f;
		if (known) continue;
		int f = h.faceCount++;
		h.normals[f] = normal;
		h.distances[f] = d;
		ubyte[maxFaceVertices] members;
		int count = 0;
		foreach (v; 0 .. n) {
			if (dot(normal, h.vertices[v]) > d - tolerance) members[count++] = cast(ubyte)v;
		}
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

// sum over the tetrahedra between the origin and the triangles of the surface
private Moments integrate(ref Hull h) {
	Moments r;
	foreach (f; 0 .. h.faceCount) {
		Vec3 a = h.vertices[h.faces[f][0]];
		foreach (m; 1 .. h.faceSizes[f] - 1) {
			Vec3 b = h.vertices[h.faces[f][m]], c = h.vertices[h.faces[f][m + 1]];
			float v = dot(a, cross(b, c)) / 6;
			r.volume += v;
			r.first += (a + b + c) * (v / 4);
			r.second.addOuter(a, v / 20);
			r.second.addOuter(b, v / 20);
			r.second.addOuter(c, v / 20);
			r.second.addOuter(a + b + c, v / 20);
		}
	}
	return r;
}

Moments scaledMoments(ShapeKind kind, Vec3 half) {
	Moments m = unitMoments[kind];
	float s = half.x * half.y * half.z;
	m.volume *= s;
	m.first = m.first * half * s;
	m.second.xx *= half.x * half.x * s;
	m.second.yy *= half.y * half.y * s;
	m.second.zz *= half.z * half.z * s;
	m.second.xy *= half.x * half.y * s;
	m.second.xz *= half.x * half.z * s;
	m.second.yz *= half.y * half.z * s;
	return m;
}

// a scaled shape somewhere in the world
struct WorldHull {
	const(Hull)* hull;
	Vec3[maxHullVertices] vertices = void;
	Vec3[maxHullFaces] normals = void;
	float[maxHullFaces] distances = void;
	Vec3[maxHullEdges] directions = void;
	Vec3 center;

	void place(ShapeKind kind, Vec3 half, Vec3 position, Quaternion rotation) {
		hull = &unitHulls[kind];
		center = position;
		Vec3 ax = rotation.rotate(Vec3(1, 0, 0)), ay = rotation.rotate(Vec3(0, 1, 0)), az = rotation.rotate(Vec3(0, 0, 1));
		Vec3 sx = ax * half.x, sy = ay * half.y, sz = az * half.z;
		Vec3 ix = ax * (1 / half.x), iy = ay * (1 / half.y), iz = az * (1 / half.z);
		foreach (i; 0 .. hull.vertexCount) {
			Vec3 v = hull.vertices[i];
			vertices[i] = position + sx * v.x + sy * v.y + sz * v.z;
		}
		foreach (f; 0 .. hull.faceCount) {
			Vec3 n = hull.normals[f];
			normals[f] = normalize(ix * n.x + iy * n.y + iz * n.z);
			distances[f] = dot(normals[f], vertices[hull.faces[f][0]]);
		}
		foreach (i; 0 .. hull.directionCount) {
			Vec3 d = hull.directions[i];
			directions[i] = normalize(sx * d.x + sy * d.y + sz * d.z);
		}
	}
	float supportMin(Vec3 n) const {
		float best = 1e30f;
		foreach (i; 0 .. hull.vertexCount) best = min(best, dot(vertices[i], n));
		return best;
	}
	float supportMax(Vec3 n) const {
		float best = -1e30f;
		foreach (i; 0 .. hull.vertexCount) best = max(best, dot(vertices[i], n));
		return best;
	}
}

// the nearest point of the surface. Returns the distance, negative inside. normal points to the outside
float closestPoint(ref const WorldHull h, Vec3 c, float limit, out Vec3 closest, out Vec3 normal) {
	int nearest = 0; // face with the largest distance
	float best = -1e30f;
	foreach (f; 0 .. h.hull.faceCount) {
		float d = dot(h.normals[f], c) - h.distances[f];
		if (d > limit) return d;
		if (d > best) { best = d; nearest = f; }
	}
	closest = c - h.normals[nearest] * best;
	normal = h.normals[nearest];
	if (best <= 0) return best;
	// outside: the closest point of all faces in front of it
	float distance = 1e30f;
	foreach (f; 0 .. h.hull.faceCount) {
		float d = dot(h.normals[f], c) - h.distances[f];
		if (d <= 0) continue;
		Vec3 p = c - h.normals[f] * d;
		bool within = true;
		Vec3 onEdge = p;
		float edgeDistance = 1e30f;
		int n = h.hull.faceSizes[f];
		foreach (i; 0 .. n) {
			Vec3 v = h.vertices[h.hull.faces[f][i]], w = h.vertices[h.hull.faces[f][(i + 1) % n]];
			if (dot(cross(w - v, h.normals[f]), p - v) <= 0) continue;
			within = false;
			Vec3 e = w - v;
			Vec3 q = v + e * clamp(dot(c - v, e) / dot(e, e), 0, 1);
			float l = (q - c).length;
			if (l < edgeDistance) { edgeDistance = l; onEdge = q; }
		}
		Vec3 q = within ? p : onEdge;
		float l = (q - c).length;
		if (l < distance) { distance = l; closest = q; }
	}
	if (distance > 1e-5f) normal = (c - closest) * (1 / distance);
	return distance;
}

// distance along the ray to a shape, or a negative number
float raycastHull(ref const WorldHull h, Vec3 origin, Vec3 direction, float range, out Vec3 normal) {
	float enter = 0, leave = range;
	bool outside = false;
	foreach (f; 0 .. h.hull.faceCount) {
		float d = dot(h.normals[f], origin) - h.distances[f], s = dot(h.normals[f], direction);
		if (abs(s) < 1e-7f) {
			if (d > 0) return -1;
			continue;
		}
		float t = -d / s;
		if (s < 0) {
			if (t > enter) { enter = t; normal = h.normals[f]; outside = true; }
		} else {
			leave = min(leave, t);
		}
		if (enter > leave) return -1;
	}
	return outside ? enter : -1;
}
float raycastBall(Vec3 center, float radius, Vec3 origin, Vec3 direction, float range, out Vec3 normal) {
	Vec3 o = origin - center;
	float b = dot(o, direction), c = dot(o, o) - radius * radius, d = b * b - c;
	if (d < 0 || c < 0) return -1;
	float t = -b - sqrt(d);
	if (t < 0 || t > range) return -1;
	normal = (o + direction * t) * (1 / radius);
	return t;
}
