module physsim.scenes;

// What can be loaded with the buttons on the left.

import object;
import physsim.math;
import physsim.shapes;
import physsim.world;
import physsim.soft;
import physsim.water : fillWater;

struct Scene {
	string name, group, hint;
}

immutable Vec3[8] palette = [
	Vec3(0.86, 0.22, 0.16), Vec3(0.95, 0.52, 0.10), Vec3(0.96, 0.78, 0.20), Vec3(0.28, 0.62, 0.30),
	Vec3(0.10, 0.56, 0.60), Vec3(0.13, 0.35, 0.74), Vec3(0.44, 0.27, 0.66), Vec3(0.90, 0.88, 0.82),
];
Vec3 color(int i) { return palette[i & 7]; }
enum Vec3 wood = Vec3(0.72, 0.47, 0.25), steel = Vec3(0.42, 0.46, 0.52);
enum float woodDensity = 500, stoneDensity = 2400, steelDensity = 7800;

int box(float x, float y, float z, float hx, float hy, float hz, Vec3 c, float density = woodDensity, float turn = 0) {
	return addBody(ShapeKind.box, Vec3(hx, hy, hz), density, Vec3(x, y, z), c, Quaternion.rotation(Vec3(0, 1, 0), turn));
}
int ball(float x, float y, float z, float r, Vec3 c, float density = woodDensity) {
	return addBody(ShapeKind.ball, Vec3(r, r, r), density, Vec3(x, y, z), c);
}

immutable Scene[] scenes = [
	Scene("Pyramid", "Rigid bodies", "Throw something heavy at it."),
	Scene("Tower", "Rigid bodies", "Pull out single planks with the hand."),
	Scene("Dominoes", "Rigid bodies", "Push the first one."),
	Scene("Wrecking ball", "Rigid bodies", "Swing the ball with the hand."),
	Scene("Shape rain", "Rigid bodies", "All shapes, one heap."),
	Scene("Jelly", "Soft bodies", "Pull at the jelly."),
	Scene("Trampoline", "Soft bodies", "Add shapes above the cloth."),
	Scene("Rings and blocks", "Soft bodies", "Soft and hard things in one heap."),
	Scene("Dam break", "Water", "The water runs into a wall of blocks."),
	Scene("Float or sink", "Water", "Same size, from cork to steel."),
	Scene("Jelly pool", "Water", "Push the rings under water."),
	Scene("Water wheel", "Water", "Aim the hose at the wheel."),
];
// a switch, because the runtime (object.d) has no type information for function pointers
void buildScene(int index) {
	switch (index) {
		case 0: pyramid(); break;
		case 1: tower(); break;
		case 2: dominoes(); break;
		case 3: wreckingBall(); break;
		case 4: shapeRain(); break;
		case 5: jellies(); break;
		case 6: trampoline(); break;
		case 7: rings(); break;
		case 8: damBreak(); break;
		case 9: floating(); break;
		case 10: jellyPool(); break;
		case 11: waterWheel(); break;
		default:
	}
}

private void pyramid() {
	enum int rows = 11;
	enum float s = 0.2f;
	foreach (row; 0 .. rows) {
		foreach (i; 0 .. rows - row) {
			box((i - (rows - row - 1) * 0.5f) * (2 * s + 0.02f), s + row * 2 * s, 0, s, s, s, color(row));
		}
	}
}

private void tower() {
	foreach (layer; 0 .. 16) {
		foreach (i; 0 .. 3) {
			float offset = (i - 1) * 0.305f, y = 0.1f + layer * 0.2f;
			Vec3 c = wood * (0.85f + 0.3f * ((layer * 7 + i * 3) % 5) / 5.0f);
			if (layer & 1) box(offset, y, 0, 0.15, 0.1, 0.45, c);
			else box(0, y, offset, 0.45, 0.1, 0.15, c);
		}
	}
}

private void dominoes() {
	// two spirals that meet in the middle
	enum int count = 120;
	float angle = 0;
	foreach (i; 0 .. count) {
		float r = 2.9f - 2.2f * i / count;
		Vec3 p = Vec3(r * 1.35f * cosf(angle), 0, r * sinf(angle));
		Vec3 along = normalize(Vec3(-1.35f * sinf(angle), 0, cosf(angle)));
		int b = addBody(ShapeKind.box, Vec3(0.13, 0.28, 0.035), woodDensity, p + Vec3(0, 0.28, 0), color(i / 8), Quaternion.between(Vec3(0, 0, 1), along));
		bodies[b].friction = 0.35f;
		angle += 0.24f / (r * sqrt(square(1.35f * sinf(angle)) + square(cosf(angle))));
	}
	ball(0, 1.2, 0, 0.3, color(7), 1000);
}

private void wreckingBall() {
	foreach (row; 0 .. 9) {
		foreach (i; 0 .. 7) {
			float shift = row & 1 ? 0.2f : 0;
			box(1.9f, 0.15f + row * 0.3f, (i - 3) * 0.41f + shift, 0.15, 0.15, 0.2, color(row % 3));
		}
	}
	// chain from the top to a steel ball that starts at the side
	int previous = box(-0.6, 5.6, 0, 0.15, 0.15, 0.15, steel, 0);
	enum int links = 12;
	enum float half = 0.16f;
	Vec3 direction = normalize(Vec3(-1, -0.35, 0));
	Vec3 p = bodies[previous].position;
	Quaternion q = Quaternion.between(Vec3(0, 1, 0), direction);
	foreach (i; 0 .. links) {
		int link = addBody(ShapeKind.cylinder, Vec3(0.045, half, 0.045), steelDensity, p + direction * half, steel, q);
		addJoint(previous, link, p);
		p += direction * (2 * half);
		previous = link;
	}
	int heavy = addBody(ShapeKind.ball, Vec3(0.42, 0.42, 0.42), 3000, p + direction * 0.42f, Vec3(0.2, 0.21, 0.24));
	addJoint(previous, heavy, p);
}

private void shapeRain() {
	foreach (i; 0 .. 180) {
		ShapeKind kind = cast(ShapeKind)(i % 5);
		float s = random(0.17, 0.3);
		Vec3 size = kind == ShapeKind.box ? Vec3(s, s * random(0.4, 1), s * random(0.7, 1.4)) : kind == ShapeKind.cylinder ? Vec3(s * 0.8, s, s * 0.8) : Vec3(s, s, s);
		Vec3 p = Vec3((i % 6 - 2.5f) * 0.85f, 1 + (i / 24) * 0.8f, (i / 6 % 4 - 1.5f) * 0.9f);
		int b = addBody(kind, size, woodDensity, p, color(i * 5 / 3), Quaternion.rotation(randomDirection, random(0, 3)));
		bodies[b].restitution = 0.3f;
	}
}

private void jellies() {
	addSoftBox(Vec3(-2.4, 0.7, 0), Vec3(0.6, 0.6, 0.6), 4, 4, 4, jelly, color(0));
	addSoftBox(Vec3(-2.3, 2.2, 0.1), Vec3(0.5, 0.5, 0.5), 4, 4, 4, jelly, color(2), Quaternion.rotation(Vec3(0, 1, 0), 0.6));
	addSoftBall(Vec3(0, 1.6, 0.3), 0.6, jelly, color(3));
	addSoftBall(Vec3(0.2, 3.2, 0), 0.5, jelly, color(1));
	addSoftBox(Vec3(2.4, 0.8, -0.2), Vec3(0.4, 0.75, 0.4), 3, 6, 3, Material(700, 8e4, 0.4), color(6));
	addSoftBox(Vec3(2.3, 3.2, 0), Vec3(0.7, 0.3, 0.7), 5, 2, 5, jelly, color(4), Quaternion.rotation(Vec3(0, 0, 1), 0.4));
}

private void trampoline() {
	enum float height = 1.6f;
	int cloth = addSoftBox(Vec3(0, height, 0), Vec3(2.6, 0.05, 1.9), 16, 1, 12, Material(600, 6e5, 0.35), color(5));
	softs[cloth].damping = 0.02f;
	pin(cloth, (Vec3 p) => abs(p.x) > 2.55f || abs(p.z) > 1.85f);
	foreach (x; 0 .. 2) foreach (z; 0 .. 2) box((x * 2 - 1) * 2.75f, height / 2, (z * 2 - 1) * 2.05f, 0.08, height / 2, 0.08, steel, 0);
	ball(-0.8, 3.6, 0.2, 0.3, color(1), 400);
	box(0.9, 4.2, -0.2, 0.28, 0.28, 0.28, color(0), 300, 0.5);
	addBody(ShapeKind.icosahedron, Vec3(0.3, 0.3, 0.3), 300, Vec3(0.1, 5, 0.4), color(3));
	addSoftBall(Vec3(0.2, 6.2, -0.4), 0.4, jelly, color(2));
}

private void rings() {
	foreach (i; 0 .. 7) {
		float angle = i * 2.4f;
		addSoftRing(Vec3(1.1f * cosf(angle), 0.5f + i * 0.55f, 0.9f * sinf(angle)), 0.55, 0.17, 14, i & 1 ? rubber : jelly, color(i),
			Quaternion.rotation(normalize(Vec3(cosf(angle), 0.3, 0)), 0.5));
	}
	foreach (i; 0 .. 24) {
		float angle = i * 2.4f + 1, s = random(0.13, 0.22);
		addBody(cast(ShapeKind)(i % 5), Vec3(s, s, s), woodDensity, Vec3(1.6f * cosf(angle), 1 + i * 0.22f, 1.2f * sinf(angle)), color(i + 3), Quaternion.rotation(randomDirection, 1));
	}
}

private void damBreak() {
	foreach (row; 0 .. 5) {
		foreach (i; 0 .. 8) box(1.4, 0.2f + row * 0.4f, (i - 3.5f) * 0.45f, 0.2, 0.2, 0.2, color(row + i), 350);
	}
	fillWater(Vec3(-tankX, 0, -tankZ), Vec3(-1.8, 2.8, tankZ));
}

private void floating() {
	// density relative to water: cork, wood, ice, plastic, stone, steel
	immutable float[6] densities = [150, 400, 700, 920, 2400, 7800];
	foreach (int i, d; densities) {
		box((i - 2.5f) * 1.3f, 2.4, -0.9, 0.3, 0.3, 0.3, color(i), d);
		ball((i - 2.5f) * 1.3f, 2.6, 0.9, 0.33, color(i), d);
	}
	addBody(ShapeKind.cylinder, Vec3(0.18, 1.1, 0.18), 450, Vec3(0, 3.4, 0), wood, Quaternion.rotation(Vec3(0, 0, 1), 1.4));
	fillWater(Vec3(-tankX, 0, -tankZ), Vec3(tankX, 0.9, tankZ));
}

private void jellyPool() {
	enum Material foam = Material(250, 4e4, 0.4f);
	addSoftRing(Vec3(-2.4, 1.9, 0.6), 0.75, 0.24, 16, foam, color(0));
	addSoftRing(Vec3(2.2, 2.2, -0.8), 0.7, 0.22, 16, foam, color(5));
	addSoftBall(Vec3(0.2, 2.6, 0.4), 0.5, Material(500, 3e4, 0.44f), color(3));
	addSoftBox(Vec3(0.3, 2.4, -1.7), Vec3(0.42, 0.42, 0.42), 3, 3, 3, Material(1500, 5e4, 0.4f), color(6));
	ball(-2.4, 3.4, 0.6, 0.3, color(2), 300);
	box(2.2, 3.4, -0.8, 0.5, 0.08, 0.5, wood, 400);
	fillWater(Vec3(-tankX, 0, -tankZ), Vec3(tankX, 0.9, tankZ));
}

private void waterWheel() {
	Vec3 hub = Vec3(0.6, 1.75, 0);
	int left = box(hub.x, hub.y, -1.1, 0.12, 0.12, 0.05, steel, 0), right = box(hub.x, hub.y, 1.1, 0.12, 0.12, 0.05, steel, 0);
	foreach (side; 0 .. 2) box(hub.x, hub.y / 2, side ? 1.22f : -1.22f, 0.1, hub.y / 2, 0.06, steel, 0);
	int axle = addBody(ShapeKind.cylinder, Vec3(0.16, 0.95, 0.16), 700, hub, steel, Quaternion.rotation(Vec3(1, 0, 0), pi / 2));
	addJoint(left, axle, hub + Vec3(0, 0, -0.95));
	addJoint(right, axle, hub + Vec3(0, 0, 0.95));
	foreach (i; 0 .. 8) {
		float a = i * pi / 4;
		Vec3 out_ = Vec3(cosf(a), sinf(a), 0), along = Vec3(-sinf(a), cosf(a), 0);
		int paddle = addBody(ShapeKind.box, Vec3(0.55, 0.04, 0.75), 500, hub + out_ * 0.75f, i & 1 ? wood : color(1), Quaternion.rotation(Vec3(0, 0, 1), a));
		// three points hold it like glue
		addJoint(axle, paddle, hub + out_ * 0.2f + Vec3(0, 0, -0.7));
		addJoint(axle, paddle, hub + out_ * 0.2f + Vec3(0, 0, 0.7));
		addJoint(axle, paddle, hub + out_ * 0.6f);
	}
	foreach (i; 0 .. 5) ball(-3.6f + i * 0.5f, 1.2, 1.6, 0.2, color(i), 300);
	fillWater(Vec3(-tankX, 0, -tankZ), Vec3(tankX, 0.6, tankZ));
}
