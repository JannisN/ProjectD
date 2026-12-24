module mc.growth;

// What grows on its own: wheat on farmland, and saplings that become trees. The server calls growAround() for the
// places around the players, everywhere else nothing happens. Only computes the changes, like mechanics.d.

import utils;
import mc.world;
import mc.terrain : shapeTree, TreeKind;
import mc.redstone : Change;

private enum int around = 4; // chunks around a player
private enum int perChunk = 24; // blocks that are looked at in one step, chosen by chance

private void put(ref Vector!Change changes, int x, int y, int z, ubyte block) {
	changes.resize(changes.length + 1);
	changes[changes.length - 1] = Change(x, y, z, block);
}

// one step (10 per second) for the chunks around (x, z), a block has its turn about every 70 seconds
void growAround(ref World world, int x, int z, uint seed, scope uint delegate() random, ref Vector!Change changes) {
	int pcx = floorDiv(x, chunkSize), pcz = floorDiv(z, chunkSize);
	foreach (cz; pcz - around .. pcz + around + 1) {
		foreach (cx; pcx - around .. pcx + around + 1) {
			Chunk* c = world.find(cx, cz);
			if (c is null) continue;
			foreach (i; 0 .. perChunk) {
				uint at = random() % chunkVolume;
				ubyte b = c.blocks[at];
				if (!isCrop(b) && !isSapling(b)) continue;
				int bx = cx * chunkSize + at % chunkSize, bz = cz * chunkSize + at / chunkSize % chunkSize, by = at / (chunkSize * chunkSize);
				uint r = random() % 100;
				// wheat is much faster close to water, a tree takes a few minutes
				if (isCrop(b) ? r < (waterNear(world, bx, by - 1, bz) ? 90 : 30) : r < 30) grow(world, bx, by, bz, seed, random(), changes);
			}
		}
	}
}

bool waterNear(ref World world, int x, int y, int z) {
	foreach (dy; 0 .. 2) {
		foreach (dz; -4 .. 5) {
			foreach (dx; -4 .. 5) {
				if (world.getBlock(x + dx, y + dy, z + dz) == Block.water) return true;
			}
		}
	}
	return false;
}

// the next stage of the plant at (x, y, z). False if there is none, or no room and no light
bool grow(ref World world, int x, int y, int z, uint seed, uint random, ref Vector!Change changes) {
	ubyte b = world.getBlock(x, y, z);
	if (isCrop(b)) {
		if (b == Block.wheatRipe || !bright(world, x, y, z)) return false;
		put(changes, x, y, z, cast(ubyte) (b + 1));
		return true;
	}
	if (!isSapling(b) || !bright(world, x, y, z)) return false;
	TreeKind kind = b == Block.birchSapling ? TreeKind.birch : b == Block.spruceSapling ? TreeKind.spruce : random % 6 == 0 ? TreeKind.bigOak : TreeKind.oak;
	// the trunk needs room
	foreach (i; 1 .. 7) {
		ubyte above = world.getBlock(x, y + i, z);
		if (above != Block.air && !isLeaves(above)) return false;
	}
	size_t first = changes.length;
	put(changes, x, y, z, Block.air);
	bool fits = shapeTree(kind, random >> 8, x, y - 1, z, seed, (int dx, int py, int dz, ubyte block) {
		int px = x + dx, pz = z + dz;
		ubyte old = world.getBlock(px, py, pz);
		bool own = dx == 0 && dz == 0 && py == y;
		// leaves do not take the place of the wood that is already in the list
		if (isLeaves(block)) {
			foreach (i; first .. changes.length) {
				Change c = changes[i];
				if (c.x == px && c.y == py && c.z == pz && isLog(c.block)) return;
			}
		}
		if (own || old == Block.air || (isLog(block) && isLeaves(old))) put(changes, px, py, pz, block);
	});
	if (!fits) changes.resize(first);
	return fits;
}

// under the sky, or close to a lamp
private bool bright(ref World world, int x, int y, int z) {
	bool sky = true;
	foreach (above; y + 1 .. chunkHeight) {
		if (blocksLight(world.getBlock(x, above, z))) {
			sky = false;
			break;
		}
	}
	if (sky) return true;
	foreach (dy; -3 .. 5) {
		foreach (dz; -5 .. 6) {
			foreach (dx; -5 .. 6) {
				if (lightEmission(world.getBlock(x + dx, y + dy, z + dz)) >= 14) return true;
			}
		}
	}
	return false;
}
