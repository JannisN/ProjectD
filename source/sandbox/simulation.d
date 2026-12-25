module sandbox.simulation;

// One step of the whole world: terrain, water, bodies and structures act on each other here.

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.solver;
import sandbox.structures;
import sandbox.terrain;
import sandbox.water;
import sandbox.effects;
import sandbox.landslide;
import sandbox.trees;

enum float timeStep = 1.0f / 60;
__gshared bool erosion = true;

void createWorld() {
	foreach (int i, ref b; bodies[]) if (b.used) removeBody(i);
	contacts.clear();
	particles.clear();
	grab = Grab.init;
	isCovered = &insideStructure;
	generateTerrain();
	// what is too steep comes down before the game begins
	resetLandslides();
	loosen(Vec3(0, 0, 0), Vec3(worldX, worldY, worldZ));
	foreach (i; 0 .. 600) {
		slide();
		edits.clear();
		if (i > 12 && waitingColumns() == 0) break;
	}
	chunkDirty[] = true;
	particles.clear();
	resetLandslides();
	initWater();
	resetErosion();
	flood(1, 1, seaLevel);
	flood(lakeCenter.x, lakeCenter.z, lakeLevel, 17);
	Vec3 p = springPlace;
	p.y = heightAt(p.x, p.z) + 0.1f;
	springs.put(Spring(p, 0.6f));
}

void step() {
	slide();
	reactToEdits();
	float dt = timeStep;
	foreach (ref b; bodies[]) if (b.used && !b.fixed) applyWater(b, dt);
	stepBodies(dt);
	applyImpacts();
	foreach (i; 0 .. bodies.length) {
		Body* b = &bodies[i];
		if (!b.used) continue;
		if (b.fuse >= 0) {
			b.fuse -= dt;
			if (random(0, 1) < 0.5f) burst(b.position + Vec3(0, b.radius, 0), 1, 1.5f, Vec3(1, 0.7f, 0.2f), 0.04f, 0.4f);
			if (b.fuse < 0) {
				Vec3 at = b.position;
				removeBody(i);
				explode(at, 7);
				continue;
			}
		}
		// lost in the ocean
		if (!b.fixed && (b.position.y < -10 || b.position.x < -60 || b.position.z < -60 || b.position.x > worldX + 60 || b.position.z > worldZ + 60)) removeBody(i);
	}
	dropLeaves();
	stepWater(dt);
	if (erosion) erode(dt, 8);
	stepParticles(dt);
}

void reactToEdits() {
	if (edits.length == 0) return;
	// usually they are close to each other
	Vec3 low = edits[0].low, high = edits[0].high;
	bool together = true;
	foreach (ref e; edits[]) {
		if (!e.sliding) loosen(e.low, e.high);
		low = minimum(low, e.low);
		high = maximum(high, e.high);
	}
	together = (high.x - low.x) * (high.z - low.z) < 500;
	Vec3 border = Vec3(0.3f, 0.3f, 0.3f);
	if (together) {
		rebuildSpans(low, high);
		wakeRegion(low - border, high + border);
		groundChanged(low - border, high + border);
	} else {
		foreach (ref e; edits[]) {
			rebuildSpans(e.low, e.high);
			wakeRegion(e.low - border, e.high + border);
		}
		foreach (i; 0 .. edits.length) groundChanged(edits[i].low - border, edits[i].high + border);
	}
	edits.clear();
}

// Buoyancy, drag and the displaced water. The volume of every part is divided into some equal pieces.
private void applyWater(ref Body b, float dt) {
	if (b.high.y < 0) return;
	bool wet = false;
	Vec3 impulse, turn;
	float under = 0;
	// (a fast check, most things are dry)
	WaterState center = waterAt(b.position);
	if (!center.wet && b.radius < 1 && b.parts.length == 1) {
		b.wasWet = false;
		return;
	}
	int finest = (b.position - waterFocus).lengthSquared > farAway * farAway ? 2 : 5;
	foreach (ref p; b.parts[]) {
		if (p.material == Material.leaves) continue; // the water runs through
		int count(float half) { return clamp(cast(int)(half * 2 / 0.6f + 0.5f), half < 0.15f ? 1 : 2, finest); }
		int nx = count(p.half.x), ny = count(p.half.y), nz = count(p.half.z);
		float volume = p.volume / (nx * ny * nz);
		float height = max((p.high.y - p.low.y) / max(nx, max(ny, nz)), 0.05f);
		// only the shape matters for the drag: thin parts have more surface
		float drag = 1.5f / max(min(p.half.x, min(p.half.y, p.half.z)) * 2, 0.15f);
		Quaternion q = b.rotation * p.rotation;
		Vec3 c = b.toWorld(p.center);
		foreach (i; 0 .. nx) foreach (j; 0 .. ny) foreach (k; 0 .. nz) {
			Vec3 unit = Vec3((i + 0.5f) * 2 / nx - 1, (j + 0.5f) * 2 / ny - 1, (k + 0.5f) * 2 / nz - 1);
			if (p.shape == ShapeKind.ball || p.shape == ShapeKind.rock) unit = unit * 0.8f;
			if (p.shape == ShapeKind.wedge) unit.y = -1 + (unit.y + 1) * (unit.z + 1) / 2;
			Vec3 x = c + q.rotate(unit * p.half);
			WaterState w = waterAt(x);
			if (!w.wet) continue;
			float part = clamp((w.level - x.y) / height + 0.5f, 0, 1);
			if (part <= 0) continue;
			wet = true;
			float v = volume * part;
			under += v;
			Vec3 relative = w.velocity - b.velocityAt(x);
			float speed = relative.length;
			// can at most stop the relative motion
			float strength = min(waterDensity * v * drag * (0.6f + 0.5f * speed) * dt, 0.5f * b.mass / (nx * ny * nz * b.parts.length));
			Vec3 f = relative * strength;
			f.y += waterDensity * v * gravity * dt;
			impulse += f;
			turn += cross(x - b.position, f);
			displace(x, v);
		}
	}
	if (!wet) {
		b.wasWet = false;
		return;
	}
	if (!b.wasWet && b.velocity.y < -2.5f) {
		int n = min(cast(int)(b.radius * -b.velocity.y * 6), 60);
		Vec3 at = b.position;
		if (center.wet) at.y = center.level;
		burst(at, n, 1 - b.velocity.y * 0.35f, Vec3(0.85f, 0.92f, 0.96f), 0.07f, 1.2f, 1, Vec3(0, -b.velocity.y * 0.5f, 0), Look.water);
		addFoam(at, b.radius * 2, 0.7f);
	}
	b.wasWet = true;
	if (b.asleep) {
		// wakes up when the water rises or starts to flow
		if ((impulse * b.inverseMass).length > gravity * dt * 1.02f || center.velocity.length > 0.5f) b.wake();
		else return;
	}
	b.velocity += impulse * b.inverseMass;
	b.spin += b.inverseInertia.rotated(b.rotation) * turn;
	b.spin *= 1 - min(1.0f * dt * under * waterDensity / b.mass, 0.2f);
}

private void applyImpacts() {
	// (the list is not changed here, but the bodies are)
	foreach (ref m; impacts[]) {
		if (m.b < 0) {
			// the parts of a body share its energy
			float sum = 0, all = bodies[m.a].mass * m.speed;
			foreach (ref o; impacts[]) if (o.a == m.a && o.b < 0) sum += o.total;
			hitGround(m, sum > all ? all / sum : 1);
			hitPart(m.a, m.partA, m);
		} else {
			// numbers of parts are only valid until something breaks
			if (hitPart(m.a, m.partA, m) | hitPart(m.b, m.partB, m)) break;
		}
		if (m.speed > 4 && m.b >= 0) burst(m.point, min(cast(int)(m.speed), 12), 2, Vec3(0.7f, 0.65f, 0.6f), 0.04f, 0.6f);
	}
}

private bool hitPart(int index, int part, ref const Impact m) {
	Body* b = &bodies[index];
	if (!b.used || part >= b.parts.length) return false;
	float amount = m.impulse / toughness(b.parts[part]);
	if (amount < 1) return false;
	const(Part)* hit = &b.parts.data[part];
	return damage(index, (ref const Body o, ref const Part p) => &p is hit ? amount : 0);
}

// Heavy or fast things leave a hole in the ground: its volume grows with the energy.
private void hitGround(ref const Impact m, float share) {
	Ground g = groundAt(m.point - m.normal * 0.2f);
	// flat faces spread the force, the ground withstands some energy per area
	float energy = 0.5f * m.total * m.speed * share - pi / 4 * (m.high - m.low).lengthSquared * 10_000 * hardness[g];
	float volume = energy / (hardness[g] * hardness[g] * 60_000); // J per m^3, softer than real ground
	if (volume < 0.02f) return;
	float depth = min(cbrt(volume) * 0.45f, 1.2f), radius = depth * 2.2f;
	radius = max(radius, 0.45f);
	crater(m.point, m.normal, radius, depth);
	burst(m.point, min(cast(int)(volume * 40) + 6, 80), 2 + m.speed * 0.25f, groundColors[g], 0.1f, 1.5f, 1, m.normal * (1 + m.speed * 0.2f));
}
extern(C) private double cbrt(double);
private float cbrt(float x) { return cast(float)cbrt(cast(double)x); }

void explode(Vec3 at, float radius) {
	carve(at, radius * 0.4f, true);
	blastWater(at, radius);
	addWater(at, radius * 0.4f, -8);
	// first everything breaks, then the pieces fly
	int count = bodies.length;
	foreach (i; 0 .. count) {
		Body* b = &bodies[i];
		if (!b.used || (b.position - at).length > radius + b.radius) continue;
		damage(i, (ref const Body o, ref const Part p) {
			if (p.material == Material.explosive) return 0;
			float d = max((o.toWorld(p.center) - at).length - p.half.length * 0.5f, 0);
			return d > radius ? 0 : 90_000 * square(1 - d / radius) / materials[p.material].strength;
		});
	}
	foreach (int i, ref b; bodies[]) {
		if (!b.used || b.fixed) continue;
		Vec3 o = b.position - at;
		float d = max(o.length - b.radius * 0.5f, 0);
		if (d > radius) continue;
		if (b.fuse < 0 && b.parts.length == 1 && b.parts[0].material == Material.explosive) b.fuse = random(0.05f, 0.3f);
		b.wake();
		float push = 5000 * square(1 - d / radius) * square(min(b.radius, 1.5f)) * pi;
		b.velocity += normalize(o + Vec3(0, 0.4f, 0)) * min(push * b.inverseMass, 25);
		b.spin += randomDirection() * min(push * b.inverseMass, 8);
	}
	if (grab.index >= 0 && !bodies[grab.index].used) grab.index = -1;
	blasts.put(Blast(at, radius));
	burst(at, 120, 14, Vec3(1, 0.6f, 0.15f), 0.18f, 0.5f, 0.1f);
	burst(at, 80, 5, Vec3(0.22f, 0.21f, 0.2f), 1.6f, 3.5f, -0.12f, Vec3(0, 1, 0), Look.smoke);
	burst(at, 140, 11, groundColors[groundAt(at)], 0.14f, 2.5f, 1, Vec3(0, 5, 0));
}

// explosions since the player was moved
struct Blast {
	Vec3 position;
	float radius;
}
__gshared List!Blast blasts;
