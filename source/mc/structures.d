module mc.structures;

// Pre-defined structures that are placed randomly in the world.
//
// The structures are text files in mc/structures (*.mcs, the format is described in mc/structures/README.md),
// they are compiled into the server and read when the first chunk is generated (structure_file.d).
// A structure is either one fixed piece or is stitched together from random pieces, on the surface or below it.
//
// To add a structure: write the file and add it to the list in loadStructures().
//
// The world is divided into square cells of 'spacing' blocks, each cell holds at most one instance of each
// structure. All of it only depends on the seed and the coordinates, so every chunk can be generated on its own
// even if a structure crosses chunk borders.

import mc.world;
import mc.terrain : terrainHeight, biomeAt, generatorVersion;
import mc.structure_file;
import functions;

// watchtower, cabin, village and dungeon are all there was in the first version of the generator (terrain.d)
private enum int firstStructures = 4;
enum int structureCount = 19;
int activeStructures() {
	return generatorVersion == 1 ? firstStructures : structureCount;
}
__gshared Structure[structureCount] structures;
private __gshared bool loaded;

// parses the files, a mistake in one of them ends the program with the file and line
void loadStructures() {
	if (loaded) return;
	loaded = true;
	// structures listed earlier win if two overlap
	load(0, "watchtower", import("watchtower.mcs"));
	load(1, "cabin", import("cabin.mcs"));
	load(2, "village", import("village.mcs"));
	load(3, "dungeon", import("dungeon.mcs"));
	load(4, "town", import("town.mcs"));
	load(5, "castle", import("castle.mcs"));
	load(6, "mansion", import("mansion.mcs"));
	load(7, "pyramid", import("pyramid.mcs"));
	load(8, "mageTower", import("mage_tower.mcs"));
	load(9, "mineshaft", import("mineshaft.mcs"));
	load(10, "ship", import("ship.mcs"));
	load(11, "igloo", import("igloo.mcs"));
	load(12, "ruins", import("ruins.mcs"));
	load(13, "lighthouse", import("lighthouse.mcs"));
	load(14, "windmill", import("windmill.mcs"));
	load(15, "witchHut", import("witch_hut.mcs"));
	load(16, "stoneCircle", import("stone_circle.mcs"));
	load(17, "well", import("well.mcs"));
	load(18, "crypt", import("crypt.mcs"));
}

private void load(int index, string name, string text) {
	const(char)[] error;
	int line;
	if (!parseStructure(name, text, structures[index], error, line)) {
		writeln("structures/", name, ".mcs:", line, ": ", error);
		import core.stdc.stdlib : exit;
		exit(1);
	}
}

// one placed piece
struct Part {
	int piece;
	int rotation; // quarter turns
	int depth; // connections from the first piece
	uint connected; // one bit for every connector of the piece
	int x, y, z; // lowest corner, y is the lowest layer
	int sizeX, sizeY, sizeZ; // after the rotation
}

// what a piece takes up: structures on different levels can be on top of each other
enum uint onSurface = 1, below = 2;

private uint levelsOf(ref const Structure def, int piece) {
	if (def.underground == 0) return onSurface;
	return def.pieces[piece].repeatUp > 0 ? onSurface | below : below; // a shaft is both
}

// one instance of a structure
struct Layout {
	int count;
	Part[maxParts] parts;

	// is a part on one of the given levels within the rectangle
	bool touches(ref const Structure def, int x, int z, int sizeX, int sizeZ, uint levels) const {
		foreach (ref p; parts[0 .. count]) {
			if ((levelsOf(def, p.piece) & levels) && p.x < x + sizeX && x < p.x + p.sizeX && p.z < z + sizeZ && z < p.z + p.sizeZ) return true;
		}
		return false;
	}
}

private struct Cached {
	bool valid;
	int structure, cellX, cellZ;
	uint seed;
	bool exists;
	Layout layout;
}

// every cell has one place in it, where it takes the place of the one before
private __gshared Cached[1024] cache;

// The instance of structure s in a cell, null if there is none. Only valid until the next call
const(Layout)* structureInCell(int s, int cellX, int cellZ, uint seed) {
	loadStructures();
	Cached* c = &cache[hash2(cellX, cellZ, s * 7919) % cache.length];
	if (!c.valid || c.structure != s || c.cellX != cellX || c.cellZ != cellZ || c.seed != seed) {
		// (looks at other cells, which may need the same place)
		Layout layout;
		bool exists = makeLayout(s, cellX, cellZ, seed, layout);
		c.valid = true;
		c.structure = s;
		c.cellX = cellX;
		c.cellZ = cellZ;
		c.seed = seed;
		c.exists = exists;
		if (exists) c.layout = layout;
	}
	return c.exists ? &c.layout : null;
}

// lowest and highest ground below a rectangle (sampled)
private void groundRange(int x, int z, int sizeX, int sizeZ, uint seed, ref int lowest, ref int highest) {
	lowest = chunkHeight;
	highest = 0;
	foreach (i; 0 .. 3) {
		foreach (j; 0 .. 3) {
			int height = terrainHeight(x + (sizeX - 1) * i / 2, z + (sizeZ - 1) * j / 2, seed);
			if (height < lowest) lowest = height;
			if (height > highest) highest = height;
		}
	}
}

private Part makePart(const Structure* def, int piece, int rotation) {
	const Piece* p = &def.pieces[piece];
	Part part;
	part.piece = piece;
	part.rotation = rotation;
	part.sizeX = (rotation & 1) ? p.depth : p.width;
	part.sizeY = p.height;
	part.sizeZ = (rotation & 1) ? p.width : p.depth;
	return part;
}

// position (u, v) of a piece after turning it
private void turn(const Piece* p, int rotation, int u, int v, ref int dx, ref int dz) {
	if (rotation == 0) { dx = u; dz = v; }
	else if (rotation == 1) { dx = p.depth - 1 - v; dz = u; }
	else if (rotation == 2) { dx = p.width - 1 - u; dz = p.depth - 1 - v; }
	else { dx = v; dz = p.width - 1 - u; }
}

private bool makeLayout(int s, int cellX, int cellZ, uint seed, ref Layout layout) {
	const Structure* def = &structures[s];
	uint h = hash2(cellX, cellZ, seed ^ def.salt);
	if (h % 100 >= def.chance) return false;
	foreach (attempt; 0 .. def.tries) {
		if (attempt > 0) h = hash2(cellX, cellZ, h + attempt);
		if (makeLayoutAt(s, cellX, cellZ, seed, h, layout)) return true;
	}
	return false;
}

// h: random number that chooses the place in the cell
private bool makeLayoutAt(int s, int cellX, int cellZ, uint seed, uint h, ref Layout layout) {
	const Structure* def = &structures[s];
	Part start = makePart(def, 0, (h >> 8) & 3);
	if (def.stitched) {
		// the start is far enough from the border of the cell for all pieces to stay inside
		int room = def.spacing - 2 * def.radius;
		int centerX = cellX * def.spacing + def.radius + cast(int) ((h >> 10) % room);
		int centerZ = cellZ * def.spacing + def.radius + cast(int) ((h >> 20) % room);
		start.x = centerX - start.sizeX / 2;
		start.z = centerZ - start.sizeZ / 2;
	} else {
		start.x = cellX * def.spacing + cast(int) ((h >> 10) % (def.spacing - start.sizeX));
		start.z = cellZ * def.spacing + cast(int) ((h >> 20) % (def.spacing - start.sizeZ));
	}
	// only on reasonably flat, dry land (what is completely underground does not care)
	bool surface = (levelsOf(*def, 0) & onSurface) != 0;
	int lowest, highest;
	groundRange(start.x, start.z, start.sizeX, start.sizeZ, seed, lowest, highest);
	int ground = terrainHeight(start.x + start.sizeX / 2, start.z + start.sizeZ / 2, seed);
	if (def.floats >= 0) {
		// the ground stays below the hull
		if (highest >= seaLevel - def.floats) return false;
	} else if (surface && (lowest <= seaLevel + 1 || highest - lowest > def.slope)) {
		return false;
	}
	if (def.shore > 0) {
		bool water;
		foreach (i; 0 .. 9) {
			int x = start.x + start.sizeX / 2 + (i % 3 - 1) * def.shore, z = start.z + start.sizeZ / 2 + (i / 3 - 1) * def.shore;
			if (terrainHeight(x, z, seed) < seaLevel - 1) water = true;
		}
		if (!water) return false;
	}
	if (def.biomes != 0 && !(def.biomes & (1u << biomeAt(start.x + start.sizeX / 2, start.z + start.sizeZ / 2, ground, seed)))) return false;
	if (def.floats >= 0) {
		start.y = seaLevel - def.floats;
	} else if (def.underground > 0) {
		start.y = ground - def.underground;
		if (surface) {
			// the shaft ends one block above the ground
			if (ground + 2 - start.y < start.sizeY) return false;
			start.sizeY = ground + 2 - start.y;
		} else if (start.y + start.sizeY > lowest - 2) {
			return false;
		}
	} else {
		start.y = ground - def.ground;
	}
	if (start.y < 1 || start.y + start.sizeY >= chunkHeight) return false;
	if (overlapsEarlier(s, start, seed)) return false;
	layout.count = 1;
	layout.parts[0] = start;
	if (def.stitched) stitch(s, layout, ground, start.x + start.sizeX / 2, start.z + start.sizeZ / 2, h ^ 0x9e3779b9, seed);
	return true;
}

// does the part collide with a structure that has priority
private bool overlapsEarlier(int s, ref const Part part, uint seed) {
	foreach (other; 0 .. s) {
		if (overlaps(other, part.x, part.z, part.sizeX, part.sizeZ, levelsOf(structures[s], part.piece), seed)) return true;
	}
	return false;
}

// adds pieces at the free connectors, breadth first
private void stitch(int s, ref Layout layout, int ground, int centerX, int centerZ, uint state, uint seed) {
	const Structure* def = &structures[s];
	uint random(uint range) {
		state ^= state << 13;
		state ^= state >> 17;
		state ^= state << 5;
		if (state == 0) state = 1;
		return state % range;
	}
	static immutable int[2][4] step = [[0, -1], [1, 0], [0, 1], [-1, 0]];

	for (int i = 0; i < layout.count; i++) {
		int depth = layout.parts[i].depth + 1;
		if (depth > def.depthLimit) continue;
		const Piece* from = &def.pieces[layout.parts[i].piece];
		foreach (c; 0 .. from.connectorCount) {
			if (layout.parts[i].connected & (1 << c)) continue;
			if (layout.count >= def.pieceLimit) return;
			const Connector* connector = &from.connectors[c];
			const Pool* pool = &def.pools[def.kinds[connector.kind].pool];
			// the block in front of the connector, the new piece has one of its connectors there
			int dx, dz;
			turn(from, layout.parts[i].rotation, connector.x, connector.z, dx, dz);
			int direction = (connector.direction + layout.parts[i].rotation) & 3;
			int tx = layout.parts[i].x + dx + step[direction][0];
			int tz = layout.parts[i].z + dz + step[direction][1];
			int ty = layout.parts[i].y + connector.y;

			// a few tries, because a chosen piece may not fit
			attempts: foreach (attempt; 0 .. 4) {
				// pick by weight among the pieces that are allowed here
				bool allowed(ref const PoolEntry e) {
					if (e.piece < 0) return true;
					if (depth < def.pieces[e.piece].minDepth) return false;
					int used = 0;
					foreach (k; 0 .. layout.count) {
						if (layout.parts[k].piece == e.piece) used++;
					}
					return used < def.pieces[e.piece].limit;
				}
				int total = 0;
				foreach (ref e; pool.entries[0 .. pool.count]) {
					if (allowed(e)) total += e.weight;
				}
				if (total == 0) break;
				int choice = random(total);
				int picked = -1;
				foreach (ref e; pool.entries[0 .. pool.count]) {
					if (!allowed(e)) continue;
					choice -= e.weight;
					if (choice < 0) {
						picked = e.piece;
						break;
					}
				}
				if (picked < 0) break; // "nothing"

				const Piece* to = &def.pieces[picked];
				int first = random(to.connectorCount > 0 ? to.connectorCount : 1);
				foreach (k; 0 .. to.connectorCount) {
					int e = (first + k) % to.connectorCount;
					const Connector* entrance = &to.connectors[e];
					if (entrance.kind != connector.kind) continue;
					// turn it so that the entrance looks back
					Part part = makePart(def, picked, (direction + 2 - entrance.direction + 4) & 3);
					int ex, ez;
					turn(to, part.rotation, entrance.x, entrance.z, ex, ez);
					part.x = tx - ex;
					part.y = ty - entrance.y;
					part.z = tz - ez;
					part.depth = depth;
					if (!fits(s, layout, part, ground, centerX, centerZ, seed)) continue;
					part.connected = 1 << e;
					layout.parts[i].connected |= 1 << c;
					layout.parts[layout.count++] = part;
					break attempts;
				}
			}
		}
	}
}

private bool fits(int s, ref const Layout layout, ref const Part part, int ground, int centerX, int centerZ, uint seed) {
	const Structure* def = &structures[s];
	if (part.x < centerX - def.radius || part.x + part.sizeX > centerX + def.radius + 1) return false;
	if (part.z < centerZ - def.radius || part.z + part.sizeZ > centerZ + def.radius + 1) return false;
	if (part.y < 1 || part.y + part.sizeY >= chunkHeight) return false;
	foreach (ref p; layout.parts[0 .. layout.count]) {
		if (p.x < part.x + part.sizeX && part.x < p.x + p.sizeX && p.z < part.z + part.sizeZ && part.z < p.z + p.sizeZ
				&& p.y < part.y + part.sizeY && part.y < p.y + p.sizeY) return false;
	}
	int lowest, highest;
	groundRange(part.x, part.z, part.sizeX, part.sizeZ, seed, lowest, highest);
	if (def.underground > 0) {
		// stays covered by the ground
		if (part.y + part.sizeY > lowest - 2) return false;
	} else if (lowest <= seaLevel || lowest < ground - def.slope || highest > ground + def.slope) {
		return false;
	}
	return !overlapsEarlier(s, part, seed);
}

// is there an instance of structure s within the rectangle
private bool overlaps(int s, int x, int z, int sizeX, int sizeZ, uint levels, uint seed) {
	loadStructures();
	int spacing = structures[s].spacing;
	foreach (cz; floorDiv(z, spacing) .. floorDiv(z + sizeZ - 1, spacing) + 1) {
		foreach (cx; floorDiv(x, spacing) .. floorDiv(x + sizeX - 1, spacing) + 1) {
			const(Layout)* layout = structureInCell(s, cx, cz, seed);
			if (layout !is null && layout.touches(structures[s], x, z, sizeX, sizeZ, levels)) return true;
		}
	}
	return false;
}

// keeps trees away from the walls
bool nearStructure(int x, int z, int margin, uint seed) {
	foreach (s; 0 .. activeStructures()) {
		if (overlaps(s, x - margin, z - margin, 2 * margin + 1, 2 * margin + 1, onSurface, seed)) return true;
	}
	return false;
}

// writes the parts of all structures that lie inside of the chunk
void placeStructures(ref Chunk chunk, uint seed) {
	loadStructures();
	int ox = chunk.cx * chunkSize, oz = chunk.cz * chunkSize;
	foreach (s; 0 .. activeStructures()) {
		int spacing = structures[s].spacing;
		foreach (cz; floorDiv(oz, spacing) .. floorDiv(oz + chunkSize - 1, spacing) + 1) {
			foreach (cx; floorDiv(ox, spacing) .. floorDiv(ox + chunkSize - 1, spacing) + 1) {
				const(Layout)* layout = structureInCell(s, cx, cz, seed);
				if (layout is null || !layout.touches(structures[s], ox, oz, chunkSize, chunkSize, onSurface | below)) continue;
				// first clear above all pieces, then build them (they can be on top of each other)
				foreach (ref part; layout.parts[0 .. layout.count]) prepare(chunk, structures[s], part, seed);
				foreach (ref part; layout.parts[0 .. layout.count]) build(chunk, structures[s], part, seed);
			}
		}
	}
}

// foundation, and no trees or ground above the roof
private void prepare(ref Chunk chunk, ref const Structure def, ref const Part part, uint seed) {
	const Piece* piece = &def.pieces[part.piece];
	if (def.floats >= 0) return; // nothing grows on the sea
	bool underground = def.underground > 0;
	if (underground && piece.repeatUp == 0) return;
	foreach (v; 0 .. piece.depth) {
		foreach (u; 0 .. piece.width) {
			int dx, dz;
			turn(piece, part.rotation, u, v, dx, dz);
			int x = part.x + dx - chunk.cx * chunkSize;
			int z = part.z + dz - chunk.cz * chunkSize;
			if (x < 0 || x >= chunkSize || z < 0 || z >= chunkSize) continue;
			if (underground) {
				// only the shaft itself is open to the sky
				if (piece.get(u, piece.height - 1, v) == '_') continue;
			} else if (piece.get(u, 0, v) != '_') {
				for (int y = part.y - 1; y > terrainHeight(part.x + dx, part.z + dz, seed); y--) chunk.set(x, y, z, def.foundation);
			}
			foreach (y; part.y + part.sizeY .. chunkHeight) chunk.set(x, y, z, Block.air);
		}
	}
}

private void build(ref Chunk chunk, ref const Structure def, ref const Part part, uint seed) {
	const Piece* piece = &def.pieces[part.piece];
	foreach (v; 0 .. piece.depth) {
		foreach (u; 0 .. piece.width) {
			int dx, dz;
			turn(piece, part.rotation, u, v, dx, dz);
			int x = part.x + dx - chunk.cx * chunkSize;
			int z = part.z + dz - chunk.cz * chunkSize;
			if (x < 0 || x >= chunkSize || z < 0 || z >= chunkSize) continue;
			foreach (height; 0 .. part.sizeY) {
				// above the piece the top layers repeat (a shaft up to the surface)
				int layer = height < piece.height ? height : piece.height - piece.repeatUp + (height - piece.height) % piece.repeatUp;
				const PaletteEntry* e = &def.palette[piece.get(u, layer, v)];
				ubyte block = e.blocks[0];
				if (e.connector >= 0) {
					bool connected;
					foreach (c; 0 .. piece.connectorCount) {
						const Connector* k = &piece.connectors[c];
						if (k.x == u && k.y == layer && k.z == v) connected = (part.connected & (1 << c)) != 0;
					}
					block = connected ? def.kinds[e.connector].open : def.kinds[e.connector].closed;
				} else if (e.above) {
					bool connected;
					int nearest = -1;
					foreach (c; 0 .. piece.connectorCount) {
						const Connector* k = &piece.connectors[c];
						if (k.x == u && k.z == v && k.y < layer && k.y > nearest) {
							nearest = k.y;
							connected = (part.connected & (1 << c)) != 0;
						}
					}
					block = e.blocks[connected ? 0 : 1];
				} else if (e.count > 1) {
					// a random mix, the same for the same position
					int choice = hash2(part.x + dx, part.z + dz, seed + (part.y + height) * 7919) % e.total;
					foreach (i; 0 .. e.count) {
						block = e.blocks[i];
						choice -= e.weights[i];
						if (choice < 0) break;
					}
				}
				if (block != keepTerrain) chunk.set(x, part.y + height, z, rotateBlock(block, part.rotation));
			}
		}
	}
}
