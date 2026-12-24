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

enum int maxModelBoxes = 22;

// bits of the connections of a model: which neighbours a wire runs to (any redstone part),
// for levers and inverters which neighbours are wires
// for glass and fences the neighbours that continue them
enum uint connectWest = 1, connectEast = 2, connectNorth = 4, connectSouth = 8, connectUp = 16, connectDown = 32;

bool hasModel(ubyte block) {
	return (block >= Block.redstoneBlock && block <= Block.inverterOff) || (block >= Block.pistonDown && block <= Block.stickyPistonHeadEast) || block == Block.torch
		|| isRail(block) || block == Block.craftingTable || block == Block.furnace || block == Block.glass || block >= Block.pumpkin;
}

// can the player not walk through it
bool hasCollision(ubyte block) {
	if (isRail(block) || isLadder(block) || (isPlant(block) && block != Block.cactus && block != Block.lilyPad)) return false;
	switch (block) {
		case Block.air, Block.water, Block.lava, Block.torch, Block.leverOff, Block.leverOn, Block.wireOff, Block.wireOn, Block.inverterOn, Block.inverterOff,
			Block.cobweb, Block.campfire:
			return false;
		default:
			return true;
	}
}

// the boxes that the player cannot enter, in blocks. Returns how many there are
int collisionBoxes(ubyte block, ref float[3][2] lo, ref float[3][2] hi) {
	if (isStairs(block)) {
		lo[0] = lo[1] = [0.0f, 0.0f, 0.0f];
		hi[0] = [1.0f, 0.5f, 1.0f];
		hi[1] = [1.0f, 1.0f, 1.0f];
		// the upper step
		lo[1][1] = 0.5f;
		int side = sideOf(block);
		if (side == 0) hi[1][2] = 0.5f;
		else if (side == 1) lo[1][0] = 0.5f;
		else if (side == 2) lo[1][2] = 0.5f;
		else hi[1][0] = 0.5f;
		return 2;
	}
	if (isDoor(block) || isSlab(block) || isBed(block) || block == Block.cactus || block == Block.lantern || block == Block.farmland || block == Block.lilyPad) {
		selectionBounds(block, lo[0], hi[0]);
	} else {
		lo[0] = [0.0f, 0.0f, 0.0f];
		hi[0] = [1.0f, 1.0f, 1.0f];
	}
	return 1;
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
	if (isSlab(block)) {
		hi[1] = 0.5f;
		return;
	}
	if (isLadder(block)) {
		int side = sideOf(block);
		if (side == 0) hi[2] = 2 / 16.0f;
		else if (side == 1) lo[0] = 14 / 16.0f;
		else if (side == 2) lo[2] = 14 / 16.0f;
		else hi[0] = 2 / 16.0f;
		return;
	}
	if (isBed(block)) {
		hi[1] = 0.5f;
		return;
	}
	switch (block) {
		case Block.farmland:
			hi[1] = 15 / 16.0f;
			break;
		case Block.lilyPad:
			lo = [1 / 16.0f, 0.0f, 1 / 16.0f];
			hi = [15 / 16.0f, 1 / 16.0f, 15 / 16.0f];
			break;
		case Block.campfire:
			lo = [1 / 16.0f, 0.0f, 1 / 16.0f];
			hi = [15 / 16.0f, 9 / 16.0f, 15 / 16.0f];
			break;
		case Block.wheatSown, Block.wheatLow:
			hi[1] = block == Block.wheatSown ? 4 / 16.0f : 7 / 16.0f;
			break;
		case Block.oakSapling, Block.birchSapling, Block.spruceSapling:
			lo = [3 / 16.0f, 0.0f, 3 / 16.0f];
			hi = [13 / 16.0f, 14 / 16.0f, 13 / 16.0f];
			break;
		case Block.cactus:
			lo = [1 / 16.0f, 0.0f, 1 / 16.0f];
			hi = [15 / 16.0f, 1.0f, 15 / 16.0f];
			break;
		case Block.tallGrass, Block.deadBush:
			lo = [2 / 16.0f, 0.0f, 2 / 16.0f];
			hi = [14 / 16.0f, 12 / 16.0f, 14 / 16.0f];
			break;
		case Block.poppy, Block.dandelion, Block.cornflower, Block.redMushroom, Block.brownMushroom:
			lo = [5 / 16.0f, 0.0f, 5 / 16.0f];
			hi = [11 / 16.0f, 10 / 16.0f, 11 / 16.0f];
			break;
		case Block.lantern:
			lo = [5 / 16.0f, 0.0f, 5 / 16.0f];
			hi = [11 / 16.0f, 11 / 16.0f, 11 / 16.0f];
			break;
		case Block.fence:
			lo = [4 / 16.0f, 0.0f, 4 / 16.0f];
			hi = [12 / 16.0f, 1.0f, 12 / 16.0f];
			break;
		case Block.treasureChest:
			lo = [1 / 16.0f, 0.0f, 1 / 16.0f];
			hi = [15 / 16.0f, 14 / 16.0f, 15 / 16.0f];
			break;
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

// only the frame, and none between panes that touch, so that a window of several blocks is one pane
private void glassModel(ref Builder m, uint connections) {
	enum float[3] frame = [0.78f, 0.88f, 0.92f];
	bool west = (connections & connectWest) != 0, east = (connections & connectEast) != 0, north = (connections & connectNorth) != 0;
	bool south = (connections & connectSouth) != 0, up = (connections & connectUp) != 0, down = (connections & connectDown) != 0;
	foreach (i; 0 .. 4) {
		bool a = (i & 1) != 0, b = (i & 2) != 0;
		float u = a ? 15 : 0, v = b ? 15 : 0;
		if (!(a ? up : down) && !(b ? south : north)) m.add(0, u, v, 16, u + 1, v + 1, frame); // along x
		if (!(a ? east : west) && !(b ? south : north)) m.add(u, 1, v, u + 1, 15, v + 1, frame); // along y
		if (!(a ? east : west) && !(b ? up : down)) m.add(u, v, 1, u + 1, v + 1, 15, frame); // along z
	}
}

private void pumpkinModel(ref Builder m, bool lit) {
	enum float[3] body_ = [0.86f, 0.44f, 0.08f], groove = [0.62f, 0.28f, 0.04f], stem = [0.30f, 0.36f, 0.12f], fire = [1.00f, 0.72f, 0.22f];
	m.add(0.6f, 0, 0.6f, 15.4f, 15, 15.4f, groove);
	// ribs
	foreach (i; 0 .. 3) {
		float a = 0.8f + i * 5.2f;
		m.add(a, 0.4f, 0, a + 4, 15.4f, 16, body_);
		m.add(0, 0.4f, a, 16, 15.4f, a + 4, body_);
	}
	m.add(7, 15, 7, 9, 16, 9, stem);
	if (lit) {
		// eyes and mouth on all four sides, there is no front
		foreach (i; 0 .. 2) {
			float a = i ? 10 : 3;
			m.add(a, 9, -0.1f, a + 3, 12, 16.1f, fire, true);
			m.add(-0.1f, 9, a, 16.1f, 12, a + 3, fire, true);
		}
		m.add(3, 3, -0.1f, 13, 6, 16.1f, fire, true);
		m.add(-0.1f, 3, 3, 16.1f, 6, 13, fire, true);
	}
}

private void chestModel(ref Builder m) {
	enum float[3] wood = [0.52f, 0.33f, 0.13f], dark = [0.28f, 0.17f, 0.07f], gold = [0.92f, 0.70f, 0.20f];
	m.add(1, 0, 1, 15, 9, 15, wood);
	m.add(1.3f, 9, 1.3f, 14.7f, 10, 14.7f, dark);
	m.add(1, 10, 1, 15, 14, 15, wood);
	// golden bands and locks
	foreach (i; 0 .. 2) {
		float a = i ? 11.5f : 3;
		m.add(a, 0, 0.7f, a + 1.5f, 14.3f, 15.3f, gold);
	}
	m.add(6.8f, 7, 0.4f, 9.2f, 11, 15.6f, gold);
	m.add(0.7f, 0, 0.7f, 15.3f, 1.2f, 15.3f, dark);
}

private void lanternModel(ref Builder m) {
	enum float[3] iron = [0.20f, 0.21f, 0.24f], fire = [1.00f, 0.72f, 0.32f];
	m.add(5, 0, 5, 11, 1, 11, iron);
	m.add(5.6f, 1, 5.6f, 10.4f, 7, 10.4f, fire, true);
	foreach (i; 0 .. 4) {
		float x = (i & 1) ? 10 : 5, z = (i & 2) ? 10 : 5;
		m.add(x, 1, z, x + 1, 7, z + 1, iron);
	}
	m.add(5, 7, 5, 11, 8, 11, iron);
	m.add(6, 8, 6, 10, 9.5f, 10, iron);
	m.add(7.5f, 9.5f, 7, 8.5f, 11, 9, iron);
}

private void fenceModel(ref Builder m, uint connections) {
	enum float[3] wood = [0.66f, 0.49f, 0.27f];
	m.add(6, 0, 6, 10, 16, 10, wood);
	foreach (i; 0 .. 2) {
		float y = i ? 11 : 5;
		if (connections & connectWest) m.add(0, y, 7, 6, y + 3, 9, wood);
		if (connections & connectEast) m.add(10, y, 7, 16, y + 3, 9, wood);
		if (connections & connectNorth) m.add(7, y, 0, 9, y + 3, 6, wood);
		if (connections & connectSouth) m.add(7, y, 10, 9, y + 3, 16, wood);
	}
}

private void ladderModel(ref Builder m, int side) {
	enum float[3] wood = [0.62f, 0.44f, 0.22f], rung = [0.52f, 0.36f, 0.17f];
	// u along the wall, away from it: out
	void part(float u0, float v0, float u1, float v1, float from, float to, float[3] color) {
		if (side == 0) m.add(u0, v0, from, u1, v1, to, color);
		else if (side == 1) m.add(16 - to, v0, u0, 16 - from, v1, u1, color);
		else if (side == 2) m.add(u0, v0, 16 - to, u1, v1, 16 - from, color);
		else m.add(from, v0, u0, to, v1, u1, color);
	}
	part(2, 0, 4, 16, 0.2f, 1.8f, wood);
	part(12, 0, 14, 16, 0.2f, 1.8f, wood);
	foreach (i; 0 .. 4) part(1, 1.2f + i * 4, 15, 2.8f + i * 4, 0.6f, 2, rung);
}

// what a stalk or blade is made of: a thin box that leans and is turned around the middle of the block
private void blade(ref Builder m, float x, float z, float width, float height, float leanSin, float leanCos, float turnSin, float turnCos, float[3] color) {
	int i = m.count;
	m.add(8 + x - width * 0.5f, 0, 8 + z - 0.25f, 8 + x + width * 0.5f, height, 8 + z + 0.25f, color);
	ModelBox* b = &(*m.boxes)[i];
	b.tiltSin = leanSin;
	b.tiltCos = leanCos;
	b.pivot = [0, 8 + z];
	b.turnSin = turnSin;
	b.turnCos = turnCos;
}

private void bedModel(ref Builder m, ubyte block) {
	enum float[3] wood = [0.50f, 0.33f, 0.16f], sheet = [0.88f, 0.88f, 0.86f], cover = [0.70f, 0.09f, 0.08f], fold = [0.85f, 0.30f, 0.26f];
	int side = sideOf(block);
	// v from the foot end to the head end of this half
	void part(float u0, float y0, float v0, float u1, float y1, float v1, float[3] color) {
		if (side == 0) m.add(u0, y0, 16 - v1, u1, y1, 16 - v0, color);
		else if (side == 1) m.add(v0, y0, u0, v1, y1, u1, color);
		else if (side == 2) m.add(u0, y0, v0, u1, y1, v1, color);
		else m.add(16 - v1, y0, u0, 16 - v0, y1, u1, color);
	}
	bool head = isBedHead(block);
	float leg = head ? 13 : 0;
	part(0, 0, leg, 3, 3, leg + 3, wood);
	part(13, 0, leg, 16, 3, leg + 3, wood);
	part(0, 3, 0, 16, 5, 16, wood);
	if (head) {
		part(0.5f, 5, 0, 15.5f, 7.4f, 15, sheet);
		part(2, 7.4f, 7, 14, 9, 14, sheet);
		part(0.2f, 5.2f, 0, 15.8f, 8, 4, fold);
		part(0, 3, 15, 16, 11, 16, wood);
	} else {
		part(0.2f, 5, 1, 15.8f, 8, 16, cover);
		part(0, 3, 0, 16, 8.5f, 1, wood);
	}
}

private void campfireModel(ref Builder m) {
	enum float[3] log = [0.36f, 0.24f, 0.12f], end = [0.62f, 0.46f, 0.26f], ash = [0.22f, 0.21f, 0.20f], stone = [0.42f, 0.42f, 0.43f];
	m.add(3, 0, 3, 13, 1, 13, ash);
	foreach (i; 0 .. 4) {
		float a = (i & 1) ? 12 : 1, b = (i & 2) ? 12 : 1;
		m.add(a, 0, b, a + 3, 2.4f, b + 3, stone);
	}
	m.add(2, 1, 4.5f, 14, 3.4f, 7, log);
	m.add(2, 1, 9, 14, 3.4f, 11.5f, log);
	m.add(4.5f, 3.4f, 2, 7, 5.6f, 14, log);
	m.add(9, 3.4f, 2, 11.5f, 5.6f, 14, log);
	m.add(1.9f, 1.4f, 5, 14.1f, 3, 6.5f, end);
	m.add(1.9f, 1.4f, 9.5f, 14.1f, 3, 11, end);
	m.add(5, 2, 5, 11, 6.4f, 11, [1.00f, 0.32f, 0.05f], true);
	m.add(6, 6.4f, 6, 10, 9.5f, 10, [1.00f, 0.52f, 0.10f], true);
	m.add(7.1f, 9.5f, 7.1f, 9, 12.5f, 9, [1.00f, 0.82f, 0.35f], true);
}

private void cobwebModel(ref Builder m) {
	enum float[3] thread = [0.82f, 0.84f, 0.86f];
	// threads across the middle and rings between them, on two planes that cross
	foreach (plane; 0 .. 2) {
		int first = m.count;
		foreach (i; 0 .. 2) {
			m.add(0, 7.85f, 7.9f, 16, 8.15f, 8.1f, thread);
			// (45 degrees around x is not possible for this plane, so the diagonals are steps of the rings)
			float r = i ? 6 : 3;
			m.add(8 - r, 8 - r, 7.9f, 8 + r, 8.3f - r, 8.1f, thread);
			m.add(8 - r, 7.7f + r, 7.9f, 8 + r, 8 + r, 8.1f, thread);
			m.add(8 - r, 8 - r, 7.9f, 8.3f - r, 8 + r, 8.1f, thread);
			m.add(7.7f + r, 8 - r, 7.9f, 8 + r, 8 + r, 8.1f, thread);
		}
		(*m.boxes)[first + 5].lo = [7.85f, 0.0f, 7.9f];
		(*m.boxes)[first + 5].hi = [8.15f, 16.0f, 8.1f];
		foreach (k; first .. m.count) {
			(*m.boxes)[k].turnSin = plane ? 0.70711f : -0.70711f;
			(*m.boxes)[k].turnCos = 0.70711f;
		}
	}
}

private void plantModel(ref Builder m, ubyte block) {
	enum float[3] green = [0.22f, 0.50f, 0.14f], light = [0.34f, 0.66f, 0.22f], stem = [0.20f, 0.46f, 0.13f], twig = [0.42f, 0.28f, 0.12f], pale = [0.86f, 0.82f, 0.72f];
	switch (block) {
		case Block.cactus: {
			enum float[3] body_ = [0.13f, 0.42f, 0.14f], rib = [0.22f, 0.54f, 0.20f], spine = [0.82f, 0.80f, 0.62f];
			m.add(1.5f, 0, 1.5f, 14.5f, 16, 14.5f, body_);
			foreach (i; 0 .. 3) {
				float a = 2.6f + i * 4.4f;
				m.add(a, 0, 1, a + 2, 16, 15, rib);
				m.add(1, 0, a, 15, 16, a + 2, rib);
			}
			foreach (i; 0 .. 4) {
				float a = (i & 1) ? 10.6f : 5.9f, y = 2.5f + i * 3.7f;
				m.add(a, y, 0.6f, a + 0.7f, y + 0.8f, 15.4f, spine);
				m.add(0.6f, y + 1.6f, a, 15.4f, y + 2.4f, a + 0.7f, spine);
			}
			break;
		}
		case Block.tallGrass:
			blade(m, 1, 3, 1.6f, 11, 0.2588f, 0.9659f, 0, 1, green);
			blade(m, -2, 2, 1.4f, 13, 0.1736f, 0.9848f, 0.8660f, 0.5f, light);
			blade(m, 2, 3, 1.6f, 9, 0.3420f, 0.9397f, 0.8660f, -0.5f, green);
			blade(m, 0, 2, 1.4f, 12, 0.2079f, 0.9781f, -0.8660f, -0.5f, light);
			blade(m, -1, 4, 1.6f, 8, 0.3420f, 0.9397f, -0.8660f, 0.5f, green);
			break;
		case Block.wheatSown, Block.wheatLow, Block.wheatHigh, Block.wheatRipe: {
			int age = block - Block.wheatSown;
			float height = 3 + age * 3.6f;
			float[3] color = [blockColors[block][0], blockColors[block][1], blockColors[block][2]];
			foreach (i; 0 .. 9) {
				float x = 1.8f + (i % 3) * 5 + (i / 3) * 0.7f, z = 2.2f + (i / 3) * 5 + (i % 3) * 0.6f, h = height - (i * 5 % 4) * 0.6f;
				m.add(x, -1, z, x + 0.8f, h, z + 0.8f, age == 3 ? cast(float[3]) [0.70f, 0.58f, 0.20f] : color);
				if (age >= 2 && m.count < maxModelBoxes - 1) m.add(x - 0.5f, h - 3.4f, z - 0.5f, x + 1.3f, h + 0.6f, z + 1.3f, color);
			}
			break;
		}
		case Block.oakSapling, Block.birchSapling, Block.spruceSapling: {
			float[3] leaf = [blockColors[block][0], blockColors[block][1], blockColors[block][2]];
			bool spruce = block == Block.spruceSapling;
			m.add(7.3f, 0, 7.3f, 8.7f, 8, 8.7f, block == Block.birchSapling ? cast(float[3]) [0.78f, 0.76f, 0.70f] : twig);
			if (spruce) {
				m.add(4, 3, 4, 12, 5, 12, leaf);
				m.add(5, 6, 5, 11, 8, 11, leaf);
				m.add(6.4f, 9, 6.4f, 9.6f, 12, 9.6f, leaf);
				m.add(7.3f, 8, 7.3f, 8.7f, 13.5f, 8.7f, leaf);
			} else {
				m.add(5, 6, 5, 11, 11, 11, leaf);
				m.add(3.6f, 7, 6, 12.4f, 10, 10, leaf);
				m.add(6, 7, 3.6f, 10, 10, 12.4f, leaf);
				m.add(6.2f, 11, 6.2f, 9.8f, 12.6f, 9.8f, leaf);
			}
			break;
		}
		case Block.lilyPad: {
			// a round leaf with a notch, a bit lower because the water does not fill its block
			enum float[3] leaf = [0.12f, 0.42f, 0.12f], vein = [0.20f, 0.52f, 0.18f];
			m.add(3, -1.6f, 1, 13, -1, 6.6f, leaf);
			m.add(1, -1.6f, 3, 7.4f, -1, 13, leaf);
			m.add(8.8f, -1.6f, 3, 15, -1, 13, leaf);
			m.add(3, -1.6f, 9, 7.4f, -1, 15, leaf);
			m.add(8.8f, -1.6f, 9, 13, -1, 15, leaf);
			m.add(2, -1, 7.6f, 14, -0.9f, 8.2f, vein);
			break;
		}
		case Block.deadBush:
			blade(m, 0, 0, 1, 12, 0.3420f, 0.9397f, 0, 1, twig);
			blade(m, 0, 0, 1, 10, 0.5f, 0.8660f, 0.9397f, 0.3420f, twig);
			blade(m, 0, 0, 1, 11, 0.4226f, 0.9063f, 0.6428f, -0.7660f, twig);
			blade(m, 0, 0, 1, 9, 0.5736f, 0.8192f, -0.8660f, -0.5f, twig);
			blade(m, 0, 0, 1, 11, 0.5f, 0.8660f, -0.7660f, 0.6428f, twig);
			break;
		case Block.redMushroom, Block.brownMushroom: {
			bool red = block == Block.redMushroom;
			float[3] cap = red ? cast(float[3]) [0.75f, 0.10f, 0.08f] : cast(float[3]) [0.52f, 0.37f, 0.25f];
			m.add(7, 0, 7, 9, 5, 9, pale);
			if (red) {
				m.add(5, 5, 5, 11, 8, 11, cap);
				m.add(6, 8, 6, 10, 9, 10, cap);
				m.add(5.6f, 6.2f, 4.9f, 6.8f, 7.3f, 11.1f, pale);
				m.add(4.9f, 5.8f, 8.4f, 11.1f, 6.9f, 9.6f, pale);
				m.add(8, 9, 7, 9, 9.15f, 8, pale);
			} else {
				m.add(4.5f, 5, 4.5f, 11.5f, 6.6f, 11.5f, cap);
				m.add(6, 6.6f, 6, 10, 7.4f, 10, cap);
			}
			break;
		}
		default: {
			// flowers: petals around the middle
			float[3] petal = [blockColors[block][0], blockColors[block][1], blockColors[block][2]];
			enum float[3] heart = [0.95f, 0.75f, 0.15f], dark = [0.10f, 0.06f, 0.05f];
			m.add(7.6f, 0, 7.6f, 8.4f, 7, 8.4f, stem);
			blade(m, 0, 0.6f, 1.6f, 4.5f, 0.5f, 0.8660f, 0.5f, 0.8660f, green);
			blade(m, 0, 0.6f, 1.6f, 3.5f, 0.5f, 0.8660f, -0.5f, -0.8660f, green);
			m.add(6, 7, 7, 10, 8.6f, 9, petal);
			m.add(7, 7, 6, 9, 8.6f, 10, petal);
			m.add(7.2f, 8.6f, 7.2f, 8.8f, 9.2f, 8.8f, block == Block.poppy ? dark : heart);
			break;
		}
	}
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
	else if (block == Block.glass) glassModel(m, connections);
	else if (block == Block.pumpkin || block == Block.jackOLantern) pumpkinModel(m, block == Block.jackOLantern);
	else if (block == Block.treasureChest) chestModel(m);
	else if (block == Block.lantern) lanternModel(m);
	else if (block == Block.fence) fenceModel(m, connections);
	else if (isLadder(block)) ladderModel(m, sideOf(block));
	else if (isBed(block)) bedModel(m, block);
	else if (block == Block.campfire) campfireModel(m);
	else if (block == Block.cobweb) cobwebModel(m);
	else if (block == Block.farmland) {
		enum float[3] earth = [0.30f, 0.19f, 0.10f], ridge = [0.38f, 0.25f, 0.14f];
		m.add(0, 0, 0, 16, 14, 16, earth);
		foreach (i; 0 .. 4) m.add(0, 14, i * 4 + 0.6f, 16, 15, i * 4 + 3.4f, ridge);
	}
	else if (isPlant(block)) plantModel(m, block);
	else if (isSlab(block) || isStairs(block)) {
		float[3][2] lo, hi;
		float[3] color = [blockColors[block][0], blockColors[block][1], blockColors[block][2]];
		foreach (i; 0 .. collisionBoxes(block, lo, hi)) m.add(lo[i][0] * 16, lo[i][1] * 16, lo[i][2] * 16, hi[i][0] * 16, hi[i][1] * 16, hi[i][2] * 16, color);
	}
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
