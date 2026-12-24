module physsim.world;

// State of the simulation: rigid bodies, vertices of the soft bodies, contacts, joints.

import object;
import physsim.math;
import physsim.shapes;

// inside of the glass tank: x from -tankX to tankX, z from -tankZ to tankZ, floor at y = 0
enum float tankX = 4.8f, tankZ = 3.2f, tankY = 6.0f;
enum int maxBodies = 1000;

struct Body {
	Shape* shape;
	Vec3 position;
	Quaternion rotation;
	Vec3 velocity;
	Vec3 spin; // angular velocity in world space
	float mass = 0, inverseMass = 0; // 0 = fixed
	Vec3 inertia; // around the principal axes
	float friction = 0.5f, restitution = 0.2f;
	Vec3 color;
	bool jointed;

	// ---- during a step ----
	Vec3 startPosition;
	Quaternion startRotation;
	Vec3 move, turn; // displacement and rotation vector since the start of the step
	Vec3 targetMove, targetTurn; // where the body would go without contacts
	Sym3 inertiaWorld;
	Vec3 low, high; // bounding box including the way of this step
	int vertexOffset, normalOffset, directionOffset; // of the hull in world space, see collision.d
	// change of the velocity in the last step by gravity, contacts and joints, the water uses it as a prediction
	Vec3 velocityChange, spinChange;

	bool fixed() const { return inverseMass == 0; }
	Vec3 toWorld(Vec3 local) const { return position + rotation.rotate(local); }
	Vec3 toLocal(Vec3 world) const { return rotation.inverse.rotate(world - position); }
	Vec3 velocityAt(Vec3 world) const { return velocity + cross(spin, world - position); }
	Sym3 inverseInertiaWorld() const {
		if (fixed) return Sym3.init;
		return Sym3.rotated(rotation, Vec3(1 / inertia.x, 1 / inertia.y, 1 / inertia.z));
	}
	void applyImpulse(Vec3 impulse, Vec3 world) {
		if (fixed) return;
		velocity += impulse * inverseMass;
		spin += inverseInertiaWorld * cross(world - position, impulse);
	}
}

// vertex of a soft body
struct Particle {
	Vec3 position;
	Vec3 start; // position at the start of the step
	Vec3 target; // where it would go without forces
	Vec3 velocity;
	Vec3 velocityChange;
	float mass = 0, inverseMass = 0; // 0 = fixed
	int soft;
}

// A point that belongs to a rigid body, to up to three vertices of a soft body, or to nothing (a point in space).
struct Side {
	int rigid = -1;
	int count = 0;
	int[3] vertex;
	float[3] weight = 0;
	Vec3 arm; // from the center of the rigid body

	static Side ofBody(int index, Vec3 world) {
		Side s;
		s.rigid = index;
		s.arm = world - bodies[index].position;
		return s;
	}
	static Side ofVertex(int index) {
		Side s;
		s.count = 1;
		s.vertex[0] = index;
		s.weight[0] = 1;
		return s;
	}
	// displacement of the point since the start of the step
	pragma(inline, true)
	Vec3 motion() const {
		if (rigid >= 0) {
			const Body* b = &bodies.data[rigid];
			return b.move + cross(b.turn, arm);
		}
		Vec3 sum;
		foreach (i; 0 .. count) {
			const Particle* p = &particles.data[vertex[i]];
			sum += (p.position - p.start) * weight[i];
		}
		return sum;
	}
	Vec3 velocity() const {
		if (rigid >= 0) return bodies[rigid].velocity + cross(bodies[rigid].spin, arm);
		Vec3 sum;
		foreach (i; 0 .. count) sum += particles[vertex[i]].velocity * weight[i];
		return sum;
	}
	Vec3 world() const {
		if (rigid >= 0) return bodies[rigid].position + arm;
		Vec3 sum;
		foreach (i; 0 .. count) sum += particles[vertex[i]].position * weight[i];
		return sum;
	}
	float inverseMass() const {
		if (rigid >= 0) return bodies[rigid].inverseMass;
		float sum = 0;
		foreach (i; 0 .. count) sum += particles[vertex[i]].inverseMass * square(weight[i]);
		return sum;
	}
}

struct Contact {
	uint key; // of the pair
	uint feature; // which corners and edges touch
	Side a, b;
	Vec3 normal; // from b to a
	Vec3 tangent1, tangent2;
	Vec3 gap; // at the start of the step along normal, tangent1, tangent2
	// augmented lagrangian: forces and stiffnesses
	float normalForce = 0;
	Vec3 frictionForce; // world space
	float normalStiffness = 0, frictionStiffness = 0;
	float unitStiffness = 0; // mass / dt^2, scale of the stiffnesses
	float friction = 0, restitution = 0, approachSpeed = 0;
	bool sticks;
	Vec3 anchorA, anchorB; // where it started to stick, in the coordinates of the bodies
}

// keeps two points together
struct Joint {
	int a, b;
	Vec3 localA, localB;
	Side sideA, sideB;
	Vec3 gap;
	Vec3 force;
	float stiffness = 0, unitStiffness = 0;
}

// spring between a point and the mouse
struct Grab {
	Side side;
	Vec3 local; // for rigid bodies
	Vec3 start;
	Vec3 offset; // to the mouse, for the vertices of soft bodies
	Vec3 target;
	float stiffness = 0, maxForce = 0;
}

List!Body bodies;
List!Particle particles;
List!Contact contacts;
List!Joint joints;
List!Grab grabs;
float gravity = -9.81f;

int addBody(ShapeKind kind, Vec3 size, float density, Vec3 position, Vec3 color, Quaternion rotation = Quaternion.init) {
	Body b;
	b.shape = getShape(kind, size);
	b.position = position;
	b.rotation = rotation;
	b.color = color;
	if (density > 0) {
		b.mass = density * b.shape.volume;
		b.inverseMass = 1 / b.mass;
		b.inertia = b.shape.inertia * b.mass;
	}
	bodies.put(b);
	return bodies.length - 1;
}

void addJoint(int a, int b, Vec3 world) {
	Joint j;
	j.a = a;
	j.b = b;
	j.localA = bodies[a].toLocal(world);
	j.localB = bodies[b].toLocal(world);
	bodies[a].jointed = bodies[b].jointed = true;
	joints.put(j);
}

// floor and walls of the tank
void addTank() {
	immutable Vec3[5] normals = [Vec3(0, 1, 0), Vec3(1, 0, 0), Vec3(-1, 0, 0), Vec3(0, 0, 1), Vec3(0, 0, -1)];
	immutable float[5] offsets = [0, -tankX, -tankX, -tankZ, -tankZ];
	foreach (i, n; normals) {
		int index = addBody(ShapeKind.halfSpace, Vec3(1, 1, 1), 0, n * offsets[i], Vec3(0, 0, 0), Quaternion.between(Vec3(0, 1, 0), n));
		bodies[index].friction = i == 0 ? 0.7f : 0.2f;
	}
}
