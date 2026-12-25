module sandbox.bodies;

// Rigid bodies. A body consists of one or more parts that are glued together: a crate has one part, a house has many.
// Parts have fixed places in the coordinates of their body, all of them on a grid for things that were built.
// A body that is anchored in the ground does not move. When parts break or lose their hold, bodies are divided (structures.d).

import object;
import sandbox.math;
import sandbox.shapes;

enum Material : ubyte { wood, stone, metal, foam, explosive, bark, leaves }
enum int materialCount = Material.max + 1;

struct MaterialInfo {
	string name;
	float density;
	float friction, restitution;
	float strength; // N s of an impact per m^2 of the smallest side that a part survives
	float reach; // how far it can stick out from its support, in meters
	Vec3 color;
}
immutable MaterialInfo[materialCount] materials = [
	MaterialInfo("Wood", 550, 0.6f, 0.15f, 9000, 7, Vec3(0.55f, 0.37f, 0.20f)),
	MaterialInfo("Stone", 2300, 0.7f, 0.05f, 14000, 5, Vec3(0.52f, 0.51f, 0.50f)),
	MaterialInfo("Metal", 3500, 0.45f, 0.15f, 60000, 14, Vec3(0.42f, 0.47f, 0.53f)),
	MaterialInfo("Foam", 80, 0.7f, 0.5f, 1e9f, 5, Vec3(0.85f, 0.30f, 0.22f)),
	MaterialInfo("Explosive", 1500, 0.6f, 0.1f, 1e9f, 1, Vec3(0.12f, 0.12f, 0.13f)),
	MaterialInfo("Tree", 650, 0.7f, 0.05f, 14000, 9, Vec3(0.33f, 0.26f, 0.19f)),
	MaterialInfo("Leaves", 12, 0.9f, 0, 20000, 4, Vec3(0.26f, 0.36f, 0.10f)),
];

struct Part {
	ShapeKind shape;
	Material material;
	bool anchored; // is stuck in the ground
	Vec3 center; // in the coordinates of the body
	Vec3 half;
	Quaternion rotation; // only multiples of 90 degrees
	// in the world, see refreshBounds
	Vec3 low, high;

	float volume() const { return unitMoments[shape].volume * half.x * half.y * half.z; }
	// size along the axes of the body
	Vec3 extents() const {
		Vec3 a = rotation.rotate(Vec3(half.x, 0, 0)), b = rotation.rotate(Vec3(0, half.y, 0)), c = rotation.rotate(Vec3(0, 0, half.z));
		return Vec3(abs(a.x) + abs(b.x) + abs(c.x), abs(a.y) + abs(b.y) + abs(c.y), abs(a.z) + abs(b.z) + abs(c.z));
	}
}

struct Body {
	bool used;
	uint generation; // increases when the place in the list is used again
	List!Part parts;
	bool fixed; // anchored, never moves
	bool built; // was made with the building tool
	Vec3 middle; // center of mass in the coordinates of the body
	Vec3 position; // of the center of mass in the world
	Quaternion rotation;
	Vec3 velocity, spin;
	float mass = 0, inverseMass = 0;
	Sym3 inverseInertia; // in the coordinates of the body
	float radius = 0; // around the center of mass
	Vec3 low, high; // in the world
	float fuse = -1; // seconds until it explodes, negative: never

	bool asleep;
	float still = 0; // seconds without movement
	bool wasWet;

	// ---- during a step ----
	Vec3 move, turn; // since the contacts were found
	Sym3 inverseInertiaWorld;
	int island;
	bool touches;
	// for the picture
	Vec3 lastPosition;
	Quaternion lastRotation;

	Vec3 toWorld(Vec3 local) const { return position + rotation.rotate(local - middle); }
	Vec3 toLocal(Vec3 world) const { return rotation.inverse.rotate(world - position) + middle; }
	Vec3 velocityAt(Vec3 world) const { return velocity + cross(spin, world - position); }
	bool moving() const { return used && !fixed && !asleep; }
	void applyImpulse(Vec3 impulse, Vec3 world) {
		if (fixed) return;
		velocity += impulse * inverseMass;
		spin += inverseInertia.rotated(rotation) * cross(world - position, impulse);
	}
	void wake() {
		asleep = false;
		still = 0;
	}
}

__gshared List!Body bodies;

int newBody() {
	int index = -1;
	foreach (int i, ref b; bodies[]) {
		if (!b.used) { index = i; break; }
	}
	if (index < 0) {
		index = bodies.length;
		bodies.put(Body.init);
	}
	uint generation = bodies[index].generation + 1;
	List!Part parts = bodies[index].parts;
	parts.clear();
	bodies[index] = Body.init;
	bodies[index].parts = parts;
	bodies[index].generation = generation;
	bodies[index].used = true;
	return index;
}
void removeBody(int index) {
	bodies[index].used = false;
	bodies[index].generation++;
}

// Mass and center of mass after the parts have changed. The parts stay where they are in the world.
void updateMass(ref Body b) {
	float mass = 0;
	Vec3 first;
	Sym3 second;
	foreach (ref p; b.parts[]) {
		float density = materials[p.material].density;
		Moments m = scaledMoments(p.shape, p.half);
		float pm = m.volume * density;
		Vec3 c = p.rotation.rotate(m.first) * density;
		Sym3 s = m.second.rotated(p.rotation);
		second.add(s, density);
		// moved by p.center: + center c^T + c center^T + m center center^T
		second.addOuter(p.center + c, 1);
		second.addOuter(p.center, -1);
		second.addOuter(c, -1);
		second.addOuter(p.center, pm);
		mass += pm;
		first += c + p.center * pm;
	}
	if (mass <= 0) return;
	Vec3 middle = first * (1 / mass);
	b.position = b.position + b.rotation.rotate(middle - b.middle);
	b.middle = middle;
	second.addOuter(middle, -mass);
	float trace = second.xx + second.yy + second.zz;
	Sym3 inertia = Sym3(trace - second.xx, trace - second.yy, trace - second.zz, -second.xy, -second.xz, -second.yz);
	b.mass = mass;
	b.inverseMass = b.fixed ? 0 : 1 / mass;
	b.inverseInertia = b.fixed ? Sym3.init : inertia.inverse;
	b.radius = 0;
	foreach (ref p; b.parts[]) b.radius = max(b.radius, (p.center - middle).length + p.half.length);
	refreshBounds(b);
}

void refreshBounds(ref Body b) {
	b.low = Vec3(1e30f, 1e30f, 1e30f);
	b.high = -b.low;
	foreach (ref p; b.parts[]) {
		Vec3 c = b.toWorld(p.center), e;
		if (p.shape == ShapeKind.ball) {
			e = Vec3(p.half.x, p.half.x, p.half.x);
		} else {
			Quaternion q = b.rotation * p.rotation;
			Vec3 x = q.rotate(Vec3(p.half.x, 0, 0)), y = q.rotate(Vec3(0, p.half.y, 0)), z = q.rotate(Vec3(0, 0, p.half.z));
			e = Vec3(abs(x.x) + abs(y.x) + abs(z.x), abs(x.y) + abs(y.y) + abs(z.y), abs(x.z) + abs(y.z) + abs(z.z));
		}
		p.low = c - e;
		p.high = c + e;
		b.low = minimum(b.low, p.low);
		b.high = maximum(b.high, p.high);
	}
}

// a body with a single part
int addBody(ShapeKind shape, Material material, Vec3 half, Vec3 position, Quaternion rotation = Quaternion.init) {
	int index = newBody();
	Body* b = &bodies[index];
	Part p;
	p.shape = shape;
	p.material = material;
	p.half = half;
	b.parts.put(p);
	b.position = position;
	b.rotation = rotation;
	updateMass(*b);
	b.lastPosition = b.position;
	b.lastRotation = b.rotation;
	return index;
}

void placeHull(ref WorldHull h, ref const Body b, ref const Part p) {
	h.place(p.shape, p.half, b.toWorld(p.center), b.rotation * p.rotation);
}

void wakeRegion(Vec3 low, Vec3 high) {
	foreach (ref b; bodies[]) {
		if (!b.used || !b.asleep || b.low.x > high.x || b.high.x < low.x || b.low.y > high.y || b.high.y < low.y || b.low.z > high.z || b.high.z < low.z) continue;
		b.wake();
	}
}

struct BodyHit {
	int index = -1, part;
	float distance = 0;
	Vec3 point, normal;
}

BodyHit raycastBodies(Vec3 origin, Vec3 direction, float range, int ignore = -1) {
	// (looks through leaves)
	BodyHit hit;
	hit.distance = range;
	foreach (int i, ref b; bodies[]) {
		if (!b.used || i == ignore) continue;
		Vec3 o = b.position - origin;
		float along = clamp(dot(o, direction), 0, range);
		if ((direction * along - o).length > b.radius) continue;
		foreach (int k, ref p; b.parts[]) {
			if (p.material == Material.leaves) continue;
			Vec3 c = b.toWorld(p.center) - origin;
			along = clamp(dot(c, direction), 0, range);
			if ((direction * along - c).lengthSquared > p.half.lengthSquared) continue;
			Vec3 normal;
			float t;
			if (p.shape == ShapeKind.ball) {
				t = raycastBall(c + origin, p.half.x, origin, direction, hit.distance, normal);
			} else {
				WorldHull h = void;
				placeHull(h, b, p);
				t = raycastHull(h, origin, direction, hit.distance, normal);
			}
			if (t < 0 || t >= hit.distance) continue;
			hit = BodyHit(i, k, t, origin + direction * t, normal);
		}
	}
	return hit;
}
