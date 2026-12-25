module sandbox.player;

// The player: three balls on top of each other that are pushed out of the terrain and the bodies.

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.solver : gravity;
import sandbox.terrain;
import sandbox.water;

enum float playerRadius = 0.32f, playerHeight = 1.8f, eyeHeight = 1.65f;
enum float playerMass = 80;

struct Controls {
	float forward = 0, right = 0; // -1 to 1
	bool jump, down, fast;
}

struct Player {
	Vec3 position; // feet
	Vec3 velocity;
	Vec3 lastPosition;
	float yaw = 0, pitch = 0;
	bool flying, onGround, swimming;
	float stepUp = 0; // the camera is still this much too low after a step
	int standsOn = -1;

	Vec3 forward() const { return Vec3(-sinf(yaw) * cosf(pitch), sinf(pitch), -cosf(yaw) * cosf(pitch)); }
	Vec3 eye(float t) const { return mix(lastPosition, position, t) + Vec3(0, eyeHeight - stepUp, 0); }

	void step(ref const Controls c, float dt) {
		lastPosition = position;
		stepUp *= 1 - min(12 * dt, 1);
		Vec3 ahead = Vec3(-sinf(yaw), 0, -cosf(yaw)), side = Vec3(cosf(yaw), 0, -sinf(yaw));
		Vec3 wish = limitLength(ahead * c.forward + side * c.right, 1);
		if (flying) {
			float speed = c.fast ? 40 : 14;
			Vec3 target = (forward * c.forward + side * c.right + Vec3(0, (c.jump ? 1.0f : 0) - (c.down ? 1.0f : 0), 0)) * speed;
			velocity = mix(velocity, target, min(10 * dt, 1));
			position += velocity * dt;
			position = Vec3(clamp(position.x, -20, worldX + 20), clamp(position.y, 0.5f, 120), clamp(position.z, -20, worldZ + 20));
			onGround = false;
			return;
		}
		WaterState w = waterAt(position + Vec3(0, 0.9f, 0));
		float under = w.wet ? clamp((w.level - position.y) / playerHeight, 0, 1) : 0;
		swimming = under > 0.6f;
		Vec3 ground; // velocity of what the player stands on
		if (standsOn >= 0 && standsOn < bodies.length && bodies[standsOn].used) ground = bodies[standsOn].velocityAt(position);
		if (swimming) {
			Vec3 target = (forward * c.forward + side * c.right) * (c.fast ? 4.5f : 3) + w.velocity;
			if (c.jump) target.y = 3;
			else if (c.down) target.y = -3;
			else target.y += (under - 0.8f) * 4; // floats with the head above the water
			velocity = mix(velocity, target, min(4 * dt, 1));
		} else {
			float speed = (c.fast ? 7.5f : 4.5f) * (1 - 0.4f * under);
			Vec3 target = wish * speed + ground + w.velocity * under;
			float grip = min((onGround ? 14 : 2.5f) * dt, 1);
			velocity.x += (target.x - velocity.x) * grip;
			velocity.z += (target.z - velocity.z) * grip;
			velocity.y -= gravity * 1.6f * (1 - under) * dt;
			if (c.jump && onGround) {
				velocity.y = 6.6f + max(ground.y, 0);
				onGround = false;
			}
		}
		velocity = limitLength(velocity, 50);

		// small steps, so that thin walls are noticed
		int parts = 1 + cast(int)(velocity.length * dt / (playerRadius * 0.5f));
		bool wasOnGround = onGround;
		onGround = false;
		standsOn = -1;
		foreach (i; 0 .. parts) {
			Vec3 from = position, way = velocity * (dt / parts);
			position += way;
			bool blocked = pushOut(true);
			float moved = (position.x - from.x) * way.x + (position.z - from.z) * way.z, wanted = way.x * way.x + way.z * way.z;
			if (blocked && wasOnGround && wanted > 1e-7f && moved < 0.5f * wanted && wish.lengthSquared > 0) {
				// something low is in the way: try to step on it
				enum float high = 0.55f;
				Vec3 stopped = position, l = sqrtDirection(way) * 0.12f;
				Vec3 speed = velocity;
				position = from + Vec3(l.x, high, l.z);
				if (!touches()) {
					foreach (k; 0 .. 11) {
						position.y -= 0.05f;
						if (touches()) { position.y += 0.05f; break; }
					}
					stepUp += position.y - from.y;
					velocity.x = way.x * parts / dt;
					velocity.z = way.z * parts / dt;
					velocity.y = 0;
					onGround = true;
				} else {
					position = stopped;
					velocity = speed;
				}
			}
		}
		if (wasOnGround && !onGround && velocity.y <= 0.5f && !swimming) {
			// stays on the ground when walking downhill
			Vec3 before = position, speed = velocity;
			position.y -= 0.25f;
			pushOut(true);
			if (!onGround) {
				position = before;
				velocity = speed;
			}
		}
		position.x = clamp(position.x, -20, worldX + 20);
		position.z = clamp(position.z, -20, worldZ + 20);
		if (position.y < -5) position.y = 60;
	}

	private static Vec3 sqrtDirection(Vec3 v) { return normalize(Vec3(v.x, 0, v.z)); }

	private Vec3 ball(int i) const { return position + Vec3(0, playerRadius + i * (playerHeight - 2 * playerRadius) / 2, 0); }

	// deepest contact of one of the balls
	private float deepest(Vec3 c, out Vec3 normal, out int index) const {
		index = -1;
		float best = distanceAt(c) - playerRadius;
		normal = normalAt(c);
		foreach (int i, ref b; bodies[]) {
			if (!b.used || c.x + 0.5f < b.low.x || c.x - 0.5f > b.high.x || c.y + 0.5f < b.low.y || c.y - 0.5f > b.high.y || c.z + 0.5f < b.low.z || c.z - 0.5f > b.high.z) continue;
			foreach (ref p; b.parts[]) {
				if (p.material == Material.leaves) continue;
				if (c.x + 0.5f < p.low.x || c.x - 0.5f > p.high.x || c.y + 0.5f < p.low.y || c.y - 0.5f > p.high.y || c.z + 0.5f < p.low.z || c.z - 0.5f > p.high.z) continue;
				Vec3 n, closest;
				float d;
				if (p.shape == ShapeKind.ball) {
					Vec3 o = c - b.toWorld(p.center);
					d = o.length - p.half.x;
					n = normalize(o);
				} else {
					WorldHull h = void;
					placeHull(h, b, p);
					d = closestPoint(h, c, playerRadius, closest, n);
				}
				d -= playerRadius;
				if (d < best) { best = d; normal = n; index = i; }
			}
		}
		return best;
	}

	bool touches() const {
		foreach (i; 0 .. 3) {
			Vec3 n;
			int b;
			if (deepest(ball(i), n, b) < -0.01f) return true;
		}
		return false;
	}

	// returns true if something was in the way
	private bool pushOut(bool push) {
		bool any = false;
		foreach (round; 0 .. 5) {
			bool again = false;
			foreach (i; 0 .. 3) {
				Vec3 n;
				int index;
				float d = deepest(ball(i), n, index);
				if (d >= 0) continue;
				again = any = true;
				Body* b = index >= 0 ? &bodies[index] : null;
				if (n.y > 0.55f) {
					onGround = true;
					if (b !is null) standsOn = index;
					// does not slide down slowly
					position.y += -d / n.y;
				} else {
					position += n * -d;
				}
				float s = dot(velocity - (b !is null && !b.fixed ? b.velocityAt(ball(i)) : Vec3(0, 0, 0)), n);
				if (s >= 0) continue;
				if (b !is null && !b.fixed && push) {
					b.wake();
					// heavy things give way slowly
					float share = b.mass / (b.mass + playerMass);
					Vec3 p = n * (s * playerMass * share);
					if (n.y > 0.55f) p = p * 0.3f; // (standing on it, most of it is only gravity)
					b.applyImpulse(limitLength(p, 120), ball(i) - n * playerRadius);
					velocity -= n * (s * share);
				} else {
					velocity -= n * s;
				}
			}
			if (!again) break;
		}
		return any;
	}
}
