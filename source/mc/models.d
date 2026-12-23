module mc.models;

// Blocks that are not drawn as a full cube. A model is a list of boxes in sixteenths of a block,
// origin at the lower north west corner of the block. mesh.d turns them into triangles, so both
// renderers show them. world.d uses the bounds to aim at them and to decide what the player
// can walk through. All parts stand on the floor.

import mc.world;

struct ModelBox {
	float[3] lo, hi;
	float[3] color;
	bool emissive = false;
	// rotation around the x axis through the point (y = pivot[0], z = pivot[1])
	float tiltSin = 0, tiltCos = 1;
	float[2] pivot = [0, 0];
	// afterwards a rotation around the vertical axis through (x = turnPivot[0], z = turnPivot[1])
	float turnSin = 0, turnCos = 1;
	float[2] turnPivot = [8, 8];

	bool rotated() const {
		return tiltSin != 0 || turnSin != 0 || turnCos != 1;
	}

	// position of a corner inside of the block, bit 0/1/2 of the corner selects hi for x/y/z
	float[3] corner(int i) const {
		float x = (i & 1) ? hi[0] : lo[0];
		float y = (i & 2) ? hi[1] : lo[1];
		float z = (i & 4) ? hi[2] : lo[2];
		float dy = y - pivot[0], dz = z - pivot[1];
		float[3] p;
		float dx = x - turnPivot[0];
		dz = pivot[1] + dy * tiltSin + (z - pivot[1]) * tiltCos - turnPivot[1];
		p[0] = (turnPivot[0] + dx * turnCos + dz * turnSin) / 16.0f;
		p[1] = (pivot[0] + dy * tiltCos - (z - pivot[1]) * tiltSin) / 16.0f;
		p[2] = (turnPivot[1] - dx * turnSin + dz * turnCos) / 16.0f;
		return p;
	}
}

enum int maxModelBoxes = 20;

// bits of the connections of a model: which neighbours a wire runs to (any redstone part),
// for levers and inverters which neighbours are wires
enum uint connectWest = 1, connectEast = 2, connectNorth = 4, connectSouth = 8, connectUp = 16;

bool hasModel(ubyte block) {
	return (block >= Block.redstoneBlock && block <= Block.inverterOff) || (block >= Block.pistonDown && block <= Block.stickyPistonHeadEast) || block == Block.torch
		|| isRail(block) || block == Block.craftingTable || block == Block.furnace;
}

// can the player not walk through it
bool hasCollision(ubyte block) {
	if (isRail(block)) return false;
	switch (block) {
		case Block.air, Block.water, Block.torch, Block.leverOff, Block.leverOn, Block.wireOff, Block.wireOn, Block.inverterOn, Block.inverterOff:
			return false;
		default:
			return true;
	}
}

// the box the player aims at, in blocks
void selectionBounds(ubyte block, ref float[3] lo, ref float[3] hi) {
	lo = [0.0f, 0.0f, 0.0f];
	hi = [1.0f, 1.0f, 1.0f];
	if (isDoor(block)) {
		// the panel is on one side of the voxel, opening turns it by a quarter
		int side = (doorFacing(block) + (doorOpen(block) ? 1 : 0)) & 3;
		if (side == 0) hi[2] = 3 / 16.0f;
		else if (side == 1) lo[0] = 13 / 16.0f;
		else if (side == 2) lo[2] = 13 / 16.0f;
		else hi[0] = 3 / 16.0f;
		return;
	}
	if (isRail(block)) {
		int shape = railShape(block);
		hi[1] = shape >= 2 && shape <= 5 ? 9 / 16.0f : 2 / 16.0f;
		return;
	}
	switch (block) {
		case Block.leverOff, Block.leverOn:
			lo = [4 / 16.0f, 0.0f, 1 / 16.0f];
			hi = [12 / 16.0f, 12 / 16.0f, 15 / 16.0f];
			break;
		case Block.torch:
			lo = [6 / 16.0f, 0.0f, 6 / 16.0f];
			hi = [10 / 16.0f, 12 / 16.0f, 10 / 16.0f];
			break;
		case Block.wireOff, Block.wireOn:
			hi[1] = 2 / 16.0f;
			break;
		case Block.inverterOn, Block.inverterOff:
			lo = [2 / 16.0f, 0.0f, 2 / 16.0f];
			hi = [14 / 16.0f, 14 / 16.0f, 14 / 16.0f];
			break;
		default:
			break;
	}
}

private struct Builder {
	ModelBox[maxModelBoxes]* boxes;
	int count;

	void add(float x0, float y0, float z0, float x1, float y1, float z1, float[3] color, bool emissive = false) {
		ModelBox b;
		b.lo = [x0, y0, z0];
		b.hi = [x1, y1, z1];
		b.color = color;
		b.emissive = emissive;
		(*boxes)[count++] = b;
	}
}

// dust from the border of the block to the base of a part (margin sixteenths away), so that wires reach it
private void leads(ref Builder m, uint connections, float margin, bool on) {
	float[3] color;
	if (on) color = [0.55f, 0.03f, 0.02f];
	else color = [0.28f, 0.06f, 0.06f];
	// the lever base is narrower in x than in z
	float marginX = margin, marginZ = margin > 2 ? margin - 1 : margin;
	if (connections & connectWest) m.add(0, 0, 6, marginX, 1, 10, color, on);
	if (connections & connectEast) m.add(16 - marginX, 0, 6, 16, 1, 10, color, on);
	if (connections & connectNorth) m.add(6, 0, 0, 10, 1, marginZ, color, on);
	if (connections & connectSouth) m.add(6, 0, 16 - marginZ, 10, 1, 16, color, on);
}

// a box of a part that pushes upwards, turned to push into the given direction
private void addTurned(ref Builder m, int facing, float x0, float y0, float z0, float x1, float y1, float z1, float[3] color) {
	switch (facing) {
		case 0: m.add(x0, 16 - y1, z0, x1, 16 - y0, z1, color); break; // down
		case 1: m.add(x0, y0, z0, x1, y1, z1, color); break; // up
		case 2: m.add(x0, z0, 16 - y1, x1, z1, 16 - y0, color); break; // north
		case 3: m.add(x0, z0, y0, x1, z1, y1, color); break; // south
		case 4: m.add(16 - y1, x0, z0, 16 - y0, x1, z1, color); break; // west
		default: m.add(y0, x0, z0, y1, x1, z1, color); break; // east
	}
}

private void pistonModel(ref Builder m, ubyte block) {
	enum float[3] body_ = [0.40f, 0.40f, 0.42f], band = [0.25f, 0.24f, 0.23f], plate = [0.68f, 0.50f, 0.27f], metal = [0.62f, 0.62f, 0.65f], slime = [0.36f, 0.72f, 0.28f];
	// the face of a sticky piston is green
	float[3] face = isStickyPiston(block) ? slime : plate;
	int f = pistonFacing(block);
	if (isPistonHead(block)) {
		addTurned(m, f, 0, 12, 0, 16, 15, 16, plate);
		addTurned(m, f, 0, 15, 0, 16, 16, 16, face);
		addTurned(m, f, 6, -4, 6, 10, 12, 10, metal); // the rod reaches back into the base
		return;
	}
	addTurned(m, f, 0, 0, 0, 16, 4, 16, band);
	addTurned(m, f, 0, 4, 0, 16, 12, 16, body_);
	if (isPiston(block)) {
		addTurned(m, f, 0, 12, 0, 16, 15, 16, plate);
		addTurned(m, f, 0, 15, 0, 16, 16, 16, face);
	}
}

private void doorModel(ref Builder m, ubyte block) {
	enum float[3] plank = [0.66f, 0.47f, 0.24f], dark = [0.42f, 0.28f, 0.13f], knob = [0.75f, 0.72f, 0.55f];
	int side = (doorFacing(block) + (doorOpen(block) ? 1 : 0)) & 3;
	// a box of the panel: u along the door, v up, inset makes it thinner or (negative) thicker
	void part(float u0, float v0, float u1, float v1, float[3] color, float inset = 0) {
		float near = inset, far = 3 - inset;
		if (side == 0) m.add(u0, v0, near, u1, v1, far, color);
		else if (side == 1) m.add(16 - far, v0, u0, 16 - near, v1, u1, color);
		else if (side == 2) m.add(u0, v0, 16 - far, u1, v1, 16 - near, color);
		else m.add(near, v0, u0, far, v1, u1, color);
	}
	if (doorUpper(block)) {
		// frame with four windows
		part(0, 0, 3, 16, plank);
		part(13, 0, 16, 16, plank);
		part(3, 0, 13, 3, plank);
		part(3, 13, 13, 16, plank);
		part(3, 7, 13, 9, dark);
		part(7, 3, 9, 7, dark);
		part(7, 9, 9, 13, dark);
	} else {
		part(0, 0, 16, 16, plank);
		part(3, 2, 13, 7, dark, -0.4f);
		part(3, 9, 13, 14, dark, -0.4f);
		part(12, 14, 14, 16, knob, -1);
	}
}

private void tntModel(ref Builder m, ubyte block) {
	bool flash = block == Block.tntFlash;
	float[3] red, white, black;
	red = flash ? cast(float[3]) [1.0f, 0.95f, 0.9f] : cast(float[3]) [0.75f, 0.10f, 0.07f];
	white = [0.92f, 0.90f, 0.85f];
	black = [0.12f, 0.10f, 0.10f];
	m.add(0, 0, 0, 16, 5, 16, red, flash);
	m.add(0, 5, 0, 16, 11, 16, white, flash);
	m.add(0, 11, 0, 16, 16, 16, red, flash);
	// lettering and fuse
	foreach (i; 0 .. 3) {
		float x = 2 + i * 4.5f;
		m.add(x, 6, -0.1f, x + 3, 10, 0, black);
		m.add(x, 6, 16, x + 3, 10, 16.1f, black);
	}
	m.add(7, 16, 7, 9, 19, 9, black);
}

// the shape without the kind of rail: 0 north-south, 1 east-west, 2 .. 5 uphill to the east, west, north, south,
// 6 .. 9 curves south-east, south-west, north-west, north-east
int railShape(ubyte block) {
	if (railIsOn(block)) return block - Block.poweredRailOnNorthSouth;
	return block - (isPoweredRail(block) ? Block.poweredRailNorthSouth : Block.railNorthSouth);
}

private void railModel(ref Builder m, ubyte block) {
	enum float[3] tie = [0.36f, 0.25f, 0.13f], iron = [0.62f, 0.60f, 0.58f], gold = [0.88f, 0.68f, 0.20f], dust = [0.32f, 0.05f, 0.05f], lit = [0.90f, 0.08f, 0.03f];
	int shape = railShape(block);
	if (shape >= 6) {
		// a quarter circle around the corner of the block between the two directions: every piece is built
		// north of that corner and turned around it
		float cx = shape == 6 || shape == 9 ? 16 : 0, cz = shape <= 7 ? 16 : 0;
		// angle at which the arc begins, clockwise from the north
		static immutable float[4] first = [270, 0, 90, 180];
		foreach (i; 0 .. 3) {
			float angle = first[shape - 6] + 15 + 30 * i;
			int from = m.count;
			m.add(cx - 1.2f, 0, cz - 15, cx + 1.2f, 1, cz - 1, tie);
			m.add(cx - 3.5f, 1, cz - 13.6f, cx + 3.5f, 2.2f, cz - 12.2f, iron);
			m.add(cx - 1.0f, 1, cz - 3.8f, cx + 1.0f, 2.2f, cz - 2.4f, iron);
			// sine and cosine of the multiples of 15 degrees that are needed
			float s, c;
			sineCosine(angle, s, c);
			foreach (k; from .. m.count) {
				(*m.boxes)[k].turnSin = -s;
				(*m.boxes)[k].turnCos = c;
				(*m.boxes)[k].turnPivot = [cx, cz];
			}
		}
		return;
	}
	bool powered = isPoweredRail(block), uphill = shape >= 2;
	// built along z, uphill towards the north
	float half = uphill ? 11.4f : 8;
	foreach (i; 0 .. 4) {
		float z = 8 - half + half * (0.25f + 0.5f * i);
		m.add(1, 0, z - 1.3f, 15, 1, z + 1.3f, tie);
	}
	float[3] metal = powered ? gold : iron;
	m.add(2.4f, 1, 8 - half, 3.8f, 2.2f, 8 + half, metal);
	m.add(12.2f, 1, 8 - half, 13.6f, 2.2f, 8 + half, metal);
	if (powered) m.add(7, 0.9f, 8 - half, 9, 1.5f, 8 + half, railIsOn(block) ? lit : dust, railIsOn(block));
	foreach (ref b; (*m.boxes)[0 .. m.count]) {
		if (uphill) {
			// 45 degrees, the middle is half a block above the ground
			b.lo[1] += 8;
			b.hi[1] += 8;
			b.tiltSin = 0.70711f;
			b.tiltCos = 0.70711f;
			b.pivot = [8.0f, 8.0f];
		}
		// north, south: as it is or turned by 180 degrees. East, west: quarter turns
		if (shape == 1 || shape == 2) {
			b.turnSin = -1;
			b.turnCos = 0;
		} else if (shape == 3) {
			b.turnSin = 1;
			b.turnCos = 0;
		} else if (shape == 5) {
			b.turnCos = -1;
		}
	}
}

// for the angles 15, 45 and 75 degrees in all four quarters
private void sineCosine(float degrees, ref float s, ref float c) {
	static immutable float[2][3] table = [[0.25882f, 0.96593f], [0.70711f, 0.70711f], [0.96593f, 0.25882f]];
	int whole = cast(int) degrees, quarter = whole / 90;
	float a = table[(whole % 90 - 15) / 30][0], b = table[(whole % 90 - 15) / 30][1];
	switch (quarter) {
		case 0: s = a; c = b; break;
		case 1: s = b; c = -a; break;
		case 2: s = -a; c = -b; break;
		default: s = -b; c = a; break;
	}
}

private void craftingTableModel(ref Builder m) {
	enum float[3] body_ = [0.55f, 0.38f, 0.20f], top = [0.72f, 0.53f, 0.30f], line = [0.32f, 0.20f, 0.10f], tool = [0.55f, 0.55f, 0.58f];
	m.add(1, 0, 1, 15, 12, 15, body_);
	m.add(0, 12, 0, 16, 15.6f, 16, top);
	// the grid on top
	foreach (i; 0 .. 4) {
		float a = 2.5f + i * 3.5f;
		m.add(a, 15.6f, 2.5f, a + 0.6f, 16, 13.6f, line);
		m.add(2.5f, 15.6f, a, 13.6f, 16, a + 0.6f, line);
	}
	// legs, and a tool hanging on two sides
	foreach (i; 0 .. 4) {
		float x = (i & 1) ? 13 : 0, z = (i & 2) ? 13 : 0;
		m.add(x, 0, z, x + 3, 12, z + 3, line);
	}
	m.add(5, 3, 15, 6.5f, 10, 15.6f, line);
	m.add(4, 8, 15, 11, 10, 15.8f, tool);
	m.add(15, 3, 6, 15.6f, 10, 7.5f, line);
	m.add(15, 2, 5, 15.8f, 5, 10, tool);
}

private void furnaceModel(ref Builder m) {
	enum float[3] stone = [0.40f, 0.40f, 0.41f], dark = [0.10f, 0.09f, 0.09f], edge = [0.28f, 0.28f, 0.29f], fire = [1.00f, 0.45f, 0.08f];
	m.add(0.5f, 0, 0.5f, 15.5f, 15, 15.5f, stone);
	m.add(0, 15, 0, 16, 16, 16, edge);
	m.add(0, 0, 0, 16, 1, 16, edge);
	// the same opening on all four sides, there is no front
	m.add(3, 1, 0.2f, 13, 6, 15.8f, dark);
	m.add(0.2f, 1, 3, 15.8f, 6, 13, dark);
	m.add(4, 1, 0.1f, 12, 3, 15.9f, fire, true);
	m.add(0.1f, 1, 4, 15.9f, 3, 12, fire, true);
	m.add(3, 9, 0.2f, 13, 11, 15.8f, dark);
	m.add(0.2f, 9, 3, 15.8f, 11, 13, dark);
}

// fills boxes and returns how many are used
int blockModel(ubyte block, uint connections, ref ModelBox[maxModelBoxes] boxes) {
	auto m = Builder(&boxes, 0);
	enum float[3] stone = [0.42f, 0.42f, 0.44f];
	enum float[3] wood = [0.45f, 0.31f, 0.15f];
	if (isPistonBlock(block)) pistonModel(m, block);
	else if (isDoor(block)) doorModel(m, block);
	else if (isTnt(block)) tntModel(m, block);
	else if (isRail(block)) railModel(m, block);
	else if (block == Block.craftingTable) craftingTableModel(m);
	else if (block == Block.furnace) furnaceModel(m);
	else switch (block) {
		case Block.torch: {
			m.add(7, 0, 7, 9, 9, 9, wood);
			m.add(6.5f, 9, 6.5f, 9.5f, 11.5f, 9.5f, [1.00f, 0.55f, 0.10f], true);
			m.add(7, 11.5f, 7, 9, 13, 9, [1.00f, 0.90f, 0.45f], true);
			break;
		}
		case Block.redstoneBlock: {
			// a dark core with reinforced corners and a bright stud on every side
			m.add(1, 1, 1, 15, 15, 15, [0.45f, 0.03f, 0.03f]);
			foreach (i; 0 .. 8) {
				float x = (i & 1) ? 12 : 0, y = (i & 2) ? 12 : 0, z = (i & 4) ? 12 : 0;
				m.add(x, y, z, x + 4, y + 4, z + 4, [0.22f, 0.02f, 0.02f]);
			}
			enum float[3] stud = [0.90f, 0.10f, 0.06f];
			m.add(0, 5, 5, 1, 11, 11, stud);
			m.add(15, 5, 5, 16, 11, 11, stud);
			m.add(5, 0, 5, 11, 1, 11, stud);
			m.add(5, 15, 5, 11, 16, 11, stud);
			m.add(5, 5, 0, 11, 11, 1, stud);
			m.add(5, 5, 15, 11, 11, 16, stud);
			break;
		}
		case Block.leverOff, Block.leverOn: {
			bool on = block == Block.leverOn;
			m.add(5, 0, 4, 11, 3, 12, stone);
			m.add(7, 2, 7, 9, 11, 9, wood);
			if (on) m.add(6.5f, 10, 6.5f, 9.5f, 13, 9.5f, [0.25f, 0.80f, 0.20f], true);
			else m.add(6.5f, 10, 6.5f, 9.5f, 13, 9.5f, [0.55f, 0.08f, 0.05f]);
			// handle and knob lean to one side or the other, 40 degrees
			foreach (i; 1 .. 3) {
				boxes[i].tiltSin = on ? 0.6428f : -0.6428f;
				boxes[i].tiltCos = 0.7660f;
				boxes[i].pivot = [2.0f, 8.0f];
			}
			leads(m, connections, 5, on);
			break;
		}
		case Block.wireOff, Block.wireOn: {
			bool on = block == Block.wireOn;
			float[3] color;
			if (on) color = [0.55f, 0.03f, 0.02f];
			else color = [0.28f, 0.06f, 0.06f];
			// a single connection continues to the other side, without any it is a dot
			uint c = connections & 15;
			if (c == connectWest || c == connectEast) c = connectWest | connectEast;
			if (c == connectNorth || c == connectSouth) c = connectNorth | connectSouth;
			if (c == 0) {
				m.add(4, 0, 4, 12, 1, 12, color, on);
			} else {
				m.add(6, 0, 6, 10, 1, 10, color, on);
			}
			if (c & connectWest) m.add(0, 0, 6, c == 0 ? 4 : 6, 1, 10, color, on);
			if (c & connectEast) m.add(10, 0, 6, 16, 1, 10, color, on);
			if (c & connectNorth) m.add(6, 0, 0, 10, 1, 6, color, on);
			if (c & connectSouth) m.add(6, 0, 10, 10, 1, 16, color, on);
			if (connections & connectUp) m.add(7, 1, 7, 9, 16, 9, color, on);
			break;
		}
		case Block.redstoneLampOff, Block.redstoneLampOn: {
			// a glass body in a frame
			bool on = block == Block.redstoneLampOn;
			if (on) m.add(1, 1, 1, 15, 15, 15, [1.00f, 0.78f, 0.45f], true);
			else m.add(1, 1, 1, 15, 15, 15, [0.40f, 0.33f, 0.22f]);
			enum float[3] frame = [0.20f, 0.13f, 0.08f];
			foreach (i; 0 .. 4) {
				float a = (i & 1) ? 14 : 0, b = (i & 2) ? 14 : 0;
				m.add(a, 0, b, a + 2, 16, b + 2, frame); // posts
				m.add(2, a, b, 14, a + 2, b + 2, frame); // beams along x
				m.add(a, b, 2, a + 2, b + 2, 14, frame); // beams along z
			}
			break;
		}
		case Block.inverterOn, Block.inverterOff: {
			// a torch on a stone plate
			bool on = block == Block.inverterOn;
			m.add(2, 0, 2, 14, 2, 14, stone);
			m.add(7, 2, 7, 9, 10, 9, wood);
			if (on) m.add(6, 10, 6, 10, 14, 10, [0.90f, 0.10f, 0.03f], true);
			else m.add(6, 10, 6, 10, 14, 10, [0.22f, 0.07f, 0.07f]);
			leads(m, connections, 2, on);
			break;
		}
		default:
			break;
	}
	return m.count;
}
