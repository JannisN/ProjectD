module mc.server_state;

// Everything besides the blocks that a server remembers: minecarts and the players of the survival mode. It is
// written into a second file next to the world file: "MCS2", then the carts, then the players. (MCS1 did not have the armor
// and the beds)

import functions;
import utils;
import mc.world;
import mc.items;
import mc.entity;
import mc.entities;
import mc.protocol;
import mc.survival;
import mc.server;
import core.stdc.stdio : fopen, fclose, fread, fwrite, rename, remove, FILE;

struct SavedPlayer {
	char[64] name;
	ubyte nameLength;
	GameMode mode;
	float health = 0, food = 0;
	float x = 0, y = 0, z = 0;
	Inventory inventory;
	bool hasBed;
	int bedX, bedY, bedZ;
}

struct ServerState {
	char[520] path = 0; // empty: nothing is saved
	Vector!SavedPlayer players; // everybody who was in the survival mode

	@disable this(ref return scope ServerState rhs);

	private SavedPlayer* find(const(char)[] name) {
		foreach (ref p; players) {
			if (p.name[0 .. p.nameLength] == name) return &p;
		}
		return null;
	}

	// Gives a player who joins what they had, true if they continue where they were. Names are not protected:
	// whoever uses one gets it
	bool restore(ref Server server, ServerClient* c) {
		if (isDouble(server, c)) return false;
		SavedPlayer* p = find(c.name[]);
		if (p is null) return false;
		c.survivor.mode = p.mode;
		c.survivor.inventory = p.inventory;
		c.hasBed = p.hasBed;
		c.bedX = p.bedX;
		c.bedY = p.bedY;
		c.bedZ = p.bedZ;
		if (p.mode != GameMode.survival || p.health <= 0) return false; // starts at the spawn point
		c.survivor.health = p.health;
		c.survivor.food = p.food;
		c.x = p.x;
		c.y = p.y;
		c.z = p.z;
		return true;
	}

	// somebody else with the same name joined earlier
	private static bool isDouble(ref Server server, ServerClient* c) {
		foreach (o; server.clients) {
			if (o !is null && o !is c && o.joined && o.id < c.id && o.name[] == c.name[]) return true;
		}
		return false;
	}

	void remember(ref Server server, ServerClient* c) {
		if (c.name.length == 0 || c.name.length > 64 || isDouble(server, c)) return;
		SavedPlayer* p = find(c.name[]);
		if (p is null) {
			// nothing to remember about players who were always in the creative mode
			if (c.survivor.mode == server.defaultMode && c.survivor.mode == GameMode.creative) return;
			players.resize(players.length + 1);
			p = &players[players.length - 1];
			*p = SavedPlayer();
			p.nameLength = cast(ubyte) c.name.length;
			foreach (i, ch; c.name[]) p.name[i] = ch;
		}
		p.mode = c.survivor.mode;
		p.health = c.survivor.health;
		p.food = c.survivor.food;
		p.x = c.x;
		p.y = c.y + (c.riding != 0 ? 1.2f : 0); // above the cart
		p.z = c.z;
		p.inventory = c.survivor.inventory;
		p.hasBed = c.hasBed;
		p.bedX = c.bedX;
		p.bedY = c.bedY;
		p.bedZ = c.bedZ;
	}

	void save(ref Server server) {
		if (path[0] == 0) return;
		foreach (c; server.clients) {
			if (c !is null && c.joined) remember(server, c);
		}
		ByteBuffer buffer;
		Writer w = Writer(&buffer);
		w.u8('M');
		w.u8('C');
		w.u8('S');
		w.u8('2');
		w.u32(server.entities.countKind(EntityKind.minecart));
		foreach (ref m; server.entities.mobs[0 .. server.entities.count]) {
			if (m.kind != EntityKind.minecart) continue;
			w.f32(m.x);
			w.f32(m.y);
			w.f32(m.z);
			w.f32(m.yaw);
		}
		w.u32(cast(uint) players.length);
		foreach (ref p; players) {
			w.str(p.name[0 .. p.nameLength]);
			w.u8(p.mode);
			w.f32(p.health);
			w.f32(p.food);
			w.f32(p.x);
			w.f32(p.y);
			w.f32(p.z);
			foreach (ref slot; p.inventory.slots) {
				w.u8(slot.item);
				w.u8(slot.count);
				w.u8(slot.wear);
			}
			w.u8(p.hasBed ? 1 : 0);
			w.i32(p.bedX);
			w.i32(p.bedY);
			w.i32(p.bedZ);
		}
		// a complete new file replaces the old one, so that there is always a whole one
		char[528] temporary = 0;
		size_t n = 0;
		while (path[n] != 0) {
			temporary[n] = path[n];
			n++;
		}
		temporary[n .. n + 4] = ".new";
		FILE* f = fopen(temporary.ptr, "wb");
		if (f is null) return;
		bool complete = fwrite(buffer.data, 1, buffer.length, f) == buffer.length;
		if (fclose(f) != 0 || !complete) return;
		version (Windows) remove(path.ptr); // rename does not replace files there
		rename(temporary.ptr, path.ptr);
	}

	// worldPath: name of the world file. False if there is a file that cannot be used
	bool load(ref Server server, const(char)[] worldPath) {
		if (worldPath.length + 7 > path.length) return true;
		path[] = 0;
		path[0 .. worldPath.length] = worldPath[];
		path[worldPath.length .. worldPath.length + 6] = ".state";
		FILE* f = fopen(path.ptr, "rb");
		if (f is null) return true;
		ByteBuffer buffer;
		ubyte[4096] part;
		while (true) {
			size_t n = fread(part.ptr, 1, part.length, f);
			if (n == 0) break;
			buffer.append(part.ptr, n);
		}
		fclose(f);
		if (read(server, buffer.slice())) {
			writeln("loaded ", server.entities.count, " minecarts and ", players.length, " players");
			return true;
		}
		writeln("the file with players and minecarts is damaged, move it away to start without it");
		return false;
	}

	private bool read(ref Server server, const(ubyte)[] data) {
		static bool inWorld(float x, float y, float z) {
			return x > -1e6f && x < 1e6f && y > -100 && y < 1000 && z > -1e6f && z < 1e6f;
		}
		Reader r = Reader(data);
		if (r.u8() != 'M' || r.u8() != 'C' || r.u8() != 'S') return false;
		ubyte fileVersion = r.u8();
		if (fileVersion != '1' && fileVersion != '2') return false;
		uint carts = r.u32();
		foreach (i; 0 .. carts) {
			float x = r.f32(), y = r.f32(), z = r.f32(), yaw = r.f32();
			if (!r.ok || !inWorld(x, y, z)) return false;
			// the rail below has to be there
			server.chunkAt(floorDiv(cast(int) floorf(x), chunkSize), floorDiv(cast(int) floorf(z), chunkSize));
			Mob* m = server.entities.spawn(EntityKind.minecart, x, y, z);
			if (m !is null) m.yaw = yaw;
		}
		uint count = r.u32();
		foreach (i; 0 .. count) {
			SavedPlayer p;
			auto name = r.str();
			ubyte mode = r.u8();
			p.health = r.f32();
			p.food = r.f32();
			p.x = r.f32();
			p.y = r.f32();
			p.z = r.f32();
			foreach (ref slot; p.inventory.slots[0 .. fileVersion == '1' ? inventorySlots : $]) {
				slot.item = r.u8();
				slot.count = r.u8();
				slot.wear = r.u8();
				if (!isItem(slot.item) || slot.count == 0) slot = Stack();
			}
			if (!isArmor(p.inventory.slots[armorSlot].item)) p.inventory.slots[armorSlot] = Stack();
			if (fileVersion != '1') {
				p.hasBed = r.u8() == 1;
				p.bedX = r.i32();
				p.bedY = r.i32();
				p.bedZ = r.i32();
				if (!inWorld(p.bedX, p.bedY, p.bedZ)) p.hasBed = false;
			}
			if (!r.ok || name.length == 0 || name.length > 64 || mode > GameMode.max || !inWorld(p.x, p.y, p.z)) return false;
			if (!(p.health >= 0 && p.health <= maxHealth)) p.health = maxHealth;
			if (!(p.food >= 0 && p.food <= maxFood)) p.food = maxFood;
			p.mode = cast(GameMode) mode;
			p.nameLength = cast(ubyte) name.length;
			foreach (k, ch; name) p.name[k] = ch;
			players.resize(players.length + 1);
			players[players.length - 1] = p;
		}
		return r.ok;
	}
}

private import core.stdc.math : floorf;
