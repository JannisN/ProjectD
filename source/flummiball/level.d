module flummiball.level;

// The world of a level and the functions levels.d builds it with.
//
// Everything solid is made of triangles, the same ones are drawn and collided with. The builder functions use
// x (right), y (up) and f (forward, = -z), so a level is written down the way it is played.

import functions;
import flummiball.math;

// growing array, the memory is kept by clear()
struct List(T) {
	T* data;
	size_t length, capacity;
	@disable this(this);

	void put(T value) {
		if (length == capacity) {
			size_t newCapacity = capacity == 0 ? 64 : capacity * 2;
			T* n = cast(T*)malloc(newCapacity * T.sizeof);
			if (data !is null) {
				memcpy(n, data, length * T.sizeof);
				free(data);
			}
			data = n;
			capacity = newCapacity;
		}
		data[length++] = value;
	}
	void clear() { length = 0; }
	ref T opIndex(size_t i) {
		assert(i < length);
		return data[i];
	}
	T[] opSlice() { return data[0 .. length]; }
}

// the numbers are also used in level.frag
enum Surface { floor, wall, ice, rubber, sand, start, finish, trapdoor, mover, accent, loop }

struct Triangle {
	Vec3 a, b, c;
	Vec3 normal;
	Vec3 low, high; // bounding box
	Surface surface;
}

enum BodyKind { fixed, mover, trapdoor }

// a part of the triangles that moves as a whole
struct Body {
	BodyKind kind;
	int firstTriangle, triangleCount;
	Vec3 offset, lastOffset; // of this and the last physics step
	Vec3 velocity;
	// mover: goes from the place it was built at to there and back again, stops at both ends
	Vec3 travel;
	float period = 1, phase = 0;
	// trapdoor: seconds since it was touched, negative = not touched
	float touched = -1;
}

enum ItemKind {
	// these are held until they are used, same order as the names in index.html
	superJump, superSpeed, superBounce, shockAbsorber, gyrocopter,
	timeTravel, gravity, gem, // used at once
	bumper, mine, fan
}
struct Item {
	ItemKind kind;
	Vec3 position;
	Vec3 direction = Vec3(0, 1, 0); // gravity: the new up, fan: where it blows, others: up
	bool taken;
	float timer = 0; // seconds until it comes back, bumper: seconds since the last hit
}

struct Hint {
	Vec3 position;
	float radius;
	string text;
}

enum int floatsPerVertex = 11; // position, normal, uv, size of the face, surface

struct Level {
	List!Triangle triangles;
	List!float vertices; // 3 vertices for every triangle, in the same order
	List!float decals; // only drawn
	List!Body bodies; // the first one is the fixed part
	List!Item items;
	List!Hint hints;
	Vec3 start;
	Vec3 finish;
	Vec3 finishUp;
	Vec3 low, high;
	int gemCount;
}
Level level;

// a point in the coordinates of the builder functions
Vec3 at(float x, float y, float f) { return Vec3(x, y, -f); }

void beginLevel() {
	level.triangles.clear();
	level.vertices.clear();
	level.decals.clear();
	level.bodies.clear();
	level.items.clear();
	level.hints.clear();
	level.gemCount = 0;
	level.low = Vec3(1e9, 1e9, 1e9);
	level.high = Vec3(-1e9, -1e9, -1e9);
	level.finishUp = Vec3(0, 1, 0);
	beginBody(BodyKind.fixed);
}
void endLevel() {
	// all the moving bodies are built after the fixed part, see beginBody
	foreach (ref t; level.triangles[]) {
		level.low = minimum(level.low, t.low);
		level.high = maximum(level.high, t.high);
	}
}

// The triangles that follow belong to a new body. Fixed geometry has to come first.
private void beginBody(BodyKind kind) {
	Body b;
	b.kind = kind;
	b.firstTriangle = cast(int)level.triangles.length;
	level.bodies.put(b);
}

private void putVertex(ref List!float list, Vec3 p, Vec3 n, float u, float v, float sizeU, float sizeV, Surface s) {
	float[floatsPerVertex] vertex = [p.x, p.y, p.z, n.x, n.y, n.z, u, v, sizeU, sizeV, s];
	foreach (value; vertex) list.put(value);
}
private void triangle(Vec3[3] p, float[2][3] uv, float sizeU, float sizeV, Surface s) {
	Vec3 n = cross(p[1] - p[0], p[2] - p[0]);
	if (n.length < 1e-7f) return;
	Triangle t;
	t.a = p[0]; t.b = p[1]; t.c = p[2];
	t.normal = normalize(n);
	t.low = minimum(p[0], minimum(p[1], p[2]));
	t.high = maximum(p[0], maximum(p[1], p[2]));
	t.surface = s;
	level.triangles.put(t);
	level.bodies[level.bodies.length - 1].triangleCount++;
	foreach (i; 0 .. 3) putVertex(level.vertices, p[i], t.normal, uv[i][0], uv[i][1], sizeU, sizeV, s);
}
// counter clockwise if seen from outside. u goes from a to b, v from a to d.
private void quad(Vec3 a, Vec3 b, Vec3 c, Vec3 d, Surface s, float v0, float v1, float sizeV) {
	float u = (b - a).length;
	Vec3[3] p = [a, b, c];
	float[2][3] uv = [[0, v0], [u, v0], [u, v1]];
	triangle(p, uv, u, sizeV, s);
	p = [a, c, d];
	uv = [[0, v0], [u, v1], [0, v1]];
	triangle(p, uv, u, sizeV, s);
}
private void quad(Vec3 a, Vec3 b, Vec3 c, Vec3 d, Surface s) {
	float v = (d - a).length;
	quad(a, b, c, d, s, 0, v, v);
}
private void decal(Vec3 center, Vec3 up, float half, Surface s) {
	Vec3 x = up.y > 0.9f ? Vec3(1, 0, 0) : anyPerpendicular(up);
	Vec3 y = cross(up, x);
	immutable float[2][6] corners = [[0, 0], [1, 0], [1, 1], [0, 0], [1, 1], [0, 1]];
	foreach (c; corners) {
		Vec3 p = center + x * ((c[0] * 2 - 1) * half) + y * ((c[1] * 2 - 1) * half) + up * 0.012f;
		putVertex(level.decals, p, up, c[0] * 2 * half, c[1] * 2 * half, 2 * half, 2 * half, s);
	}
}

// slab with four corners, counter clockwise from above
private void slab(Vec3 a, Vec3 b, Vec3 c, Vec3 d, float thickness, Surface s, Surface other = Surface.wall) {
	Vec3 down = Vec3(0, -thickness, 0);
	Vec3[4] top = [a, b, c, d];
	quad(a, b, c, d, s);
	quad(d + down, c + down, b + down, a + down, other);
	foreach (i; 0 .. 4) {
		Vec3 p = top[i], q = top[(i + 1) % 4];
		quad(p + down, q + down, q, p, other);
	}
}

// ---- solid parts ---------------------------------------------------------------

// y is the height of the upper side, other: surface of the remaining sides
void block(float x0, float x1, float f0, float f1, float y, Surface s = Surface.floor, float thickness = 0.6, Surface other = Surface.wall) {
	slab(at(x0, y, f0), at(x1, y, f0), at(x1, y, f1), at(x0, y, f1), thickness, s, other);
}
// from the height y0 at f0 to y1 at f1
void ramp(float x0, float x1, float f0, float y0, float f1, float y1, Surface s = Surface.floor, float thickness = 0.6) {
	slab(at(x0, y0, f0), at(x1, y0, f0), at(x1, y1, f1), at(x0, y1, f1), thickness, s);
}
// the same along x
void rampX(float f0, float f1, float x0, float y0, float x1, float y1, Surface s = Surface.floor, float thickness = 0.6) {
	slab(at(x0, y0, f0), at(x1, y1, f0), at(x1, y1, f1), at(x0, y0, f1), thickness, s);
}

// road made of cross sections, for everything that is curved
struct Strip {
	Surface surface;
	float thickness = 0.6;
	private bool started;
	private Vec3 left, right, down;
	private float v = 0;

	// the edges of the road if one drives along it
	void add(Vec3 l, Vec3 r, Vec3 up) {
		Vec3 d = up * -thickness;
		if (!started) {
			started = true;
			quad(l + d, r + d, r, l, Surface.wall);
		} else {
			float step = ((l + r) * 0.5f - (left + right) * 0.5f).length;
			enum float endless = 1e6; // no border across the road
			quad(left, right, r, l, surface, v + 1000, v + step + 1000, endless);
			quad(l + d, r + d, right + down, left + down, Surface.wall);
			quad(right + down, r + d, r, right, Surface.wall);
			quad(l + d, left + down, left, l, Surface.wall);
			v += step;
		}
		left = l;
		right = r;
		down = d;
	}
	void end() {
		quad(right + down, left + down, left, right, Surface.wall);
	}
}

// Part of a circle around (x, f), angles in degrees: 0 = right of the center, 90 = in front of it.
// The height goes from y0 to y1, bank raises the outer edge.
void arc(float x, float f, float radius, float width, float angle0, float angle1, float y0, float y1,
		Surface s = Surface.floor, float bank = 0, float thickness = 0.6) {
	int segments = cast(int)(abs(angle1 - angle0) / 5) + 1;
	Strip strip = Strip(s, thickness);
	foreach (i; 0 .. segments + 1) {
		float t = cast(float)i / segments;
		float a = radians(mix(angle0, angle1, t));
		float y = mix(y0, y1, t);
		float inner = radius - width / 2, outer = radius + width / 2;
		// the bank starts and ends flat
		float b = bank * min(1, min(t, 1 - t) * 4);
		Vec3 p = at(x + inner * cosf(a), y, f + inner * sinf(a));
		Vec3 q = at(x + outer * cosf(a), y + b, f + outer * sinf(a));
		if (angle1 > angle0) strip.add(p, q, Vec3(0, 1, 0)); else strip.add(q, p, Vec3(0, 1, 0));
	}
	strip.end();
}
void rail(float x0, float x1, float f0, float f1, float y, float height = 0.5) {
	block(x0, x1, f0, f1, y + height, Surface.accent, height + 0.6f);
}
void arcRail(float x, float f, float radius, float angle0, float angle1, float y0, float y1, float height = 0.5) {
	arc(x, f, radius, 0.4, angle0, angle1, y0 + height, y1 + height, Surface.accent, 0, height + 0.6f);
}

// Looping that starts at (x, y, f) and is left shift further to the right. The borders lead the ball there.
void loop(float x, float y, float f, float radius, float width, float shift) {
	enum int segments = 90;
	foreach (part; 0 .. 3) {
		Strip strip = Strip(part == 0 ? Surface.loop : Surface.accent, part == 0 ? 0.4 : 0.7);
		foreach (i; 0 .. segments + 1) {
			float t = cast(float)i / segments;
			float a = 2 * pi * t;
			// no sideways movement at the ends, so that they fit to straight roads
			float s = t * t * (3 - 2 * t);
			Vec3 up = at(0, cosf(a), -sinf(a));
			Vec3 center = at(x + shift * s, y + radius, f) - up * radius;
			float l = -width / 2, r = width / 2;
			if (part == 1) { r = l; l -= 0.3f; }
			if (part == 2) { l = r; r += 0.3f; }
			if (part != 0) center += up * 0.4f;
			strip.add(center + Vec3(l, 0, 0), center + Vec3(r, 0, 0), up);
		}
		strip.end();
	}
}
// Pipe along f that is open at the top, y is its deepest point. The sides go up to the angle (degrees).
void halfPipe(float x, float y, float f0, float f1, float radius, float angle, Surface s = Surface.floor) {
	enum int segments = 40;
	Strip strip = Strip(s, 0.5);
	foreach (i; 0 .. segments + 1) {
		float a = radians(mix(-angle, angle, cast(float)i / segments));
		Vec3 up = Vec3(-sinf(a), cosf(a), 0);
		Vec3 p = at(x, y + radius, 0) - up * radius;
		strip.add(p + at(0, 0, f1), p + at(0, 0, f0), up);
	}
	strip.end();
}

// ---- moving parts, after all the solid ones ------------------------------------

// block that moves by (dx, dy, df) and back in period seconds, phase is a part of the period
void mover(float x0, float x1, float f0, float f1, float y, float dx, float dy, float df, float period, float phase = 0) {
	beginBody(BodyKind.mover);
	Body* b = &level.bodies[level.bodies.length - 1];
	b.travel = at(dx, dy, df);
	b.period = period;
	b.phase = phase;
	block(x0, x1, f0, f1, y, Surface.mover, 0.4);
}
// falls down shortly after it was touched and comes back later
void trapdoor(float x0, float x1, float f0, float f1, float y) {
	beginBody(BodyKind.trapdoor);
	block(x0, x1, f0, f1, y, Surface.trapdoor, 0.3);
}

// ---- items ---------------------------------------------------------------------

private Item* put(ItemKind kind, Vec3 position) {
	Item item;
	item.kind = kind;
	item.position = position;
	level.items.put(item);
	return &level.items[level.items.length - 1];
}
// y is the height of the ground below all these
void gem(float x, float y, float f) {
	put(ItemKind.gem, at(x, y + 0.5f, f));
	level.gemCount++;
}
// gem in the air or below a ceiling
void gemAt(Vec3 position, Vec3 up = Vec3(0, 1, 0)) {
	put(ItemKind.gem, position).direction = up;
	level.gemCount++;
}
void powerup(ItemKind kind, float x, float y, float f) {
	put(kind, at(x, y + 0.5f, f));
}
// up is the direction that will be up afterwards
void gravity(Vec3 position, Vec3 up) {
	put(ItemKind.gravity, position).direction = up;
}
void bumper(float x, float y, float f) {
	put(ItemKind.bumper, at(x, y + 0.5f, f));
}
void mine(float x, float y, float f) {
	put(ItemKind.mine, at(x, y + 0.2f, f));
}
void fan(float x, float y, float f, Vec3 direction) {
	put(ItemKind.fan, at(x, y, f)).direction = direction;
}
void hint(float x, float y, float f, float radius, string text) {
	level.hints.put(Hint(at(x, y, f), radius, text));
}
void start(float x, float y, float f) {
	level.start = at(x, y, f);
	decal(level.start, Vec3(0, 1, 0), 1.5, Surface.start);
}
void finish(Vec3 position, Vec3 up = Vec3(0, 1, 0)) {
	level.finish = position;
	level.finishUp = up;
	decal(position, up, 1.5, Surface.finish);
}
