module sandbox.demo;

// Scripts that play the game without a player, to test it and to make pictures of it: SANDBOX_DEMO=name

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.structures;
import sandbox.terrain;
import sandbox.water;
import sandbox.simulation;
import sandbox.game;
import core.stdc.string : strcmp;
import core.stdc.stdlib : getenv;
import core.stdc.stdio : sscanf;

private bool same(const(char)* a, const(char)* b) { return strcmp(a, b) == 0; }

private void lookFrom(ref Game game, Vec3 eye, Vec3 target) {
	Vec3 d = normalize(target - eye);
	game.player.flying = true;
	game.player.position = game.player.lastPosition = eye - Vec3(0, 1.65f, 0);
	game.player.velocity = Vec3(0, 0, 0);
	game.player.pitch = asin(d.y);
	game.player.yaw = atan2(-d.x, -d.z);
}
extern(C) private double asin(double);
extern(C) private double atan2(double, double);
private float asin(float x) { return cast(float)asin(cast(double)x); }
private float atan2(float y, float x) { return cast(float)atan2(cast(double)y, cast(double)x); }

// a piece at a place in the coordinates of the structure. Returns the index of the structure
int put(int structure, Vec3 origin, int piece, Vec3 center, int yaw, Material material, bool fixed = true) {
	Placement p;
	p.visible = p.valid = true;
	p.fixed = fixed;
	p.index = structure;
	p.position = structure >= 0 ? bodies[structure].toWorld(Vec3(0, 0, 0)) : origin;
	if (structure >= 0) p.rotation = bodies[structure].rotation;
	p.part.shape = pieces[piece].shape;
	p.part.half = pieces[piece].half;
	p.part.material = material;
	p.part.rotation = pieceRotation(yaw, 0);
	p.part.center = center;
	Body probe;
	probe.position = p.position;
	probe.rotation = p.rotation;
	p.part.anchored = fixed && stuckInGround(probe, p.part);
	return place(p);
}

int buildHouse(Vec3 at) {
	flatten(at, 6, 1, Ground.grass);
	reactToEdits();
	int s = -1;
	foreach (k; 0 .. 2) foreach (floor_; 0 .. 2) {
		float y = 1 + floor_ * 2.25f;
		foreach (i; 0 .. 2) {
			s = put(s, at, 2, Vec3(i * 2 - 1, y, k * 4 - 2.0f), 0, floor_ ? Material.wood : Material.stone);
			if (i == 1 || k == 1 || floor_) s = put(s, at, 2, Vec3(k * 4 - 2.0f, y, i * 2 - 1), 1, floor_ ? Material.wood : Material.stone);
		}
	}
	// (the floors lie on the walls below)
	foreach (floor_; 1 .. 3) foreach (x; 0 .. 2) foreach (z; 0 .. 2) s = put(s, at, 3, Vec3(x * 2 - 1, floor_ * 2.25f - 0.125f, z * 2 - 1), 0, Material.wood);
	return s;
}

// returns the number of steps, -1 if there is no demo with this name
int prepareDemo(const(char)* name, ref Game game) {
	Vec3 spawn = game.player.position;
	if (same(name, "start")) return 240;
	if (same(name, "island")) {
		lookFrom(game, Vec3(20, 48, 125), Vec3(68, 14, 58));
		return 600;
	}
	if (same(name, "wood") || same(name, "fall")) {
		// below the first tree that is large enough
		foreach (ref b; bodies[]) {
			if (!b.used || !b.fixed || b.parts.length < 6 || b.parts[0].half.x < 0.22f) continue;
			Vec3 at = b.toWorld(Vec3(0, 0.6f, 0));
			lookFrom(game, at + Vec3(-5, same(name, "wood") ? 1.4f : 4, 7), at + Vec3(0, 2.6f, 0));
			return same(name, "wood") ? 60 : 330;
		}
	}
	if (same(name, "look")) {
		// from where, to where, steps
		Vec3 eye, target;
		int steps = 480;
		const(char)* at = getenv("SANDBOX_LOOK");
		if (at !is null) sscanf(at, "%f %f %f %f %f %f %d", &eye.x, &eye.y, &eye.z, &target.x, &target.y, &target.z, &steps);
		lookFrom(game, eye, target);
		return steps;
	}
	if (same(name, "waterfall")) {
		lookFrom(game, Vec3(20.5f, 16.0f, 51.5f), Vec3(31, 13.7f, 52.6f));
		return 900;
	}
	if (same(name, "diving")) {
		foreach (i; 0 .. 12) game.spawnObject(i % 9 == 8 ? 0 : i % 9, Vec3(lakeCenter.x - 3 + (i % 4) * 2.2f, 19 + i * 0.5f, lakeCenter.z - 3 + (i % 3) * 2));
		lookFrom(game, Vec3(56, 14.2f, 72), Vec3(51, 14.6f, 64));
		return 300;
	}
	if (same(name, "shore")) {
		lookFrom(game, Vec3(57, lakeLevel + 1.7f, 80), Vec3(52, lakeLevel - 0.3f, 74));
		return 240;
	}
	if (same(name, "brook")) {
		lookFrom(game, Vec3(66, heightAt(66, 66) + 2.2f, 66), Vec3(73, heightAt(73, 57), 57));
		return 900;
	}
	if (same(name, "pour")) {
		lookFrom(game, Vec3(64, heightAt(64, 92) + 2.5f, 92), Vec3(60, heightAt(60, 86), 86));
		return 200;
	}
	if (same(name, "beach")) {
		lookFrom(game, Vec3(66, 15.2f, 116.5f), Vec3(100, 11.5f, 108));
		return 300;
	}
	if (same(name, "meadow")) {
		lookFrom(game, Vec3(70, heightAt(70, 78) + 1.3f, 78), Vec3(88, 24, 48));
		return 120;
	}
	if (same(name, "sand") || same(name, "sinkhole")) {
		lookFrom(game, Vec3(68, spawn.y + 5, 96), Vec3(60, spawn.y + 0.5f, 82));
		return same(name, "sand") ? 480 : 500;
	}
	if (same(name, "tunnel")) {
		lookFrom(game, Vec3(55, 21.5f, 33), Vec3(66, 20.5f, 34));
		return 120;
	}
	if (same(name, "house") || same(name, "bomb")) {
		buildHouse(Vec3(60, spawn.y, 82));
		lookFrom(game, Vec3(68, spawn.y + 5, 92), Vec3(60, spawn.y + 1.5f, 82));
		return same(name, "house") ? 120 : 260;
	}
	if (same(name, "objects")) {
		foreach (i; 0 .. 60) game.spawnObject(i % 9 == 8 ? 0 : i % 9, Vec3(lakeCenter.x - 6 + (i % 6) * 2.2f, 20 + i * 0.5f, lakeCenter.z + 1 + (i % 5) * 2));
		lookFrom(game, Vec3(56, 21.5f, 84), Vec3(52, 16, 68));
		return 480;
	}
	if (same(name, "dam") || same(name, "flood")) {
		// a channel from the lake to the sea, closed by a dam
		foreach (i; 0 .. 60) foreach (k; 0 .. 3) carve(Vec3(46 - i * 0.5f, 17.2f + k * 1.2f, 72), 2.4f);
		int s = -1;
		foreach (i; 0 .. 2) s = put(s, Vec3(32, 16, 72), 8, Vec3(0, 0, i * 4 - 2.0f), 1, Material.stone);
		reactToEdits();
		lookFrom(game, Vec3(22, 22, 80), Vec3(33, 16, 72));
		return same(name, "dam") ? 420 : 520;
	}
	if (same(name, "player")) return 1500;
	return -1;
}

// what the player does in this step
Input demoStep(const(char)* name, ref Game game, int i) {
	Input input;
	if (same(name, "bomb") && i == 30) explode(Vec3(62.5f, game.player.position.y - 2, 83), 7);
	if (same(name, "flood") && i == 420) explode(Vec3(31, 15.5f, 72), 7);
	if (same(name, "sand") && i < 240 && i % 12 == 0) deposit(Vec3(60, min(heightAt(60, 82), 26) + 0.6f, 82), 0.9f, Ground.sand);
	if (same(name, "fall") && i == 30) {
		// digs below the tree
		foreach (ref b; bodies[]) if (b.used && b.fixed && b.parts.length >= 6 && b.parts[0].half.x >= 0.22f) {
			Vec3 foot = b.toWorld(Vec3(0, 0, 0));
			carve(foot + Vec3(0.4f, -0.2f, 0.3f), 1.5f);
			break;
		}
	}
	if (same(name, "pour")) addWater(Vec3(60, heightAt(60, 86) + 0.2f, 86), 1, 0.05f);
	if (same(name, "sinkhole") && i == 60) {
		float y = heightAt(60, 82) - 2.8f;
		foreach (x; 0 .. 7) foreach (z; 0 .. 7) carve(Vec3(55.5f + x * 1.5f, y, 77.5f + z * 1.5f), 1.8f);
	}
	if (same(name, "player")) {
		// uses every tool like a player does
		int second = i / 60, frame = i % 60;
		input.tool = min(second / 3, toolCount - 1);
		game.player.pitch = -0.45f;
		game.player.yaw += 0.004f;
		input.left = second % 3 < 2;
		input.leftPressed = input.left && frame % 20 == 0;
		input.right = second % 3 == 2;
		input.rightPressed = input.right && frame == 0;
		if (frame == 10) input.variant = 1;
		if (frame == 30) input.material = true;
		if (second > 21) {
			input = Input.init;
			input.tool = Tool.build;
			input.move.forward = 1;
			input.move.jump = frame < 5;
		}
	}
	return input;
}
