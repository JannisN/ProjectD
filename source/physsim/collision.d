module physsim.collision;

// Collision detection of the rigid bodies: sweep and prune, separating axis test, clipping of the touching faces.
// Contacts are also reported for bodies that could touch during the step (speculative contacts).

import object;
import physsim.math;
import physsim.shapes;
import physsim.world;

enum float contactMargin = 0.02f;

struct ManifoldPoint {
	Vec3 onA, onB;
	uint feature;
}
struct Manifold {
	int a, b;
	Vec3 normal; // from b to a
	int count;
	ManifoldPoint[4] points;
}
List!Manifold manifolds;

private List!Vec3 worldVertices, worldNormals, worldDirections;
private List!float worldDistances;
private List!int order; // moving bodies sorted by low.x

private struct WorldHull {
	Hull* hull;
	Vec3* vertices, normals, directions;
	float* distances;
	this(ref Body b) {
		hull = b.shape.hull;
		vertices = worldVertices.data + b.vertexOffset;
		normals = worldNormals.data + b.normalOffset;
		distances = worldDistances.data + b.normalOffset;
		directions = worldDirections.data + b.directionOffset;
	}
	float supportMin(Vec3 n) {
		float best = 1e30f;
		foreach (i; 0 .. hull.vertexCount) best = min(best, dot(vertices[i], n));
		return best;
	}
	float supportMax(Vec3 n) {
		float best = -1e30f;
		foreach (i; 0 .. hull.vertexCount) best = max(best, dot(vertices[i], n));
		return best;
	}
}

void detectCollisions(float dt) {
	manifolds.clear();
	worldVertices.clear();
	worldNormals.clear();
	worldDirections.clear();
	worldDistances.clear();
	foreach (ref b; bodies[]) prepare(b, dt);

	// insertion sort, the order hardly changes between steps
	if (order.length != bodies.length) {
		order.resize(bodies.length);
		foreach (i; 0 .. bodies.length) order[i] = i;
	}
	foreach (i; 1 .. order.length) {
		int index = order[i];
		float key = bodies[index].low.x;
		int j = i - 1;
		while (j >= 0 && bodies[order[j]].low.x > key) {
			order[j + 1] = order[j];
			j--;
		}
		order[j + 1] = index;
	}
	foreach (i; 0 .. order.length) {
		Body* a = &bodies[order[i]];
		foreach (j; i + 1 .. order.length) {
			Body* b = &bodies[order[j]];
			if (b.low.x > a.high.x) break;
			if (a.low.y > b.high.y || b.low.y > a.high.y || a.low.z > b.high.z || b.low.z > a.high.z) continue;
			if (a.fixed && b.fixed) continue;
			int first = min(order[i], order[j]), second = max(order[i], order[j]);
			if (a.jointed && b.jointed && connected(first, second)) continue;
			collide(first, second, dt);
		}
	}
}

private bool connected(int a, int b) {
	foreach (ref j; joints[]) {
		if ((j.a == a && j.b == b) || (j.a == b && j.b == a)) return true;
	}
	return false;
}

private void prepare(ref Body b, float dt) {
	if (b.shape.kind == ShapeKind.halfSpace) {
		// is handled by the axis aligned walls: everything behind the plane
		Vec3 n = b.rotation.rotate(Vec3(0, 1, 0));
		b.low = Vec3(-1e6, -1e6, -1e6);
		b.high = Vec3(1e6, 1e6, 1e6);
		if (n.x > 0.99f) b.high.x = b.position.x;
		if (n.x < -0.99f) b.low.x = b.position.x;
		if (n.y > 0.99f) b.high.y = b.position.y;
		if (n.z > 0.99f) b.high.z = b.position.z;
		if (n.z < -0.99f) b.low.z = b.position.z;
		return;
	}
	Vec3 low = b.position, high = b.position;
	if (b.shape.hull is null) {
		Vec3 r = Vec3(b.shape.radius, b.shape.radius, b.shape.radius);
		low = low - r;
		high = high + r;
	} else {
		Hull* h = b.shape.hull;
		b.vertexOffset = worldVertices.length;
		b.normalOffset = worldNormals.length;
		b.directionOffset = worldDirections.length;
		foreach (v; h.vertices[0 .. h.vertexCount]) {
			Vec3 p = b.toWorld(v);
			low = minimum(low, p);
			high = maximum(high, p);
			worldVertices.put(p);
		}
		foreach (i; 0 .. h.faceCount) {
			Vec3 n = b.rotation.rotate(h.normals[i]);
			worldNormals.put(n);
			worldDistances.put(h.distances[i] + dot(n, b.position));
		}
		foreach (d; h.directions[0 .. h.directionCount]) worldDirections.put(b.rotation.rotate(d));
	}
	float reach = contactMargin * 0.5f + (b.spin.length * b.shape.radius + abs(gravity) * dt) * dt;
	Vec3 way = b.velocity * dt, r = Vec3(reach, reach, reach);
	b.low = minimum(low, low + way) - r;
	b.high = maximum(high, high + way) + r;
}

private void collide(int ia, int ib, float dt) {
	Body* a = &bodies[ia];
	Body* b = &bodies[ib];
	float margin = contactMargin + ((a.velocity - b.velocity).length + a.spin.length * a.shape.radius * !a.fixed
		+ b.spin.length * b.shape.radius * !b.fixed + abs(gravity) * dt) * dt;
	Manifold m;
	m.a = ia;
	m.b = ib;
	bool swapped = false;
	// order: half space, ball, hull
	int rank(Body* x) { return x.shape.kind == ShapeKind.halfSpace ? 0 : x.shape.kind == ShapeKind.ball ? 1 : 2; }
	if (rank(a) > rank(b)) {
		Body* t = a; a = b; b = t;
		swapped = true;
	}
	// the functions return the normal from the second to the first body
	bool hit;
	if (rank(a) == 0) hit = rank(b) == 1 ? halfSpaceBall(a, b, margin, m) : halfSpaceHull(a, b, margin, m);
	else if (rank(a) == 1) hit = rank(b) == 1 ? ballBall(a, b, margin, m) : ballHull(a, b, margin, m);
	else hit = hullHull(a, b, margin, m);
	if (!hit || m.count == 0) return;
	if (swapped) {
		m.normal = -m.normal;
		foreach (ref p; m.points[0 .. m.count]) {
			Vec3 t = p.onA; p.onA = p.onB; p.onB = t;
		}
	}
	manifolds.put(m);
}

private bool halfSpaceBall(Body* plane, Body* ball, float margin, ref Manifold m) {
	Vec3 n = plane.rotation.rotate(Vec3(0, 1, 0));
	float d = dot(ball.position - plane.position, n);
	if (d - ball.shape.size.x > margin) return false;
	m.normal = -n;
	m.points[m.count++] = ManifoldPoint(ball.position - n * d, ball.position - n * ball.shape.size.x, 0);
	return true;
}

private bool halfSpaceHull(Body* plane, Body* b, float margin, ref Manifold m) {
	Vec3 n = plane.rotation.rotate(Vec3(0, 1, 0));
	WorldHull h = WorldHull(*b);
	ManifoldPoint[maxHullVertices] points = void;
	int count = 0;
	foreach (i; 0 .. h.hull.vertexCount) {
		float d = dot(h.vertices[i] - plane.position, n);
		if (d < margin) points[count++] = ManifoldPoint(h.vertices[i] - n * d, h.vertices[i], i);
	}
	m.normal = -n;
	reduce(points[0 .. count], m);
	return true;
}

private bool ballBall(Body* a, Body* b, float margin, ref Manifold m) {
	Vec3 d = a.position - b.position;
	float l = d.length;
	if (l - a.shape.size.x - b.shape.size.x > margin) return false;
	m.normal = l > 1e-6f ? d * (1 / l) : Vec3(0, 1, 0);
	m.points[m.count++] = ManifoldPoint(a.position - m.normal * a.shape.size.x, b.position + m.normal * b.shape.size.x, 0);
	return true;
}

private Vec3 closestOnSegment(Vec3 p, Vec3 a, Vec3 b) {
	Vec3 d = b - a;
	return a + d * clamp(dot(p - a, d) / dot(d, d), 0, 1);
}

private bool ballHull(Body* ball, Body* b, float margin, ref Manifold m) {
	WorldHull h = WorldHull(*b);
	Vec3 c = ball.position;
	float radius = ball.shape.size.x;
	int inside = 0; // face with the largest distance
	float best = -1e30f;
	foreach (f; 0 .. h.hull.faceCount) {
		float d = dot(h.normals[f], c) - h.distances[f];
		if (d > radius + margin) return false;
		if (d > best) { best = d; inside = f; }
	}
	Vec3 closest = c - h.normals[inside] * best;
	Vec3 normal = h.normals[inside];
	float distance = best;
	if (best > 0) {
		// center outside: closest point of all faces in front of it
		distance = 1e30f;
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
				Vec3 q = closestOnSegment(c, v, w);
				float l = (q - c).length;
				if (l < edgeDistance) { edgeDistance = l; onEdge = q; }
			}
			Vec3 q = within ? p : onEdge;
			float l = (q - c).length;
			if (l < distance) { distance = l; closest = q; }
		}
		if (distance > 1e-5f) normal = (c - closest) * (1 / distance);
	}
	if (distance - radius > margin) return false;
	m.normal = normal;
	m.points[m.count++] = ManifoldPoint(c - normal * radius, closest, 0);
	return true;
}

private bool hullHull(Body* bodyA, Body* bodyB, float margin, ref Manifold m) {
	WorldHull a = WorldHull(*bodyA), b = WorldHull(*bodyB);
	Vec3 between = bodyB.position - bodyA.position;

	static float faceQuery(ref WorldHull a, ref WorldHull b, float margin, out int face) {
		float best = -1e30f;
		foreach (f; 0 .. a.hull.faceCount) {
			float s = b.supportMin(a.normals[f]) - a.distances[f];
			if (s > best) {
				best = s;
				face = f;
				if (s > margin) break;
			}
		}
		return best;
	}
	int faceA, faceB;
	float separationA = faceQuery(a, b, margin, faceA);
	if (separationA > margin) return false;
	float separationB = faceQuery(b, a, margin, faceB);
	if (separationB > margin) return false;

	float edgeSeparation = -1e30f;
	Vec3 edgeAxis;
	int directionA, directionB;
	foreach (i; 0 .. a.hull.directionCount) {
		foreach (j; 0 .. b.hull.directionCount) {
			Vec3 n = cross(a.directions[i], b.directions[j]);
			float l = n.length;
			if (l < 0.02f) continue;
			n = n * ((dot(n, between) < 0 ? -1 : 1) / l);
			float s = b.supportMin(n) - a.supportMax(n);
			if (s > edgeSeparation) {
				edgeSeparation = s;
				edgeAxis = n;
				directionA = i;
				directionB = j;
				if (s > margin) return false;
			}
		}
	}
	// faces are preferred, they give more contact points
	if (edgeSeparation > max(separationA, separationB) + 0.005f) {
		return edgeContact(a, b, edgeAxis, directionA, directionB, m);
	}
	if (separationB > separationA + 0.003f) {
		faceContact(b, a, faceB, margin, m);
		// the normal was from a to b, the points are in the wrong order
		m.normal = -m.normal;
		foreach (ref p; m.points[0 .. m.count]) {
			Vec3 t = p.onA; p.onA = p.onB; p.onB = t;
			p.feature |= 0x8000_0000;
		}
	} else {
		faceContact(a, b, faceA, margin, m);
	}
	return true;
}

private bool edgeContact(ref WorldHull a, ref WorldHull b, Vec3 n, int directionA, int directionB, ref Manifold m) {
	// the edge with this direction that is furthest along the axis
	static int support(ref WorldHull h, int direction, Vec3 n) {
		int result = 0;
		float best = -1e30f;
		foreach (e; 0 .. h.hull.edgeCount) {
			if (h.hull.edgeDirection[e] != direction) continue;
			float d = dot(h.vertices[h.hull.edges[e][0]] + h.vertices[h.hull.edges[e][1]], n);
			if (d > best) { best = d; result = e; }
		}
		return result;
	}
	int ea = support(a, directionA, n), eb = support(b, directionB, -n);
	Vec3 p1 = a.vertices[a.hull.edges[ea][0]], d1 = a.vertices[a.hull.edges[ea][1]] - p1;
	Vec3 p2 = b.vertices[b.hull.edges[eb][0]], d2 = b.vertices[b.hull.edges[eb][1]] - p2;
	// closest points of two lines
	Vec3 r = p1 - p2;
	float aa = dot(d1, d1), bb = dot(d2, d2), ab = dot(d1, d2), ar = dot(d1, r), br = dot(d2, r);
	float determinant = aa * bb - ab * ab;
	float s = determinant > 1e-12f ? clamp((ab * br - ar * bb) / determinant, 0, 1) : 0.5f;
	float t = clamp((ab * s + br) / bb, 0, 1);
	m.normal = -n;
	m.points[m.count++] = ManifoldPoint(p1 + d1 * s, p2 + d2 * t, 0x4000_0000 | ea << 8 | eb);
	return true;
}

// clips the face of b that is most parallel to the face of a
private void faceContact(ref WorldHull a, ref WorldHull b, int face, float margin, ref Manifold m) {
	Vec3 n = a.normals[face];
	int incident = 0;
	float lowest = 1e30f;
	foreach (f; 0 .. b.hull.faceCount) {
		float d = dot(b.normals[f], n);
		if (d < lowest) { lowest = d; incident = f; }
	}
	enum int maxPoints = maxFaceVertices * 2;
	Vec3[maxPoints][2] polygon = void;
	uint[maxPoints][2] features = void;
	int current = 0, count = b.hull.faceSizes[incident];
	foreach (i; 0 .. count) {
		int v = b.hull.faces[incident][i];
		polygon[0][i] = b.vertices[v];
		features[0][i] = v;
	}
	int sides = a.hull.faceSizes[face];
	foreach (i; 0 .. sides) {
		Vec3 v = a.vertices[a.hull.faces[face][i]], w = a.vertices[a.hull.faces[face][(i + 1) % sides]];
		Vec3 outside = cross(w - v, n);
		int next = 1 - current, kept = 0;
		foreach (k; 0 .. count) {
			int l = (k + 1) % count;
			Vec3 p = polygon[current][k], q = polygon[current][l];
			float dp = dot(outside, p - v), dq = dot(outside, q - v);
			if (dp <= 0) {
				polygon[next][kept] = p;
				features[next][kept++] = features[current][k];
			}
			if (dp * dq < 0 && kept < maxPoints) {
				polygon[next][kept] = p + (q - p) * (dp / (dp - dq));
				features[next][kept++] = (features[current][k] & 0xff) << 8 | (i + 1) << 16 | (dp <= 0 ? 0x20 : 0x40);
			}
			if (kept >= maxPoints - 1) break;
		}
		current = next;
		count = kept;
		if (count == 0) return;
	}
	ManifoldPoint[maxPoints] points = void;
	int kept = 0;
	foreach (i; 0 .. count) {
		Vec3 p = polygon[current][i];
		float d = dot(n, p) - a.distances[face];
		if (d < margin) points[kept++] = ManifoldPoint(p - n * d, p, features[current][i]);
	}
	m.normal = -n;
	reduce(points[0 .. kept], m);
}

// keeps at most four points: the deepest one and those that span the largest area
private void reduce(ManifoldPoint[] points, ref Manifold m) {
	if (points.length <= 4) {
		foreach (i, ref p; points) m.points[i] = p;
		m.count = cast(int)points.length;
		return;
	}
	Vec3 n = m.normal; // from b to a, onA - onB along it is the distance
	int pick(scope float delegate(ref ManifoldPoint) value) {
		int result = 0;
		float best = -1e30f;
		foreach (int i, ref p; points) {
			float v = value(p);
			if (v > best) { best = v; result = i; }
		}
		return result;
	}
	int[4] chosen;
	// with a small preference for one direction, so that the choice does not change all the time
	Vec3 t = anyPerpendicular(n);
	chosen[0] = pick((ref ManifoldPoint p) => -dot(p.onA - p.onB, n) * 10 + dot(p.onA, t) * 0.1f);
	Vec3 p0 = points[chosen[0]].onA;
	chosen[1] = pick((ref ManifoldPoint p) => (p.onA - p0).lengthSquared);
	Vec3 p1 = points[chosen[1]].onA;
	Vec3 side = cross(p1 - p0, n);
	chosen[2] = pick((ref ManifoldPoint p) => dot(p.onA - p0, side));
	chosen[3] = pick((ref ManifoldPoint p) => -dot(p.onA - p0, side));
	foreach (i, c; chosen) {
		bool duplicate = false;
		foreach (other; chosen[0 .. i]) duplicate |= other == c;
		if (!duplicate) m.points[m.count++] = points[c];
	}
}
