module sandbox.tests;

// Tests of the simulation without graphics: ./build.sh tests && bin/tests

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.solver;
import sandbox.structures;
import sandbox.terrain;
import sandbox.display;
import sandbox.water;
import sandbox.effects;
import sandbox.simulation;
import sandbox.player;
import sandbox.save;
import sandbox.landslide;
import sandbox.trees;
import core.stdc.stdio : printf;
import core.stdc.time : clock, CLOCKS_PER_SEC;

__gshared int failed;

void check(bool ok, const(char)* what, float value = 0) {
	printf("%s %s (%.4f)\n", ok ? "  ok  ".ptr : "FAILED".ptr, what, value);
	if (!ok) failed++;
}
double now() { return cast(double)clock() / CLOCKS_PER_SEC; }

void run(float seconds) {
	foreach (i; 0 .. cast(int)(seconds * 60)) step();
}

// flat ground at 20 m without water
void flatWorld() {
	createWorld();
	foreach (z; 0 .. sizeZ) foreach (x; 0 .. sizeX) foreach (y; 0 .. sizeY) {
		field[nodeIndex(x, y, z)] = clamp(y * voxel - 20.1f, -maxDistance, maxDistance);
		ground[nodeIndex(x, y, z)] = Ground.soil;
	}
	edits.clear();
	initWater();
	resetErosion();
	resetLandslides();
}

int crate(Vec3 p, float half = 0.5f, Material m = Material.wood) { return addBody(ShapeKind.box, m, Vec3(half, half, half), p); }

void massTests() {
	int i = crate(Vec3(60, 30, 60));
	check(abs(bodies[i].mass - 550) < 1, "mass of a crate", bodies[i].mass);
	check(abs(1 / bodies[i].inverseInertia.xx - 550.0f / 6) < 0.5f, "inertia of a crate", 1 / bodies[i].inverseInertia.xx);
	int w = addBody(ShapeKind.wedge, Material.wood, Vec3(1, 0.5f, 1), Vec3(70, 30, 70));
	check(abs(bodies[w].middle.z - 1.0f / 3) < 0.01f && abs(bodies[w].middle.y + 0.5f / 3) < 0.01f, "center of a ramp", bodies[w].middle.z);
	int b = addBody(ShapeKind.ball, Material.wood, Vec3(0.5f, 0.5f, 0.5f), Vec3(80, 30, 70));
	check(abs(1 / bodies[b].inverseInertia.yy / (0.4f * bodies[b].mass * 0.25f) - 1) < 0.01f, "inertia of a ball", 1 / bodies[b].inverseInertia.yy);
}

void restTests() {
	flatWorld();
	massTests();
	flatWorld();
	int c = crate(Vec3(60, 22, 60));
	int b = addBody(ShapeKind.ball, Material.stone, Vec3(0.4f, 0.4f, 0.4f), Vec3(64, 20.7f, 60));
	int d = addBody(ShapeKind.cylinder, Material.metal, Vec3(0.4f, 0.6f, 0.4f), Vec3(68, 22, 60), Quaternion.rotation(Vec3(1, 0, 0), 0.5f));
	run(6);
	check(abs(bodies[c].position.y - 20.6f) < 0.05f, "crate lies on the ground", bodies[c].position.y);
	check(abs(bodies[b].position.y - 20.5f) < 0.1f, "ball lies on the ground", bodies[b].position.y);
	check(bodies[c].asleep && bodies[d].asleep, "they sleep", bodies[d].velocity.length);

	flatWorld();
	int[8] s;
	foreach (i; 0 .. 8) s[i] = crate(Vec3(60 + 0.02f * (i & 1), 20.61f + i * 1.0f, 60));
	run(8);
	check(abs(bodies[s[7]].position.y - 27.6f) < 0.1f && abs(bodies[s[7]].position.x - 60) < 0.2f, "tower of 8 crates stands", bodies[s[7]].position.y);
	check(bodies[s[7]].asleep, "and sleeps", bodies[s[7]].velocity.length);
	carve(Vec3(60, 19.5f, 60), 2.2f);
	run(4);
	check(bodies[s[0]].position.y < 19.2f, "falls into a hole that is dug below", bodies[s[0]].position.y);

	// pyramid
	flatWorld();
	int last;
	foreach (row; 0 .. 8) foreach (i; 0 .. 8 - row) last = crate(Vec3(50 + i * 1.05f + row * 0.52f, 20.61f + row, 60), 0.5f, Material.stone);
	run(6);
	check(bodies[last].position.y > 27.4f, "pyramid of stone stands", bodies[last].position.y);

	// slope
	flatWorld();
	int f = addBody(ShapeKind.box, Material.metal, Vec3(3, 0.1f, 2), Vec3(60, 21.5f, 60), Quaternion.rotation(Vec3(0, 0, 1), 0.3f));
	bodies[f].fixed = true;
	updateMass(bodies[f]);
	int r = crate(Vec3(60, 22.3f, 60), 0.3f);
	run(3);
	check(bodies[r].position.y > 21.4f, "friction holds a crate on a slope", bodies[r].position.y);
}

void craterTest() {
	flatWorld();
	int b = addBody(ShapeKind.ball, Material.stone, Vec3(1.2f, 1.2f, 1.2f), Vec3(60, 40, 60));
	run(5);
	float h = heightAt(60, 60);
	check(h < 19.6f && h > 17, "a boulder leaves a crater", h);
	check(bodies[b].position.y > h, "and lies in it", bodies[b].position.y);
	check(heightAt(66, 60) > 20 && heightAt(66, 60) < 20.2f, "the ground around is unchanged", heightAt(66, 60));
	int c = crate(Vec3(90, 23, 60));
	run(3);
	check(abs(heightAt(90, 60) - 20.1f) < 0.15f, "a crate from 3 m does (almost) not", heightAt(90, 60));
}

void waterTests() {
	flatWorld();
	ground[0 .. cast(size_t)sizeX * sizeY * sizeZ] = Ground.rock; // the walls of the basin stay
	erosion = false;
	// a basin
	foreach (i; 0 .. 9) foreach (k; 0 .. 9) carve(Vec3(50 + i * 1.5f, 18.5f, 50 + k * 1.5f), 2);
	reactToEdits();
	double before = totalWater();
	flood(56, 56, 19);
	double full = totalWater();
	run(5);
	check(abs(totalWater() / full - 1) < 0.002f, "a lake keeps its water", totalWater() / full);
	WaterState w = waterAt(Vec3(56, 18.8f, 56));
	check(w.wet && abs(w.level - 19) < 0.02f && w.velocity.length < 0.02f, "and is calm", w.level);

	int wood = crate(Vec3(54, 21, 54)), stone = crate(Vec3(58, 21, 58), 0.4f, Material.stone), foam = crate(Vec3(58, 21, 53), 0.4f, Material.foam);
	run(12);
	float level = waterAt(Vec3(56, 18.8f, 56)).level;
	check(level > 19.001f, "bodies raise the level", level);
	check(abs(level - bodies[wood].position.y) < 0.12f, "wood floats, half of it is under water", level - bodies[wood].position.y);
	check(bodies[stone].position.y < 18, "stone sinks", bodies[stone].position.y);
	check(bodies[foam].position.y > level + 0.1f, "foam floats high", bodies[foam].position.y - level);
	check(abs(totalWater() / full - 1) < 0.003f, "splashing keeps the volume", totalWater() / full);

	// canal to a second, deeper basin
	foreach (i; 0 .. 7) foreach (k; 0 .. 7) carve(Vec3(75 + i * 1.5f, 16.5f, 50 + k * 1.5f), 2);
	reactToEdits();
	run(1);
	check(!waterAt(Vec3(79, 15, 54)).wet, "the second basin is dry");
	// a tunnel below the surface
	foreach (i; 0 .. 24) carve(Vec3(60 + i * 0.75f, 17.2f, 55), 1.0f);
	check(distanceAt(Vec3(69, 19.5f, 55)) < 0, "the canal is a tunnel");
	run(80);
	float a = waterAt(Vec3(56, 17.8f, 56)).level, b = waterAt(Vec3(79, 17, 55)).level;
	check(b > 16 && a < 18.8f, "water flows through a tunnel", b);
	check(abs(a - b) < 0.2f || a < 17, "until the levels are equal", a - b);
	Mesh m;
	meshWater(m);
	int bad = 0;
	foreach (ref v; m.vertices[]) bad += v.normal.y < -0.01f || v.position.y > 20;
	check(m.indices.length > 100 && bad == 0, "the water in the tunnel has a surface", m.indices.length / 3);
	check(abs(totalWater() / full - 1) < 0.01f, "nothing is lost", totalWater() / full);
}

void damTest() {
	flatWorld();
	erosion = false;
	// a trench, 5 m wide, closed by dams at x = 60
	foreach (i; 0 .. 40) foreach (k; 0 .. 4) carve(Vec3(45 + i * 0.75f, 18.8f, 58 + k), 1.4f);
	reactToEdits();
	float bed = heightAt(60, 59.5f);
	Placement p;
	p.visible = p.valid = p.fixed = true;
	p.part.shape = ShapeKind.box;
	p.part.material = Material.stone;
	p.part.half = Vec3(2, 1.5f, 0.125f);
	p.part.anchored = true;
	p.rotation = Quaternion.rotation(Vec3(0, 1, 0), pi / 2 + 0.3f); // not along the grid
	foreach (i; 0 .. 3) {
		p.part.center = Vec3((i - 1) * 4.0f, 0, 0);
		p.position = Vec3(60, bed + 1.2f, 59.5f);
		p.index = i == 0 ? -1 : 0;
		p.index = place(p);
	}
	int dam = p.index;
	check(bodies[dam].fixed && bodies[dam].parts.length == 3, "the dam stands", bodies[dam].parts.length);
	foreach (i; 0 .. 600) { addWater(Vec3(50, bed + 0.3f, 59.5f), 2, 110 / 600.0f); step(); }
	run(10);
	WaterState l = waterAt(Vec3(52, bed + 0.3f, 59.5f)), r = waterAt(Vec3(68, bed + 0.2f, 59.5f));
	check(l.wet && l.level > bed + 0.7f, "and holds the water back", l.level - bed);
	check(!r.wet, "it is dry behind it", r.level - bed);
	explode(Vec3(60, bed + 1, 59.5f), 6);
	run(10);
	r = waterAt(Vec3(68, bed + 0.2f, 59.5f));
	check(r.wet && !bodies[dam].fixed, "until it is blown up", r.level - bed);
}

void structureTests() {
	flatWorld();
	// two pillars, a beam, a floor on top
	Placement add(int index, int piece, Vec3 center, int yaw = 0) {
		Placement p;
		p.visible = p.valid = p.fixed = true;
		p.index = index;
		p.part.shape = pieces[piece].shape;
		p.part.half = pieces[piece].half;
		p.part.rotation = pieceRotation(yaw, 0);
		p.part.center = center;
		p.position = Vec3(60, 20.05f, 60);
		Body probe;
		probe.position = p.position;
		p.part.anchored = stuckInGround(probe, p.part);
		p.index = place(p);
		return p;
	}
	int s = add(-1, 4, Vec3(0, 1.5f, 0)).index;
	add(s, 4, Vec3(2.5f, 1.5f, 0));
	add(s, 5, Vec3(1.25f, 3.125f, 0));
	add(s, 3, Vec3(1.25f, 3.375f, 0));
	check(bodies[s].fixed && bodies[s].parts.length == 4, "a structure stands", bodies[s].parts.length);
	int c = crate(Vec3(61.25f, 24.5f, 60), 0.3f);
	run(3);
	check(bodies[c].position.y > 23.6f, "it carries a crate", bodies[c].position.y);
	removePart(s, 0);
	check(bodies[s].fixed && bodies[s].parts.length == 3, "one pillar is enough", bodies[s].parts.length);
	carve(Vec3(62.5f, 20, 60), 1.5f);
	run(4);
	check(!bodies[s].fixed && bodies[c].position.y < 23, "without ground it falls", bodies[c].position.y);

	// sticking out too far
	flatWorld();
	s = add(-1, 4, Vec3(0, 1.5f, 0)).index;
	foreach (i; 0 .. 5) add(s, 5, Vec3(1.75f + i * 3, 2.75f, 0));
	int parts = 0;
	foreach (ref b; bodies[]) if (b.used && b.fixed) parts += b.parts.length;
	check(parts >= 2 && parts <= 4, "long arms break off", parts);

	// cannon ball against wood
	flatWorld();
	s = add(-1, 2, Vec3(0, 1, 0)).index;
	add(s, 2, Vec3(0, 3, 0));
	int ball = addBody(ShapeKind.ball, Material.metal, Vec3(0.25f, 0.25f, 0.25f), Vec3(60, 21, 50));
	bodies[ball].velocity = Vec3(0, 2, 45);
	run(2);
	check(!bodies[s].fixed || bodies[s].parts.length < 2, "a cannon ball breaks a wall", bodies[s].parts.length);
	int soft = add(-1, 2, Vec3(8, 1, 0)).index;
	int box = crate(Vec3(68, 21, 57), 0.3f);
	bodies[box].velocity = Vec3(0, 2, 8);
	run(2);
	check(bodies[soft].fixed && bodies[soft].parts.length == 1, "a thrown crate does not", bodies[soft].parts.length);
	check(bodies[box].position.z < 60, "and bounces off", bodies[box].position.z);

	// a raft: loose, parts hold together
	int raft = -1;
	foreach (i; 0 .. 3) {
		Placement p;
		p.visible = p.valid = true;
		p.index = raft;
		p.part.shape = ShapeKind.box;
		p.part.half = pieces[3].half;
		p.part.center = Vec3(i * 2.0f, 0, 0);
		p.position = Vec3(75, 24, 60);
		raft = place(p);
	}
	run(3);
	check(bodies[raft].parts.length == 3 && abs(bodies[raft].position.y - 20.225f) < 0.05f, "loose parts fall as one body", bodies[raft].position.y);
}

void placementTest() {
	flatWorld();
	Vec3 eye = Vec3(60, 22, 60);
	Placement p = findPlacement(eye, normalize(Vec3(0, -0.5f, -1)), 8, 0, Material.stone, 0, 0, 0.1f, true, false);
	check(p.visible && p.valid && p.supported && p.part.anchored, "a block can be placed on the ground");
	int s = place(p);
	p = findPlacement(eye, normalize(bodies[s].position + Vec3(0, 0.45f, 0) - eye), 8, 0, Material.stone, 0, 0, 0.1f, true, false);
	check(p.valid && p.index == s && p.supported, "another one on it");
	place(p);
	check(bodies[s].parts.length == 2 && abs(bodies[s].parts[1].center.x - bodies[s].parts[0].center.x) < 0.51f, "both are one body", bodies[s].parts.length);
	p = findPlacement(eye, normalize(Vec3(0, 1, 0.1f)), 8, 0, Material.stone, 0, 0, 0, true, false);
	check(!p.visible, "nothing in the sky");
}

// the picture of the ground follows the simulation smoothly
void displayTest() {
	createWorld();
	showAll();
	meshDirty[] = 0;
	Mesh m;
	Vec3 at = spawnPlace;
	at.y = heightAt(at.x, at.z);
	enum size_t nodes = cast(size_t)sizeX * sizeY * sizeZ;
	float* before = cast(float*)malloc(nodes * float.sizeof);
	carve(at, 2.5f);
	float jump = 0;
	double follow = 0, mesh = 0, slowest = 0;
	int frames = 0, meshed = 0;
	bool busy = true;
	while (busy && frames < 200) {
		memcpy(before, shown, nodes * float.sizeof);
		double t = now();
		followTerrain(1 / 60.0f);
		double u = now();
		busy = false;
		foreach (c; 0 .. chunkCount) if (meshDirty[c]) {
			meshChunk(c, m, meshDirty[c] == 2);
			meshDirty[c] = 0;
			meshed++;
			busy = true;
		}
		double v = now();
		follow += u - t;
		mesh += v - u;
		slowest = max(slowest, v - t);
		foreach (i; 0 .. nodes) jump = max(jump, abs(shown[i] - before[i]));
		frames++;
	}
	printf("       %d frames, %.1f chunks each, follow %.2f ms, mesh %.2f ms, slowest %.2f ms\n", frames, cast(float)meshed / frames, follow * 1000 / frames, mesh * 1000 / frames, slowest * 1000);
	check(frames > 10 && frames < 60, "a hole grows within a second", frames);
	check(jump < 0.9f, "nothing jumps", jump);
	size_t different = 0;
	foreach (i; 0 .. nodes) different += shown[i] != field[i];
	check(different == 0, "in the end the ground is shown as it is", different);
	free(before);
}

void meshTest() {
	createWorld();
	Mesh m;
	showAll();
	double t = now();
	int triangles = 0, bad = 0;
	foreach (c; 0 .. chunkCount) {
		meshChunk(c, m);
		triangles += m.indices.length / 3;
		for (int i = 0; i < m.indices.length; i += 3) {
			Vec3 a = m.vertices[m.indices[i]].position, b = m.vertices[m.indices[i + 1]].position, d = m.vertices[m.indices[i + 2]].position;
			Vec3 n = cross(b - a, d - a);
			if (n.length > 0.02f && dot(normalize(n), m.vertices[m.indices[i]].normal) < -0.1f) bad++;
		}
	}
	printf("       %d triangles, %.2f ms per chunk\n", triangles, (now() - t) * 1000 / chunkCount);
	check(bad < triangles / 1000, "triangles face outwards", bad);
	__gshared List!WaterPatch patches;
	run(0.1f);
	Vec3 eye = Vec3(52, 18, 66);
	t = now();
	waterPatches(patches, eye, (Vec3 center, float radius) => true);
	printf("       water: %d patches, %.2f ms\n", patches.length, (now() - t) * 1000);
	// the ocean around the world has no gaps, small cells are only near
	float area = 0;
	bad = 0;
	foreach (ref p; patches[]) {
		float size = p.cell * patchCells;
		if (p.outside > 0) area += size * size / (128 * 128);
		float dx = max(max(p.x - eye.x, eye.x - p.x - size), 0), dz = max(max(p.z - eye.z, eye.z - p.z - size), 0);
		if (sqrt(dx * dx + dz * dz) > 80 * p.cell + 1.5f * size && p.cell < 0.4f) bad++;
		// surface.vert moves the points of larger cells from 80 % of this distance on
		if (sqrt(dx * dx + dz * dz) < 40 * p.cell && p.cell > 0.13f) bad++;
	}
	check(abs(area - 224) < 0.01f, "patches cover the ocean", area);
	check(bad == 0, "the cells grow with the distance", bad);
	bad = 0;
	foreach (z; 1 .. sizeZ - 1) foreach (x; 1 .. sizeX - 1) {
		int c = z * sizeX + x;
		if (moisture[c].level > -50) {
			if (moisture[c].surface != moisture[c].level) bad++;
			foreach (o; [c - 1, c + 1, c - sizeX, c + sizeX]) if (moisture[o].surface < -50) bad++;
		} else if (moisture[c].surface > moisture[c].bottom) bad++;
	}
	check(bad == 0, "the surface goes on behind the shore, below the ground", bad);
}

void islandTest() {
	createWorld();
	erosion = true;
	double before = totalWater();
	run(30);
	WaterState lake = waterAt(Vec3(lakeCenter.x, lakeLevel - 0.3f, lakeCenter.z));
	check(lake.wet && abs(lake.level - lakeLevel) < 0.8f, "the lake is still there", lake.level);
	WaterState sea = waterAt(Vec3(3, 11, 3));
	check(abs(sea.level - seaLevel) < 0.3f, "and the sea", sea.level);
	Vec3 pool = Vec3(29, 12.5f, 52);
	WaterState w = waterAt(pool);
	check(w.wet && w.level < 13.5f, "the lake runs over into the pool", w.level);
	float foam = 0;
	eachSpan((ref Span s, int i) {
		int x = i % columnCount % sizeX, z = i % columnCount / sizeX;
		if (abs(x * voxel - pool.x) < 3 && abs(z * voxel - pool.z) < 3) foam = max(foam, s.foam);
	});
	check(foam > 0.3f, "with foam below the waterfall", foam);
	float low = 1e9f, high = 0;
	foreach (i; 0 .. 300) { step(); float l = waterAt(Vec3(8, 11, 20)).level; low = min(low, l); high = max(high, l); }
	check(high - low > 0.15f && high - low < 0.8f, "the sea swells", high - low);
	int dry = cast(int)(100 / voxel) * sizeX + cast(int)(80 / voxel);
	addWater(Vec3(80, heightAt(80, 100) + 0.1f, 100), 1, 0.3f);
	run(1);
	bool soaked = moisture[dry].wet > heightAt(80, 100);
	run(25);
	check(soaked && moisture[dry].wet < heightAt(80, 100), "the ground gets wet and dries", moisture[dry].wet - heightAt(80, 100));
	float fastest = 0, deepest = 0;
	eachSpan((ref Span s, int i) {
		fastest = max(fastest, sqrt(s.speedX * s.speedX + s.speedZ * s.speedZ));
		deepest = max(deepest, s.depth);
	});
	check(fastest < 12 && deepest < 25, "no water explodes", fastest);
	foreach (i; 0 .. 300) {
		Vec3 p = Vec3(random(30, 95), 0, random(30, 95));
		p.y = heightAt(p.x, p.z) + random(2, 12);
		int b = addBody(i % 5 == 0 ? ShapeKind.ball : i % 5 == 1 ? ShapeKind.cylinder : ShapeKind.box, cast(Material)(i % 3), Vec3(0.4f, 0.4f, 0.4f), p);
	}
	double t = now(), worst = 0;
	foreach (i; 0 .. 600) {
		double s = now();
		step();
		worst = worst > now() - s ? worst : now() - s;
	}
	int awake = 0, below = 0, awakeWet = 0;
	foreach (ref b; bodies[]) {
		if (!b.used) continue;
		if (b.moving) { awake++; awakeWet += b.wasWet; }
		if (distanceAt(b.position) < -0.5f) below++;
	}
	printf("       300 bodies: %.2f ms per step, at most %.2f, %d awake after 10 s (%d in water)\n", (now() - t) * 1000 / 600, worst * 1000, awake, awakeWet);
	check(below == 0, "nothing sinks into the ground", below);
	t = now();
	foreach (i; 0 .. 200) stepWater(timeStep);
	printf("       water: %.2f ms per step\n", (now() - t) * 1000 / 200);
	t = now();
	foreach (i; 0 .. 60) { carve(Vec3(60 + i * 0.1f, 18, 60), 2); reactToEdits(); stepWater(timeStep); }
	printf("       digging: %.2f ms per step\n", (now() - t) * 1000 / 60);
}

// One group: SANDBOX_TEST=water bin/tests. Every group makes its own world, so they can run at the same time
void playerTest() {
	flatWorld();
	Player p;
	p.position = p.lastPosition = Vec3(60, 21, 60);
	Controls c;
	void walk(float seconds) {
		foreach (i; 0 .. cast(int)(seconds * 60)) { step(); p.step(c, timeStep); }
	}
	walk(1);
	check(p.onGround && abs(p.position.y - 20.1f) < 0.03f, "the player stands on the ground", p.position.y);
	c.forward = 1; // -z
	walk(2);
	check(abs(p.position.z - 51.3f) < 0.6f && abs(p.position.y - 20.1f) < 0.05f, "walks 9 m in two seconds", 60 - p.position.z);
	// a step of half a meter, then a wall
	int s = addBody(ShapeKind.box, Material.stone, Vec3(2, 0.25f, 2), Vec3(60, 20.35f, 46));
	int w = addBody(ShapeKind.box, Material.stone, Vec3(2, 2, 0.125f), Vec3(60, 22.6f, 45));
	int[2] made = [s, w];
	foreach (i; made) { bodies[i].fixed = true; updateMass(bodies[i]); }
	walk(3);
	check(abs(p.position.y - 20.6f) < 0.05f, "climbs a step", p.position.y);
	check(p.position.z > 45.4f && p.position.z < 45.6f, "is stopped by a wall", p.position.z);
	c = Controls.init;
	walk(0.3f);
	c.jump = true;
	float highest = 0;
	foreach (i; 0 .. 40) { walk(1 / 59.0f); highest = max(highest, p.position.y); c.jump = false; }
	check(highest > 21.6f && highest < 22.4f, "jumps", highest - 20.6f);
	// pushes a crate
	p.position = p.lastPosition = Vec3(80, 20.15f, 60);
	int b = crate(Vec3(80, 20.52f, 58), 0.4f);
	c.forward = 1;
	walk(4);
	check(bodies[b].position.z < 57, "pushes a crate", bodies[b].position.z);
	check(p.position.z > bodies[b].position.z + 0.6f || abs(p.position.x - bodies[b].position.x) > 0.6f, "without walking through it", p.position.z);
	// swims
	createWorld();
	p = Player.init;
	p.position = p.lastPosition = Vec3(lakeCenter.x, lakeLevel - 1, lakeCenter.z);
	c = Controls.init;
	walk(6);
	check(p.swimming && abs(p.eye(1).y - lakeLevel) < 0.6f, "floats with the head at the surface", p.eye(1).y - lakeLevel);
	// walks up the mountain without getting stuck in the ground
	p.position = p.lastPosition = Vec3(58, 25, 60);
	p.yaw = -pi / 2 + 0.4f;
	c.forward = 1;
	c.fast = true;
	walk(12);
	check(distanceAt(p.position + Vec3(0, 0.4f, 0)) > 0 && p.position.x > 66, "walks across the island", p.position.x);
}

void saveTest() {
	createWorld();
	int b = crate(Vec3(60, 30, 80));
	run(2);
	Player p, q;
	p.position = Vec3(1, 2, 3);
	double water = totalWater();
	float ground = distanceAt(Vec3(70, 16, 80)), lake = distanceAt(Vec3(60, 17, 60));
	Vec3 at = bodies[b].position;
	enum const(char)* file = "bin/test.save";
	check(saveWorld(file, p), "saves the world");
	carve(Vec3(70, 17, 80), 4);
	run(1);
	check(loadWorld(file, q), "loads it");
	check((q.position - p.position).length == 0 && (bodies[0].position - at).length < 1e-3f, "everything is where it was", bodies[0].position.y);
	check(abs(totalWater() - water) < 0.01, "the water too", totalWater() - water);
	check(ground < 0 && abs(distanceAt(Vec3(70, 16, 80)) - ground) < 0.02f, "and the ground", distanceAt(Vec3(70, 16, 80)) - ground);
	check(abs(distanceAt(Vec3(60, 17, 60)) - lake) < 0.02f, "and the lake bed", distanceAt(Vec3(60, 17, 60)) - lake);
	run(1);
	check(abs(totalWater() / water - 1) < 0.001f, "and it goes on", totalWater() / water);
	import core.stdc.stdio : remove;
	remove(file);
}

// a brook runs for two minutes
void erosionTest() {
	createWorld();
	float* before = cast(float*)malloc(columnCount * float.sizeof);
	foreach (c; 0 .. columnCount) before[c] = spans[c].bottom;
	foreach (i; 0 .. 6) {
		run(20);
		float lowest = 0, highest = 0, rough = 0;
		int many = 0;
		foreach (c; sizeX + 1 .. columnCount - sizeX) {
			float d = spans[c].bottom - before[c];
			lowest = min(lowest, d);
			highest = max(highest, d);
			many += abs(d) > 0.05f;
			if (abs(d) > 0.05f) rough = max(rough, abs((spans[c].bottom - (spans[c - 1].bottom + spans[c + 1].bottom + spans[c - sizeX].bottom + spans[c + sizeX].bottom) / 4)));
		}
		printf("       %3d s: %d columns changed, from %.2f to %.2f m, roughness %.2f, lake %.2f\n", (i + 1) * 20, many, lowest, highest, rough, waterAt(Vec3(lakeCenter.x, 16, lakeCenter.z)).level);
	}
	check(rough_(before) < 1.5f, "erosion makes no spikes", rough_(before));
}
float rough_(const(float)* before) {
	float r = 0;
	foreach (z; 1 .. sizeZ - 1) foreach (x; 1 .. sizeX - 1) {
		int c = z * sizeX + x;
		if (abs(spans[c].bottom - before[c]) < 0.05f) continue;
		r = max(r, spans[c].bottom - max(max(spans[c - 1].bottom, spans[c + 1].bottom), max(spans[c - sizeX].bottom, spans[c + sizeX].bottom)));
	}
	return r;
}

double groundVolume() {
	double sum = 0;
	foreach (z; 0 .. sizeZ) foreach (x; 0 .. sizeX) foreach (y; 1 .. sizeY) {
		float a = field[nodeIndex(x, y - 1, z)], b = field[nodeIndex(x, y, z)];
		sum += a < 0 && b < 0 ? 1 : a >= 0 && b >= 0 ? 0 : a < 0 ? a / (a - b) : b / (b - a);
	}
	return sum * voxel * voxel * voxel;
}

void landslideTest() {
	flatWorld();
	erosion = false;
	// a heap of sand
	double flat = groundVolume();
	foreach (i; 0 .. 12) { deposit(Vec3(60, 21 + i * 0.5f, 60), 1.5f, Ground.sand); reactToEdits(); }
	double full = groundVolume();
	run(8);
	float top = heightAt(60, 60), steep = 0;
	foreach (i; 1 .. 16) steep = max(steep, abs(heightAt(60 + i * 0.5f, 60) - heightAt(59.5f + i * 0.5f, 60)) / 0.5f);
	check(top > 21 && top < 24.5f, "a tower of sand becomes a heap", top);
	check(steep < 0.85f, "with the slope of sand", steep);
	check(abs((groundVolume() - flat) / (full - flat) - 1) < 0.1f, "of the same volume", (groundVolume() - flat) / (full - flat));
	double calm = groundVolume();
	run(3);
	check(abs(groundVolume() - calm) < 0.05f, "that lies still", groundVolume() - calm);
	// sand that is poured while the ground also changes at the other end of the world
	foreach (i; 0 .. 480) {
		if (i < 240 && i % 8 == 0) deposit(Vec3(90, heightAt(90, 30) + 1, 30), 0.9f, Ground.sand);
		if (i % 5 == 0) carve(Vec3(10, 20.5f, 110), 0.6f);
		step();
	}
	run(6);
	check(waitingColumns() == 0, "it comes to rest", waitingColumns());
	int floating = 0;
	foreach (z; 40 .. 80) foreach (x; 160 .. 200) foreach (y; 1 .. sizeY) floating += field[nodeIndex(x, y, z)] < 0 && field[nodeIndex(x, y - 1, z)] > 0.2f;
	check(floating == 0, "nothing stays in the air", floating);
	check(heightAt(90, 30) > 21 && heightAt(90, 30) < 25, "poured sand makes a heap", heightAt(90, 30));
	// a pit with steep walls in soil, and in rock
	foreach (y; 0 .. sizeY) foreach (z; 150 .. 200) foreach (x; 150 .. 200) ground[nodeIndex(x, y, z)] = Ground.rock;
	foreach (i; 0 .. 6) { carve(Vec3(30, 20 - i, 30), 2); carve(Vec3(87, 20 - i, 87), 2); }
	float before = heightAt(87, 87), soil = heightAt(30, 30);
	run(6);
	check(heightAt(30, 30) > soil + 0.4f, "high walls of soil slide", heightAt(30, 30) - soil);
	check(abs(heightAt(87, 87) - before) < 0.01f, "rock stays", heightAt(87, 87) - before);
	// a narrow tunnel holds, a wide hall does not
	flatWorld();
	foreach (i; 0 .. 30) carve(Vec3(40 + i * 0.6f, 16, 40), 1.4f);
	foreach (i; 0 .. 9) foreach (k; 0 .. 9) carve(Vec3(70 + i * 1.5f, 15, 70 + k * 1.5f), 2);
	double hollow = groundVolume();
	run(12);
	check(distanceAt(Vec3(48, 16, 40)) > 1 && heightAt(48, 40) > 20, "a narrow tunnel holds", distanceAt(Vec3(48, 16, 40)));
	check(heightAt(76, 76) < 19.5f, "the roof of a wide hall comes down", heightAt(76, 76));
	check(abs(groundVolume() / hollow - 1) < 0.002f, "and fills it", groundVolume() - hollow);
	// the island is at rest
	createWorld();
	loosen(Vec3(0, 0, 0), Vec3(worldX, worldY, worldZ));
	double all = groundVolume();
	float* old = cast(float*)malloc(sizeX * sizeZ * float.sizeof);
	foreach (z; 0 .. sizeZ) foreach (x; 0 .. sizeX) old[z * sizeX + x] = heightAt(x * voxel, z * voxel);
	run(10);
	int moved = 0;
	foreach (z; 0 .. sizeZ) foreach (x; 0 .. sizeX) moved += abs(old[z * sizeX + x] - heightAt(x * voxel, z * voxel)) > 0.2f;
	check(moved < 700, "the island hardly moves", moved);
	check(abs(groundVolume() - all) < 30, "and loses nothing", groundVolume() - all);
}

void treeTest() {
	flatWorld();
	int tree = plantTree(Vec3(50, 20.1f, 50), 1), other = plantTree(Vec3(70, 20.1f, 70), 1);
	int parts = bodies[tree].parts.length;
	run(3);
	check(bodies[tree].used && bodies[tree].fixed && bodies[tree].parts.length == parts, "a tree stands", bodies[tree].parts.length);
	float top = bodies[tree].high.y;
	carve(Vec3(50.4f, 19.7f, 50.2f), 1.6f);
	run(8);
	float high = 0;
	bool fell = !bodies[tree].fixed;
	foreach (ref b; bodies[]) if (b.used && b.position.x < 60) high = max(high, b.high.y);
	check(fell && high < top - 2, "and falls without ground", high - top);
	check(bodies[other].fixed, "the other one still stands");
	explode(Vec3(70.8f, 21, 70), 7);
	run(0.1f);
	int leaves = 0, logs = 0;
	foreach (int i, ref b; bodies[]) {
		if (!b.used || b.fixed) continue;
		bool wood = false;
		foreach (ref p; b.parts[]) wood |= p.material == Material.bark;
		if (!wood) leaves++;
		else if (b.position.x > 60) logs++;
	}
	check(leaves == 0, "leaves without a branch scatter", leaves);
	check(logs > 0, "an explosion breaks a tree", logs);
	// the island
	createWorld();
	run(1);
	double t = now();
	plantTrees();
	printf("       planted in %.0f ms\n", (now() - t) * 1000);
	int count = 0, stand = 0, wet = 0;
	foreach (ref b; bodies[]) count += b.used;
	t = now();
	run(4);
	printf("       %.2f ms per step\n", (now() - t) * 1000 / 240);
	foreach (ref b; bodies[]) if (b.used) {
		stand += b.fixed;
		Vec3 foot = b.toWorld(Vec3(0, 0, 0));
		wet += waterAt(foot + Vec3(0, 0.1f, 0)).wet;
	}
	check(count > 80 && stand == count, "trees stand all over the island", stand);
	check(wet == 0, "on dry ground", wet);
}

// calm water sleeps
void sleepTest() {
	flatWorld();
	erosion = false;
	foreach (i; 0 .. 9) foreach (j; 0 .. 5) carve(Vec3(40 + i * 1.5f, 18.5f, 46 + j * 1.5f), 2);
	run(4);
	// a wave runs through the basin
	addWater(Vec3(42, 18, 49), 2, 40);
	run(3);
	double volume = totalWater();
	check(volume > 39.5f, "nothing is lost", volume);
	run(75);
	check(awakeWaterTiles() == 0, "calm water sleeps", awakeWaterTiles());
	check(abs(totalWater() - volume) < 0.5f, "and stays", totalWater() - volume);
	float level = waterAt(Vec3(50, 18, 49)).level;
	double asleep = totalWater();
	run(5);
	check(abs(totalWater() - asleep) < 0.02f, "without any change", totalWater() - asleep);
	addWater(Vec3(42, 18, 49), 1, 10);
	run(30);
	float a = waterAt(Vec3(42, 18, 49)).level, b = waterAt(Vec3(51, 18, 49)).level;
	check(b > level + 0.05f && abs(a - b) < 0.03f, "new water wakes it up", b - level);
	erosion = true;
}

// no waves out of nothing, wherever the player is
void calmTest() {
	createWorld();
	float lake = 0, sea = 0;
	foreach (i; 0 .. 2400) {
		if (i % 600 == 0) waterFocus = Vec3(i / 600 * 35.0f + 15, 20, 110 - i / 600 * 30.0f);
		step();
		if (i % 10 == 0) foreach (z; 0 .. sizeZ / 2) foreach (x; 0 .. sizeX / 2) {
			Span* s = &spans[z * 2 * sizeX + x * 2];
			if (s.depth < 2) continue;
			float level = s.bottom + s.depth;
			if (level > 14) lake = max(lake, abs(level - lakeLevel));
			else sea = max(sea, abs(level - seaLevel));
		}
	}
	check(lake < 0.08f, "the lake is calm", lake);
	check(sea < 0.08f, "the sea too, except for its swell", sea);
	waterFocus = Vec3(worldX / 2, 0, worldZ / 2);
}

void timing() {
	createWorld();
	run(5);
	Mesh m;
	double t = now();
	__gshared List!WaterPatch patches;
	foreach (i; 0 .. 100) {
		meshWater(m);
		waterPatches(patches, Vec3(60, 20, 60), (Vec3 center, float radius) => true);
	}
	printf("surface of the water %.2f ms\n", (now() - t) * 10);
	t = now();
	foreach (i; 0 .. 200) stepWater(timeStep);
	printf("stepWater %.2f ms, %d tiles awake\n", (now() - t) * 5, awakeWaterTiles());
	t = now();
	foreach (i; 0 .. 200) step();
	printf("step %.2f ms\n", (now() - t) * 5);
}

extern(C) int _Dmain(string[] args) {
	initShapes();
	import core.stdc.stdio : setvbuf, stdout, _IONBF;
	setvbuf(stdout, null, _IONBF, 0);
	import core.stdc.stdlib : getenv;
	import core.stdc.string : strcmp;
	const(char)* only = getenv("SANDBOX_TEST"); // (the runtime does not pass the arguments of the command line)
	bool wanted(string name) { return only is null || strcmp(only, name.ptr) == 0; }
	if (wanted("rest")) restTests();
	if (wanted("crater")) craterTest();
	if (wanted("water")) waterTests();
	if (wanted("dam")) damTest();
	if (wanted("structures")) structureTests();
	if (wanted("placement")) placementTest();
	if (wanted("mesh")) meshTest();
	if (wanted("display")) displayTest();
	if (wanted("player")) playerTest();
	if (wanted("save")) saveTest();
	if (wanted("island")) islandTest();
	if (wanted("erosion")) erosionTest();
	if (wanted("landslide")) landslideTest();
	if (wanted("trees")) treeTest();
	if (wanted("sleep")) sleepTest();
	if (wanted("calm")) calmTest();
	if (only !is null && wanted("timing")) timing();
	printf(failed ? "%d checks failed\n" : "all checks passed\n", failed);
	return failed != 0;
}
