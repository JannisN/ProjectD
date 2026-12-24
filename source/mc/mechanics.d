module mc.mechanics;

// What pistons, doors and tnt do to the world. The functions only compute the changes, the caller applies
// them in the order given (server.d), so this can be used and tested on its own.

import functions;
import utils;
import mc.world;
import mc.redstone : Change;
import mc.rails : placeRail;
import mc.models : hasCollision;

enum int pushLimit = 12; // blocks a piston can move
enum float blastRadius = 3.6f;

private void put(ref Vector!Change changes, int x, int y, int z, ubyte block) {
	changes.resize(changes.length + 1);
	changes[changes.length - 1] = Change(x, y, z, block);
}

// is moved along by a piston
private bool pushable(ubyte b) {
	if (b == Block.lamp || b == Block.redstoneBlock || b == Block.redstoneLampOff || b == Block.redstoneLampOn || b == Block.tnt || isPiston(b)) return true;
	if (b == Block.glass || b == Block.pumpkin || b == Block.jackOLantern || isSlab(b) || isStairs(b)) return true;
	return isOpaqueCube(b) && b != Block.obsidian && b != Block.lava;
}

// sand and the like can drop into these (what stands there breaks)
bool givesWay(ubyte b) {
	return breaksWhenPushed(b);
}

// is in the way of nothing: it is replaced when something is pushed into its place
private bool breaksWhenPushed(ubyte b) {
	return b == Block.air || isFluid(b) || needsGround(b) || (b >= Block.leverOff && b <= Block.wireOn) || b == Block.inverterOn || b == Block.inverterOff || b == Block.cobweb;
}

// extends the retracted piston at (x, y, z), false if something is in the way
bool extendPiston(ref World world, int x, int y, int z, ref Vector!Change changes) {
	ubyte piston = world.getBlock(x, y, z);
	if (!isPiston(piston)) return false;
	int f = pistonFacing(piston);
	int dx = directions[f][0], dy = directions[f][1], dz = directions[f][2];
	// how many blocks are in a row in front of the piston
	int n = 0;
	while (true) {
		int cx = x + dx * (n + 1), cy = y + dy * (n + 1), cz = z + dz * (n + 1);
		if (cy < 0 || cy >= chunkHeight) return false;
		ubyte b = world.getBlock(cx, cy, cz);
		if (breaksWhenPushed(b)) break;
		if (!pushable(b) || n == pushLimit) return false;
		n++;
	}
	// the farthest block moves first
	for (int i = n; i >= 1; i--) {
		put(changes, x + dx * (i + 1), y + dy * (i + 1), z + dz * (i + 1), world.getBlock(x + dx * i, y + dy * i, z + dz * i));
	}
	put(changes, x + dx, y + dy, z + dz, pistonBlock(PistonPart.head, f, isStickyPiston(piston)));
	put(changes, x, y, z, pistonBlock(PistonPart.extended, f, isStickyPiston(piston)));
	return true;
}

void retractPiston(ref World world, int x, int y, int z, ref Vector!Change changes) {
	ubyte piston = world.getBlock(x, y, z);
	if (!isPistonOn(piston)) return;
	int f = pistonFacing(piston);
	int hx = x + directions[f][0], hy = y + directions[f][1], hz = z + directions[f][2];
	bool sticky = isStickyPiston(piston);
	put(changes, x, y, z, pistonBlock(PistonPart.base, f, sticky));
	if (world.getBlock(hx, hy, hz) != pistonBlock(PistonPart.head, f, sticky)) return;
	// a sticky piston pulls the block in front of its head back
	int fx = hx + directions[f][0], fy = hy + directions[f][1], fz = hz + directions[f][2];
	ubyte front = world.getBlock(fx, fy, fz);
	if (sticky && fy >= 0 && fy < chunkHeight && pushable(front) && !breaksWhenPushed(front)) {
		put(changes, hx, hy, hz, front);
		put(changes, fx, fy, fz, Block.air);
	} else {
		put(changes, hx, hy, hz, Block.air);
	}
}

// opens or closes both halves of the door that contains (x, y, z)
void setDoor(ref World world, int x, int y, int z, bool open, ref Vector!Change changes) {
	ubyte b = world.getBlock(x, y, z);
	if (!isDoor(b) || doorOpen(b) == open) return;
	int lower = doorUpper(b) ? y - 1 : y;
	foreach (half; 0 .. 2) {
		ubyte h = world.getBlock(x, lower + half, z);
		if (isDoor(h)) put(changes, x, lower + half, z, makeDoor(doorFacing(h), open, half == 1));
	}
}

// Everything that changing one block causes: the other half of a door or piston appears or disappears, rails
// connect. The first change is the block itself.
// false: the block cannot be placed there
bool edit(ref World world, int x, int y, int z, ubyte block, ref Vector!Change changes) {
	ubyte old = world.getBlock(x, y, z);
	if (isDoor(block) && !doorUpper(block) && !isDoor(old)) {
		if (y + 1 >= chunkHeight) return false;
		ubyte above = world.getBlock(x, y + 1, z);
		if (!isReplaceable(above)) return false;
	}
	int[3] partner(ubyte bed) {
		int side = bedPartner(bed);
		return [x + sideSteps[side][0], y, z + sideSteps[side][1]];
	}
	bool newBed = isBed(block) && !isBedHead(block) && !isBed(old);
	if (newBed) {
		// the other half needs room and ground too
		int[3] p = partner(block);
		if (!isReplaceable(world.getBlock(p[0], p[1], p[2])) || !hasCollision(world.getBlock(p[0], p[1] - 1, p[2]))) return false;
	}
	if (isRail(block)) placeRail(world, x, y, z, block, changes);
	else put(changes, x, y, z, block);
	// remove what belonged to the old block
	if (isDoor(old) && !isDoor(block)) {
		int other = doorUpper(old) ? y - 1 : y + 1;
		if (isDoor(world.getBlock(x, other, z))) put(changes, x, other, z, Block.air);
	}
	if (isPistonOn(old) && !isPistonOn(block)) {
		int f = pistonFacing(old);
		int hx = x + directions[f][0], hy = y + directions[f][1], hz = z + directions[f][2];
		if (world.getBlock(hx, hy, hz) == pistonBlock(PistonPart.head, f, isStickyPiston(old))) put(changes, hx, hy, hz, Block.air);
	}
	if (isPistonHead(old) && !isPistonHead(block)) {
		int f = pistonFacing(old);
		int bx = x - directions[f][0], by = y - directions[f][1], bz = z - directions[f][2];
		if (world.getBlock(bx, by, bz) == pistonBlock(PistonPart.extended, f, isStickyPiston(old))) put(changes, bx, by, bz, Block.air);
	}
	if (isBed(old) && !isBed(block)) {
		int[3] p = partner(old);
		ubyte other = world.getBlock(p[0], p[1], p[2]);
		if (isBed(other) && isBedHead(other) != isBedHead(old) && sideOf(other) == sideOf(old)) put(changes, p[0], p[1], p[2], Block.air);
	}
	if (newBed) {
		int[3] p = partner(block);
		put(changes, p[0], p[1], p[2], cast(ubyte) (Block.bedHeadNorth + sideOf(block)));
	}
	// add the other half of a new door
	if (isDoor(block) && !doorUpper(block) && !isDoor(old)) put(changes, x, y + 1, z, makeDoor(doorFacing(block), doorOpen(block), true));
	return true;
}

// Destroys what is around the tnt at (x, y, z). Water, lava, obsidian and the bottom of the world stay, other tnt is
// returned in chain: it gets lit instead. Other halves of doors and pistons are handled by edit()
void explode(ref World world, int x, int y, int z, ref Vector!Change destroyed, ref Vector!Change chain) {
	int r = cast(int) blastRadius + 1;
	foreach (dy; -r .. r + 1) {
		foreach (dz; -r .. r + 1) {
			foreach (dx; -r .. r + 1) {
				int bx = x + dx, by = y + dy, bz = z + dz;
				if (by < 1 || by >= chunkHeight) continue;
				// a ragged edge
				float limit = blastRadius - (hash2(bx * 31 + by, bz, 99) % 100) / 120.0f;
				if (dx * dx + dy * dy + dz * dz > limit * limit) continue;
				ubyte b = world.getBlock(bx, by, bz);
				if (b == Block.air || isFluid(b) || b == Block.obsidian) continue;
				if (b == Block.tnt) put(chain, bx, by, bz, b);
				else put(destroyed, bx, by, bz, Block.air);
			}
		}
	}
}
