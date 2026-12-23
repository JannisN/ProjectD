module mc.redstone;

// Redstone simulation (server side). The state of every part is part of its block id, see Block in world.d.
//
//  - sources:   redstone block (always), lever (when on), inverter (when on)
//  - wire:      gets strength 15 next to a source, every wire block passes on strength - 1 to adjacent wires
//  - lamp:      lit when a source or a wire with strength > 0 is adjacent
//  - inverter:  looks at the block below it. It is on (powers all sides except the block below) as long as
//               that block is not powered. A wire ring around an inverter makes a clock.
// A simulation step (10 per second) computes the strength of all wires from the current states and switches
// wires, lamps and inverters at once, so an inverter reacts one step later.

import functions;
import utils;
import mc.world;

struct Pos {
	int x, y, z;
}

struct Change {
	int x, y, z;
	ubyte block;
}

bool isRedstonePart(ubyte b) {
	return b >= Block.redstoneBlock;
}
bool isWire(ubyte b) {
	return b == Block.wireOff || b == Block.wireOn;
}
bool isLever(ubyte b) {
	return b == Block.leverOff || b == Block.leverOn;
}
bool isLamp(ubyte b) {
	return b == Block.redstoneLampOff || b == Block.redstoneLampOn;
}
bool isInverter(ubyte b) {
	return b == Block.inverterOn || b == Block.inverterOff;
}
// a power source towards the block at offset (dx, dy, dz) from the source
private bool isSourceFor(ubyte b, int dx, int dy, int dz) {
	if (b == Block.redstoneBlock || b == Block.leverOn) return true;
	// an inverter does not power the block below it
	if (b == Block.inverterOn) return !(dx == 0 && dy == -1 && dz == 0);
	return false;
}

private ulong packPos(int x, int y, int z) {
	return (cast(ulong) (x + (1 << 20)) << 42) | (cast(ulong) (z + (1 << 20)) << 21) | cast(ulong) (y + 1024);
}

// small hash map for the wire strengths of one step
private struct StrengthMap {
	Vector!ulong keys; // 0 = free
	Vector!ubyte values;
	size_t count;
	this(size_t capacity) {
		size_t c = 64;
		while (c < capacity * 2) c *= 2;
		keys = Vector!ulong(c);
		values = Vector!ubyte(c);
		foreach (i; 0 .. c) {
			keys[i] = 0;
			values[i] = 0;
		}
	}
	@disable this(ref return scope StrengthMap rhs);
	private size_t slot(ulong key) {
		size_t i = cast(size_t) ((key * 11400714819323198485UL) >> 20) & (keys.length - 1);
		while (keys[i] != 0 && keys[i] != key) i = (i + 1) & (keys.length - 1);
		return i;
	}
	ubyte get(int x, int y, int z) {
		ulong key = packPos(x, y, z) + 1;
		size_t i = slot(key);
		return keys[i] == key ? values[i] : 0;
	}
	void set(int x, int y, int z, ubyte v) {
		ulong key = packPos(x, y, z) + 1;
		size_t i = slot(key);
		if (keys[i] == 0) count++;
		keys[i] = key;
		values[i] = v;
	}
}

struct Redstone {
	Vector!Pos parts;

	@disable this(ref return scope Redstone rhs);

	private long find(int x, int y, int z) {
		foreach (i; 0 .. parts.length) {
			if (parts[i].x == x && parts[i].y == y && parts[i].z == z) return cast(long) i;
		}
		return -1;
	}

	// call whenever a block of the world changed
	void blockChanged(int x, int y, int z, ubyte block) {
		long i = find(x, y, z);
		if (isRedstonePart(block)) {
			if (i < 0) {
				parts.resize(parts.length + 1);
				parts[parts.length - 1] = Pos(x, y, z);
			}
		} else if (i >= 0) {
			parts[cast(size_t) i] = parts[parts.length - 1];
			parts.resize(parts.length - 1);
		}
	}

	// one simulation step, the changed blocks are applied to the world and returned in changes
	void step(ref World world, ref Vector!Change changes) {
		if (parts.length == 0) return;
		static immutable int[3][6] dirs = [[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]];

		// strength of the wires: breadth first search from the sources
		auto strength = StrengthMap(parts.length);
		Vector!Pos queue = Vector!Pos(parts.length * 2 + 16);
		size_t head = 0, tail = 0;
		void push(int x, int y, int z, ubyte s) {
			if (tail == queue.length) {
				// grow
				queue.resize(queue.length * 2);
			}
			queue[tail++] = Pos(x, y, z);
			strength.set(x, y, z, s);
		}
		foreach (p; parts) {
			ubyte b = world.getBlock(p.x, p.y, p.z);
			foreach (d; dirs) {
				if (isSourceFor(b, d[0], d[1], d[2]) && isWire(world.getBlock(p.x + d[0], p.y + d[1], p.z + d[2]))) {
					if (strength.get(p.x + d[0], p.y + d[1], p.z + d[2]) < 15) push(p.x + d[0], p.y + d[1], p.z + d[2], 15);
				}
			}
		}
		while (head < tail) {
			Pos p = queue[head++];
			ubyte s = strength.get(p.x, p.y, p.z);
			if (s <= 1) continue;
			foreach (d; dirs) {
				int nx = p.x + d[0], ny = p.y + d[1], nz = p.z + d[2];
				if (isWire(world.getBlock(nx, ny, nz)) && strength.get(nx, ny, nz) < s - 1) push(nx, ny, nz, cast(ubyte) (s - 1));
			}
		}

		// is the block at (x, y, z) powered by a neighbour
		bool powered(int x, int y, int z) {
			foreach (d; dirs) {
				int nx = x + d[0], ny = y + d[1], nz = z + d[2];
				ubyte nb = world.getBlock(nx, ny, nz);
				// the neighbour is at offset d from us, we are at offset -d from it
				if (isSourceFor(nb, -d[0], -d[1], -d[2])) return true;
				if (isWire(nb) && strength.get(nx, ny, nz) > 0) return true;
			}
			return false;
		}

		// new states, computed from the old ones
		Vector!Change next;
		foreach (p; parts) {
			ubyte b = world.getBlock(p.x, p.y, p.z);
			ubyte want = b;
			if (isWire(b)) {
				want = strength.get(p.x, p.y, p.z) > 0 ? Block.wireOn : Block.wireOff;
			} else if (isLamp(b)) {
				want = powered(p.x, p.y, p.z) ? Block.redstoneLampOn : Block.redstoneLampOff;
			} else if (isInverter(b)) {
				// the input is the block below
				ubyte below = world.getBlock(p.x, p.y - 1, p.z);
				bool input = isSourceFor(below, 0, 1, 0) || (isWire(below) && strength.get(p.x, p.y - 1, p.z) > 0);
				want = input ? Block.inverterOff : Block.inverterOn;
			}
			if (want != b) {
				next.resize(next.length + 1);
				next[next.length - 1] = Change(p.x, p.y, p.z, want);
			}
		}
		foreach (c; next) {
			world.setBlock(c.x, c.y, c.z, c.block);
			changes.resize(changes.length + 1);
			changes[changes.length - 1] = c;
		}
	}
}

// right click on a lever, returns the new block or 0 if there is nothing to toggle
ubyte toggled(ubyte block) {
	if (block == Block.leverOff) return Block.leverOn;
	if (block == Block.leverOn) return Block.leverOff;
	return 0;
}
