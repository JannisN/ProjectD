module mc.structure_file;

// Parser of the structure files (*.mcs), see mc/structures/README.md for the format.

import functions;
import utils;
import mc.world;
import mc.terrain : Biome;

enum int maxPieceSize = 32; // x and z
enum int maxPieceHeight = 40;
enum int maxPieces = 24;
enum int maxPools = 8;
enum int maxPoolEntries = 16;
enum int maxConnectorKinds = 16;
enum int maxPieceConnectors = 8;
enum int maxMix = 6;
enum int maxParts = 96; // pieces in one generated structure
enum ubyte keepTerrain = 255;

// what a character of a layer stands for
struct PaletteEntry {
	bool defined;
	bool above; // a doorway: opens with the connector below it, blocks[0] if so, blocks[1] if not
	int connector = -1; // index into kinds
	int count; // blocks, one of them is picked at random
	ubyte[maxMix] blocks;
	int[maxMix] weights;
	int total;
}

struct ConnectorKind {
	const(char)[] poolName;
	int pool;
	ubyte open; // the block of the connector if a piece is attached there
	ubyte closed; // ... if not
}

struct PoolEntry {
	const(char)[] pieceName;
	int piece; // -1: nothing
	int weight;
}

struct Pool {
	const(char)[] name;
	int count;
	PoolEntry[maxPoolEntries] entries;
}

struct Connector {
	int x, y, z; // within the piece
	int direction; // the side of the piece it is on: 0 north, 1 east, 2 south, 3 west
	int kind;
}

struct Piece {
	const(char)[] name;
	int width, depth, height; // x, z, y
	int limit = maxParts; // instances in one structure
	int minDepth; // connections from the first piece
	int repeatUp; // underground: the top layers that repeat until the surface is reached
	ubyte* cells; // characters, height * depth * width, never freed
	int connectorCount;
	Connector[maxPieceConnectors] connectors;

	ubyte get(int x, int y, int z) const {
		return cells[(y * depth + z) * width + x];
	}
}

struct Structure {
	const(char)[] name;
	int ground; // index of the layer that replaces the surface of the ground
	int spacing; // size of a cell in blocks
	int chance; // percent of the cells that contain the structure
	uint salt; // different structures use different random numbers
	ubyte foundation = Block.cobblestone; // fills the gap below the lowest layer
	// stitched structures
	int radius; // how far pieces can be from the start
	int pieceLimit = maxParts;
	int depthLimit = 8;
	int shore = 0; // there has to be water this many blocks from the middle, 0: does not matter
	int tries = 1; // how many places are tried in a cell
	int slope = 3; // how much the ground may differ from the start
	int underground; // blocks between the surface and the floor of the start, 0: on the surface
	bool stitched; // has connectors
	uint biomes; // one bit for each Biome in which it can start, 0: all with dry land
	int floats = -1; // on water: index of the layer at the surface of the sea, -1: stands on the ground
	int pieceCount;
	Piece[maxPieces] pieces; // the first one is the start
	int poolCount;
	Pool[maxPools] pools;
	int kindCount;
	ConnectorKind[maxConnectorKinds] kinds;
	PaletteEntry[128] palette;
}

// the names in the files are the names of the members of Block, like "planks" or "leverOff"
private bool blockByName(const(char)[] name, ref ubyte block) {
	static foreach (member; __traits(allMembers, Block)) {
		static if (member != "count") {
			if (name == member) {
				block = __traits(getMember, Block, member);
				return true;
			}
		}
	}
	return false;
}

private bool biomeByName(const(char)[] name, ref uint bit) {
	static foreach (member; __traits(allMembers, Biome)) {
		if (name == member) {
			bit = 1u << __traits(getMember, Biome, member);
			return true;
		}
	}
	return false;
}

// removes and returns the first word
private const(char)[] word(ref const(char)[] line) {
	size_t i = 0;
	while (i < line.length && line[i] != ' ' && line[i] != '\t') i++;
	auto result = line[0 .. i];
	while (i < line.length && (line[i] == ' ' || line[i] == '\t')) i++;
	line = line[i .. $];
	return result;
}

private bool number(const(char)[] text, ref int value) {
	if (text.length == 0 || text.length > 9) return false;
	int v = 0;
	foreach (c; text) {
		if (c < '0' || c > '9') return false;
		v = v * 10 + (c - '0');
	}
	value = v;
	return true;
}

// splits "name:number", the number is 1 if it is missing
private bool weighted(const(char)[] text, ref const(char)[] name, ref int weight) {
	size_t i = 0;
	while (i < text.length && text[i] != ':' && text[i] != '=') i++;
	name = text[0 .. i];
	weight = 1;
	if (i == text.length) return true;
	return number(text[i + 1 .. $], weight) && weight > 0 && weight <= 10000;
}

private int kindOrPool(string what)(ref Structure s, const(char)[] name) {
	foreach (i; 0 .. s.poolCount) {
		if (s.pools[i].name == name) return i;
	}
	return -1;
}

// false: error says what is wrong in which line. The names keep pointing into text
bool parseStructure(string name, const(char)[] text, ref Structure s, ref const(char)[] error, ref int lineNumber) {
	s = Structure.init;
	s.name = name;
	lineNumber = 0;

	s.palette['.'].defined = true;
	s.palette['.'].count = 1;
	s.palette['.'].total = 1;
	s.palette['.'].weights[0] = 1;
	s.palette['.'].blocks[0] = Block.air;
	s.palette['_'] = s.palette['.'];
	s.palette['_'].blocks[0] = keepTerrain;

	enum int capacity = maxPieceSize * maxPieceSize * maxPieceHeight;
	ubyte* cells = cast(ubyte*) malloc(capacity);
	scope (exit) free(cells);
	int used = 0;
	bool version_;
	bool inLayer;
	int rows = 0, repeat = 1;
	Piece* piece = null;

	bool fail(const(char)[] message) {
		error = message;
		return false;
	}
	// ends the layer that is being read
	bool finishLayer() {
		if (!inLayer) return true;
		inLayer = false;
		if (rows == 0) return fail("empty layer");
		if (piece.depth == 0) piece.depth = rows;
		if (rows != piece.depth) return fail("all layers of a piece need the same number of rows");
		int size = piece.width * piece.depth;
		if (piece.height + repeat > maxPieceHeight) return fail("too many layers");
		if (used + size * (repeat - 1) > capacity) return fail("piece too large");
		foreach (copy; 1 .. repeat) {
			foreach (i; 0 .. size) cells[used + i] = cells[used - size + i];
			used += size;
		}
		piece.height += repeat;
		return true;
	}
	// stores the cells of the piece and finds its connectors
	bool finishPiece() {
		if (piece is null) return true;
		if (!finishLayer()) return false;
		if (piece.height == 0) return fail("piece without layers");
		piece.cells = cast(ubyte*) malloc(used);
		piece.cells[0 .. used] = cells[0 .. used];
		foreach (y; 0 .. piece.height) {
			foreach (z; 0 .. piece.depth) {
				foreach (x; 0 .. piece.width) {
					int kind = s.palette[piece.get(x, y, z)].connector;
					if (kind < 0) continue;
					int sides = 0, direction = 0;
					if (z == 0) { sides++; direction = 0; }
					if (x == piece.width - 1) { sides++; direction = 1; }
					if (z == piece.depth - 1) { sides++; direction = 2; }
					if (x == 0) { sides++; direction = 3; }
					if (sides != 1) return fail("a connector has to be on one edge of its piece, not inside or in a corner");
					if (piece.connectorCount == maxPieceConnectors) return fail("too many connectors in one piece");
					piece.connectors[piece.connectorCount++] = Connector(x, y, z, direction, kind);
					s.stitched = true;
				}
			}
		}
		piece = null;
		used = 0;
		return true;
	}
	bool newPiece(const(char)[] pieceName) {
		if (!finishPiece()) return false;
		if (s.pieceCount == maxPieces) return fail("too many pieces");
		foreach (i; 0 .. s.pieceCount) {
			if (s.pieces[i].name == pieceName) return fail("two pieces with the same name");
		}
		piece = &s.pieces[s.pieceCount++];
		piece.name = pieceName;
		used = 0;
		return true;
	}

	size_t pos = 0;
	while (pos < text.length) {
		size_t end = pos;
		while (end < text.length && text[end] != '\n') end++;
		const(char)[] line = text[pos .. end];
		pos = end + 1;
		lineNumber++;
		while (line.length > 0 && (line[$ - 1] == ' ' || line[$ - 1] == '\t' || line[$ - 1] == '\r')) line = line[0 .. $ - 1];
		if (line.length == 0 || line[0] == '#') continue;

		const(char)[] rest = line;
		auto first = word(rest);
		if (!version_) {
			if (first != "mcstructure" || rest != "1") return fail("the file has to start with 'mcstructure 1'");
			version_ = true;
		} else if (first == "layer") {
			if (piece is null && !newPiece("main")) return false;
			if (!finishLayer()) return false;
			repeat = 1;
			if (rest.length > 0 && (!number(rest, repeat) || repeat < 1 || repeat > maxPieceHeight)) return fail("layer takes an optional repeat count");
			inLayer = true;
			rows = 0;
		} else if (first == "piece") {
			if (rest.length == 0) return fail("piece takes a name");
			if (!newPiece(rest)) return false;
		} else if (piece !is null && (first == "limit" || first == "min_depth" || first == "repeat_up") && !inLayer) {
			int value;
			if (!number(rest, value)) return fail("expected a number");
			if (first == "limit") piece.limit = value;
			else if (first == "min_depth") piece.minDepth = value;
			else piece.repeatUp = value;
		} else if (inLayer) {
			if (piece.width == 0) piece.width = cast(int) line.length;
			if (line.length != piece.width) return fail("all rows of a piece need the same length");
			if (piece.width > maxPieceSize || rows >= maxPieceSize) return fail("piece too large");
			if (used + piece.width > capacity) return fail("piece too large");
			foreach (c; line) {
				if (c >= 128 || !s.palette[c].defined) return fail("character without a 'block' or 'connector' line");
				cells[used++] = c;
			}
			rows++;
		} else if (piece !is null) {
			return fail("expected layer, piece, limit, min_depth or repeat_up");
		} else if (first == "block" || first == "connector" || first == "above") {
			auto key = word(rest);
			if (key.length != 1 || key[0] >= 128 || key[0] <= ' ' || key[0] == '#') return fail("block, connector and above take a single character first");
			if (key[0] == '.' || key[0] == '_') return fail("'.' (air) and '_' (terrain) cannot be redefined");
			PaletteEntry* e = &s.palette[key[0]];
			*e = PaletteEntry.init;
			e.defined = true;
			if (first == "block") {
				// one block or a random mix: name:weight name:weight
				while (rest.length > 0) {
					const(char)[] blockName;
					int weight;
					if (!weighted(word(rest), blockName, weight)) return fail("weights are positive numbers");
					if (e.count == maxMix) return fail("too many blocks in one mix");
					if (!blockByName(blockName, e.blocks[e.count])) return fail("unknown block name");
					e.weights[e.count++] = weight;
					e.total += weight;
				}
				if (e.count == 0) return fail("block takes a character and a block name");
			} else if (first == "above") {
				auto open = word(rest);
				auto closed = word(rest);
				if (!blockByName(open, e.blocks[0]) || !blockByName(closed, e.blocks[1]) || rest.length > 0) {
					return fail("above takes: character block_if_connected block_if_not");
				}
				e.above = true;
				e.count = 1;
			} else {
				if (s.kindCount == maxConnectorKinds) return fail("too many connectors");
				e.connector = s.kindCount;
				ConnectorKind* k = &s.kinds[s.kindCount++];
				k.poolName = word(rest);
				auto open = word(rest);
				auto closed = word(rest);
				if (k.poolName.length == 0 || !blockByName(open, k.open) || !blockByName(closed, k.closed) || rest.length > 0) {
					return fail("connector takes: character pool block_if_connected block_if_not");
				}
			}
		} else if (first == "pool") {
			auto poolName = word(rest);
			if (poolName.length == 0 || s.poolCount == maxPools) return fail("too many pools or no name");
			if (kindOrPool!"pool"(s, poolName) >= 0) return fail("two pools with the same name");
			Pool* pool = &s.pools[s.poolCount++];
			pool.name = poolName;
			while (rest.length > 0) {
				PoolEntry entry;
				if (!weighted(word(rest), entry.pieceName, entry.weight)) return fail("weights are positive numbers");
				if (pool.count == maxPoolEntries) return fail("too many entries in one pool");
				pool.entries[pool.count++] = entry;
			}
			if (pool.count == 0) return fail("empty pool");
		} else if (first == "biomes") {
			while (rest.length > 0) {
				uint bit;
				if (!biomeByName(word(rest), bit)) return fail("unknown biome");
				s.biomes |= bit;
			}
		} else if (first == "foundation") {
			if (!blockByName(rest, s.foundation)) return fail("unknown block name");
		} else {
			int value;
			if (!number(rest, value)) return fail("expected a number");
			if (first == "spacing") s.spacing = value;
			else if (first == "chance") s.chance = value;
			else if (first == "salt") s.salt = value;
			else if (first == "ground") s.ground = value;
			else if (first == "radius") s.radius = value;
			else if (first == "pieces") s.pieceLimit = value;
			else if (first == "depth") s.depthLimit = value;
			else if (first == "slope") s.slope = value;
			else if (first == "shore") s.shore = value;
			else if (first == "tries") s.tries = value;
			else if (first == "underground") s.underground = value;
			else if (first == "floats") s.floats = value;
			else return fail("unknown setting");
		}
	}
	if (!finishPiece()) return false;

	// checks of the whole file
	if (s.pieceCount == 0) return fail("no layers");
	foreach (i; 0 .. s.pieceCount) {
		Piece* p = &s.pieces[i];
		if (s.floats >= p.height) return fail("floats has to be one of the layers of every piece");
		if (s.ground >= p.height) return fail("ground has to be one of the layers of every piece");
		if (p.repeatUp > 0 && (i != 0 || s.underground == 0 || p.repeatUp > p.height)) {
			return fail("repeat_up is only for the first piece of an underground structure");
		}
		if (s.stitched) {
			if (p.width > s.radius || p.depth > s.radius) return fail("radius has to be at least the size of the largest piece");
		} else if (s.spacing <= p.width || s.spacing <= p.depth) {
			return fail("spacing has to be larger than the structure");
		}
	}
	if (s.stitched) {
		if (s.radius < 1 || s.radius > 96) return fail("stitched structures need a radius from 1 to 96");
		if (s.spacing <= 2 * s.radius + 1) return fail("spacing has to be more than twice the radius");
		if (s.pieceLimit > maxParts) return fail("too many pieces");
	} else if (s.pieceCount > 1) {
		return fail("pieces need connectors to be put together");
	}
	foreach (i; 0 .. s.kindCount) {
		s.kinds[i].pool = kindOrPool!"pool"(s, s.kinds[i].poolName);
		if (s.kinds[i].pool < 0) return fail("a connector uses a pool that does not exist");
	}
	foreach (i; 0 .. s.poolCount) {
		foreach (ref entry; s.pools[i].entries[0 .. s.pools[i].count]) {
			entry.piece = -1;
			if (entry.pieceName == "nothing") continue;
			foreach (k; 0 .. s.pieceCount) {
				if (s.pieces[k].name == entry.pieceName) entry.piece = k;
			}
			if (entry.piece < 0) return fail("a pool uses a piece that does not exist");
		}
	}
	if (s.floats >= 0 && (s.stitched || s.underground > 0)) return fail("what floats has one piece");
	if (s.chance > 100) return fail("chance is a percentage");
	if (s.salt == 0) {
		foreach (c; name) s.salt = s.salt * 31 + c;
	}
	return true;
}
