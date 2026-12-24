module sandbox.solver;

// Moves the rigid bodies. The contacts are found once per step, then several small steps follow, in which sequential
// impulses push the bodies apart. The contacts are a bit soft and the push does not stay in the velocities
// ("soft step" of Box2D 3, Erin Catto 2024). That keeps stacks calm with a single iteration per small step.

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.collision;
import sandbox.terrain;

enum float gravity = 9.81f;
enum int substeps = 4;
enum float maxSpeed = 60; // so fast that nothing passes through a wall unnoticed
enum float contactSlop = 0.005f;
enum float maxPush = 3; // m/s that remove a penetration
enum float bounceSpeed = 1; // slower impacts do not bounce
enum float sleepSpeed = 0.06f, sleepTime = 0.6f;

struct Contact {
	int a, b; // b = -1: terrain
	int partA, partB;
	uint feature;
	Vec3 normal, tangent1, tangent2; // normal from b to a
	Vec3 armA, armB; // from the centers of mass
	float gap = 0; // at the start of the step
	float massN = 0, mass1 = 0, mass2 = 0;
	float forceN = 0, force1 = 0, force2 = 0; // impulses of a small step
	float largest = 0; // normal impulse
	float friction = 0, restitution = 0, approach = 0;
	bool hard; // against something that does not move
}
__gshared List!Contact contacts;
private __gshared List!Contact oldContacts;
private __gshared List!int table; // first old contact of every pair of parts

// something hit something else
struct Impact {
	int a, partA, b, partB; // b = -1: terrain
	Vec3 point, normal; // from b to a
	float speed, impulse;
	float total = 0; // of all points together
	int points = 1;
	Vec3 low, high; // the box around the points
}
__gshared List!Impact impacts;

// what the player carries
struct Grab {
	int index = -1;
	Vec3 local; // where it is held
	Vec3 target;
	float force = 0;
}
__gshared Grab grab;

private uint pairHash(ref const Contact c) {
	uint h = c.a * 73_856_093u ^ c.b * 19_349_663u ^ c.partA * 83_492_791u ^ c.partB * 2_654_435_761u;
	h ^= h >> 15; h *= 0x2c1b3c6d; h ^= h >> 13;
	return h;
}
private bool samePair(ref const Contact c, ref const Contact d) {
	return c.a == d.a && c.b == d.b && c.partA == d.partA && c.partB == d.partB;
}

private void rememberContacts() {
	List!Contact swap = oldContacts;
	oldContacts = contacts;
	contacts = swap;
	contacts.clear();
	int size = 64;
	while (size < oldContacts.length * 2) size *= 2;
	table.resize(size);
	table[][] = -1;
	foreach (int i, ref c; oldContacts[]) {
		if (i > 0 && samePair(oldContacts[i - 1], c)) continue;
		uint h = pairHash(c) & (size - 1);
		while (table[h] >= 0) h = (h + 1) & (size - 1);
		table[h] = i;
	}
}
private int findOld(ref const Contact c) {
	uint h = pairHash(c) & (table.length - 1);
	while (table[h] >= 0) {
		if (samePair(oldContacts[table[h]], c)) return table[h];
		h = (h + 1) & (table.length - 1);
	}
	return -1;
}

// Numbers of bodies and parts are not valid any more after a change of structures
void forgetContacts() {
	contacts.clear();
}

private __gshared float stepLength;

private void addContacts(int ia, int partA, int ib, int partB, ref Manifold m) {
	Body* a = &bodies[ia];
	Body* b = ib >= 0 ? &bodies[ib] : null;
	Contact c;
	c.a = ia;
	c.b = ib;
	c.partA = partA;
	c.partB = partB;
	const MaterialInfo* ma = &materials[a.parts[partA].material];
	if (b !is null) {
		const MaterialInfo* mb = &materials[b.parts[partB].material];
		c.friction = sqrt(ma.friction * mb.friction);
		c.restitution = max(ma.restitution, mb.restitution);
	} else {
		c.friction = sqrt(ma.friction * 0.9f);
		c.restitution = ma.restitution * 0.5f;
	}
	c.hard = !a.moving || b is null || !b.moving;
	c.normal = m.normal;
	c.tangent1 = anyPerpendicular(c.normal);
	c.tangent2 = cross(c.normal, c.tangent1);
	int old = findOld(c);
	foreach (ref p; m.points[0 .. m.count]) {
		c.feature = p.feature;
		Vec3 point = mix(p.onA, p.onB, 0.5f);
		c.armA = point - a.position;
		c.armB = b !is null ? point - b.position : Vec3(0, 0, 0);
		c.gap = dot(p.onA - p.onB, m.normal);
		Vec3 v = a.velocityAt(point);
		if (b !is null) v -= b.velocityAt(point);
		c.approach = dot(v, c.normal);
		c.massN = c.mass1 = c.mass2 = 0;
		c.forceN = c.force1 = c.force2 = c.largest = 0;
		if (old >= 0) {
			for (int i = old; i < oldContacts.length && samePair(oldContacts[i], c); i++) {
				Contact* o = &oldContacts[i];
				if (o.feature != p.feature || dot(o.normal, c.normal) < 0.8f) continue;
				c.forceN = o.forceN;
				Vec3 f = o.tangent1 * o.force1 + o.tangent2 * o.force2;
				c.force1 = dot(f, c.tangent1);
				c.force2 = dot(f, c.tangent2);
				break;
			}
		}
		contacts.put(c);
	}
}

private float effectiveMass(ref const Contact c, Vec3 n) {
	float k = 0;
	void side(int i, Vec3 arm) {
		const Body* b = &bodies.data[i];
		if (!b.moving) return;
		Vec3 r = cross(arm, n);
		k += b.inverseMass + dot(r, b.inverseInertiaWorld * r);
	}
	side(c.a, c.armA);
	if (c.b >= 0) side(c.b, c.armB);
	return k > 0 ? 1 / k : 0;
}

void stepBodies(float dt) {
	stepLength = dt;
	foreach (ref b; bodies[]) {
		if (!b.used) continue;
		b.lastPosition = b.position;
		b.lastRotation = b.rotation;
	}
	rememberContacts();
	void found(int a, int pa, int b, int pb, ref Manifold m) { addContacts(a, pa, b, pb, m); }
	detectCollisions(dt, &found);

	// things that are hit wake up
	foreach (ref c; contacts[]) {
		if (c.b < 0) continue;
		Body* a = &bodies[c.a];
		Body* b = &bodies[c.b];
		if (a.moving == b.moving || a.fixed || b.fixed) continue;
		Body* active = a.asleep ? b : a;
		Body* sleeping = a.asleep ? a : b;
		if (c.gap < 0.03f && active.velocity.length + active.spin.length * 0.5f > 0.15f) sleeping.wake();
	}
	foreach (ref b; bodies[]) {
		if (!b.moving) continue;
		b.move = b.turn = Vec3(0, 0, 0);
		b.inverseInertiaWorld = b.inverseInertia.rotated(b.rotation);
	}
	foreach (ref c; contacts[]) {
		c.massN = effectiveMass(c, c.normal);
		c.mass1 = effectiveMass(c, c.tangent1);
		c.mass2 = effectiveMass(c, c.tangent2);
		c.hard = !bodies[c.a].moving || c.b < 0 || !bodies[c.b].moving;
	}

	float h = dt / substeps;
	foreach (s; 0 .. substeps) {
		foreach (ref b; bodies[]) {
			if (!b.moving) continue;
			b.velocity.y -= gravity * h;
			b.velocity = limitLength(b.velocity * (1 - 0.01f * h), maxSpeed);
			b.spin = limitLength(b.spin * (1 - 0.1f * h), 30);
		}
		pullGrab(h);
		foreach (ref c; contacts[]) applyImpulse(c, c.normal * c.forceN + c.tangent1 * c.force1 + c.tangent2 * c.force2);
		// back and forth, so that no direction is preferred
		if (s & 1) foreach_reverse (i; 0 .. contacts.length) solve(contacts.data[i], h, true);
		else foreach (i; 0 .. contacts.length) solve(contacts.data[i], h, true);
		foreach (ref b; bodies[]) {
			if (!b.moving) continue;
			b.move += b.velocity * h;
			b.turn += b.spin * h;
		}
		// removes the velocity that was only needed to push the bodies apart
		foreach (ref c; contacts[]) solve(c, h, false);
	}
	impacts.clear();
	foreach (ref c; contacts[]) {
		if (c.largest <= 0) continue;
		if (c.approach < -1.5f) {
			Vec3 point = bodies[c.a].position + c.armA;
			float impulse = -c.approach * c.massN;
			Impact* last = impacts.length > 0 ? &impacts[impacts.length - 1] : null;
			if (c.b < 0 && last !is null && last.b < 0 && last.a == c.a && last.partA == c.partA && dot(last.normal, c.normal) > 0.8f) {
				// a flat landing is one impact, not one per point
				last.points++;
				last.low = minimum(last.low, point);
				last.high = maximum(last.high, point);
				last.point += (point - last.point) * (1.0f / last.points);
				last.speed = max(last.speed, -c.approach);
				last.impulse = max(last.impulse, impulse);
				last.total = min(last.total + impulse, bodies[c.a].mass * last.speed);
			} else impacts.put(Impact(c.a, c.partA, c.b, c.partB, point, c.normal, -c.approach, impulse, impulse, 1, point, point));
		}
		if (c.approach > -bounceSpeed || c.restitution == 0) continue;
		float missing = -c.restitution * c.approach - relativeSpeed(c, c.normal);
		if (missing > 0) applyImpulse(c, c.normal * (missing * c.massN));
	}
	foreach (ref b; bodies[]) {
		if (!b.moving) continue;
		b.position += b.move;
		b.rotation = (Quaternion.fromVector(b.turn) * b.rotation).normalized;
		refreshBounds(b);
	}
	fallAsleep(dt);
}

pragma(inline, true)
private float relativeSpeed(ref const Contact c, Vec3 n) {
	const Body* a = &bodies.data[c.a];
	Vec3 v = a.velocity + cross(a.spin, c.armA);
	if (c.b >= 0) {
		const Body* b = &bodies.data[c.b];
		v -= b.velocity + cross(b.spin, c.armB);
	}
	return dot(v, n);
}
pragma(inline, true)
private void applyImpulse(ref const Contact c, Vec3 p) {
	Body* a = &bodies.data[c.a];
	if (a.moving) {
		a.velocity += p * a.inverseMass;
		a.spin += a.inverseInertiaWorld * cross(c.armA, p);
	}
	if (c.b < 0) return;
	Body* b = &bodies.data[c.b];
	if (b.moving) {
		b.velocity -= p * b.inverseMass;
		b.spin -= b.inverseInertiaWorld * cross(c.armB, p);
	}
}

private void solve(ref Contact c, float h, bool push) {
	const Body* a = &bodies.data[c.a];
	Vec3 moved;
	if (a.moving) moved = a.move + cross(a.turn, c.armA);
	if (c.b >= 0) {
		const Body* b = &bodies.data[c.b];
		if (b.moving) moved -= b.move + cross(b.turn, c.armB);
	}
	float gap = c.gap + dot(moved, c.normal);
	float bias = 0, massScale = 1, forceScale = 0;
	if (gap > 0) {
		bias = gap / h; // may just reach the surface
	} else if (push) {
		// spring and damper: stiffer against things that do not move
		float omega = 2 * pi * (c.hard ? 60 : 30), damping = 10;
		float a1 = 2 * damping + h * omega, a2 = h * omega * a1, a3 = 1 / (1 + a2);
		bias = max(omega / a1 * min(gap + contactSlop, 0), -maxPush);
		massScale = a2 * a3;
		forceScale = a3;
	}
	float n = max(c.forceN - c.massN * massScale * (relativeSpeed(c, c.normal) + bias) - forceScale * c.forceN, 0);
	applyImpulse(c, c.normal * (n - c.forceN));
	c.forceN = n;
	c.largest = max(c.largest, n);

	float limit = c.friction * c.forceN;
	float f1 = c.force1 - c.mass1 * relativeSpeed(c, c.tangent1), f2 = c.force2 - c.mass2 * relativeSpeed(c, c.tangent2);
	float size = sqrt(f1 * f1 + f2 * f2);
	if (size > limit) {
		float s = size > 0 ? limit / size : 0;
		f1 *= s;
		f2 *= s;
	}
	applyImpulse(c, c.tangent1 * (f1 - c.force1) + c.tangent2 * (f2 - c.force2));
	c.force1 = f1;
	c.force2 = f2;
}

private void pullGrab(float h) {
	if (grab.index < 0) return;
	Body* b = &bodies[grab.index];
	if (!b.moving) return;
	Vec3 arm = b.rotation.rotate(grab.local - b.middle);
	Vec3 wanted = limitLength((grab.target - (b.position + b.move + arm)) * 10, 14);
	Vec3 missing = wanted - (b.velocity + cross(b.spin, arm));
	missing.y += gravity * h;
	// acts mostly on the center, so that things do not swing too much
	b.velocity += limitLength(missing * 0.35f, grab.force * b.inverseMass * h);
	b.spin *= 1 - min(8 * h, 1);
}

private int root(int i) {
	while (bodies[i].island != i) {
		bodies[i].island = bodies[bodies[i].island].island;
		i = bodies[i].island;
	}
	return i;
}

// bodies that touch each other fall asleep together
private void fallAsleep(float dt) {
	foreach (int i, ref b; bodies[]) {
		b.island = i;
		if (!b.moving) continue;
		if (b.velocity.length < sleepSpeed && b.spin.length < sleepSpeed * 1.5f) b.still += dt;
		else b.still = 0;
		if (i == grab.index || b.fuse >= 0) b.still = 0;
	}
	foreach (ref c; contacts[]) {
		// rolling costs energy
		foreach (k; 0 .. 2) {
			int i = k ? c.b : c.a;
			if (i < 0 || c.forceN <= 0) continue;
			Body* b = &bodies[i];
			b.touches = true;
			if (b.moving && b.parts.length == 1 && (b.parts[0].shape == ShapeKind.ball || b.parts[0].shape == ShapeKind.cylinder)) b.spin *= 1 - 0.8f * dt;
		}
		if (c.b < 0 || !bodies[c.a].moving || !bodies[c.b].moving || c.forceN <= 0) continue;
		int a = root(c.a), b = root(c.b);
		if (a != b) bodies[a].island = b;
	}
	foreach (int i, ref b; bodies[]) {
		if (!b.moving) continue;
		if (b.touches && b.velocity.length < 0.2f && b.spin.length < 0.3f) {
			// the last wobbling
			b.velocity *= 0.96f;
			b.spin *= 0.96f;
		}
		b.touches = false;
		int r = root(i);
		bodies[r].still = min(bodies[r].still, b.still);
	}
	foreach (int i, ref b; bodies[]) {
		if (!b.moving) continue;
		if (bodies[root(i)].still < sleepTime) continue;
		b.asleep = true;
		b.velocity = b.spin = Vec3(0, 0, 0);
	}
}
