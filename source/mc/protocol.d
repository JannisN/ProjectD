module mc.protocol;

// Messages between server and client. Every message is a frame: u32 length (type + payload), u8 type, payload.
// All numbers are little endian.

import functions;
import utils;
import mc.world;
import core.stdc.string : memmove, memcpy;

enum ushort defaultPort = 25565;
enum uint protocolVersion = 13;
enum float dayLength = 1200.0f; // seconds of a full day (20 minutes)
// how far a player sees, in chunks (radius). Every client chooses its own
enum int defaultViewDistance = 6;
enum int minViewDistance = 2;
enum int maxViewDistance = 16;
int clampViewDistance(int d) {
	return d < minViewDistance ? minViewDistance : (d > maxViewDistance ? maxViewDistance : d);
}
enum size_t maxMessageSize = 1 << 20;

enum float bowInterval = 0.7f; // seconds between two arrows

enum GameMode : ubyte { creative, survival }

// eyes of a rider relative to those of somebody who stands where the minecart is
enum float riderOffset = -0.35f;

// what stopped a bullet
enum ShotHit : ubyte { nothing, block, body_, head }

// (described in documentation/protocol.md)
enum MsgType : ubyte {
	// client -> server
	hello = 1, // u32 protocolVersion, string name
	position = 2, // f32 x, y, z, yaw, pitch
	setBlock = 3, // i32 x, i32 y, i32 z, u8 block
	interact = 4, // i32 x, i32 y, i32 z (right click on a lever, door, bed or treasure chest)
	chat = 5, // string text, lines starting with / are commands
	viewDistance = 6, // u8 chunks, how far the server has to send the world
	hitEntity = 7, // u32 id (left click on an entity)
	interactEntity = 8, // u32 id: sit down in a minecart, 0: get out
	steer = 9, // f32 forward, -1 .. 1: the rider pushes the minecart
	selectSlot = 10, // u8 slot of the hotbar that is in the hand, u8 item in it
	useItem = 11, // u8 item, i32 x, y, z: eat it, put a minecart onto the rail there, fill or empty a bucket,
	// shoot with the bow in the direction of the last position message, put on armor, use a hoe, seeds or a bone there
	startBreak = 12, // i32 x, y, z: survival mode, setBlock with air follows when enough time has passed
	moveSlot = 13, // u8 from, u8 to, u8 1 = only one piece
	craft = 14, // u8 index into recipes (items.d)
	dropItem = 15, // u8 slot, u8 1 = the whole stack
	respawn = 16, // (empty) after dying
	shoot = 17, // u8 item, u8 1 = aimed, f32 x, y, z: direction
	reload = 18, // (empty) the gun in the hand

	// server -> client
	welcome = 32, // u32 playerId, u32 seed, f32 x, y, z (spawn), f32 time of day
	chunk = 33, // i32 cx, i32 cz, rle compressed blocks
	blockUpdate = 34, // i32 x, y, z, u8 block
	playerJoin = 35, // u32 id, string name
	playerLeave = 36, // u32 id
	playerPos = 37, // u32 id, f32 x, y, z, yaw, pitch
	disconnect = 38, // string reason
	timeUpdate = 39, // f32 time in seconds
	chatMessage = 40, // string line to show in the chat
	teleport = 41, // f32 x, y, z
	explosion = 42, // f32 x, y, z
	entitySpawn = 43, // u32 id, u8 kind, u32 look, f32 x, y, z, yaw
	entityMove = 44, // u32 id, f32 x, y, z, yaw
	entityRemove = 45, // u32 id, u8 reason: 0 vanished, 1 died, 2 collected
	mount = 46, // u32 id of the minecart in which the player sits now, 0: none
	gameMode = 47, // u8 GameMode
	health = 48, // u8 health, u8 food (0 .. 20), u8 seconds of air. Health 0: dead
	inventory = 49, // 37 times (the last one is the armor) u8 item, u8 count, u8 wear
	knock = 50, // f32 dx, dy, dz: speed that is added to the player
	entityHurt = 51, // u32 id
	shot = 52, // u32 player, u8 item, u8 n, n times f32 x, y, z (where the bullet ended), u8 ShotHit
	held = 53, // u32 player, u8 item in the hand (0: nothing)
}

// growable byte buffer
struct ByteBuffer {
	ubyte* data;
	size_t length;
	size_t capacity;

	@disable this(ref return scope ByteBuffer rhs);
	~this() {
		if (data !is null) free(data);
	}
	void reserve(size_t needed) {
		if (needed <= capacity) return;
		size_t newCapacity = capacity == 0 ? 256 : capacity;
		while (newCapacity < needed) newCapacity *= 2;
		ubyte* n = cast(ubyte*) malloc(newCapacity);
		if (length > 0) memcpy(n, data, length);
		if (data !is null) free(data);
		data = n;
		capacity = newCapacity;
	}
	void append(const(ubyte)* p, size_t n) {
		reserve(length + n);
		memcpy(data + length, p, n);
		length += n;
	}
	void clear() {
		length = 0;
	}
	// removes the first n bytes
	void consume(size_t n) {
		if (n >= length) {
			length = 0;
			return;
		}
		memmove(data, data + n, length - n);
		length -= n;
	}
	const(ubyte)[] slice() {
		return data[0 .. length];
	}
}

struct Writer {
	ByteBuffer* buffer;
	void u8(ubyte v) {
		buffer.append(&v, 1);
	}
	void u16(ushort v) {
		ubyte[2] b = [cast(ubyte) v, cast(ubyte) (v >> 8)];
		buffer.append(b.ptr, 2);
	}
	void u32(uint v) {
		ubyte[4] b = [cast(ubyte) v, cast(ubyte) (v >> 8), cast(ubyte) (v >> 16), cast(ubyte) (v >> 24)];
		buffer.append(b.ptr, 4);
	}
	void i32(int v) {
		u32(cast(uint) v);
	}
	void f32(float v) {
		u32(*cast(uint*) &v);
	}
	// u8 length + characters
	void str(const(char)[] s) {
		size_t n = s.length > 255 ? 255 : s.length;
		u8(cast(ubyte) n);
		buffer.append(cast(const(ubyte)*) s.ptr, n);
	}
}

struct Reader {
	const(ubyte)[] data;
	size_t pos;
	bool ok = true;

	this(const(ubyte)[] data) {
		this.data = data;
	}
	bool has(size_t n) {
		if (pos + n > data.length) {
			ok = false;
			return false;
		}
		return true;
	}
	ubyte u8() {
		if (!has(1)) return 0;
		return data[pos++];
	}
	ushort u16() {
		if (!has(2)) return 0;
		ushort v = cast(ushort) (data[pos] | (data[pos + 1] << 8));
		pos += 2;
		return v;
	}
	uint u32() {
		if (!has(4)) return 0;
		uint v = data[pos] | (data[pos + 1] << 8) | (data[pos + 2] << 16) | (cast(uint) data[pos + 3] << 24);
		pos += 4;
		return v;
	}
	int i32() {
		return cast(int) u32();
	}
	float f32() {
		uint v = u32();
		return *cast(float*) &v;
	}
	// the string is only valid as long as the data is
	const(char)[] str() {
		size_t n = u8();
		if (!has(n)) return null;
		auto s = cast(const(char)[]) data[pos .. pos + n];
		pos += n;
		return s;
	}
	const(ubyte)[] rest() {
		auto r = data[pos .. $];
		pos = data.length;
		return r;
	}
}

// ---- chunk compression: runs of (u16 count, u8 block) ----

void compressChunk(ref Chunk chunk, ref ByteBuffer output) {
	Writer w = Writer(&output);
	size_t i = 0;
	while (i < chunkVolume) {
		ubyte b = chunk.blocks[i];
		size_t run = 1;
		while (i + run < chunkVolume && chunk.blocks[i + run] == b && run < 65535) run++;
		w.u16(cast(ushort) run);
		w.u8(b);
		i += run;
	}
}

// false if the data is damaged
bool decompressChunk(const(ubyte)[] data, ref Chunk chunk) {
	Reader r = Reader(data);
	size_t i = 0;
	while (i < chunkVolume) {
		size_t run = r.u16();
		ubyte b = r.u8();
		if (!r.ok || run == 0 || i + run > chunkVolume || b >= Block.count) return false;
		foreach (k; 0 .. run) chunk.blocks[i + k] = b;
		i += run;
	}
	return true;
}
