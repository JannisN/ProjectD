module sandbox.structures;

// Building: which part fits where, what holds a structure, and how it falls apart.
// The parts of a body that touch each other are glued together. A structure stands as long as it is stuck in the ground
// somewhere. Every part has a support: it is largest at the ground and decreases along the way, quickly to the side and
// slowly upwards. Parts without support break off and become bodies that fall.

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.collision : hullHull, Manifold;
import sandbox.terrain;
import sandbox.effects;
import sandbox.solver : forgetContacts;
import sandbox.water : rebuildSpans;

// water flows around a structure and no grass grows in it
void surroundingsChanged(Vec3 low, Vec3 high) {
	rebuildSpans(low - Vec3(0.5f, 0, 0.5f), high + Vec3(0.5f, 0, 0.5f));
	redraw(low, high);
}
bool insideStructure(Vec3 p) {
	foreach (ref b; bodies[]) {
		if (!b.used || !b.fixed || b.low.x > p.x + 0.2f || b.high.x < p.x - 0.2f || b.low.z > p.z + 0.2f || b.high.z < p.z - 0.2f || b.low.y > p.y + 0.3f || b.high.y < p.y) continue;
		foreach (ref q; b.parts[])
			if (q.material != Material.leaves && q.low.x < p.x + 0.2f && q.high.x > p.x - 0.2f && q.low.z < p.z + 0.2f && q.high.z > p.z - 0.2f && q.low.y < p.y + 0.3f && q.high.y > p.y - 0.1f) return true;
	}
	return false;
}

struct PieceInfo {
	string name;
	ShapeKind shape;
	Vec3 half;
}
immutable PieceInfo[9] pieces = [
	PieceInfo("Block", ShapeKind.box, Vec3(0.5f, 0.5f, 0.5f)),
	PieceInfo("Small block", ShapeKind.box, Vec3(0.25f, 0.25f, 0.25f)),
	PieceInfo("Wall", ShapeKind.box, Vec3(1, 1, 0.125f)),
	PieceInfo("Floor", ShapeKind.box, Vec3(1, 0.125f, 1)),
	PieceInfo("Pillar", ShapeKind.box, Vec3(0.25f, 1.5f, 0.25f)),
	PieceInfo("Beam", ShapeKind.box, Vec3(1.5f, 0.125f, 0.125f)),
	PieceInfo("Ramp", ShapeKind.wedge, Vec3(1, 0.5f, 1)),
	PieceInfo("Column", ShapeKind.cylinder, Vec3(0.5f, 1, 0.5f)),
	PieceInfo("Dam", ShapeKind.box, Vec3(2, 1.5f, 0.5f)),
];
enum float grid = 0.25f;
enum int maxParts = 4000;

Quaternion pieceRotation(int yaw, int tilt) {
	Quaternion y = Quaternion.rotation(Vec3(0, 1, 0), yaw * pi / 2);
	if (tilt == 0) return y;
	return y * (tilt == 3 ? Quaternion.rotation(Vec3(0, 0, 1), pi / 2) : Quaternion.rotation(Vec3(1, 0, 0), tilt * pi / 2));
}

// ---- what holds together ------------------------------------------------------------------------

// The axis along which two parts of a body touch, or -1
private int touching(ref const Part p, ref const Part q) {
	Vec3 d = q.center - p.center, e = p.extents + q.extents;
	int axis = -1;
	float least = 1e30f;
	foreach (i; 0 .. 3) {
		float overlap = e[i] - abs(d[i]);
		if (overlap < -0.02f) return -1;
		if (overlap < least) { least = overlap; axis = i; }
	}
	foreach (i; 0 .. 3) if (i != axis && e[i] - abs(d[i]) < 0.04f) return -1; // only an edge
	return axis;
}

bool stuckInGround(ref const Body b, ref const Part p) {
	Vec3 c = b.toWorld(p.center);
	if (p.shape == ShapeKind.ball) return p.material != Material.leaves && distanceAt(c) < p.half.x * 0.5f;
	if (distanceAt(c) > min(p.half.length + 0.1f, maxDistance - 0.01f)) return false;
	Quaternion q = b.rotation * p.rotation;
	if (distanceAt(c) < 0.1f) return true;
	const(Hull)* h = &unitHulls[p.shape];
	foreach (v; h.vertices[0 .. h.vertexCount]) {
		// the corners, and points between them and the center
		if (distanceAt(c + q.rotate(v * p.half)) < 0.1f) return true;
		if (distanceAt(c + q.rotate(v * p.half * Vec3(0.5f, 1, 0.5f))) < 0.1f) return true;
	}
	return false;
}

private struct Bond {
	int a, b;
	float up = 0; // height of b above a, if they lie on each other, otherwise 0
	float side = 0; // horizontal distance
}
private __gshared List!Bond bonds;
private __gshared List!float support;
private __gshared List!int labels;

private void findBonds(ref const Body b) {
	bonds.clear();
	foreach (int i; 0 .. b.parts.length) {
		const Part* p = &b.parts.data[i];
		foreach (int j; i + 1 .. b.parts.length) {
			const Part* q = &b.parts.data[j];
			int axis = touching(*p, *q);
			if (axis < 0) continue;
			Vec3 d = b.rotation.rotate(q.center - p.center), n = b.rotation.rotate(.axis(axis));
			Bond o = Bond(i, j);
			if (abs(n.y) > 0.7f) o.up = d.y;
			else o.side = 1e-3f;
			o.side += sqrt(d.x * d.x + d.z * d.z);
			bonds.put(o);
		}
	}
}

// Fills support (0 = breaks off) of every part of an anchored body
private void findSupport(ref const Body b) {
	support.resize(b.parts.length);
	foreach (int i; 0 .. b.parts.length) support[i] = b.parts.data[i].anchored ? materials[b.parts.data[i].material].reach : 0;
	bool changed = true;
	foreach (round; 0 .. 200) {
		if (!changed) break;
		changed = false;
		foreach (k; 0 .. bonds.length) {
			Bond o = bonds[round & 1 ? bonds.length - 1 - k : k];
			foreach (direction; 0 .. 2) {
				int from = direction ? o.b : o.a, to = direction ? o.a : o.b;
				float up = direction ? -o.up : o.up;
				if (support[from] <= 0) continue;
				// standing on something is good, hanging below it is worse
				float cost = up > 0 ? 0.12f * up + 0.5f * o.side : o.side - 0.4f * up;
				float s = min(support[from] - cost, materials[b.parts.data[to].material].reach);
				if (s > support[to] + 1e-4f) {
					support[to] = s;
					changed = true;
				}
			}
		}
	}
}

// Divides a body into the pieces that still hold together. broken: parts that were hit too hard (may be null)
void checkStructure(int index, const(bool)* broken = null) {
	int count = bodies[index].parts.length;
	if (count == 0) {
		removeBody(index);
		return;
	}
	bool wasFixed = bodies[index].fixed;
	findBonds(bodies[index]);
	if (broken !is null) {
		// a broken part does not hold anything
		int kept = 0;
		foreach (o; bonds[]) if (!broken[o.a] && !broken[o.b]) bonds[kept++] = o;
		bonds.resize(kept);
	}
	if (wasFixed) findSupport(bodies[index]);
	bool holds(int i) { return wasFixed && support[i] > 0 && (broken is null || !broken[i]); }
	labels.resize(count);
	foreach (i; 0 .. count) labels[i] = i;
	int root(int i) {
		while (labels[i] != i) i = labels[i] = labels[labels[i]];
		return i;
	}
	int fixedRoot = -1; // everything that stands stays in one body
	foreach (i; 0 .. count) {
		if (!holds(i)) continue;
		if (fixedRoot < 0) fixedRoot = i;
		labels[i] = fixedRoot;
	}
	foreach (ref o; bonds[]) {
		if (holds(o.a) != holds(o.b)) continue;
		int a = root(o.a), b = root(o.b);
		if (a != b) labels[b] = a;
	}
	int main = fixedRoot >= 0 ? root(fixedRoot) : root(0);
	bool together = true;
	foreach (i; 0 .. count) {
		labels[i] = root(i);
		together &= labels[i] == main;
	}
	Vec3 low = bodies[index].low, high = bodies[index].high;
	bool falls = wasFixed && fixedRoot < 0;
	if (together && !falls) return;
	forgetContacts();

	Vec3 oldPosition = bodies[index].position;
	foreach (r; 0 .. count) {
		if (labels[r] != r || r == main) continue;
		int n = newBody(); // (moves the list of bodies)
		Body* from = &bodies[index];
		Body* b = &bodies[n];
		foreach (i; 0 .. count) {
			if (labels[i] != r) continue;
			b.parts.put(from.parts[i]);
			b.parts[b.parts.length - 1].anchored = false;
		}
		b.built = from.built;
		b.position = from.position;
		b.rotation = from.rotation;
		b.middle = from.middle;
		updateMass(*b);
		b.velocity = from.velocityAt(b.position);
		b.spin = from.spin;
		b.lastPosition = b.position;
		b.lastRotation = b.rotation;
	}
	Body* b = &bodies[index];
	int kept = 0;
	foreach (i; 0 .. count) {
		if (labels[i] == main) b.parts[kept++] = b.parts[i];
	}
	b.parts.resize(kept);
	if (falls) {
		b.fixed = false;
		foreach (ref p; b.parts[]) p.anchored = false;
	}
	updateMass(*b);
	b.velocity += cross(b.spin, b.position - oldPosition);
	b.lastPosition = b.position;
	b.wake();
	wakeRegion(low - Vec3(0.2f, 0.2f, 0.2f), high + Vec3(0.2f, 0.2f, 0.2f));
	if (wasFixed) surroundingsChanged(low, high);
}

// the ground has changed: some parts may have lost their hold
void groundChanged(Vec3 low, Vec3 high) {
	foreach (i; 0 .. bodies.length) {
		Body* b = &bodies[i];
		if (!b.used || !b.fixed || b.low.x > high.x || b.high.x < low.x || b.low.y > high.y || b.high.y < low.y || b.low.z > high.z || b.high.z < low.z) continue;
		bool lost = false;
		foreach (ref p; b.parts[]) {
			if (p.low.x > high.x || p.high.x < low.x || p.low.z > high.z || p.high.z < low.z) continue;
			bool stuck = stuckInGround(*b, p);
			lost |= p.anchored && !stuck;
			p.anchored = stuck;
		}
		if (lost) checkStructure(i);
	}
}

void removePart(int index, int part) {
	Body* b = &bodies[index];
	Vec3 low = b.parts[part].low, high = b.parts[part].high;
	bool fixed = b.fixed;
	foreach (i; part .. b.parts.length - 1) b.parts[i] = b.parts[i + 1];
	b.parts.resize(b.parts.length - 1);
	forgetContacts();
	if (b.parts.length > 0) updateMass(*b);
	checkStructure(index);
	wakeRegion(low - Vec3(0.2f, 0.2f, 0.2f), high + Vec3(0.2f, 0.2f, 0.2f));
	if (fixed) surroundingsChanged(low, high);
}

// ---- damage -----------------------------------------------------------------------------------------

float smallestSide(ref const Part p) {
	Vec3 a = p.half * 2;
	return min(a.x * a.y, min(a.x * a.z, a.y * a.z));
}
// impulse (N s) that a part survives
float toughness(ref const Part p) {
	return materials[p.material].strength * smallestSide(p);
}

private void splinters(ref const Body b, ref const Part p) {
	Vec3 c = b.toWorld(p.center);
	Quaternion q = b.rotation * p.rotation;
	foreach (i; 0 .. 14) {
		Vec3 at = c + q.rotate(Vec3(random(-1, 1), random(-1, 1), random(-1, 1)) * p.half);
		burst(at, 1, 2.5f, materials[p.material].color, 0.12f, 2.5f, 1, b.velocityAt(at));
	}
}

// Damage of all parts of a body at once, in multiples of what they survive. Returns true if something broke
bool damage(int index, scope float delegate(ref const Body, ref const Part) amount) {
	__gshared List!bool broken;
	Body* b = &bodies[index];
	broken.resize(b.parts.length);
	bool any = false, removed = false;
	int kept = 0;
	Vec3 low = b.low, high = b.high;
	foreach (i; 0 .. b.parts.length) {
		float d = amount(*b, b.parts[i]);
		if (d > 3.5f || (d > 2 && b.parts.length == 1)) {
			splinters(*b, b.parts[i]);
			any = removed = true;
			continue;
		}
		broken[kept] = d > 1 && b.parts.length > 1;
		any |= broken[kept];
		b.parts[kept++] = b.parts[i];
	}
	if (!any) return false;
	bool wasFixed = b.fixed;
	b.parts.resize(kept);
	forgetContacts();
	if (kept > 0) updateMass(*b);
	checkStructure(index, broken.data);
	if (removed) {
		wakeRegion(low - Vec3(0.2f, 0.2f, 0.2f), high + Vec3(0.2f, 0.2f, 0.2f));
		if (wasFixed) surroundingsChanged(low, high);
	}
	return true;
}

// ---- placing ---------------------------------------------------------------------------------------------

struct Placement {
	bool visible, valid;
	bool supported; // it will not fall down right away
	int index = -1; // body that gets the part, -1: a new one
	Part part;
	Vec3 position; // of the origin of the body
	Quaternion rotation;
	bool fixed;
	const(char)[] problem;
}

private float snap(float v, float edge) { return floor((v - edge) / grid + 0.5f) * grid + edge; }

// Finds out where a piece would go when the player looks along the ray. anchor: things on the ground are stuck in it
Placement findPlacement(Vec3 origin, Vec3 direction, float range, int piece, Material material, int yaw, int tilt, float playerYaw, bool anchor, bool free) {
	Placement r;
	float ground = raycastTerrain(origin, direction, range);
	BodyHit hit = raycastBodies(origin, direction, ground >= 0 ? ground : range);
	r.part.shape = pieces[piece].shape;
	r.part.half = pieces[piece].half;
	r.part.material = material;
	r.part.rotation = pieceRotation(yaw, tilt);
	Vec3 e = r.part.extents;
	if (hit.index >= 0) {
		Body* b = &bodies[hit.index];
		if (b.parts[hit.part].shape == ShapeKind.ball || b.parts[hit.part].shape == ShapeKind.rock) return r;
		r.visible = true;
		r.index = hit.index;
		r.fixed = b.fixed;
		Vec3 p = b.toLocal(hit.point), n = b.rotation.inverse.rotate(hit.normal);
		int axis = abs(n.x) > abs(n.y) ? (abs(n.x) > abs(n.z) ? 0 : 2) : (abs(n.y) > abs(n.z) ? 1 : 2);
		// flush with the side that was hit (of the bounding box, for ramps)
		const Part* old = &b.parts[hit.part];
		float side = n[axis] < 0 ? -1 : 1;
		float face = old.center[axis] + side * old.extents[axis];
		float[3] c = [p.x, p.y, p.z];
		foreach (i; 0 .. 3) {
			if (i == axis) c[i] = face + side * e[i];
			// aligned with the corner of the part that was hit
			else c[i] = free ? c[i] : snap(c[i], old.center[i] - old.extents[i] + e[i]);
		}
		r.part.center = Vec3(c[0], c[1], c[2]);
		r.position = b.toWorld(Vec3(0, 0, 0));
		r.rotation = b.rotation;
	} else if (ground >= 0) {
		r.visible = true;
		Vec3 at = origin + direction * ground;
		// continue a structure that is close, so that everything stays on one grid
		float nearest = 5;
		if (!free && anchor) foreach (int i, ref b; bodies[]) {
			if (!b.used || !b.fixed || !b.built) continue;
			foreach (ref p; b.parts[]) {
				float d = (b.toWorld(p.center) - at).length;
				if (d < nearest) { nearest = d; r.index = i; }
			}
		}
		if (r.index >= 0) {
			Body* b = &bodies[r.index];
			Vec3 p = b.toLocal(at), first = b.parts[0].center - b.parts[0].extents;
			r.part.center = Vec3(snap(p.x, first.x + e.x), floor((p.y - first.y) / grid + 0.2f) * grid + first.y + e.y, snap(p.z, first.z + e.z));
			r.position = b.toWorld(Vec3(0, 0, 0));
			r.rotation = b.rotation;
		} else {
			// turned to the player in steps of 15 degrees
			float step = pi / 12;
			r.rotation = Quaternion.rotation(Vec3(0, 1, 0), floor(playerYaw / step + 0.5f) * step);
			r.position = at + Vec3(0, e.y - (anchor ? 0.08f : -0.03f), 0);
		}
		r.fixed = anchor;
	} else {
		return r;
	}

	// does it fit?
	r.valid = true;
	Vec3 center = r.position + r.rotation.rotate(r.part.center);
	Quaternion q = r.rotation * r.part.rotation;
	WorldHull h = void;
	h.place(r.part.shape, r.part.half, center, q);
	float radius = r.part.half.length;
	int total = 0;
	foreach (int i, ref b; bodies[]) {
		if (!b.used) continue;
		if (b.built) total += b.parts.length;
		if ((b.position - center).length > b.radius + radius) continue;
		foreach (ref p; b.parts[]) {
			Vec3 pc = b.toWorld(p.center);
			if ((pc - center).length > p.half.length + radius) continue;
			if (p.shape == ShapeKind.ball) {
				Vec3 a, n;
				if (closestPoint(h, pc, p.half.x, a, n) < p.half.x - 0.03f) r.valid = false;
				continue;
			}
			WorldHull o = void;
			placeHull(o, b, p);
			Manifold m;
			if (hullHull(h, o, -0.03f, m)) r.valid = false;
		}
	}
	if (!r.valid) r.problem = "Something is in the way";
	if (total >= maxParts) {
		r.valid = false;
		r.problem = "Too many parts";
	}
	if (center.y + radius > worldY - 1 || !insideWorld(center)) {
		r.valid = false;
		r.problem = "Outside of the world";
	}
	// what would hold it?
	Body probe;
	probe.position = r.position;
	probe.rotation = r.rotation;
	r.part.anchored = r.fixed && stuckInGround(probe, r.part);
	r.supported = r.part.anchored || !r.fixed;
	if (!r.supported && r.index >= 0) {
		Body* b = &bodies[r.index];
		b.parts.put(r.part);
		findBonds(*b);
		findSupport(*b);
		r.supported = support[b.parts.length - 1] > 0;
		b.parts.resize(b.parts.length - 1);
	}
	if (r.valid && !r.supported) r.problem = "Nothing holds it here, it will fall";
	return r;
}

// returns the index of the body, or -1
int place(ref const Placement p) {
	if (!p.visible || !p.valid) return -1;
	int index = p.index;
	forgetContacts();
	if (index < 0) {
		index = newBody();
		Body* b = &bodies[index];
		b.position = p.position;
		b.rotation = p.rotation;
		b.built = true;
	}
	Body* b = &bodies[index];
	b.fixed = p.fixed;
	b.parts.put(p.part);
	updateMass(*b);
	b.lastPosition = b.position;
	b.lastRotation = b.rotation;
	b.wake();
	Vec3 low = b.parts[b.parts.length - 1].low, high = b.parts[b.parts.length - 1].high;
	if (b.fixed) {
		surroundingsChanged(low, high);
		checkStructure(index);
	}
	return index;
}
