module mc.rails;

// Rails: which shape they take and how a minecart moves on them. Works on the world only, the server applies
// the changes (mechanics.d) and moves the carts (entities.d).

import utils;
import mc.world;
import mc.models : railShape, hasCollision;
import mc.redstone : Change;
import core.stdc.math : sinf, cosf, sqrtf, floorf, fabsf, atan2f, expf;

// north, east, south, west
static immutable int[2][4] compass = [[0, -1], [1, 0], [0, 1], [-1, 0]];

// one end of a rail: the side of the block it leads to and whether it is a block higher there
struct RailEnd {
	int direction; // index into compass
	bool raised;
}

// the two ends of every shape (see railShape in models.d)
RailEnd[2] railEnds(ubyte rail) {
	static immutable RailEnd[2][10] ends = [
		[RailEnd(0), RailEnd(2)], [RailEnd(3), RailEnd(1)],
		[RailEnd(3), RailEnd(1, true)], [RailEnd(1), RailEnd(3, true)], [RailEnd(2), RailEnd(0, true)], [RailEnd(0), RailEnd(2, true)],
		[RailEnd(2), RailEnd(1)], [RailEnd(2), RailEnd(3)], [RailEnd(0), RailEnd(3)], [RailEnd(0), RailEnd(1)],
	];
	RailEnd[2] e = ends[railShape(rail)];
	return e;
}

private ubyte makeRail(ubyte like, int shape) {
	int first = railIsOn(like) ? Block.poweredRailOnNorthSouth : isPoweredRail(like) ? Block.poweredRailNorthSouth : Block.railNorthSouth;
	return cast(ubyte) (first + shape);
}

// the rail next to (x, y, z), it can be a block higher or lower. False if there is none
private bool railBeside(ref World world, int x, int y, int z, int direction, ref int ny) {
	static immutable int[3] offsets = [0, 1, -1];
	foreach (dy; offsets) {
		if (isRail(world.getBlock(x + compass[direction][0], y + dy, z + compass[direction][1]))) {
			ny = y + dy;
			return true;
		}
	}
	return false;
}

// does the rail have an end on this side
private bool leadsTo(ubyte rail, int direction) {
	auto e = railEnds(rail);
	return e[0].direction == direction || e[1].direction == direction;
}

// the sides on which the rail at (x, y, z) is connected to another one that leads back
private int linkedSides(ref World world, int x, int y, int z, ref int[2] sides) {
	int n = 0;
	foreach (e; railEnds(world.getBlock(x, y, z))) {
		int ny;
		if (!railBeside(world, x, y, z, e.direction, ny)) continue;
		if (leadsTo(world.getBlock(x + compass[e.direction][0], ny, z + compass[e.direction][1]), (e.direction + 2) & 3)) sides[n++] = e.direction;
	}
	return n;
}

// a shape that connects the marked sides, up: the neighbour there is a block higher. fallback: 0 or 1, the
// axis if there is no side
private int shapeFor(bool[4] side, bool[4] up, bool curves, int fallback) {
	bool northSouth = side[0] || side[2], eastWest = side[1] || side[3];
	if (northSouth && eastWest && curves) {
		if (side[2] && side[1]) return 6;
		if (side[2] && side[3]) return 7;
		if (side[0] && side[3]) return 8;
		return 9;
	}
	int axis = northSouth && eastWest ? fallback : northSouth ? 0 : eastWest ? 1 : fallback;
	if (axis == 0) return side[0] && up[0] ? 4 : side[2] && up[2] ? 5 : 0;
	return side[1] && up[1] ? 2 : side[3] && up[3] ? 3 : 1;
}

// What placing the rail at (x, y, z) changes: it takes the shape that connects it to the rails around it, and
// those turn towards it if they have a free end
void placeRail(ref World world, int x, int y, int z, ubyte rail, ref Vector!Change changes) {
	void put(int px, int py, int pz, ubyte b) {
		changes.resize(changes.length + 1);
		changes[changes.length - 1] = Change(px, py, pz, b);
	}
	bool[4] side, up;
	int[4] height;
	foreach (d; 0 .. 4) {
		int ny;
		if (!railBeside(world, x, y, z, d, ny)) continue;
		int nx = x + compass[d][0], nz = z + compass[d][1];
		int[2] sides;
		bool leads = leadsTo(world.getBlock(nx, ny, nz), (d + 2) & 3);
		if (!leads && linkedSides(world, nx, ny, nz, sides) >= 2) continue; // has two neighbours already
		side[d] = true;
		up[d] = ny > y;
		height[d] = ny;
	}
	int preferred = railShape(rail) == 1 ? 1 : 0;
	ubyte placed = makeRail(rail, shapeFor(side, up, !isPoweredRail(rail), preferred));
	put(x, y, z, placed);
	foreach (e; railEnds(placed)) {
		int d = e.direction, back = (d + 2) & 3;
		if (!side[d]) continue;
		int nx = x + compass[d][0], ny = height[d], nz = z + compass[d][1];
		ubyte old = world.getBlock(nx, ny, nz);
		bool[4] s, u;
		int[2] sides;
		foreach (link; sides[0 .. linkedSides(world, nx, ny, nz, sides)]) {
			int h;
			railBeside(world, nx, ny, nz, link, h);
			s[link] = true;
			u[link] = h > ny;
		}
		bool curves = !isPoweredRail(old);
		// a powered rail cannot turn when it is connected on its other axis
		if (!curves && (s[(back + 1) & 3] || s[(back + 3) & 3])) continue;
		s[back] = true;
		u[back] = y > ny;
		ubyte turned = makeRail(old, shapeFor(s, u, curves, back & 1));
		if (turned != old) put(nx, ny, nz, turned);
	}
}

// the rail that follows at one end (0 or 1), false if the track ends there
bool nextRail(ref World world, int x, int y, int z, int end, ref int nx, ref int ny, ref int nz) {
	ubyte rail = world.getBlock(x, y, z);
	if (!isRail(rail)) return false;
	RailEnd e = railEnds(rail)[end];
	nx = x + compass[e.direction][0];
	nz = z + compass[e.direction][1];
	int level = y + (e.raised ? 1 : 0);
	// on the same level, or one that goes up towards here from below
	foreach (dy; 0 .. 2) {
		ny = level - dy;
		ubyte next = world.getBlock(nx, ny, nz);
		if (!isRail(next)) continue;
		foreach (other; railEnds(next)) {
			if (other.direction == ((e.direction + 2) & 3) && other.raised == (dy == 1)) return true;
		}
	}
	return false;
}

// ---- movement ----

enum float maxCartSpeed = 8;
private enum float railTop = 0.10f; // the wheels stand a bit above the ground

// position on a rail: which one, how far along (0 .. 1 from its first to its second end)
struct Track {
	int x, y, z;
	float at = 0.5f;
}

private float lengthOf(ubyte rail) {
	int shape = railShape(rail);
	return shape >= 6 ? 0.7854f : shape >= 2 ? 1.41421f : 1;
}

// where that is in the world, and the direction towards the second end
void trackPosition(ref World world, ref const Track t, ref float[3] position, ref float[3] direction) {
	ubyte rail = world.getBlock(t.x, t.y, t.z);
	RailEnd[2] e = railEnds(rail);
	float[2][2] p;
	foreach (i; 0 .. 2) {
		p[i][0] = 0.5f * compass[e[i].direction][0];
		p[i][1] = 0.5f * compass[e[i].direction][1];
	}
	float[2] at, d;
	if (railShape(rail) >= 6) {
		// quarter circle around the corner between the two ends
		float a = t.at * 1.5707963f, s = sinf(a), c = cosf(a);
		foreach (i; 0 .. 2) {
			float corner = p[0][i] + p[1][i];
			at[i] = corner - p[1][i] * c - p[0][i] * s;
			d[i] = 2 * (p[1][i] * s - p[0][i] * c);
		}
	} else {
		foreach (i; 0 .. 2) {
			at[i] = p[0][i] + (p[1][i] - p[0][i]) * t.at;
			d[i] = p[1][i] - p[0][i];
		}
	}
	float rise = e[1].raised ? 1 : 0; // only second ends are raised
	position = [t.x + 0.5f + at[0], t.y + railTop + rise * t.at, t.z + 0.5f + at[1]];
	float k = rise > 0 ? 0.70711f : 1;
	direction = [d[0] * k, rise * k, d[1] * k];
}

// the place on the rail in the block (x, y, z) that is closest to a position
Track trackAt(ref World world, int x, int y, int z, float px, float pz) {
	Track best = Track(x, y, z);
	float distance = 1e9f;
	foreach (i; 0 .. 17) {
		Track t = Track(x, y, z, i / 16.0f);
		float[3] p, d;
		trackPosition(world, t, p, d);
		float dx = p[0] - px, dz = p[2] - pz;
		if (dx * dx + dz * dz >= distance) continue;
		distance = dx * dx + dz * dz;
		best = t;
	}
	return best;
}

// Moves a cart along the track. speed: blocks per second towards the second end of the rail it is on, the sign
// changes when the next rail is laid the other way around. push: acceleration from a passenger, in the same
// direction. False if the track ended: the cart is at its end and rolls on without rails
bool followTrack(ref World world, ref Track t, ref float speed, float push, bool occupied, float dt) {
	ubyte rail = world.getBlock(t.x, t.y, t.z);
	if (railEnds(rail)[1].raised) speed -= 5.0f * dt;
	speed += push * dt;
	if (isPoweredRail(rail)) {
		if (railIsOn(rail)) {
			if (fabsf(speed) > 0.05f) {
				speed += (speed > 0 ? 10.0f : -10.0f) * dt;
			} else {
				// at the end of the track it starts away from the block that is there
				int nx, ny, nz;
				bool[2] open = [nextRail(world, t.x, t.y, t.z, 0, nx, ny, nz), nextRail(world, t.x, t.y, t.z, 1, nx, ny, nz)];
				if (open[0] != open[1]) speed = open[1] ? 1.0f : -1.0f;
			}
		} else {
			// the brake
			speed *= expf(-9 * dt);
			if (fabsf(speed) < 0.15f) speed = 0;
		}
	}
	speed *= expf((occupied ? -0.06f : -0.25f) * dt);
	if (speed > maxCartSpeed) speed = maxCartSpeed;
	if (speed < -maxCartSpeed) speed = -maxCartSpeed;
	if (fabsf(speed) < 0.02f && !railEnds(rail)[1].raised) speed = 0;

	float left = speed * dt; // blocks to go
	foreach (step; 0 .. 8) {
		rail = world.getBlock(t.x, t.y, t.z);
		float length = lengthOf(rail);
		float target = t.at + left / length;
		if (target >= 0 && target <= 1) {
			t.at = target;
			return true;
		}
		int end = target > 1 ? 1 : 0;
		left = (target > 1 ? target - 1 : target) * length;
		t.at = end;
		int nx, ny, nz;
		if (!nextRail(world, t.x, t.y, t.z, end, nx, ny, nz)) {
			// against a wall
			RailEnd e = railEnds(rail)[end];
			int wx = t.x + compass[e.direction][0], wz = t.z + compass[e.direction][1];
			if (e.raised || hasCollision(world.getBlock(wx, t.y, wz)) || isRail(world.getBlock(wx, t.y, wz))) {
				t.at = end ? 0.98f : 0.02f;
				speed = 0;
				return true;
			}
			return false;
		}
		int back = (railEnds(rail)[end].direction + 2) & 3;
		t = Track(nx, ny, nz);
		bool enterSecond = railEnds(world.getBlock(nx, ny, nz))[1].direction == back;
		t.at = enterSecond ? 1 : 0;
		// going in the direction of the second end if it entered at the first
		float forward = enterSecond ? -1 : 1;
		left = fabsf(left) * forward;
		speed = fabsf(speed) * forward;
	}
	return true;
}
