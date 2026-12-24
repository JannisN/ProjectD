module flummiball.marble;

// Physics of the ball: a solid sphere with spin that touches triangles, fixed time step.
//
// The player does not push the ball but turns it (motor in step()). What moves it is the friction in the contact
// points, so slipping on ice, spin in the air and bouncing off with spin need no special cases.

import flummiball.math;
import flummiball.level;

enum float stepTime = 1.0f / 240;
enum float radius = 0.3;
enum float gravityStrength = 20;
enum float maxRollSpeed = 15; // the motor does not accelerate further, slopes and power ups do
enum float rollAcceleration = 15;
enum float brakeAcceleration = 5; // without input
enum float airAcceleration = 5;
enum float jumpSpeed = 7.5;
enum float maxSpeed = 55; // has to be below radius / stepTime, otherwise the ball could pass through a surface
enum float skin = 0.004; // surfaces closer than this are touched
enum float minBounceSpeed = 0.9; // slower impacts do not bounce

struct SurfaceInfo {
	float friction;
	float bounce; // part of the normal speed that is left after an impact
	float drag; // slows down the rotation, 1/s
}
immutable SurfaceInfo[Surface.max + 1] surfaceInfos = [
	Surface.floor: SurfaceInfo(1.1, 0.45, 0),
	Surface.wall: SurfaceInfo(0.8, 0.45, 0),
	Surface.ice: SurfaceInfo(0.18, 0.4, 0),
	Surface.rubber: SurfaceInfo(1.1, 1.1, 0),
	Surface.sand: SurfaceInfo(1.4, 0.1, 2.2),
	Surface.start: SurfaceInfo(1.1, 0.45, 0),
	Surface.finish: SurfaceInfo(1.1, 0.45, 0),
	Surface.trapdoor: SurfaceInfo(1.1, 0.3, 0),
	Surface.mover: SurfaceInfo(1.2, 0.3, 0),
	Surface.accent: SurfaceInfo(0.5, 0.5, 0),
	Surface.loop: SurfaceInfo(1.1, 0.45, 0),
];

struct Contact {
	Vec3 normal; // to the ball
	Vec3 point;
	float distance;
	bool onFace; // not on an edge or a corner of the triangle
	Surface surface;
	int body_;
	Vec3 velocity; // of the surface
	float impulse = 0; // along the normal, for a ball with mass 1
	float targetSpeed = 0; // along the normal after the step
}

struct Marble {
	Vec3 position, lastPosition;
	Vec3 velocity;
	Vec3 spin; // angular velocity
	Quaternion orientation;
	Vec3 up = Vec3(0, 1, 0); // against the gravity

	// set by the game
	float gravityScale = 1;
	float bounceOverride = -1; // instead of the one of the surface if not negative
	Vec3 wind; // additional acceleration

	// result of the last step
	Contact[16] contacts;
	int contactCount;
	bool grounded;
	bool slipping;
	bool jumped;
	float impact; // speed of the hardest impact
	bool rubberImpact;

	void reset(Vec3 p) {
		this = Marble.init;
		position = p;
		lastPosition = p;
	}

	// move: direction the player wants to go to, perpendicular to up, length up to 1
	void step(Vec3 move, bool jump) {
		lastPosition = position;
		findContacts();
		velocity += up * (-gravityStrength * gravityScale * stepTime) + wind * stepTime;
		motor(move);
		collide();
		friction();
		jumped = false;
		if (jump) doJump();

		float speed = velocity.length;
		if (speed > maxSpeed) velocity *= maxSpeed / speed;
		position += velocity * stepTime;
		foreach (ref c; contacts[0 .. contactCount]) {
			// out of the surface, but the contact is kept
			float depth = radius - c.distance;
			if (depth > 0) position += c.normal * depth;
		}
		float angle = spin.length * stepTime;
		if (angle > 1e-6f) {
			orientation = (Quaternion.rotation(normalize(spin), angle) * orientation).normalized;
		}
	}

	private void motor(Vec3 move) {
		enum float maxSpin = maxRollSpeed / radius;
		float amount = move.length;
		Vec3 target;
		float acceleration = rollAcceleration;
		if (amount > 0.01f) {
			Vec3 axis = normalize(cross(up, move));
			float along = dot(spin, axis);
			// faster than the motor: keep it
			target = axis * max(maxSpin * min(amount, 1), along);
			if (along < 0) acceleration *= 1.4f; // turning around should not feel sluggish
		} else {
			if (!grounded) return;
			acceleration = brakeAcceleration;
		}
		Vec3 change = target - spin;
		float needed = change.length;
		if (needed < 1e-5f) return;
		float available = acceleration / radius * stepTime;
		change *= min(1, available / needed);
		// The friction passes 2/7 of a change of the rotation on to the movement (solid sphere). This makes up for it,
		// so that the ball really gets faster with the acceleration.
		if (grounded && !slipping) change *= 3.5f;
		spin += change;

		if (contactCount == 0 && amount > 0.01f && dot(velocity, normalize(move)) < maxRollSpeed) {
			velocity += move * (airAcceleration * (gravityScale < 1 ? 1.8f : 1) * stepTime);
		}
	}

	private void collide() {
		impact = 0;
		rubberImpact = false;
		foreach (ref c; contacts[0 .. contactCount]) {
			float speed = -dot(velocity - c.velocity, c.normal);
			if (speed > impact) impact = speed;
			if (speed <= minBounceSpeed) continue;
			float bounce = bounceOverride >= 0 ? bounceOverride : surfaceInfos[c.surface].bounce;
			// fades in, a hard limit would be noticeable
			c.targetSpeed = bounce * speed * min(1, (speed - minBounceSpeed) / 2);
			if (c.surface == Surface.rubber && bounceOverride != 0) {
				c.targetSpeed = clamp(speed * 1.1f, 12, 16);
				rubberImpact = true;
			}
		}
		// several iterations, because the contacts influence each other
		foreach (iteration; 0 .. 6) {
			foreach (ref c; contacts[0 .. contactCount]) {
				float missing = c.targetSpeed - dot(velocity - c.velocity, c.normal);
				if (missing <= 0 || (c.targetSpeed == 0 && missing < 1e-6f)) continue;
				velocity += c.normal * missing;
				c.impulse += missing;
			}
		}
	}

	private void friction() {
		grounded = false;
		slipping = false;
		foreach (ref c; contacts[0 .. contactCount]) {
			bool isGround = dot(c.normal, up) > 0.3f;
			if (isGround) grounded = true;
			if (c.impulse <= 0) continue;
			immutable(SurfaceInfo)* info = &surfaceInfos[c.surface];
			Vec3 slip = velocity - c.velocity - cross(spin, c.normal) * radius;
			slip = tangential(slip, c.normal);
			float speed = slip.length;
			if (speed > 1e-6f) {
				float needed = speed * 2 / 7;
				float possible = c.impulse * info.friction * (c.targetSpeed > 0 ? 0.3f : 1);
				if (needed > possible) {
					needed = possible;
					if (isGround) slipping = true;
				}
				Vec3 direction = slip * (1 / speed);
				velocity -= direction * needed;
				spin += cross(c.normal, direction) * (needed * 2.5f / radius);
			}
			if (info.drag > 0) spin *= 1 - info.drag * stepTime * 3.5f;
		}
	}

	private void doJump() {
		Contact* best = null;
		foreach (ref c; contacts[0 .. contactCount]) {
			if (dot(c.normal, up) > 0.2f && (best is null || dot(c.normal, up) > dot(best.normal, up))) best = &c;
		}
		if (best is null) return;
		float missing = jumpSpeed - dot(velocity - best.velocity, best.normal);
		if (missing <= 0) return;
		velocity += best.normal * missing;
		jumped = missing > jumpSpeed * 0.3f;
	}

	private void findContacts() {
		contactCount = 0;
		foreach (i, ref b; level.bodies[]) {
			Vec3 p = position - b.offset;
			enum float reach = radius + skin;
			foreach (ref t; level.triangles[][b.firstTriangle .. b.firstTriangle + b.triangleCount]) {
				if (p.x + reach < t.low.x || p.x - reach > t.high.x) continue;
				if (p.z + reach < t.low.z || p.z - reach > t.high.z) continue;
				if (p.y + reach < t.low.y || p.y - reach > t.high.y) continue;
				bool onFace;
				Vec3 closest = closestPoint(t, p, onFace);
				Vec3 d = p - closest;
				float distance = d.length;
				if (distance > reach || distance < 1e-6f) continue;
				Contact c;
				c.normal = d * (1 / distance);
				c.point = closest + b.offset;
				c.distance = distance;
				c.onFace = onFace;
				c.surface = t.surface;
				c.body_ = cast(int)i;
				c.velocity = b.velocity;
				if (contactCount < contacts.length) contacts[contactCount++] = c;
			}
		}
		removeInnerEdges();
	}
	// The ball must not get stuck at the edges between triangles that form a flat surface together: a contact with an
	// edge that lies in the plane of a touched face is not real.
	private void removeInnerEdges() {
		int kept = 0;
		foreach (i; 0 .. contactCount) {
			Contact c = contacts[i];
			bool keep = true;
			if (!c.onFace) {
				foreach (ref o; contacts[0 .. contactCount]) {
					if (o.onFace && abs(dot(c.point - o.point, o.normal)) < 0.012f) keep = false;
				}
			}
			// the same surface twice
			foreach (ref o; contacts[0 .. kept]) {
				if (dot(o.normal, c.normal) > 0.9995f && o.body_ == c.body_) keep = false;
			}
			// kept <= i, but the contacts before i may be overwritten: only by contacts that were kept
			if (keep) contacts[kept++] = c;
		}
		contactCount = kept;
	}
}

// Ericson, Real-Time Collision Detection
Vec3 closestPoint(ref const Triangle t, Vec3 p, out bool onFace) {
	Vec3 ab = t.b - t.a, ac = t.c - t.a, ap = p - t.a;
	float d1 = dot(ab, ap), d2 = dot(ac, ap);
	if (d1 <= 0 && d2 <= 0) return t.a;
	Vec3 bp = p - t.b;
	float d3 = dot(ab, bp), d4 = dot(ac, bp);
	if (d3 >= 0 && d4 <= d3) return t.b;
	float vc = d1 * d4 - d3 * d2;
	if (vc <= 0 && d1 >= 0 && d3 <= 0) return t.a + ab * (d1 / (d1 - d3));
	Vec3 cp = p - t.c;
	float d5 = dot(ab, cp), d6 = dot(ac, cp);
	if (d6 >= 0 && d5 <= d6) return t.c;
	float vb = d5 * d2 - d1 * d6;
	if (vb <= 0 && d2 >= 0 && d6 <= 0) return t.a + ac * (d2 / (d2 - d6));
	float va = d3 * d6 - d5 * d4;
	if (va <= 0 && d4 - d3 >= 0 && d5 - d6 >= 0) return t.b + (t.c - t.b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6)));
	onFace = true;
	return p - t.normal * dot(p - t.a, t.normal);
}

// distance to the first surface along the unit vector direction, at most limit
float castRay(Vec3 origin, Vec3 direction, float limit) {
	foreach (ref b; level.bodies[]) {
		Vec3 o = origin - b.offset;
		foreach (ref t; level.triangles[][b.firstTriangle .. b.firstTriangle + b.triangleCount]) {
			float facing = dot(direction, t.normal);
			if (facing > -1e-5f) continue; // only from outside
			float distance = dot(t.a - o, t.normal) / facing;
			if (distance < 0 || distance >= limit) continue;
			Vec3 p = o + direction * distance;
			if (dot(cross(t.b - t.a, p - t.a), t.normal) < 0) continue;
			if (dot(cross(t.c - t.b, p - t.b), t.normal) < 0) continue;
			if (dot(cross(t.a - t.c, p - t.c), t.normal) < 0) continue;
			limit = distance;
		}
	}
	return limit;
}
