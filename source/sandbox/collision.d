module sandbox.collision;

// Finds the contacts of the bodies with each other and with the terrain: sweep and prune for the bodies, bounding boxes
// for their parts, then the separating axis test and clipping of the touching faces (like in physsim/collision.d).
// Contacts are also reported for parts that could touch during the step (speculative contacts).

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.terrain;

enum float contactMargin = 0.02f;

struct ManifoldPoint {
	Vec3 onA, onB;
	uint feature;
}
enum int maxManifoldPoints = 5;

struct Manifold {
	Vec3 normal; // from b to a
	int count;
	ManifoldPoint[maxManifoldPoints] points;
}

private __gshared List!int order; // bodies sorted by low.x

// found(a, partA, b, partB, manifold). b = -1 is the terrain
void detectCollisions(float dt, scope void delegate(int, int, int, int, ref Manifold) found) {
	// insertion sort, the order hardly changes between steps
	int kept = 0;
	foreach (i; order[]) if (i < bodies.length) order[kept++] = i;
	order.resize(kept);
	foreach (i; kept .. bodies.length) order.put(i);
	float key(int i) { return bodies.data[i].used ? bodies.data[i].low.x : 1e30f; }
	foreach (i; 1 .. order.length) {
		int index = order[i];
		float k = key(index);
		int j = i - 1;
		while (j >= 0 && key(order[j]) > k) {
			order[j + 1] = order[j];
			j--;
		}
		order[j + 1] = index;
	}
	foreach (i; 0 .. order.length) {
		Body* a = &bodies[order[i]];
		if (!a.used) break;
		float reach = contactMargin + a.velocity.length * dt;
		foreach (j; i + 1 .. order.length) {
			Body* b = &bodies[order[j]];
			if (!b.used) break;
			// (nothing is faster than maxSpeed, see solver.d)
			if (b.low.x > a.high.x + reach + 1) break;
			if (!a.moving && !b.moving) continue;
			float r = reach + b.velocity.length * dt;
			if (apart(a.low, a.high, b.low, b.high, r)) continue;
			collideBodies(order[i], order[j], dt, found);
		}
		if (a.moving) collideTerrain(order[i], dt, found);
	}
}

private bool apart(Vec3 lowA, Vec3 highA, Vec3 lowB, Vec3 highB, float r) {
	return lowA.x > highB.x + r || lowB.x > highA.x + r || lowA.y > highB.y + r || lowB.y > highA.y + r || lowA.z > highB.z + r || lowB.z > highA.z + r;
}

private void collideBodies(int ia, int ib, float dt, scope void delegate(int, int, int, int, ref Manifold) found) {
	// always the same order, the solver recognizes its contacts by it
	if (bodies[ia].parts.length < bodies[ib].parts.length || (bodies[ia].parts.length == bodies[ib].parts.length && ia > ib)) { int t = ia; ia = ib; ib = t; }
	Body* a = &bodies[ia];
	Body* b = &bodies[ib];
	float margin = contactMargin + ((a.velocity - b.velocity).length + a.spin.length * a.radius + b.spin.length * b.radius) * dt;
	margin = min(margin, 0.5f);
	WorldHull ha = void, hb = void;
	foreach (int i, ref p; a.parts[]) {
		if (apart(p.low, p.high, b.low, b.high, margin)) continue;
		bool placed = false;
		foreach (int j, ref q; b.parts[]) {
			if (apart(p.low, p.high, q.low, q.high, margin)) continue;
			if (!placed && p.shape != ShapeKind.ball) placeHull(ha, *a, p);
			placed = true;
			Manifold m;
			if (p.shape == ShapeKind.ball && q.shape == ShapeKind.ball) {
				if (!ballBall(a.toWorld(p.center), p.half.x, b.toWorld(q.center), q.half.x, margin, m)) continue;
			} else if (p.shape == ShapeKind.ball) {
				placeHull(hb, *b, q);
				if (!ballHull(a.toWorld(p.center), p.half.x, hb, margin, m)) continue;
			} else if (q.shape == ShapeKind.ball) {
				if (!ballHull(b.toWorld(q.center), q.half.x, ha, margin, m)) continue;
				m.normal = -m.normal;
				Vec3 t = m.points[0].onA; m.points[0].onA = m.points[0].onB; m.points[0].onB = t;
			} else {
				placeHull(hb, *b, q);
				if (!hullHull(ha, hb, margin, m)) continue;
			}
			if (m.count > 0) found(ia, i, ib, j, m);
		}
	}
}

// Points on the surface of the part are compared with the distance field. Every point has its own normal.
private void collideTerrain(int index, float dt, scope void delegate(int, int, int, int, ref Manifold) found) {
	Body* b = &bodies[index];
	float margin = min(contactMargin + (b.velocity.length + b.spin.length * b.radius) * dt, 0.5f);
	foreach (int i, ref p; b.parts[]) {
		Vec3 c = b.toWorld(p.center);
		float reach = p.half.length + margin;
		float d = distanceAt(c);
		if (d > reach || (d >= maxDistance && reach < maxDistance)) continue;
		ManifoldPoint[64] points = void;
		Vec3[64] normals = void;
		int count = 0;
		void test(Vec3 x, uint feature) {
			float distance = distanceAt(x);
			if (distance > margin || count >= points.length) return;
			Vec3 n = normalAt(x);
			normals[count] = n;
			points[count] = ManifoldPoint(x, x - n * distance, feature);
			count++;
		}
		if (p.shape == ShapeKind.ball) {
			// The distances are not exact near edited places: a few steps towards the surface, from some directions
			float r = p.half.x;
			Vec3 toward = -normalAt(c);
			foreach (k; 0 .. 3) {
				Vec3 x = c + toward * r;
				toward = normalize(toward * r - normalAt(x) * (0.5f * r));
			}
			test(c + toward * r, 0);
			foreach (k; 0 .. 12) test(c + unitHulls[ShapeKind.rock].vertices[k] * r, k + 1);
		} else {
			Quaternion q = b.rotation * p.rotation;
			const(Hull)* h = &unitHulls[p.shape];
			foreach (k; 0 .. h.vertexCount) test(c + q.rotate(h.vertices[k] * p.half), k);
			// the nodes of the terrain are 0.5 m apart, long edges and large faces need more points
			foreach (k; 0 .. h.edgeCount) {
				Vec3 v = h.vertices[h.edges[k][0]] * p.half, w = h.vertices[h.edges[k][1]] * p.half;
				int n = min(cast(int)((w - v).length / 0.6f), 5);
				foreach (s; 1 .. n) test(c + q.rotate(mix(v, w, cast(float)s / n)), 0x100 + k * 8 + s);
			}
			foreach (f; 0 .. h.faceCount) {
				Vec3 middle;
				int size = h.faceSizes[f];
				foreach (k; 0 .. size) middle += h.vertices[h.faces[f][k]] * p.half * (1.0f / size);
				foreach (k; 0 .. size) {
					Vec3 v = h.vertices[h.faces[f][k]] * p.half;
					if ((v - middle).lengthSquared > 0.5f) test(c + q.rotate(mix(middle, v, 0.5f)), 0x400 + f * 16 + k);
				}
				if (size != 3) test(c + q.rotate(middle), 0x800 + f);
			}
		}
		if (count == 0) continue;
		// the most important points of similar directions together
		bool[64] taken = false;
		foreach (first; 0 .. count) {
			if (taken[first]) continue;
			ManifoldPoint[64] group = void;
			Vec3 n;
			int size = 0;
			foreach (k; first .. count) {
				if (taken[k] || dot(normals[k], normals[first]) < 0.8f) continue;
				taken[k] = true;
				group[size++] = points[k];
				n += normals[k];
			}
			Manifold m;
			m.normal = normalize(n);
			reduce(group[0 .. size], m);
			found(index, i, -1, 0, m);
		}
	}
}

private bool ballBall(Vec3 a, float ra, Vec3 b, float rb, float margin, ref Manifold m) {
	Vec3 d = a - b;
	float l = d.length;
	if (l - ra - rb > margin) return false;
	m.normal = l > 1e-6f ? d * (1 / l) : Vec3(0, 1, 0);
	m.points[m.count++] = ManifoldPoint(a - m.normal * ra, b + m.normal * rb, 0);
	return true;
}

private bool ballHull(Vec3 c, float radius, ref const WorldHull h, float margin, ref Manifold m) {
	Vec3 closest, normal;
	if (closestPoint(h, c, radius + margin, closest, normal) - radius > margin) return false;
	m.normal = normal;
	m.points[m.count++] = ManifoldPoint(c - normal * radius, closest, 0);
	return true;
}

bool hullHull(ref const WorldHull a, ref const WorldHull b, float margin, ref Manifold m) {
	Vec3 between = b.center - a.center;

	static float faceQuery(ref const WorldHull a, ref const WorldHull b, float margin, out int face) {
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

private bool edgeContact(ref const WorldHull a, ref const WorldHull b, Vec3 n, int directionA, int directionB, ref Manifold m) {
	// the edge with this direction that is furthest along the axis
	static int support(ref const WorldHull h, int direction, Vec3 n) {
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
private void faceContact(ref const WorldHull a, ref const WorldHull b, int face, float margin, ref Manifold m) {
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

// Keeps at most five points: the deepest one and the outermost ones along four fixed directions.
// Points that only hover above the surface count less, and nothing here depends on another choice,
// so a body at rest keeps the same points from step to step.
private void reduce(ManifoldPoint[] points, ref Manifold m) {
	if (points.length <= maxManifoldPoints) {
		foreach (i, ref p; points) m.points[i] = p;
		m.count = cast(int)points.length;
		return;
	}
	Vec3 n = m.normal; // from b to a, onA - onB along it is the distance
	Vec3 t = anyPerpendicular(n), s = cross(n, t);
	Vec3[maxManifoldPoints] directions = [Vec3(0, 0, 0), t + s * 0.13f, s - t * 0.13f, t * -1 - s * 0.13f, t * 0.13f - s];
	int[maxManifoldPoints] chosen;
	foreach (k, d; directions) {
		float best = -1e30f;
		foreach (int i, ref p; points) {
			float v = dot(p.onA - points[0].onA, d) - dot(p.onA - p.onB, n) * 10;
			if (v > best) { best = v; chosen[k] = i; }
		}
		bool duplicate = false;
		foreach (other; chosen[0 .. k]) duplicate |= other == chosen[k];
		if (!duplicate) m.points[m.count++] = points[chosen[k]];
	}
}
