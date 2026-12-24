module physsim.solver;

// Augmented Vertex Block Descent (Giles, Diaz, Yuksel 2025): implicit Euler as a minimization that is solved
// block by block, 6x6 for a rigid body, 3x3 for a vertex of a soft body. See documentation/physics.md.

import object;
import physsim.math;
import physsim.shapes;
import physsim.world;
import physsim.collision;
import physsim.soft;

int iterations = 10;
enum float errorKept = 0.95f; // alpha: part of an old error that is not corrected in this step
enum float warmStart = 0.9f; // gamma: part of the forces and stiffnesses taken over from the last step
// Stiffnesses are relative to mass / dt^2, so that they fit light and heavy things. The limit is much lower than
// in the paper: above about 30, stacks explode with 10 iterations and 32 bit floats, see physics.md.
enum float stiffnessGrowth = 100; // beta: per meter of error
enum float stiffnessMin = 1, stiffnessMax = 10;
// joints never open like contacts do and may be corrected faster
enum float jointErrorKept = 0.5f, jointWarmStart = 0.99f, jointGrowth = 1000, jointStiffnessMax = 100;
enum float contactSlop = 0.001f; // penetration that is allowed, keeps the contacts alive
enum float bounceSpeed = 0.7f; // slower impacts do not bounce

// contacts of every owner i: references[offsets[i] .. offsets[i + 1]], first bodies, then vertices, then soft bodies
struct ContactRef {
	int contact; // joints are stored as -1 - index
	int part; // 0 = side a, 1 = side b
	float weight;
}
private List!ContactRef references;
private List!int offsets;
private List!Contact oldContacts;
private List!int pairTable;

void step(float dt) {
	detectCollisions(dt);
	oldContacts.clear();
	List!Contact swap = oldContacts;
	oldContacts = contacts;
	contacts = swap;
	buildPairTable();
	foreach (ref m; manifolds[]) addManifold(m, dt);
	detectSoftCollisions(dt);
	prepareJoints(dt);
	buildReferences();
	predict(dt);
	predictParticles(dt);

	foreach (iteration; 0 .. iterations) {
		// back and forth, so that forces travel quickly in both directions
		if (iteration & 1) {
			foreach_reverse (i; 0 .. particles.length) solveVertex(i, dt);
			foreach_reverse (i; 0 .. bodies.length) solveBody(i, dt);
		} else {
			foreach (i; 0 .. bodies.length) solveBody(i, dt);
			foreach (i; 0 .. particles.length) solveVertex(i, dt);
		}
		foreach (i; 0 .. softs.length) solveWhole(i, dt);
		updateForces();
	}
	finish(dt);
	finishParticles(dt);
}

// ---- contacts ------------------------------------------------------------------------

private uint hash(uint x) {
	x ^= x >> 16; x *= 0x45d9f3b; x ^= x >> 16; x *= 0x45d9f3b; x ^= x >> 16;
	return x;
}
private void buildPairTable() {
	int size = 64;
	while (size < oldContacts.length * 2) size *= 2;
	pairTable.resize(size);
	pairTable[][] = -1;
	foreach (i; 0 .. oldContacts.length) {
		uint key = oldContacts[i].key;
		if (i > 0 && oldContacts[i - 1].key == key) continue; // only the first one of the pair
		uint h = hash(key) & (size - 1);
		while (pairTable[h] >= 0) h = (h + 1) & (size - 1);
		pairTable[h] = i;
	}
}
// first contact of the pair in the last step, or -1
int findOld(uint key) {
	uint h = hash(key) & (pairTable.length - 1);
	while (pairTable[h] >= 0) {
		if (oldContacts[pairTable[h]].key == key) return pairTable[h];
		h = (h + 1) & (pairTable.length - 1);
	}
	return -1;
}

Contact* oldContact(int i) { return &oldContacts[i]; }

private void addManifold(ref Manifold m, float dt) {
	Body* a = &bodies[m.a];
	Body* b = &bodies[m.b];
	uint key = m.a << 16 | m.b;
	int old = findOld(key);
	bool round = a.shape.kind == ShapeKind.ball || b.shape.kind == ShapeKind.ball;
	foreach (ref p; m.points[0 .. m.count]) {
		Contact c;
		c.key = key;
		c.feature = p.feature;
		c.a = Side.ofBody(m.a, p.onA);
		c.b = Side.ofBody(m.b, p.onB);
		c.normal = m.normal;
		c.gap = Vec3(dot(p.onA - p.onB, m.normal), 0, 0);
		c.friction = sqrt(a.friction * b.friction);
		c.restitution = max(a.restitution, b.restitution);
		c.anchorA = a.toLocal(p.onA);
		c.anchorB = b.toLocal(p.onB);

		// the same corner in the last step, otherwise the closest one
		Contact* match = null;
		if (old >= 0) {
			float best = square(0.1f);
			for (int i = old; i < oldContacts.length && oldContacts[i].key == key; i++) {
				Contact* o = &oldContacts[i];
				if (o.feature == p.feature) { match = o; break; }
				float d = (a.toWorld(o.anchorA) - p.onA).lengthSquared;
				if (d < best) { best = d; match = o; }
			}
		}
		if (match !is null && match.sticks && !round && match.feature == p.feature) {
			// static friction pulls back to where the contact started to stick
			Vec3 drift = a.toWorld(match.anchorA) - b.toWorld(match.anchorB);
			drift -= c.normal * dot(drift, c.normal);
			if (drift.length < 0.02f) {
				c.anchorA = match.anchorA;
				c.anchorB = match.anchorB;
				addContact(c, match, dt, drift);
				continue;
			}
		}
		addContact(c, match, dt);
	}
}

// completes the contact and takes over the forces of the last step
void addContact(ref Contact c, Contact* old, float dt, Vec3 drift = Vec3(0, 0, 0)) {
	c.tangent1 = anyPerpendicular(c.normal);
	c.tangent2 = cross(c.normal, c.tangent1);
	c.gap.y = dot(drift, c.tangent1);
	c.gap.z = dot(drift, c.tangent2);
	c.unitStiffness = 1 / ((c.a.inverseMass + c.b.inverseMass) * dt * dt);
	float low = stiffnessMin * c.unitStiffness, high = stiffnessMax * c.unitStiffness;
	if (old !is null) {
		c.normalForce = old.normalForce * warmStart;
		c.frictionForce = old.frictionForce * warmStart;
		c.normalStiffness = clamp(old.normalStiffness * warmStart, low, high);
		c.frictionStiffness = clamp(old.frictionStiffness * warmStart, low, high);
	} else {
		c.normalStiffness = c.frictionStiffness = low;
	}
	c.approachSpeed = dot(c.a.velocity - c.b.velocity, c.normal);
	// an existing penetration is only corrected step by step, a gap can be used completely
	float gap = c.gap.x + contactSlop;
	c.gap = Vec3(gap < 0 ? gap * (1 - errorKept) : gap, c.gap.y * (1 - errorKept), c.gap.z * (1 - errorKept));
	contacts.put(c);
}

private void prepareJoints(float dt) {
	foreach (ref j; joints[]) {
		Vec3 a = bodies[j.a].toWorld(j.localA), b = bodies[j.b].toWorld(j.localB);
		j.sideA = Side.ofBody(j.a, a);
		j.sideB = Side.ofBody(j.b, b);
		j.gap = (a - b) * (1 - jointErrorKept);
		j.unitStiffness = 1 / ((bodies[j.a].inverseMass + bodies[j.b].inverseMass) * dt * dt);
		j.stiffness = clamp(j.stiffness * jointWarmStart, stiffnessMin * j.unitStiffness, jointStiffnessMax * j.unitStiffness);
		j.force = j.force * jointWarmStart;
	}
	foreach (ref g; grabs[]) {
		if (g.side.rigid >= 0) g.side = Side.ofBody(g.side.rigid, bodies[g.side.rigid].toWorld(g.local));
		g.start = g.side.world;
	}
}

private void buildReferences() {
	int total = bodies.length + particles.length + softs.length;
	offsets.resize(total + 2);
	offsets[][] = 0;
	void each(scope void delegate(int owner, ContactRef r) use) {
		void side(ref Side s, int contact, int part) {
			if (s.rigid >= 0) {
				if (!bodies[s.rigid].fixed) use(s.rigid, ContactRef(contact, part, 1));
			} else {
				foreach (i; 0 .. s.count) use(bodies.length + s.vertex[i], ContactRef(contact, part, s.weight[i]));
				use(bodies.length + particles.length + particles[s.vertex[0]].soft, ContactRef(contact, part, 1));
			}
		}
		foreach (i; 0 .. contacts.length) {
			side(contacts[i].a, i, 0);
			side(contacts[i].b, i, 1);
		}
		foreach (i; 0 .. joints.length) {
			side(joints[i].sideA, -1 - i, 0);
			side(joints[i].sideB, -1 - i, 1);
		}
	}
	// counting sort
	each((int owner, ContactRef r) { offsets[owner + 2]++; });
	foreach (i; 2 .. offsets.length) offsets[i] += offsets[i - 1];
	references.resize(offsets[offsets.length - 1]);
	each((int owner, ContactRef r) { references[offsets[owner + 1]++] = r; });
}
ContactRef[] contactsOf(int owner) { return references.data[offsets[owner] .. offsets[owner + 1]]; }

// ---- minimization -------------------------------------------------------------------------

private void predict(float dt) {
	Vec3 g = Vec3(0, gravity, 0);
	foreach (ref b; bodies[]) {
		b.startPosition = b.position;
		b.startRotation = b.rotation;
		b.move = b.turn = b.targetMove = b.targetTurn = Vec3(0, 0, 0);
		if (b.fixed) continue;
		b.inertiaWorld = Sym3.rotated(b.rotation, b.inertia);
		b.targetMove = (b.velocity + g * dt) * dt;
		b.targetTurn = b.spin * dt;
		// first guess: gravity only as far as the body really accelerated in the last step
		float falling = gravity != 0 ? clamp(b.velocityChange.y / (gravity * dt), 0, 1) : 0;
		b.move = (b.velocity + g * (dt * falling)) * dt;
		b.turn = b.targetTurn;
	}
}

// Force on side a of the contact and the stiffnesses along the normal and the tangents.
struct ContactForce {
	float normal = 0;
	float friction1 = 0, friction2 = 0;
	float normalStiffness = 0, frictionStiffness = 0;
	bool sticks;
	Vec3 error;

	pragma(inline, true)
	Vec3 total(ref const Contact c) const { return c.normal * normal + c.tangent1 * friction1 + c.tangent2 * friction2; }
}
pragma(inline, true)
ContactForce evaluate(ref Contact c) {
	ContactForce f;
	Vec3 d = c.a.motion - c.b.motion;
	f.error = c.gap + Vec3(dot(c.normal, d), dot(c.tangent1, d), dot(c.tangent2, d));
	f.normal = c.normalForce - c.normalStiffness * f.error.x;
	if (f.normal <= 0) {
		f.normal = 0;
		// The spring stays while the contact had a force after the last iteration. Without it a body that was
		// pushed out a bit too far would fall freely in the next iteration, be pushed out again and so on.
		if (c.normalForce > 0) f.normalStiffness = c.normalStiffness;
		return f;
	}
	f.normalStiffness = c.normalStiffness;
	f.friction1 = dot(c.frictionForce, c.tangent1) - c.frictionStiffness * f.error.y;
	f.friction2 = dot(c.frictionForce, c.tangent2) - c.frictionStiffness * f.error.z;
	f.frictionStiffness = c.frictionStiffness;
	float size = sqrt(square(f.friction1) + square(f.friction2)), limit = c.friction * f.normal;
	f.sticks = size <= limit;
	if (!f.sticks) {
		// Coulomb cone
		float s = limit / size;
		f.friction1 *= s;
		f.friction2 *= s;
		f.frictionStiffness *= s;
	}
	return f;
}

private void solveBody(int index, float dt) {
	Body* b = &bodies.data[index];
	if (b.fixed) return;
	float inertial = 1 / (dt * dt);
	System6 s;
	s.a[0] = s.a[2] = s.a[5] = b.mass * inertial;
	s.a[9] = b.inertiaWorld.xx * inertial;
	s.a[13] = b.inertiaWorld.xy * inertial;
	s.a[14] = b.inertiaWorld.yy * inertial;
	s.a[18] = b.inertiaWorld.xz * inertial;
	s.a[19] = b.inertiaWorld.yz * inertial;
	s.a[20] = b.inertiaWorld.zz * inertial;
	Vec3 linear = (b.targetMove - b.move) * (b.mass * inertial);
	Vec3 angular = b.inertiaWorld * (b.targetTurn - b.turn) * inertial;
	s.b = [linear.x, linear.y, linear.z, angular.x, angular.y, angular.z];

	foreach (ref r; contactsOf(index)) {
		float sign = r.part == 0 ? 1 : -1;
		if (r.contact >= 0) {
			Contact* c = &contacts.data[r.contact];
			ContactForce f = evaluate(*c);
			if (f.normalStiffness <= 0) continue;
			Vec3 arm = r.part == 0 ? c.a.arm : c.b.arm;
			s.addPoint(arm, c.normal, f.normalStiffness, f.frictionStiffness, f.total(*c) * sign);
		} else {
			Joint* j = &joints.data[-1 - r.contact];
			Vec3 armA, armB;
			Vec3 f = j.force - jointError(*j, armA, armB) * j.stiffness;
			Vec3 arm = r.part == 0 ? armA : armB;
			foreach (k; 0 .. 3) s.addRow(axis(k), cross(arm, axis(k)), j.stiffness, f[k] * sign);
			// The arm turns with the body: diagonal approximation of the derivative of the torque arm x f
			Vec3 g = f * sign;
			float d = dot(arm, g);
			Vec3 c0 = g * arm.x - Vec3(d, 0, 0), c1 = g * arm.y - Vec3(0, d, 0), c2 = g * arm.z - Vec3(0, 0, d);
			s.a[9] += c0.length;
			s.a[14] += c1.length;
			s.a[20] += c2.length;
		}
	}
	foreach (ref g; grabs[]) {
		if (g.side.rigid != index) continue;
		float stiffness;
		Vec3 f = grabForce(g, stiffness);
		foreach (k; 0 .. 3) s.addRow(axis(k), cross(g.side.arm, axis(k)), stiffness, f[k]);
	}
	Vec3 dx, dr;
	s.solve(dx, dr);
	b.move += dx;
	b.turn += dr;
}

// joints turn far in one step, so the arms are really rotated here
private Vec3 jointError(ref Joint j, out Vec3 armA, out Vec3 armB) {
	Body* a = &bodies.data[j.a];
	Body* b = &bodies.data[j.b];
	armA = Quaternion.fromVector(a.turn).rotate(j.sideA.arm);
	armB = Quaternion.fromVector(b.turn).rotate(j.sideB.arm);
	return j.gap + (a.move + armA - j.sideA.arm) - (b.move + armB - j.sideB.arm);
}

Vec3 grabForce(ref Grab g, out float stiffness) {
	Vec3 f = (g.target + g.offset - g.start - g.side.motion) * g.stiffness;
	stiffness = g.stiffness;
	float size = f.length;
	if (size > g.maxForce) {
		stiffness *= g.maxForce / size;
		f = f * (g.maxForce / size);
	}
	return f;
}

// The dual step: the forces take over what the springs had to do, the springs get stiffer where errors remain.
private void updateForces() {
	foreach (ref c; contacts[]) {
		ContactForce f = evaluate(c);
		c.normalForce = f.normal;
		c.frictionForce = c.tangent1 * f.friction1 + c.tangent2 * f.friction2;
		c.sticks = f.sticks;
		if (f.normal <= 0) continue;
		float growth = stiffnessGrowth * c.unitStiffness, limit = stiffnessMax * c.unitStiffness;
		c.normalStiffness = min(c.normalStiffness + growth * abs(f.error.x), limit);
		if (f.sticks) {
			c.frictionStiffness = min(c.frictionStiffness + growth * sqrt(square(f.error.y) + square(f.error.z)), limit);
		}
	}
	foreach (ref j; joints[]) {
		Vec3 armA, armB;
		Vec3 error = jointError(j, armA, armB);
		j.force -= error * j.stiffness;
		j.stiffness = min(j.stiffness + jointGrowth * j.unitStiffness * error.length, jointStiffnessMax * j.unitStiffness);
	}
}

// ---- end of the step ------------------------------------------------------------------------

private void finish(float dt) {
	foreach (ref b; bodies[]) {
		if (b.fixed) continue;
		Vec3 velocity = b.velocity, spin = b.spin;
		b.position = b.startPosition + b.move;
		b.rotation = (Quaternion.fromVector(b.turn) * b.startRotation).normalized;
		b.velocity = b.move * (1 / dt);
		b.spin = b.turn * (1 / dt);
		b.velocityChange = b.velocity - velocity;
		b.spinChange = b.spin - spin;
	}
	bounce();
	foreach (ref b; bodies[]) {
		if (b.fixed) continue;
		// the angular momentum stays the same while the inertia turns with the body
		Vec3 momentum = b.inertiaWorld * b.spin;
		b.spin = b.inverseInertiaWorld * momentum;
		// a bit of air resistance
		b.velocity *= 0.9995f;
		b.spin *= 0.997f;
		b.spin = limitLength(b.spin, 40);
		b.velocity = limitLength(b.velocity, 40);
	}
}

// Implicit Euler stops at the surface, the velocity for the way back is added afterwards.
private void bounce() {
	foreach (ref c; contacts[]) {
		if (c.a.rigid < 0 || c.b.rigid < 0 || c.normalForce <= 0 || c.approachSpeed > -bounceSpeed || c.restitution == 0) continue;
		Body* a = &bodies[c.a.rigid];
		Body* b = &bodies[c.b.rigid];
		float speed = dot(c.a.velocity - c.b.velocity, c.normal);
		float missing = -c.restitution * c.approachSpeed - speed;
		if (missing <= 0) continue;
		Sym3 ia = a.inverseInertiaWorld, ib = b.inverseInertiaWorld;
		Vec3 ra = cross(c.a.arm, c.normal), rb = cross(c.b.arm, c.normal);
		float k = a.inverseMass + b.inverseMass + dot(ra, ia * ra) + dot(rb, ib * rb);
		Vec3 impulse = c.normal * (missing / k);
		a.velocity += impulse * a.inverseMass;
		a.spin += ia * cross(c.a.arm, impulse);
		b.velocity -= impulse * b.inverseMass;
		b.spin -= ib * cross(c.b.arm, impulse);
	}
}
