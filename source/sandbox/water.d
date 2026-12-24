module sandbox.water;

// Water flows between vertical columns, one at every node of the terrain. The empty space of a column consists of up to
// four spans (above the ground, in a tunnel below it, ...), each with its own depth of water. Links join the openings of
// neighbouring spans and have a flow, accelerated by the difference of the levels and slowed down by friction
// ("local inertial" shallow water equations, Bates et al. 2010, on layers). A span that is full up to its ceiling
// is under pressure: what does not fit raises its level steeply. So water comes up on the other side of a siphon.
// Walls that were built and are anchored in the ground hold the water back like the terrain does.
// Bodies push up the water they displace, that makes waves.

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.terrain;
import sandbox.effects;

enum int columnCount = sizeX * sizeZ;
enum int maxSpans = 4;
enum float waterDensity = 1000;
enum float dryDepth = 0.004f; // less is not drawn and does not flow
private enum float pressureSlope = 10; // meters of level per meter of water that does not fit
private enum float minSpan = 0.12f;

struct Span {
	float bottom = 0, top = 0;
	float depth = 0;
	float level = 0;
	float displaced = 0; // by bodies, part of the depth
	float displacing = 0; // the same for the current step
	float outflow = 0;
	float speedX = 0, speedZ = 0;
	float foam = 0; // 0 .. 1, drifts with the water
}
struct Link {
	int a, b; // spans
	float sill = 0, roof = 0; // of the opening
	float flow = 0; // m^2/s from a to b
	float moving = 0; // the same with the smoothing, for the current step
}

// The number of a span is layer * columnCount + column: the lowest spans of all columns are neighbours in memory
__gshared Span[] spans;
__gshared ubyte[] spanCount;
private __gshared List!Link links, newLinks;
private __gshared int[] linkStart; // column * 2 + direction, ends at the next one
private __gshared bool[] columnDirty;
private __gshared bool[] isSea;
private __gshared bool anyDirty;
__gshared float time = 0;

// For every column: the level of the highest water (-100: dry) and how high the ground is still wet
struct Moisture {
	float level = -100, wet = -100;
}
__gshared Moisture[] moisture;
private __gshared float[] foamChange;

struct Spring {
	Vec3 position;
	float rate; // m^3/s
}
__gshared List!Spring springs;

pragma(inline, true) int spanIndex(int column, int layer) { return layer * columnCount + column; }
// calls use(ref Span, index) for every span
void eachSpan(scope void delegate(ref Span, int) use) {
	foreach (layer; 0 .. maxSpans) foreach (c; 0 .. columnCount) {
		if (layer < spanCount.ptr[c]) use(spans.ptr[spanIndex(c, layer)], spanIndex(c, layer));
	}
}

private int columnAt(float x, float z) {
	return clamp(cast(int)(z / voxel + 0.5f), 0, sizeZ - 1) * sizeX + clamp(cast(int)(x / voxel + 0.5f), 0, sizeX - 1);
}

private T[] allocate(T)(int n) {
	T[] a = (cast(T*)malloc(n * T.sizeof))[0 .. n];
	foreach (ref e; a) e = T.init;
	return a;
}

void initWater() {
	if (spans.ptr is null) {
		spans = allocate!Span(columnCount * maxSpans);
		spanCount = allocate!ubyte(columnCount);
		linkStart = allocate!int(columnCount * 2 + 1);
		columnDirty = allocate!bool(columnCount);
		isSea = allocate!bool(columnCount);
		moisture = allocate!Moisture(columnCount);
		foamChange = allocate!float(columnCount * maxSpans);
		foamChange[] = 0;
	}
	moisture[] = Moisture.init;
	spanCount[] = 0;
	linkStart[] = 0;
	links.clear();
	springs.clear();
	time = 0;
	rebuildSpans(Vec3(0, 0, 0), Vec3(worldX, worldY, worldZ));
	updateLinks();
	foreach (c; 0 .. columnCount) {
		int x = c % sizeX, z = c / sizeX;
		isSea[c] = (x == 0 || z == 0 || x == sizeX - 1 || z == sizeZ - 1) && spans[c].bottom < seaLevel;
	}
}

// ---- geometry -------------------------------------------------------------------------------

private struct Interval {
	float low, high;
}

// The spans of all columns in the box are made again after the terrain or a structure has changed. The water stays,
// what does not fit any more goes up.
void rebuildSpans(Vec3 low, Vec3 high) {
	int x0 = clamp(cast(int)floor(low.x / voxel), 0, sizeX - 1), x1 = clamp(cast(int)floor(high.x / voxel) + 1, 0, sizeX - 1);
	int z0 = clamp(cast(int)floor(low.z / voxel), 0, sizeZ - 1), z1 = clamp(cast(int)floor(high.z / voxel) + 1, 0, sizeZ - 1);
	// parts of structures that are near
	__gshared List!(const(Part)*) nearParts;
	__gshared List!(const(Body)*) nearBodies;
	nearParts.clear();
	nearBodies.clear();
	Vec3 l = Vec3(x0, 0, z0) * voxel, h = Vec3(x1, 0, z1) * voxel;
	foreach (ref b; bodies[]) {
		if (!b.used || !b.fixed || b.low.x > h.x + 0.5f || b.high.x < l.x - 0.5f || b.low.z > h.z + 0.5f || b.high.z < l.z - 0.5f) continue;
		foreach (ref p; b.parts[]) {
			if (p.low.x > h.x + 0.5f || p.high.x < l.x - 0.5f || p.low.z > h.z + 0.5f || p.high.z < l.z - 0.5f) continue;
			nearParts.put(&p);
			nearBodies.put(&b);
		}
	}
	enum int maxIntervals = 32;
	foreach (z; z0 .. z1 + 1) foreach (x; x0 .. x1 + 1) {
		Interval[maxIntervals] solid = void;
		int count = 0;
		void add(float a, float b) {
			if (count < maxIntervals) solid[count++] = Interval(a, b);
		}
		const(float)* f = field + nodeIndex(x, 0, z);
		float start = -10;
		foreach (y; 1 .. sizeY) {
			bool below = f[y - 1] < 0, now = f[y] < 0;
			if (below == now) continue;
			float at = (y - 1 + f[y - 1] / (f[y - 1] - f[y])) * voxel;
			if (now) start = at;
			else add(start, at);
		}
		Vec3 foot = Vec3(x * voxel, 0, z * voxel);
		foreach (i; 0 .. nearParts.length) {
			Interval cut;
			if (cutColumn(*nearBodies[i], *nearParts[i], foot, cut)) add(cut.low, cut.high);
		}
		foreach (i; 1 .. count) {
			Interval s = solid[i];
			int j = i - 1;
			for (; j >= 0 && solid[j].low > s.low; j--) solid[j + 1] = solid[j];
			solid[j + 1] = s;
		}
		int c = z * sizeX + x;
		Span[maxSpans] made;
		int n = 0;
		float floor_ = count > 0 ? solid[0].high : 0;
		foreach (i; 1 .. count + 1) {
			float ceiling = i < count ? solid[i].low : worldY + 100;
			if (ceiling - floor_ > minSpan) {
				if (n == maxSpans) n--; // the lowest ones are lost if there are too many
				made[n].bottom = floor_;
				made[n++].top = ceiling;
			}
			if (i < count) floor_ = max(floor_, solid[i].high);
		}
		// where the water goes: the span with the largest overlap, else the next one above
		foreach (layer; 0 .. spanCount[c]) {
			const Span* o = &spans[spanIndex(c, layer)];
			if (o.depth <= 0) continue;
			int best = n - 1;
			float most = 0;
			foreach (int i, ref m; made[0 .. n]) {
				float overlap = min(o.bottom + max(o.depth, 0.05f), m.top) - max(o.bottom, m.bottom);
				if (overlap > most) { most = overlap; best = i; }
			}
			if (most == 0) {
				foreach_reverse (i; 0 .. n) if (made[i].top > o.bottom) best = i;
			}
			made[best].depth += o.depth;
			made[best].displaced += o.displaced;
			made[best].foam = max(made[best].foam, o.foam);
		}
		foreach (ref m; made[0 .. n]) m.level = levelOf(m);
		foreach (layer; 0 .. maxSpans) spans[spanIndex(c, layer)] = made[layer];
		spanCount[c] = cast(ubyte)n;
		columnDirty[c] = true;
	}
	anyDirty = true;
}

// where the vertical line through the point p goes through a part. Thin walls are made thicker, so that they are tight
private bool cutColumn(ref const Body b, ref const Part p, Vec3 foot, out Interval cut) {
	Vec3 half = p.half;
	enum float tight = 0.36f;
	Quaternion q = b.rotation * p.rotation;
	if (abs(q.rotate(Vec3(1, 0, 0)).y) < 0.7f) half.x = max(half.x, tight);
	if (abs(q.rotate(Vec3(0, 1, 0)).y) < 0.7f) half.y = max(half.y, tight);
	if (abs(q.rotate(Vec3(0, 0, 1)).y) < 0.7f) half.z = max(half.z, tight);
	Vec3 c = b.toWorld(p.center);
	if (square(c.x - foot.x) + square(c.z - foot.z) > half.lengthSquared) return false;
	Quaternion i = q.inverse;
	Vec3 origin = i.rotate(foot - c), up = i.rotate(Vec3(0, 1, 0));
	float enter = -1e6f, leave = 1e6f;
	void plane(Vec3 n, float d) {
		float s = dot(n, up), o = dot(n, origin) - d;
		if (abs(s) < 1e-5f) {
			if (o > 0) leave = -1e7f;
		} else if (s < 0) enter = max(enter, -o / s);
		else leave = min(leave, -o / s);
	}
	if (p.shape == ShapeKind.ball) return false;
	const(Hull)* h = &unitHulls[p.shape];
	foreach (f; 0 .. h.faceCount) {
		Vec3 n = h.normals[f];
		plane(Vec3(n.x / half.x, n.y / half.y, n.z / half.z), h.distances[f]);
	}
	if (enter >= leave) return false;
	cut = Interval(enter, leave);
	return true;
}

private void updateLinks() {
	newLinks.clear();
	newLinks.reserve(links.length + 1024);
	foreach (c; 0 .. columnCount) {
		foreach (direction; 0 .. 2) {
			int start = linkStart[c * 2 + direction], end = linkStart[c * 2 + direction + 1];
			linkStart[c * 2 + direction] = newLinks.length;
			if (direction == 0 ? c % sizeX == sizeX - 1 : c / sizeX == sizeZ - 1) continue;
			int d = direction == 0 ? c + 1 : c + sizeX;
			if (!columnDirty[c] && !columnDirty[d]) {
				foreach (i; start .. end) newLinks.put(links.data[i]);
				continue;
			}
			foreach (i; 0 .. spanCount[c]) foreach (j; 0 .. spanCount[d]) {
				Link l;
				l.a = spanIndex(c, i);
				l.b = spanIndex(d, j);
				l.sill = max(spans[l.a].bottom, spans[l.b].bottom);
				l.roof = min(spans[l.a].top, spans[l.b].top);
				if (l.roof - l.sill < 0.05f) continue;
				foreach (k; start .. end) if (links[k].a == l.a && links[k].b == l.b) l.flow = links[k].flow;
				newLinks.put(l);
			}
		}
	}
	linkStart[columnCount * 2] = newLinks.length;
	List!Link t = links;
	links = newLinks;
	newLinks = t;
	columnDirty[] = false;
	anyDirty = false;
}

// ---- flow -------------------------------------------------------------------------------------

pragma(inline, true)
private float levelOf(ref const Span s) {
	float space = s.top - s.bottom;
	return s.depth <= space ? s.bottom + s.depth : s.top + (s.depth - space) * pressureSlope;
}

void stepWater(float dt) {
	if (anyDirty) updateLinks();
	time += dt;
	foreach (ref s; springs[]) addWater(s.position, 0.6f, s.rate * dt);
	applyDisplacement();
	enum int parts = 2;
	foreach (i; 0 .. parts) flow(dt / parts);
	moveFoam(dt);
	soak(dt);
}

// White water: made where water falls or is slowed down, moves with the flow and disappears after some seconds.
private void moveFoam(float dt) {
	foreach (ref l; links[]) {
		if (l.moving == 0) continue;
		bool forward = l.moving > 0;
		Span* from = spans.ptr + (forward ? l.a : l.b);
		Span* to = spans.ptr + (forward ? l.b : l.a);
		int target = forward ? l.b : l.a;
		float q = abs(l.moving), depth = max(to.depth, 0.05f);
		foamChange.ptr[target] += (from.foam - to.foam) * min(q * dt / (voxel * depth), 0.2f);
		float fall = max(from.level, l.sill) - to.level;
		if (fall < 0.22f || q < 0.02f) continue;
		float made = min(q * (fall - 0.15f) * dt * 6 / (0.3f + depth), 0.3f);
		foamChange.ptr[target] += made;
		foamChange.ptr[forward ? l.a : l.b] += made * 0.35f;
		if (fall < 0.7f || q < 0.03f || random(0, 1) > min(q * fall, 1.5f) * dt * 14) continue;
		// spray where a waterfall lands
		int a = l.a % columnCount, b = l.b % columnCount;
		Vec3 at = Vec3((a % sizeX + b % sizeX) * voxel / 2, to.level + 0.1f, (a / sizeX + b / sizeX) * voxel / 2);
		burst(at, 3, 1 + 0.6f * sqrt(fall), Vec3(0.88f, 0.94f, 0.97f), 0.06f, 0.8f, 1, Vec3(0, 1 + 0.5f * fall, 0), Look.water);
		burst(at, 1, 0.5f, Vec3(0.9f, 0.95f, 0.98f), 0.5f + 0.25f * min(fall, 4), 1.8f, 0.02f, Vec3(0, 0.5f, 0), Look.mist);
	}
	float keep = 1 - 0.4f * dt;
	eachSpan((ref Span s, int i) {
		s.foam = s.depth < dryDepth ? 0 : clamp((s.foam + foamChange.ptr[i]) * keep, 0, 1);
		foamChange.ptr[i] = 0;
	});
}
void addFoam(Vec3 p, float radius, float amount) {
	int r = max(1, cast(int)(radius / voxel + 0.5f)), cx = cast(int)(p.x / voxel + 0.5f), cz = cast(int)(p.z / voxel + 0.5f);
	foreach (z; max(cz - r, 0) .. min(cz + r + 1, sizeZ)) foreach (x; max(cx - r, 0) .. min(cx + r + 1, sizeX)) {
		Span* s = spanAt(z * sizeX + x, p.y);
		if (s !is null && s.depth > dryDepth) s.foam = min(s.foam + amount * max(0, 1 - sqrt(cast(float)(square(x - cx) + square(z - cz))) / (r + 0.5f)), 1);
	}
}

// the ground gets wet and dries again
private void soak(float dt) {
	foreach (c; 0 .. columnCount) {
		Moisture* m = &moisture.ptr[c];
		int layer = spanCount.ptr[c] - 1;
		const Span* s = spans.ptr + spanIndex(c, max(layer, 0));
		// (water in a cave below is not seen from above)
		m.wet -= 0.012f * dt;
		if (s.depth > 0.01f) {
			m.level = s.level;
			m.wet = max(m.wet, s.level + 0.05f);
		} else m.level = -100;
	}
}

// ---- swell ----------------------------------------------------------------------------------------

// Waves of the open sea that are longer than what the columns do well. water.vert has the same formula.
struct Wave {
	float x, z, height, speed; // direction * 2 pi / length, m, radians per second
}
immutable Wave[4] swellWaves = [Wave(0.36f, 0.22f, 0.11f, 2.03f), Wave(0.28f, 0.62f, 0.06f, 2.58f), Wave(1.02f, 0.05f, 0.035f, 3.16f), Wave(0.9f, -1.2f, 0.018f, 3.84f)];

float swell(float x, float z) {
	float h = 0;
	foreach (ref w; swellWaves) h += w.height * sinf(w.x * x + w.z * z + w.speed * time);
	return h;
}
private float swellPart(float level, float depth) {
	return smoothstep(0.8f, 0.4f, abs(level - seaLevel)) * clamp(depth / 3, 0, 1);
}

private void flow(float dt) {
	Span* s = spans.ptr;
	eachSpan((ref Span o, int i) {
		o.level = levelOf(o);
		o.outflow = o.speedX = o.speedZ = 0;
	});
	enum float gravity = 9.81f;
	enum float roughness = gravity * 0.03f * 0.03f; // Manning
	foreach (ref l; links[]) {
		Span* a = s + l.a;
		Span* b = s + l.b;
		float high = max(a.level, b.level);
		float h = min(high, l.roof) - l.sill; // height of the flowing water
		if (h < dryDepth || max(a.depth, b.depth) < dryDepth) {
			l.flow = l.moving = 0;
			continue;
		}
		// behind an edge the water falls freely, however deep it is
		float slope = (max(a.level, l.sill) - max(b.level, l.sill)) / voxel;
		float f = l.flow;
		f = (f + gravity * h * slope * dt) / (1 + dt * roughness * abs(f) / (h * h * sqrt(h)));
		float limit = h * min(2 * sqrt(gravity * h) + 0.5f, 12);
		f = clamp(f, -limit, limit) * 0.9992f;
		l.flow = f;
		// evens out waves that are as short as the grid, long ones hardly notice it
		f += 0.02f * voxel / dt * slope * voxel * min(h, 1);
		l.moving = f;
		if (f > 0) a.outflow += f;
		else b.outflow -= f;
	}
	// nothing can lose more than it has
	eachSpan((ref Span o, int i) {
		float wanted = o.outflow * (dt / voxel);
		o.outflow = wanted > o.depth ? o.depth / wanted : 1;
	});
	foreach (c; 0 .. columnCount) {
		foreach (direction; 0 .. 2) {
			foreach (k; linkStart[c * 2 + direction] .. linkStart[c * 2 + direction + 1]) {
				Link* l = &links.data[k];
				if (l.moving == 0) continue;
				Span* a = s + l.a;
				Span* b = s + l.b;
				float part = l.moving > 0 ? a.outflow : b.outflow;
				l.flow *= part;
				float moved = l.moving * part * (dt / voxel);
				a.depth -= moved;
				b.depth += moved;
				float h = min(max(a.level, b.level), l.roof) - l.sill;
				float speed = l.flow / max(h, 0.05f) * 0.5f;
				if (direction == 0) { a.speedX += speed; b.speedX += speed; }
				else { a.speedZ += speed; b.speedZ += speed; }
			}
		}
	}
	foreach (c; 0 .. columnCount) {
		// the border of the world is connected to the ocean, small waves come in
		if (isSea[c]) s[c].depth = max(0, seaLevel + 0.07f * sinf(time * 1.1f + (c % sizeX) * 0.05f + (c / sizeX) * 0.03f) - s[c].bottom);
	}
	eachSpan((ref Span o, int i) {
		if (o.depth < 0) o.depth = 0;
		else if (o.depth < 0.02f) o.depth = max(0, o.depth - 0.0008f * dt); // seeps away
	});
}

// Every body has reported how much water it displaces with displace(). Only the change is a push for the water.
private void applyDisplacement() {
	eachSpan((ref Span s, int i) {
		if (s.displaced == 0 && s.displacing == 0) return;
		float change = clamp((s.displacing - s.displaced) * 0.15f, -0.1f, 0.1f);
		change = max(change, -s.depth);
		s.depth += change;
		s.displaced += change;
		if (abs(s.displaced) < 1e-5f && s.displacing == 0) s.displaced = 0;
		s.displacing = 0;
	});
}

// ---- reading and changing -----------------------------------------------------------------------

private Span* spanAt(int column, float y) {
	foreach (layer; 0 .. spanCount[column]) {
		Span* s = &spans[spanIndex(column, layer)];
		if (y < s.top + 0.1f && y > s.bottom - 0.4f) return s;
	}
	return null;
}

struct WaterState {
	bool wet;
	float level = 0; // of the surface above or below the point
	Vec3 velocity;
}

WaterState waterAt(Vec3 p) {
	WaterState r;
	if (p.x < 0 || p.z < 0 || p.x > worldX || p.z > worldZ) {
		r.wet = true;
		r.level = seaLevel + swell(p.x, p.z);
		return r;
	}
	float fx = clamp(p.x / voxel, 0, sizeX - 1.001f), fz = clamp(p.z / voxel, 0, sizeZ - 1.001f);
	int x = cast(int)fx, z = cast(int)fz;
	float u = fx - x, v = fz - z, total = 0, depth = 0;
	foreach (i; 0 .. 4) {
		float weight = (i & 1 ? u : 1 - u) * (i & 2 ? v : 1 - v);
		Span* s = spanAt((z + (i >> 1)) * sizeX + x + (i & 1), p.y);
		if (s is null || s.depth < dryDepth) continue;
		r.level += s.level * weight;
		depth += s.depth * weight;
		r.velocity += Vec3(s.speedX, 0, s.speedZ) * weight;
		total += weight;
	}
	if (total < 0.05f) return r;
	r.wet = true;
	r.level /= total;
	r.velocity *= 1 / total;
	if (r.level < seaLevel + 0.8f && r.level > seaLevel - 0.8f) r.level += swell(p.x, p.z) * swellPart(r.level, depth / total);
	return r;
}

// a body takes the place of this much water. Shared by the four columns around, so that nothing jumps when it moves
void displace(Vec3 p, float volume) {
	float fx = clamp(p.x / voxel, 0, sizeX - 1.001f), fz = clamp(p.z / voxel, 0, sizeZ - 1.001f);
	int x = cast(int)fx, z = cast(int)fz;
	float u = fx - x, v = fz - z;
	foreach (i; 0 .. 4) {
		Span* s = spanAt((z + (i >> 1)) * sizeX + x + (i & 1), p.y);
		if (s !is null && s.depth > 0.02f) s.displacing += volume * (i & 1 ? u : 1 - u) * (i & 2 ? v : 1 - v) / (voxel * voxel);
	}
}

// Adds (or removes, with a negative volume) water around a point. Returns the volume that really changed
float addWater(Vec3 p, float radius, float volume) {
	int r = max(1, cast(int)(radius / voxel + 0.5f)), n = 0;
	int cx = cast(int)(p.x / voxel + 0.5f), cz = cast(int)(p.z / voxel + 0.5f);
	float done = 0;
	foreach (pass; 0 .. 2) {
		foreach (z; max(cz - r, 0) .. min(cz + r + 1, sizeZ)) foreach (x; max(cx - r, 0) .. min(cx + r + 1, sizeX)) {
			if (square(x - cx) + square(z - cz) > r * r + 0.5f) continue;
			Span* s = spanAt(z * sizeX + x, p.y);
			if (s is null) continue;
			if (pass == 0) {
				n++;
				continue;
			}
			float change = max(volume / (n * voxel * voxel), -s.depth);
			s.depth += change;
			done += change * voxel * voxel;
		}
		if (n == 0) return 0;
	}
	return done;
}

// fills everything that is connected with the open air at the place, up to the level
void flood(float x, float z, float level, float radius = 1e6f) {
	if (anyDirty) updateLinks();
	List!int queue;
	bool[] seen = allocate!bool(columnCount * maxSpans);
	int c = columnAt(x, z), start = spanIndex(c, spanCount[c] - 1);
	queue.put(start);
	seen[start] = true;
	for (int i = 0; i < queue.length; i++) {
		int n = queue[i], column = n % columnCount;
		Span* s = &spans[n];
		if (s.bottom >= level || square(column % sizeX * voxel - x) + square(column / sizeX * voxel - z) > radius * radius) continue;
		s.depth = max(s.depth, level > s.top ? s.top - s.bottom + (level - s.top) / pressureSlope : level - s.bottom);
		void through(int first) {
			foreach (ref l; links.data[linkStart[first] .. linkStart[first + 1]]) {
				if ((l.a != n && l.b != n) || l.sill >= level) continue;
				int other = l.a == n ? l.b : l.a;
				if (seen[other]) continue;
				seen[other] = true;
				queue.put(other);
			}
		}
		through(column * 2);
		through(column * 2 + 1);
		if (column % sizeX > 0) through((column - 1) * 2);
		if (column >= sizeX) through((column - sizeX) * 2 + 1);
	}
	queue.free();
	free(seen.ptr);
}

// pushes water away from an explosion
void blastWater(Vec3 center, float radius) {
	foreach (ref l; links[]) {
		int ca = l.a % columnCount, cb = l.b % columnCount;
		Vec3 p = Vec3((ca % sizeX + cb % sizeX) * voxel * 0.5f, (spans[l.a].level + spans[l.b].level) * 0.5f, (ca / sizeX + cb / sizeX) * voxel * 0.5f);
		Vec3 o = p - center;
		float d = o.length;
		if (d > radius || d < 0.01f) continue;
		float push = (1 - d / radius) * 12 * min(max(spans[l.a].depth, spans[l.b].depth), 2);
		l.flow += (cb == ca + 1 ? o.x : o.z) / d * push;
	}
}

double totalWater() {
	double sum = 0;
	eachSpan((ref Span s, int i) { sum += s.depth; });
	return sum * voxel * voxel;
}

// ---- erosion --------------------------------------------------------------------------------------

// Fast water carries soft ground away and leaves it where it is slow. Works on a few rows of columns per call.
private __gshared float[] carried, worn; // meters of ground that are in the water / that were not applied yet
private __gshared int erosionRow;

void resetErosion() {
	if (carried.ptr is null) {
		carried = allocate!float(columnCount);
		worn = allocate!float(columnCount);
	}
	carried[] = 0;
	worn[] = 0;
}

void erode(float dt, int rows) {
	float time = dt * sizeZ / rows; // since the last visit
	int budget = 24; // changes of the terrain per call, chunks have to be meshed again after them
	foreach (n; 0 .. rows) {
		int z = erosionRow = (erosionRow + 1) % sizeZ;
		if (z == 0 || z == sizeZ - 1) continue;
		foreach (x; 1 .. sizeX - 1) {
			int c = z * sizeX + x;
			Span* s = &spans[spanIndex(c, spanCount[c] - 1)]; // only under the open sky
			if (s.depth < 0.03f) {
				worn[c] -= carried[c];
				carried[c] = 0;
			} else {
				float speed = sqrt(s.speedX * s.speedX + s.speedZ * s.speedZ);
				float capacity = 0.02f * max(0, speed - 1.2f) * min(s.depth, 0.5f);
				float change = (capacity - carried[c]) * min(time * 0.5f, 1);
				if (change > 0) {
					Ground g = groundAt(Vec3(x * voxel, s.bottom - 0.1f, z * voxel));
					change *= g == Ground.rock ? 0 : 1 / hardness[g];
				}
				worn[c] += change;
				carried[c] += change;
				// moves on with the water
				int dx = s.speedX > 0.1f ? 1 : s.speedX < -0.1f ? -1 : 0, dz = s.speedZ > 0.1f ? sizeX : s.speedZ < -0.1f ? -sizeX : 0;
				int next = abs(s.speedX) > abs(s.speedZ) ? c + dx : c + dz;
				float part = carried[c] * min(speed * time / voxel, 0.9f);
				carried[c] -= part;
				carried[next] += part;
			}
			if (abs(worn[c]) > 0.06f && budget > 0 && s.bottom > bedrock * voxel + 0.5f) {
				budget--;
				Ground kind = groundAt(Vec3(x * voxel, s.bottom - 0.1f, z * voxel));
				moveColumn(x, z, s.bottom, clamp(worn[c], -0.1f, 0.1f), kind == Ground.grass ? Ground.soil : kind == Ground.rock ? Ground.sand : kind);
				worn[c] -= clamp(worn[c], -0.1f, 0.1f);
			}
		}
	}
}

// ---- mesh ---------------------------------------------------------------------------------------------

private __gshared float[] shore; // for dry spans next to wet ones: the level there
private __gshared int[] vertexOf;
private __gshared ubyte[] wetLayers; // a bit for every span of a column

// The surface: a vertex at every wet column and at the dry ones next to it, where the surface ends in the ground.
// color: depth (12 m = 1), foam, velocity (-8 .. 8 m/s) in x and z
void meshWater(ref Mesh mesh) {
	mesh.clear();
	if (shore.ptr is null) {
		shore = allocate!float(columnCount * maxSpans);
		vertexOf = allocate!int(columnCount * maxSpans);
		wetLayers = allocate!ubyte(columnCount);
	}
	enum float visible = 0.012f;
	shore[] = -1;
	vertexOf[] = -1;
	wetLayers[] = 0;
	eachSpan((ref Span s, int i) {
		if (s.depth > visible) wetLayers.ptr[i % columnCount] |= 1 << (i / columnCount);
	});
	foreach (ref l; links[]) {
		const Span* a = spans.ptr + l.a;
		const Span* b = spans.ptr + l.b;
		bool wa = a.depth > visible, wb = b.depth > visible;
		if (wa == wb) continue;
		if (wa) shore[l.b] = max(shore[l.b], a.level);
		else shore[l.a] = max(shore[l.a], b.level);
	}
	uint waterColor(ref const Span s) {
		uint speed(float v) { return cast(uint)clamp(v * 16 + 128, 0, 255); }
		return cast(uint)min(s.depth * (255 / 12.0f), 255) | cast(uint)(s.foam * 255) << 8 | speed(s.speedX) << 16 | speed(s.speedZ) << 24;
	}
	int vertex(int i) {
		if (vertexOf.ptr[i] >= 0) return vertexOf.ptr[i];
		const Span* s = spans.ptr + i;
		int c = i % columnCount;
		bool wet = s.depth > visible;
		float y = wet ? min(s.level, s.top) : min(s.bottom - 0.03f, shore[i]);
		vertexOf.ptr[i] = mesh.vertices.length;
		mesh.vertices.put(Vertex(Vec3(c % sizeX * voxel, y, c / sizeX * voxel), Vec3(0, 0, 0), wet ? waterColor(*s) : 0x80800000));
		return vertexOf.ptr[i];
	}
	void triangle(int a, int b, int c) {
		mesh.indices.put(a);
		mesh.indices.put(b);
		mesh.indices.put(c);
		Vertex* v = mesh.vertices.data;
		Vec3 n = cross(v[b].position - v[a].position, v[c].position - v[a].position);
		v[a].normal += n;
		v[b].normal += n;
		v[c].normal += n;
	}
	foreach (z; 0 .. sizeZ - 1) foreach (x; 0 .. sizeX - 1) {
		int first = z * sizeX + x;
		int[4] corner = [first, first + 1, first + sizeX + 1, first + sizeX];
		uint wet = wetLayers.ptr[first] | wetLayers.ptr[first + 1] | wetLayers.ptr[first + sizeX] | wetLayers.ptr[first + sizeX + 1];
		if (wet == 0) continue;
		uint[4] used = 0;
		int[4] v = void;
		if ((spanCount.ptr[first] | spanCount.ptr[first + 1] | spanCount.ptr[first + sizeX] | spanCount.ptr[first + sizeX + 1]) == 1
			&& (wetLayers.ptr[first] & wetLayers.ptr[first + 1] & wetLayers.ptr[first + sizeX] & wetLayers.ptr[first + sizeX + 1])) {
			// the usual case: open water without anything below
			foreach (m; 0 .. 4) v[m] = vertex(corner[m]);
			triangle(v[0], v[3], v[2]);
			triangle(v[0], v[2], v[1]);
			continue;
		}
		foreach (k; 0 .. 4) foreach (i; 0 .. spanCount[corner[k]]) {
			const Span* seed = &spans[spanIndex(corner[k], i)];
			if (seed.depth <= visible || (used[k] >> i & 1)) continue;
			foreach (m; 0 .. 4) {
				// the span with the largest common opening
				int best = -1;
				float most = 0.05f;
				if (m == k) best = i;
				else foreach (j; 0 .. spanCount[corner[m]]) {
					const Span* o = &spans[spanIndex(corner[m], j)];
					float common = min(min(o.top, seed.top), seed.level + 1) - max(o.bottom, seed.bottom);
					if (common > most) { most = common; best = j; }
				}
				int o = spanIndex(corner[m], best);
				if (best >= 0 && (spans[o].depth > visible || shore[o] >= 0)) {
					used[m] |= 1 << best;
					v[m] = vertex(o);
				} else {
					// a wall: the surface goes on inside of it
					v[m] = mesh.vertices.length;
					mesh.vertices.put(Vertex(Vec3(corner[m] % sizeX * voxel, min(seed.level, seed.top), corner[m] / sizeX * voxel), Vec3(0, 0, 0), waterColor(*seed)));
				}
			}
			triangle(v[0], v[3], v[2]);
			triangle(v[0], v[2], v[1]);
		}
	}
	foreach (ref v; mesh.vertices[]) v.normal = normalize(v.normal);
}

// The ocean around the world, it does not change. The cells get larger with the distance.
void meshOcean(ref Mesh mesh) {
	mesh.clear();
	__gshared List!float[2] lines;
	foreach (k; 0 .. 2) {
		lines[k].clear();
		int inside = k == 0 ? sizeX : sizeZ;
		enum int rings = 44;
		float distance(int i) { return voxel * (i * 1.0f + exp2(i * 0.24f) - 1); }
		foreach_reverse (i; 1 .. rings) lines[k].put(-distance(i));
		foreach (i; 0 .. inside) lines[k].put(i * voxel);
		foreach (i; 1 .. rings) lines[k].put((inside - 1) * voxel + distance(i));
	}
	int w = lines[0].length, h = lines[1].length;
	foreach (z; 0 .. h) foreach (x; 0 .. w) mesh.vertices.put(Vertex(Vec3(lines[0][x], seaLevel, lines[1][z]), Vec3(0, 0, 0), 0x808000ff));
	foreach (z; 0 .. h - 1) foreach (x; 0 .. w - 1) {
		float mx = (lines[0][x] + lines[0][x + 1]) / 2, mz = (lines[1][z] + lines[1][z + 1]) / 2;
		if (mx > 0 && mz > 0 && mx < worldX && mz < worldZ) continue;
		uint a = z * w + x;
		uint[6] corners = [a, a + w, a + w + 1, a, a + w + 1, a + 1];
		foreach (c; corners) mesh.indices.put(c);
	}
}
extern(C) private double exp2(double);
private float exp2(float x) { return cast(float)exp2(cast(double)x); }
