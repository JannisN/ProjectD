module physsim.main;

// Physics sandbox (WebAssembly + WebGL2): rigid bodies, soft bodies and water that act on each other.
//
//   main.d       entry points for index.html, keyboard
//   game.d       camera, tools, clock
//   scenes.d     what can be loaded
//   world.d      bodies, vertices, contacts, joints
//   shapes.d     shapes with mass properties
//   collision.d  collision detection of rigid bodies
//   solver.d     AVBD, moves rigid and soft bodies
//   soft.d       soft bodies: construction, elasticity, collisions
//   water.d      water: particles, grid, pressure, coupling with the bodies
//   render.d     drawing, shaders/
//   platform.d   what index.html offers
//   documentation/physics.md   the methods and their formulas

import webassembly;
import object;

import wasm.gl;
import physsim.math;
import physsim.shapes : ShapeKind;
import physsim.world;
import physsim.solver;
import physsim.soft;
import physsim.water;
import physsim.scenes;
import physsim.game;
import physsim.render;
import physsim.platform;

enum Key { w, a, s, d, q, e, count }
immutable string[Key.count] keyCodes = ["KeyW", "KeyA", "KeyS", "KeyD", "KeyQ", "KeyE"];

Game game;
Renderer renderer;
double lastFrame = 0;
double lastStats = 0;
float drawMs = 0;

private float direction(Key negative, Key positive) {
	return (keyDown(positive) ? 1 : 0) - (keyDown(negative) ? 1 : 0);
}

// Called by the browser once per display refresh (requestAnimationFrame).
export extern(C) void frame() {
	double now = preciseTime();
	float dt = clamp(cast(float)(now - lastFrame), 0, 0.1); // tab was in the background
	lastFrame = now;

	Camera* c = &game.camera;
	float step = c.distance * 0.7f * dt;
	Vec3 forward = Vec3(-sinf(c.yaw), 0, -cosf(c.yaw));
	game.move(c.right * (direction(Key.a, Key.d) * step) + forward * (direction(Key.s, Key.w) * step) + Vec3(0, direction(Key.q, Key.e) * step, 0));
	c.aspect = cast(float)glGetWidth() / max(glGetHeight(), 1);
	c.update();

	float part = game.update(dt);
	double before = preciseTime();
	renderer.draw(game, part, dt);
	drawMs = mix(drawMs, cast(float)(preciseTime() - before) * 1000, 0.05f);
	if (now - lastStats > 0.25) {
		lastStats = now;
		uiStats(bodies.length, contacts.length, tetrahedra.length, drops.length, game.solverMs, game.waterMs, drawMs, game.speed);
	}
}

// x and y from -1 to 1, y up
export extern(C) void pointerMove(float x, float y) {
	float dx = x - game.mouseX, dy = y - game.mouseY;
	game.mouseX = x;
	game.mouseY = y;
	game.drag(dx, dy);
}
export extern(C) void pointerDown(int button) { game.press(button); }
export extern(C) void pointerUp(int button) { game.release(button); }
export extern(C) void wheel(float amount) { game.zoom(amount); }
export extern(C) void loadScene(int index) {
	if (index >= 0 && index < scenes.length) game.load(index);
}
export extern(C) void setTool(int tool, int kind) {
	game.tool = cast(Tool)clamp(tool, 0, Tool.count - 1);
	game.spawnKind = cast(ShapeKind)clamp(kind, 0, ShapeKind.icosahedron);
}
export extern(C) void setPaused(int value) { game.paused = value != 0; }
export extern(C) void singleStep() { game.singleSteps++; }

export extern(C) void setShowParticles(int value) { game.showParticles = value != 0; }

enum Parameter { gravity, speed, iterations }
export extern(C) void setParameter(int parameter, float value) {
	switch (parameter) {
		case Parameter.gravity: gravity = -value; break;
		case Parameter.speed: game.speed = value; break;
		case Parameter.iterations: iterations = cast(int)value; break;
		default:
	}
}

// ---- for tests/ ----
export extern(C) void testSteps(int count) { foreach (i; 0 .. count) game.advance(); }
export extern(C) int testCount(int what) { return what == 0 ? bodies.length : what == 1 ? contacts.length : what == 2 ? particles.length : what == 3 ? drops.length : what == 4 ? lastIterations : softs.length; }
export extern(C) float* testBody(int i) {
	__gshared float[16] v;
	Body* b = &bodies[i];
	float[16] values = [b.position.x, b.position.y, b.position.z, b.velocity.x, b.velocity.y, b.velocity.z,
		b.spin.x, b.spin.y, b.spin.z, b.mass, b.rotation.x, b.rotation.y, b.rotation.z, b.rotation.w, b.shape.kind, b.shape.size.x];
	v = values;
	return v.ptr;
}
// deepest penetration of two rigid bodies, updates the collision detection
export extern(C) float testPenetration() {
	import physsim.collision;
	detectCollisions(0);
	float deepest = 0;
	foreach (ref m; manifolds[]) foreach (ref p; m.points[0 .. m.count]) deepest = min(deepest, dot(p.onA - p.onB, m.normal));
	return -deepest;
}
export extern(C) int testAddBody(int kind, float sx, float sy, float sz, float density, float x, float y, float z) {
	return addBody(cast(ShapeKind)kind, Vec3(sx, sy, sz), density, Vec3(x, y, z), color(0));
}
export extern(C) void testSetBody(int i, int what, float x, float y, float z) {
	Vec3 v = Vec3(x, y, z);
	if (what == 0) bodies[i].velocity = v;
	else if (what == 1) bodies[i].spin = v;
	else if (what == 2) { bodies[i].friction = x; bodies[i].restitution = y; }
	else bodies[i].rotation = Quaternion.fromVector(v);
}
export extern(C) void testEmpty() {
	game.load(0);
	bodies.length = 5; // the tank
	clearSofts();
}

// kind 0 = ball, 1 = box, 2 = ring
export extern(C) int testAddSoft(int kind, float size, float density, float young, float poisson, float x, float y, float z) {
	Material m = Material(density, young, poisson);
	Vec3 p = Vec3(x, y, z);
	return kind == 0 ? addSoftBall(p, size, m, color(1)) : kind == 1 ? addSoftBox(p, Vec3(size, size, size), 4, 4, 4, m, color(1)) : addSoftRing(p, size, size * 0.3f, 14, m, color(1));
}
// center, velocity, volume / volume at rest, smallest J, height, mass, widest z
export extern(C) float* testSoft(int i) {
	__gshared float[12] v;
	SoftBody* s = &softs[i];
	Vec3 center, velocity;
	foreach (ref p; particles.data[s.firstVertex .. s.firstVertex + s.vertexCount]) {
		center += p.position * (p.mass / s.mass);
		velocity += p.velocity * (p.mass / s.mass);
	}
	float now = 0, rest = 0, lowest = 1e9;
	foreach (ref t; tetrahedra.data[s.firstTetrahedron .. s.firstTetrahedron + s.tetrahedronCount]) {
		float volume = dot(volumeGradient(t, 1), particles[t.vertex[1]].position - particles[t.vertex[0]].position);
		now += volume;
		rest += t.volume;
		lowest = min(lowest, volume / t.volume);
	}
	float[12] values = [center.x, center.y, center.z, velocity.x, velocity.y, velocity.z, now / rest, lowest, s.high.y - s.low.y, s.mass, s.high.z - s.low.z, rest];
	v = values;
	return v.ptr;
}
export extern(C) void testPin(int soft, float above) { pin(soft, (Vec3 p) => p.y > above); }

export extern(C) void testFill(float x0, float y0, float z0, float x1, float y1, float z1) { fillWater(Vec3(x0, y0, z0), Vec3(x1, y1, z1)); }
// mean height, highest particle, kinetic energy per kg, largest speed, mean x, residual, momentum x and z per kg, number with a bad value
export extern(C) float* testWater() {
	__gshared float[10] v;
	float height = 0, top = 0, energy = 0, fastest = 0, x = 0, bad = 0, px = 0, pz = 0;
	foreach (ref d; drops[]) {
		Vec3 p = toMeters(d.position);
		if (!(p.y > -1 && p.y < 100)) { bad++; continue; }
		height += p.y / drops.length;
		x += p.x / drops.length;
		top = max(top, p.y);
		energy += 0.5f * d.velocity.lengthSquared / drops.length;
		px += d.velocity.x / drops.length;
		pz += d.velocity.z / drops.length;
		fastest = max(fastest, d.velocity.length);
	}
	float[10] values = [height, top, energy, fastest, x, lastResidual, px, pz, bad, 0];
	v = values;
	return v.ptr;
}

void main() {
	foreach (int i, code; keyCodes) registerKey(i, code);
	glInit(0, 0); // the canvas always has the size of the window
	renderer.initialize();
	foreach (int i, ref s; scenes) uiAddScene(i, s.name, s.group, s.hint);
	game.load(0);
	lastFrame = preciseTime();
	startLoop();
}
export extern(C) float* testContact(int i) {
	__gshared float[8] v;
	Contact* c = &contacts[i];
	float[8] values = [c.normalForce, c.normalStiffness / c.unitStiffness, c.frictionStiffness / c.unitStiffness, c.gap.x, c.unitStiffness, c.approachSpeed, c.key, c.feature];
	v = values;
	return v.ptr;
}
export extern(C) void testJoint(int a, int b, float x, float y, float z) { addJoint(a, b, Vec3(x, y, z)); }
// largest distance between the two points of a joint
export extern(C) float testJointError() {
	float worst = 0;
	foreach (ref j; joints[]) worst = max(worst, (bodies[j.a].toWorld(j.localA) - bodies[j.b].toWorld(j.localB)).length);
	return worst;
}
