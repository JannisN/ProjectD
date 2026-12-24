module physsim.game;

// Camera, tools and the clock of the simulation.

import object;
import physsim.math;
import physsim.shapes;
import physsim.world;
import physsim.solver;
import physsim.soft;
import physsim.water : stepWater, clearWater, addOrMoveDrop, blastWater, h, particlesPerCell;
import physsim.scenes;
import physsim.platform;

enum float stepTime = 1.0f / 60;

struct Camera {
	Vec3 target = Vec3(0, 1.3, 0);
	float yaw = 0.5f, pitch = 0.32f, distance = 11;
	float tanHalfFov = 0.45f, aspect = 1;
	Vec3 position, right, up, back;

	void update() {
		back = Vec3(sinf(yaw) * cosf(pitch), sinf(pitch), cosf(yaw) * cosf(pitch));
		right = Vec3(cosf(yaw), 0, -sinf(yaw));
		up = cross(back, right);
		position = target + back * distance;
		if (position.y < 0.15f) position.y = 0.15f;
	}
	// direction through a point of the screen, x and y from -1 to 1
	Vec3 ray(float x, float y) const {
		return normalize(right * (x * tanHalfFov * aspect) + up * (y * tanHalfFov) - back);
	}
}

enum Tool { hand, thrower, shape, jelly, hose, blast, count }

struct Hit {
	float distance = 1e30f;
	int rigid = -1; // -2 = floor, -3 = soft body
	int triangle = -1;
	Vec3 position, normal;
}

struct Game {
	Camera camera;
	int scene;
	Tool tool;
	ShapeKind spawnKind = ShapeKind.box;
	float mouseX = 0, mouseY = 0;
	bool pressed, orbiting, panning;
	float grabDistance = 0;
	double repeatAt = 0;
	bool paused;
	int singleSteps;
	float speed = 1; // slow motion
	float waiting = 0; // time that is not simulated yet
	float solverMs = 0, waterMs = 0;
	int thrown;
	bool showParticles; // draw the particles instead of the surface of the water

	void load(int index) {
		scene = index;
		bodies.clear();
		clearSofts();
		clearWater();
		contacts.clear();
		joints.clear();
		grabs.clear();
		randomState = 0x9E3779B9;
		addTank();
		buildScene(index);
		waiting = 0;
		uiScene(index);
	}

	// ---- time -----------------------------------------------------------------------

	// returns how much of the next step is already over, for drawing
	float update(float dt) {
		if (paused) {
			if (singleSteps > 0) { singleSteps--; advance(); }
			return 1;
		}
		waiting += dt * speed;
		int steps = 0;
		while (waiting >= stepTime) {
			waiting -= stepTime;
			advance();
			// a computer that is too slow gets slow motion instead of more and more work
			if (++steps == 2) {
				waiting = min(waiting, stepTime * 0.99f);
				break;
			}
		}
		return waiting / stepTime;
	}
	void advance() {
		useTool();
		double start = preciseTime();
		stepWater(stepTime);
		double before = preciseTime();
		step(stepTime);
		double after = preciseTime();
		waterMs = mix(waterMs, cast(float)(before - start) * 1000, 0.05f);
		solverMs = mix(solverMs, cast(float)(after - before) * 1000, 0.05f);
		removeLost();
	}
	// bodies that flew out of the tank and far away
	private void removeLost() {
		foreach (ref b; bodies[]) {
			if (b.fixed || (b.position.y > -3 && b.position.lengthSquared < 1e4f)) continue;
			b.position = Vec3(random(-2, 2), tankY + 2, random(-1, 1));
			b.velocity = b.spin = Vec3(0, 0, 0);
		}
	}

	// ---- mouse -------------------------------------------------------------------------

	Vec3 mouseRay() const { return camera.ray(mouseX, mouseY); }

	void press(int button) {
		if (button == 1) { orbiting = true; return; }
		if (button == 2) { panning = true; return; }
		pressed = true;
		repeatAt = 0;
		if (tool == Tool.hand) {
			startGrab();
			if (grabs.length == 0) orbiting = true;
		}
		if (paused) useTool();
	}
	void release(int button) {
		orbiting = panning = false;
		if (button == 0) {
			pressed = false;
			grabs.clear();
		}
	}
	void drag(float dx, float dy) {
		if (orbiting) {
			camera.yaw -= dx * 2.6f;
			camera.pitch = clamp(camera.pitch - dy * 1.6f, -0.1f, 1.5f);
		} else if (panning) {
			float s = camera.distance * camera.tanHalfFov;
			move(camera.right * (-dx * s * camera.aspect) + camera.up * (-dy * s));
		}
	}
	void move(Vec3 v) {
		Vec3 t = camera.target + v;
		camera.target = Vec3(clamp(t.x, -8, 8), clamp(t.y, 0.2f, 6), clamp(t.z, -8, 8));
	}
	void zoom(float amount) {
		if (grabs.length > 0) grabDistance = clamp(grabDistance * (1 - amount * 0.1f), 1, 30);
		else camera.distance = clamp(camera.distance * (1 + amount * 0.1f), 2, 30);
	}

	Hit pick(Vec3 origin, Vec3 direction) {
		Hit hit;
		foreach (int i, ref b; bodies[]) {
			if (b.shape.kind == ShapeKind.halfSpace) continue;
			Vec3 o = b.toLocal(origin), d = b.rotation.inverse.rotate(direction);
			float near = -1e30f, far = 1e30f;
			Vec3 normal;
			if (b.shape.kind == ShapeKind.ball) {
				float m = -dot(o, d), r = square(b.shape.size.x) - (o + d * m).lengthSquared;
				if (r < 0) continue;
				near = m - sqrt(r);
				normal = normalize(o + d * near);
			} else {
				Hull* h = b.shape.hull;
				foreach (f; 0 .. h.faceCount) {
					float slope = dot(h.normals[f], d), distance = h.distances[f] - dot(h.normals[f], o);
					if (abs(slope) < 1e-8f) {
						if (distance < 0) far = -1e30f;
						continue;
					}
					float t = distance / slope;
					if (slope < 0) {
						if (t > near) { near = t; normal = h.normals[f]; }
					} else far = min(far, t);
				}
				if (near > far) continue;
			}
			if (near < 0 || near > hit.distance) continue;
			hit = Hit(near, i, -1, origin + direction * near, b.rotation.rotate(normal));
		}
		foreach (int i, ref t; triangles[]) {
			// Moeller, Trumbore 1997
			Vec3 a = particles[t[0]].position, e1 = particles[t[1]].position - a, e2 = particles[t[2]].position - a;
			Vec3 n = cross(e1, e2), o = origin - a, q = cross(o, direction);
			float slope = -dot(direction, n);
			if (slope < 1e-9f) continue;
			float u = dot(e2, q), v = -dot(e1, q), l = dot(o, n) / slope;
			if (u < 0 || v < 0 || u + v > slope || l < 0 || l > hit.distance) continue;
			hit = Hit(l, -3, i, origin + direction * l, normalize(n));
		}
		if (direction.y < 0) {
			float t = -origin.y / direction.y;
			if (t < hit.distance) hit = Hit(t, -2, -1, origin + direction * t, Vec3(0, 1, 0));
		}
		return hit;
	}

	private void startGrab() {
		Hit hit = pick(camera.position, mouseRay);
		grabs.clear();
		grabDistance = hit.distance;
		if (hit.rigid >= 0 && !bodies[hit.rigid].fixed) {
			Grab g;
			g.side.rigid = hit.rigid;
			g.local = bodies[hit.rigid].toLocal(hit.position);
			// 3 oscillations per second, at most 25 times the weight
			g.stiffness = bodies[hit.rigid].mass * square(2 * pi * 3);
			g.maxForce = bodies[hit.rigid].mass * 250;
			grabs.put(g);
		} else if (hit.rigid == -3) {
			// the vertices around, less strong further away
			SoftBody* s = &softs[particles[triangles[hit.triangle][0]].soft];
			foreach (i; s.firstVertex .. s.firstVertex + s.vertexCount) {
				float d = (particles[i].position - hit.position).length;
				if (d > 0.4f) continue;
				Grab g;
				g.side = Side.ofVertex(i);
				g.offset = particles[i].position - hit.position;
				g.stiffness = s.mass * 0.05f * square(2 * pi * 4) * (1 - d / 0.4f);
				g.maxForce = s.mass * 15;
				grabs.put(g);
			}
		}
	}

	private void useTool() {
		Vec3 ray = mouseRay;
		foreach (ref g; grabs[]) {
			Vec3 p = camera.position + ray * grabDistance;
			g.target = Vec3(clamp(p.x, -tankX, tankX), max(p.y, 0), clamp(p.z, -tankZ, tankZ));
			if (g.side.rigid >= 0) bodies[g.side.rigid].spin *= 0.94f;
		}
		if (!pressed || tool == Tool.hand) return;
		if (tool == Tool.hose) {
			hose(ray);
			return;
		}
		double now = preciseTime();
		if (now < repeatAt) return;
		repeatAt = now + 0.18;
		if (tool == Tool.thrower) {
			if (bodies.length >= maxBodies) return;
			// inside the walls, on the way of the mouse
			Vec3 p = camera.position;
			float t = 0.5f;
			while (t < 40 && !inside(p + ray * t, 0.3f)) t += 0.1f;
			if (t >= 40) return;
			int b = addBody(ShapeKind.ball, Vec3(0.22, 0.22, 0.22), 3000, p + ray * t, toolColor(thrown++));
			bodies[b].velocity = ray * 17;
		} else if (tool == Tool.shape) {
			if (bodies.length >= maxBodies) return;
			Hit hit = pick(camera.position, ray);
			if (hit.distance > 60) return;
			float s = random(0.2, 0.32);
			Vec3 size = spawnKind == ShapeKind.cylinder ? Vec3(s * 0.8f, s, s * 0.8f) : Vec3(s, s, s);
			Vec3 p = hit.position + hit.normal * (s * 1.8f) + Vec3(0, 0.3, 0);
			p = Vec3(clamp(p.x, -tankX + s * 2, tankX - s * 2), p.y, clamp(p.z, -tankZ + s * 2, tankZ - s * 2));
			addBody(spawnKind, size, woodDensity, p, toolColor(thrown++), Quaternion.rotation(randomDirection, random(0, 1)));
		} else if (tool == Tool.jelly) {
			repeatAt = now + 0.4;
			if (particles.length > 4000) return;
			Hit hit = pick(camera.position, ray);
			if (hit.distance > 60) return;
			Vec3 p = hit.position + hit.normal * 0.55f + Vec3(0, 0.3, 0);
			p = Vec3(clamp(p.x, -tankX + 0.6f, tankX - 0.6f), p.y, clamp(p.z, -tankZ + 0.6f, tankZ - 0.6f));
			int kind = thrown % 3;
			if (kind == 0) addSoftBall(p, 0.45, physsim.soft.jelly, toolColor(thrown++));
			else if (kind == 1) addSoftBox(p, Vec3(0.38, 0.38, 0.38), 3, 3, 3, physsim.soft.jelly, toolColor(thrown++));
			else addSoftRing(p, 0.42, 0.15, 12, physsim.soft.jelly, toolColor(thrown++));
		} else if (tool == Tool.blast) {
			repeatAt = now + 0.5;
			Hit hit = pick(camera.position, ray);
			if (hit.distance < 60) blast(hit.position - Vec3(0, 0.2, 0));
		}
	}
	// water from the upper edge of the tank in the direction of the mouse
	private void hose(Vec3 ray) {
		Hit hit = pick(camera.position, ray);
		if (hit.distance > 60) return;
		Vec3 target = Vec3(clamp(hit.position.x, -tankX, tankX), hit.position.y, clamp(hit.position.z, -tankZ, tankZ));
		Vec3 from = Vec3(clamp(camera.position.x, -tankX + 0.5f, tankX - 0.5f), 4.6f, clamp(camera.position.z, -tankZ + 0.5f, tankZ - 0.5f));
		Vec3 way = target - from;
		enum float speed = 8, radius = 0.24f;
		// aims a bit higher because of gravity
		float time = way.length / speed;
		Vec3 direction = normalize(way - Vec3(0, 0.5f * gravity * time * time, 0));
		Vec3 side = anyPerpendicular(direction), up = cross(direction, side);
		enum float count = pi * radius * radius * speed * stepTime / (h * h * h) * particlesPerCell;
		foreach (i; 0 .. cast(int)count) {
			float r = radius * sqrt(random(0, 1)), a = random(0, 2 * pi);
			addOrMoveDrop(from + side * (r * cosf(a)) + up * (r * sinf(a)) + direction * random(0, speed * stepTime), direction * speed);
		}
	}
	private static bool inside(Vec3 p, float border) {
		return abs(p.x) < tankX - border && abs(p.z) < tankZ - border && p.y > border;
	}
	private static Vec3 toolColor(int i) { return color(i * 3); }

	void blast(Vec3 center) {
		enum float radius = 2.6f, speed = 11;
		foreach (ref b; bodies[]) {
			if (b.fixed) continue;
			Vec3 d = b.position - center;
			float l = d.length;
			if (l > radius) continue;
			// lighter things fly faster, but not without limit
			float v = speed * (1 - l / radius) * clamp(sqrt(30 / b.mass), 0.35f, 1.3f);
			b.velocity += d * (v / max(l, 0.1f));
			b.spin += randomDirection * v;
		}
		blastWater(center, radius, speed);
		foreach (ref p; particles[]) {
			Vec3 d = p.position - center;
			float l = d.length;
			if (l < radius && p.inverseMass > 0) p.velocity += d * (speed * 0.7f * (1 - l / radius) / max(l, 0.1f));
		}
	}
}
