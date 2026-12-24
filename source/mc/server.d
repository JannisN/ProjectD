module mc.server;

// Dedicated server. Configure with MC_PORT (default 25565), MC_SEED (default 1337) and MC_WORLD
// (save file, default world.mcw, "none" disables saving),
// MC_GAMEMODE = creative | survival (of new players), MC_ENTITIES (how many creatures), MC_COMMANDS=0.
// Build (from source/): ldc2 -defaultlib= -debuglib= -preview=in -I. -Jmc/structures -i mc/server.d object.d -of=mcserver

import functions;
import utils;
import mc.world;
import mc.terrain;
import mc.protocol;
import mc.net;
import mc.redstone;
import mc.mechanics;
import mc.models : hasCollision;
import mc.entity;
import mc.entities;
import mc.server_commands : runCommand;
import mc.survival;
import mc.server_survival;
import mc.server_state;
import mc.growth : growAround;
import mc.vmath : sunDirection;
import core.stdc.string : memset;
import core.stdc.stdio : fflush, FILE, fopen, fclose, fread, fwrite;
import mc.config;
import core.stdc.math : sqrtf, floorf;

enum int maxClients = 16;
enum int chunksPerTick = 4;
enum double tickRate = 20;

struct ServerClient {
	Connection connection;
	uint id;
	String name;
	bool joined; // hello received
	float age = 0; // seconds since connecting
	float x = 0, y = 0, z = 0, yaw = 0, pitch = 0;
	Vector!ulong sent; // chunks the client has
	int viewDistance = defaultViewDistance;
	// everything around this chunk has been sent
	bool streamed;
	int streamedX, streamedZ;
	Survivor survivor; // also has the game mode
	uint riding; // id of the minecart, 0: none
	ubyte shownItem; // what the others think is in the hand
	bool hasBed; // where the player starts again
	int bedX, bedY, bedZ;
	double sleptAt = -1000; // on the clock uptime
}

struct Spot {
	int x, y, z;
}

struct Fuse {
	int x, y, z;
	float left = 0; // seconds
}

struct Server {
	Socket listener = invalidSocket;
	World world;
	uint seed;
	uint nextId = 1;
	float time = 0; // seconds, the sun position follows from it
	float timeBroadcast = 0;
	Redstone redstone;
	Vector!Fuse fuses; // lit tnt
	size_t fuseCount;
	float simTimer = 0;
	Entities entities;
	Vector!Spot unsettled; // places where something may fall or lose its support
	size_t unsettledCount;
	float entityTimer = 0;
	uint announced = 1; // the clients know the entities with a lower id
	FILE* saveFile; // log of all block edits
	ServerClient*[maxClients] clients;
	double uptime = 0; // seconds
	GameMode defaultMode; // of new players
	ServerState state;
	float saveTimer = 0;
	uint randomState = 0x6b8b4567;
	bool commandsAllowed = true; // commands that change the world, MC_COMMANDS=0 turns them off

	@disable this(ref return scope Server rhs);

	uint random() {
		randomState ^= randomState << 13;
		randomState ^= randomState >> 17;
		randomState ^= randomState << 5;
		return randomState >> 4;
	}

	Chunk* chunkAt(int cx, int cz) {
		Chunk* c = world.find(cx, cz);
		if (c is null) {
			c = world.getOrCreate(cx, cz);
			generateChunk(*c, seed);
			// redstone parts of generated structures
			foreach (i; 0 .. chunkVolume) {
				ubyte b = c.blocks[i];
				if (isRedstonePart(b)) {
					int x = i % chunkSize, z = (i / chunkSize) % chunkSize, y = i / (chunkSize * chunkSize);
					redstone.blockChanged(cx * chunkSize + x, y, cz * chunkSize + z, b);
				}
			}
		}
		return c;
	}

	// the nearest dry column to the origin, searched in growing squares
	void spawnPoint(out float x, out float y, out float z) {
		int sx = 8, sz = 8;
		search: foreach (radius; 0 .. 64) {
			foreach (dz; -radius .. radius + 1) {
				foreach (dx; -radius .. radius + 1) {
					int cx = 8 + dx * 8, cz = 8 + dz * 8;
					if (terrainHeight(cx, cz, seed) > seaLevel + 1) {
						sx = cx;
						sz = cz;
						break search;
					}
				}
			}
		}
		chunkAt(floorDiv(sx, chunkSize), floorDiv(sz, chunkSize));
		int h = chunkHeight - 1;
		while (h > 0 && !isSolid(world.getBlock(sx, h, sz))) h--;
		x = sx + 0.5f;
		y = h + 1.01f;
		z = sz + 0.5f;
	}

	bool start(ushort port) {
		netInit();
		listener = netListen(port);
		return listener != invalidSocket;
	}

	bool touchesWater(int x, int y, int z) {
		return world.getBlock(x, y + 1, z) == Block.water || world.getBlock(x - 1, y, z) == Block.water || world.getBlock(x + 1, y, z) == Block.water
			|| world.getBlock(x, y, z - 1) == Block.water || world.getBlock(x, y, z + 1) == Block.water;
	}

	// every block change goes through here so that the redstone parts are tracked
	bool placeBlock(int x, int y, int z, ubyte b) {
		if (!world.setBlock(x, y, z, b)) return false;
		redstone.blockChanged(x, y, z, b);
		// this block and the one on top of it have to be checked
		foreach (dy; 0 .. 2) {
			if (unsettledCount >= unsettled.length) unsettled.resize(unsettledCount * 2 + 64);
			unsettled[unsettledCount++] = Spot(x, y + dy, z);
		}
		return true;
	}

	// water and lava that touch: the lava becomes obsidian
	private void cool(int x, int y, int z, ubyte b) {
		foreach (ref d; directions) {
			ubyte other = world.getBlock(x + d[0], y + d[1], z + d[2]);
			if (b == Block.lava && other == Block.water) {
				changeBlock(x, y, z, Block.obsidian);
				return;
			}
			if (b == Block.water && other == Block.lava) changeBlock(x + d[0], y + d[1], z + d[2], Block.obsidian);
		}
	}

	// sand falls by one block per step, torches and rails without ground under them break
	void settle() {
		size_t n = unsettledCount;
		foreach (i; 0 .. n) {
			Spot s = unsettled[i];
			if (s.y <= 0 || s.y >= chunkHeight) continue;
			ubyte b = world.getBlock(s.x, s.y, s.z);
			if (isFluid(b)) cool(s.x, s.y, s.z, b);
			if (isFalling(b)) {
				ubyte under = world.getBlock(s.x, s.y - 1, s.z);
				if (!givesWay(under)) continue;
				// water closes the gap again
				ubyte left = isFluid(under) ? under : Block.air;
				editBlock(s.x, s.y - 1, s.z, b);
				changeBlock(s.x, s.y, s.z, left);
			} else if (needsGround(b) && !carries(world.getBlock(s.x, s.y - 1, s.z), b)) {
				changeBlock(s.x, s.y, s.z, Block.air);
				dropBlock(this, b, s.x, s.y, s.z);
			}
		}
		// keep what was added in the meantime
		foreach (i; n .. unsettledCount) unsettled[i - n] = unsettled[i];
		unsettledCount -= n;
	}

	// a change that did not come from the client's own prediction: apply, save and tell everybody
	bool changeBlock(int x, int y, int z, ubyte b) {
		chunkAt(floorDiv(x, chunkSize), floorDiv(z, chunkSize));
		if (world.getBlock(x, y, z) == b || !placeBlock(x, y, z, b)) return false;
		saveEdit(x, y, z, b);
		broadcast(MsgType.blockUpdate, (ref Writer w) { w.i32(x); w.i32(y); w.i32(z); w.u8(b); });
		return true;
	}

	void apply(ref Vector!Change changes) {
		foreach (ch; changes) changeBlock(ch.x, ch.y, ch.z, ch.block);
	}

	// changes one block and whatever belongs to it (other half of a door or piston)
	bool editBlock(int x, int y, int z, ubyte b) {
		chunkAt(floorDiv(x, chunkSize), floorDiv(z, chunkSize));
		if (world.getBlock(x, y, z) == b) return false;
		Vector!Change changes;
		if (!mc.mechanics.edit(world, x, y, z, b, changes)) return false;
		apply(changes);
		return true;
	}

	// pistons push and pull, doors swing, tnt is lit
	void perform(ref const Action a) {
		Vector!Change changes;
		switch (a.kind) {
			case ActionKind.extend: {
				// load what the piston could reach into
				foreach (d; directions) {
					chunkAt(floorDiv(a.x + d[0] * (pushLimit + 1), chunkSize), floorDiv(a.z + d[2] * (pushLimit + 1), chunkSize));
				}
				extendPiston(world, a.x, a.y, a.z, changes);
				break;
			}
			case ActionKind.retract: retractPiston(world, a.x, a.y, a.z, changes); break;
			case ActionKind.openDoor: setDoor(world, a.x, a.y, a.z, true, changes); break;
			case ActionKind.closeDoor: setDoor(world, a.x, a.y, a.z, false, changes); break;
			case ActionKind.ignite:
				if (world.getBlock(a.x, a.y, a.z) == Block.tnt) light(a.x, a.y, a.z, 2.5f);
				break;
			default: break;
		}
		apply(changes);
	}

	void light(int x, int y, int z, float seconds) {
		changeBlock(x, y, z, Block.tntPrimed);
		setFuse(x, y, z, seconds);
	}

	private void setFuse(int x, int y, int z, float seconds) {
		if (fuseCount == fuses.length) fuses.resize(fuseCount + 16);
		fuses[fuseCount++] = Fuse(x, y, z, seconds);
	}

	// counts the fuses down, called 10 times per second
	void burnFuses(float dt) {
		// lit tnt from the world file has no fuse yet
		foreach (p; redstone.parts) {
			ubyte b = world.getBlock(p.x, p.y, p.z);
			if (b != Block.tntPrimed && b != Block.tntFlash) continue;
			bool known = false;
			foreach (i; 0 .. fuseCount) {
				if (fuses[i].x == p.x && fuses[i].y == p.y && fuses[i].z == p.z) known = true;
			}
			if (!known) setFuse(p.x, p.y, p.z, 2.5f);
		}
		size_t i = 0;
		while (i < fuseCount) {
			Fuse f = fuses[i];
			fuses[i].left -= dt;
			ubyte b = world.getBlock(f.x, f.y, f.z);
			bool lit = b == Block.tntPrimed || b == Block.tntFlash;
			if (lit && fuses[i].left > 0) {
				// blink
				changeBlock(f.x, f.y, f.z, (cast(int) (fuses[i].left * 4) & 1) ? Block.tntFlash : Block.tntPrimed);
				i++;
				continue;
			}
			fuses[i] = fuses[--fuseCount];
			if (lit) blowUp(f.x, f.y, f.z);
		}
	}

	void blowUp(int x, int y, int z, Cause cause = Cause.explosion) {
		foreach (dz; -1 .. 2) {
			foreach (dx; -1 .. 2) chunkAt(floorDiv(x, chunkSize) + dx, floorDiv(z, chunkSize) + dz);
		}
		if (isTnt(world.getBlock(x, y, z))) changeBlock(x, y, z, Block.air);
		Vector!Change destroyed, chain;
		explode(world, x, y, z, destroyed, chain);
		foreach (ch; destroyed) {
			// (it may be gone already as the other half of something)
			ubyte old = world.getBlock(ch.x, ch.y, ch.z);
			if (old == Block.air) continue;
			editBlock(ch.x, ch.y, ch.z, Block.air);
			if (random() % 4 == 0) dropBlock(this, old, ch.x, ch.y, ch.z);
		}
		foreach (ch; chain) light(ch.x, ch.y, ch.z, 0.4f + (hash2(ch.x, ch.z, ch.y) % 100) / 150.0f);
		float fx = x + 0.5f, fy = y + 0.5f, fz = z + 0.5f;
		entities.knock(fx, fy, fz);
		foreach (c; clients) {
			if (c is null || !c.joined) continue;
			float dx = c.x - fx, dy = c.y + 0.9f - fy, dz = c.z - fz;
			float distance = sqrtf(dx * dx + dy * dy + dz * dz);
			if (distance < 7) hit(this, c, (1 - distance / 7) * 26, cause);
		}
		broadcast(MsgType.explosion, (ref Writer w) { w.f32(fx); w.f32(fy); w.f32(fz); });
	}

	// a line that everybody sees
	void announce(const(char)[] a, const(char)[] b = null, const(char)[] c = null, const(char)[] d = null) {
		char[255] line = void;
		size_t n = 0;
		void add(const(char)[] s) {
			foreach (ch; s) {
				if (n < line.length) line[n++] = (ch >= 32 && ch < 127) ? ch : '?';
			}
		}
		add(a);
		add(b);
		add(c);
		add(d);
		const(char)[] text = line[0 .. n];
		writeln(text);
		broadcast(MsgType.chatMessage, (ref Writer w) { w.str(text); });
	}

	// ---- persistence: header "MCW2" + seed, then one record (x, y, z, block) per accepted edit ----

	// returns false if the file exists but is not a world file
	bool openWorld(const(char)[] path) {
		char[512] name;
		if (path.length >= name.length) return false;
		foreach (i; 0 .. path.length) name[i] = path[i];
		name[path.length] = 0;
		FILE* f = fopen(name.ptr, "rb");
		if (f !is null) {
			ubyte[8] header;
			if (fread(header.ptr, 1, 8, f) != 8 || header[0] != 'M' || header[1] != 'C' || header[2] != 'W' || header[3] < '1' || header[3] > '0' + newestGenerator) {
				fclose(f);
				return false;
			}
			// the file only has the changes, so the ground below them has to stay what it was
			generatorVersion = header[3] - '0';
			if (generatorVersion < newestGenerator) {
				writeln(path, " was made by an older version. Its landscape stays as it was, start with another MC_WORLD to see the new one");
			}
			uint fileSeed = header[4] | (header[5] << 8) | (header[6] << 16) | (cast(uint) header[7] << 24);
			if (fileSeed != seed) {
				writeln("the world file was created with seed ", fileSeed, ", using it instead of ", seed);
				seed = fileSeed;
			}
			uint count = 0;
			ubyte[13] rec;
			while (fread(rec.ptr, 1, 13, f) == 13) {
				Reader r = Reader(rec[]);
				int x = r.i32(), y = r.i32(), z = r.i32();
				ubyte b = r.u8();
				if (b >= Block.count || y < 0 || y >= chunkHeight) continue;
				chunkAt(floorDiv(x, chunkSize), floorDiv(z, chunkSize));
				placeBlock(x, y, z, b);
				count++;
			}
			fclose(f);
			writeln("loaded ", count, " block edits from ", path);
			saveFile = fopen(name.ptr, "ab");
		} else {
			saveFile = fopen(name.ptr, "wb");
			if (saveFile !is null) {
				ubyte[8] header;
				header[0] = 'M'; header[1] = 'C'; header[2] = 'W'; header[3] = cast(ubyte) ('0' + generatorVersion);
				header[4] = cast(ubyte) seed; header[5] = cast(ubyte) (seed >> 8); header[6] = cast(ubyte) (seed >> 16); header[7] = cast(ubyte) (seed >> 24);
				fwrite(header.ptr, 1, 8, saveFile);
				fflush(saveFile);
			}
		}
		if (saveFile is null) writeln("warning: cannot write ", path, ", the world will not be saved");
		return true;
	}

	void saveEdit(int x, int y, int z, ubyte b) {
		if (saveFile is null) return;
		ByteBuffer buf;
		Writer w = Writer(&buf);
		w.i32(x);
		w.i32(y);
		w.i32(z);
		w.u8(b);
		fwrite(buf.data, 1, buf.length, saveFile);
		fflush(saveFile);
	}

	void acceptClients() {
		while (true) {
			Socket s = netAccept(listener);
			if (s == invalidSocket) return;
			int slot = -1;
			foreach (i; 0 .. maxClients) {
				if (clients[i] is null) {
					slot = i;
					break;
				}
			}
			if (slot < 0) {
				Connection full;
				full.open(s);
				full.send(MsgType.disconnect, (ref Writer w) { w.str("server full"); });
				full.flush();
				continue;
			}
			ServerClient* c = cast(ServerClient*) malloc(ServerClient.sizeof);
			emplace(c);
			c.connection.open(s);
			c.id = nextId++;
			clients[slot] = c;
		}
	}

	void removeClient(int slot) {
		ServerClient* c = clients[slot];
		clients[slot] = null;
		if (c.joined) {
			state.remember(this, c);
			leaveCart(this, c, false);
			c.joined = false; // no messages to the connection that is closing
			writeln("player ", c.id, " left");
			announce(c.name[], " left the game");
			uint id = c.id;
			foreach (o; clients) {
				if (o !is null && o.joined) {
					o.connection.send(MsgType.playerLeave, (ref Writer w) { w.u32(id); });
				}
			}
		}
		destroy(*c); // (c.destroy() would only set the pointer to null)
		free(c);
	}

	void broadcast(Fill)(MsgType type, Fill fill, ServerClient* except = null) {
		foreach (o; clients) {
			if (o !is null && o.joined && o !is except) {
				o.connection.send(type, fill);
			}
		}
	}

	void teleport(ServerClient* c, float x, float y, float z) {
		leaveCart(this, c, false);
		c.x = x;
		c.y = y;
		c.z = z;
		c.survivor.moved();
		c.connection.send(MsgType.teleport, (ref Writer w) { w.f32(x); w.f32(y); w.f32(z); });
	}

	void tellRemoved(ref Vector!Removed removed) {
		foreach (gone; removed) {
			Removed r = gone;
			broadcast(MsgType.entityRemove, (ref Writer w) { w.u32(r.id); w.u8(r.reason); });
		}
	}

	void handleMessage(ServerClient* c, MsgType type, const(ubyte)[] payload) {
		Reader r = Reader(payload);
		if (!c.joined) {
			if (type != MsgType.hello) {
				c.connection.close();
				return;
			}
			uint ver = r.u32();
			auto name = r.str();
			if (!r.ok || ver != protocolVersion) {
				c.connection.send(MsgType.disconnect, (ref Writer w) { w.str("protocol version mismatch"); });
				c.connection.flush();
				c.connection.close();
				return;
			}
			c.name = String(cast(char[]) name);
			spawnPoint(c.x, c.y, c.z);
			c.joined = true;
			c.survivor.mode = defaultMode;
			writeln("player ", c.id, " joined: ", name);
			uint id = c.id;
			float sx = c.x, sy = c.y, sz = c.z;
			uint sd = seed;
			float tm = time;
			c.connection.send(MsgType.welcome, (ref Writer w) {
				w.u32(id);
				w.u32(sd);
				w.f32(sx);
				w.f32(sy);
				w.f32(sz);
				w.f32(tm);
			});
			if (state.restore(this, c)) teleport(c, c.x, c.y, c.z);
			sendMode(c);
			c.survivor.statsChanged = c.survivor.inventoryChanged = true;
			foreach (ref m; entities.mobs[0 .. entities.count]) sendSpawn(c, m);
			// introduce everybody to everybody
			foreach (o; clients) {
				if (o is null || !o.joined || o is c) continue;
				uint oid = o.id;
				const(char)[] oname = o.name[];
				c.connection.send(MsgType.playerJoin, (ref Writer w) { w.u32(oid); w.str(oname); });
				float ox = o.x, oy = o.y, oz = o.z, oyaw = o.yaw, opitch = o.pitch;
				c.connection.send(MsgType.playerPos, (ref Writer w) {
					w.u32(oid);
					w.f32(ox);
					w.f32(oy);
					w.f32(oz);
					w.f32(oyaw);
					w.f32(opitch);
				});
				ubyte oitem = o.shownItem;
				if (oitem != 0) c.connection.send(MsgType.held, (ref Writer w) { w.u32(oid); w.u8(oitem); });
			}
			const(char)[] myName = c.name[];
			broadcast(MsgType.playerJoin, (ref Writer w) { w.u32(id); w.str(myName); }, c);
			announce(myName, " joined the game");
			return;
		}
		if (type == MsgType.position) {
			float x = r.f32(), y = r.f32(), z = r.f32(), yaw = r.f32(), pitch = r.f32();
			if (!r.ok) return;
			// reject garbage
			if (!(x > -1e6f && x < 1e6f && y > -1e3f && y < 1e3f && z > -1e6f && z < 1e6f)) return;
			c.yaw = yaw;
			c.pitch = pitch;
			// riders are moved by their cart, the dead not at all
			if (c.riding != 0 || c.survivor.dead) return;
			c.x = x;
			c.y = y;
			c.z = z;
			if (c.survivor.plays() && world.find(floorDiv(cast(int) floorf(x), chunkSize), floorDiv(cast(int) floorf(z), chunkSize)) !is null) {
				hurt(this, c, c.survivor.move(world, x, y, z), Cause.fall);
			}
		} else if (type == MsgType.chat) {
			auto text = r.str();
			if (!r.ok || text.length == 0) return;
			if (text[0] == '/') {
				writeln("player ", c.id, ": ", text);
				runCommand(this, c, text);
			} else {
				announce("<", c.name[], "> ", text);
			}
		} else if (type == MsgType.interact) {
			int x = r.i32(), y = r.i32(), z = r.i32();
			if (!r.ok) return;
			float dx = x + 0.5f - c.x, dy = y + 0.5f - (c.y + playerEye), dz = z + 0.5f - c.z;
			if (dx * dx + dy * dy + dz * dz > 10.0f * 10.0f) return;
			ubyte old = world.getBlock(x, y, z);
			ubyte now = toggled(old);
			if (now != 0) {
				changeBlock(x, y, z, now);
			} else if (isDoor(old)) {
				Vector!Change changes;
				setDoor(world, x, y, z, !doorOpen(old), changes);
				apply(changes);
			} else if (old == Block.treasureChest) {
				openTreasure(this, c, x, y, z);
			} else if (isBed(old)) {
				useBed(this, c, x, y, z);
			}
		} else if (type == MsgType.viewDistance) {
			ubyte d = r.u8();
			if (!r.ok) return;
			c.viewDistance = clampViewDistance(d);
			c.streamed = false;
		} else if (handleSurvival(this, c, type, r)) {
			return;
		} else if (type == MsgType.setBlock) {
			int x = r.i32(), y = r.i32(), z = r.i32();
			ubyte b = r.u8();
			if (!r.ok || b >= Block.count || y < 0 || y >= chunkHeight) return;
			// reach check
			float dx = x + 0.5f - c.x, dy = y + 0.5f - (c.y + playerEye), dz = z + 0.5f - c.z;
			if (dx * dx + dy * dy + dz * dz > 10.0f * 10.0f) {
				// tell the client what is really there
				ubyte actual = world.getBlock(x, y, z);
				c.connection.send(MsgType.blockUpdate, (ref Writer w) { w.i32(x); w.i32(y); w.i32(z); w.u8(actual); });
				return;
			}
			chunkAt(floorDiv(x, chunkSize), floorDiv(z, chunkSize));
			ubyte before = world.getBlock(x, y, z), wanted = b;
			// water does not flow, but it fills holes that are dug next to it
			if (b == Block.air && y <= seaLevel && touchesWater(x, y, z)) b = Block.water;
			// parts that only the server creates
			bool allowed = !(isPistonOn(b) || isPistonHead(b) || (isDoor(b) && doorUpper(b)) || b == Block.tntPrimed || b == Block.tntFlash || railIsOn(b) || isBedHead(b) || (isCrop(b) && b != Block.wheatSown))
				&& !(needsGround(b) && !carries(world.getBlock(x, y - 1, z), b)) && !(isLadder(b) && !ladderFits(world, x, y, z, b)) && mayEdit(this, c, x, y, z, wanted);
			Vector!Change changes;
			if (allowed && mc.mechanics.edit(world, x, y, z, b, changes)) {
				foreach (i; 0 .. changes.length) {
					auto ch = changes[i];
					// the client has already placed the first one itself, tell everybody anyway
					placeBlock(ch.x, ch.y, ch.z, ch.block);
					saveEdit(ch.x, ch.y, ch.z, ch.block);
					broadcast(MsgType.blockUpdate, (ref Writer w) { w.i32(ch.x); w.i32(ch.y); w.i32(ch.z); w.u8(ch.block); });
				}
				edited(this, c, x, y, z, before, wanted);
			} else {
				ubyte actual = world.getBlock(x, y, z);
				c.connection.send(MsgType.blockUpdate, (ref Writer w) { w.i32(x); w.i32(y); w.i32(z); w.u8(actual); });
				c.survivor.inventoryChanged = true; // the client may have counted it already
			}
		}
	}

	bool hasSent(ServerClient* c, ulong key) {
		foreach (k; c.sent) {
			if (k == key) return true;
		}
		return false;
	}

	void streamChunks(ServerClient* c) {
		int pcx = floorDiv(cast(int) c.x, chunkSize);
		int pcz = floorDiv(cast(int) c.z, chunkSize);
		int budget = chunksPerTick;
		if (c.streamed && c.streamedX == pcx && c.streamedZ == pcz) return;
		c.streamed = false;
		// nearest rings first
		foreach (ring; 0 .. c.viewDistance + 1) {
			foreach (dz; -ring .. ring + 1) {
				foreach (dx; -ring .. ring + 1) {
					if ((dx < 0 ? -dx : dx) != ring && (dz < 0 ? -dz : dz) != ring) continue;
					if (budget == 0) return;
					int cx = pcx + dx, cz = pcz + dz;
					ulong key = chunkKey(cx, cz);
					if (hasSent(c, key)) continue;
					Chunk* chunk = chunkAt(cx, cz);
					c.connection.send(MsgType.chunk, (ref Writer w) {
						w.i32(cx);
						w.i32(cz);
						compressChunk(*chunk, *w.buffer);
					});
					size_t n = c.sent.length;
					c.sent.resize(n + 1);
					c.sent[n] = key;
					budget--;
				}
			}
		}
		c.streamed = true;
		c.streamedX = pcx;
		c.streamedZ = pcz;
	}

	void simulateRedstone() {
		Vector!Change changes;
		Vector!Action actions;
		redstone.step(world, changes, actions);
		foreach (ch; changes) {
			int x = ch.x, y = ch.y, z = ch.z;
			ubyte b = ch.block;
			broadcast(MsgType.blockUpdate, (ref Writer w) { w.i32(x); w.i32(y); w.i32(z); w.u8(b); });
		}
		foreach (a; actions) perform(a);
		burnFuses(0.1f);
		settle();
	}

	void sendSpawn(ServerClient* c, ref const Mob m) {
		c.connection.send(MsgType.entitySpawn, (ref Writer w) {
			w.u32(m.id);
			w.u8(m.kind);
			w.u32(m.look);
			w.f32(m.x);
			w.f32(m.y);
			w.f32(m.z);
			w.f32(m.yaw);
		});
	}

	// used by /summon, false if there are too many
	bool summon(ubyte kind, float x, float y, float z) {
		return entities.spawn(kind, x, y, z) !is null; // the clients hear of it with the next step
	}

	bool isNight() {
		return sunDirection(time, dayLength).y < -0.05f;
	}

	void setTime(float t) {
		time = t;
		broadcast(MsgType.timeUpdate, (ref Writer w) { w.f32(t); });
	}

	private void growPlants() {
		Vector!Change grown;
		foreach (c; clients) {
			if (c !is null && c.joined) growAround(world, cast(int) floorf(c.x), cast(int) floorf(c.z), seed, &random, grown);
		}
		apply(grown);
	}

	void simulateEntities(float dt) {
		Position[maxClients] players = void;
		size_t n = 0;
		foreach (c; clients) {
			if (c !is null && c.joined) players[n++] = Position(c.x, c.y, c.z, c.id, c.survivor.plays(), c.riding != 0);
		}
		EntityEvents events;
		entities.update(world, players[0 .. n], isNight(), dt, events);
		tellRemoved(events.removed);
		monstersActed(this, events);
		carryRiders(this);
		foreach (ref m; entities.mobs[0 .. entities.count]) {
			if (m.id >= announced) {
				foreach (o; clients) {
					if (o !is null && o.joined) sendSpawn(o, m);
				}
			} else if (m.changed) {
				broadcast(MsgType.entityMove, (ref Writer w) {
					w.u32(m.id);
					w.f32(m.x);
					w.f32(m.y);
					w.f32(m.z);
					w.f32(m.yaw);
				});
			}
			m.changed = false;
		}
		announced = entities.nextId;
	}

	void tick() {
		time += 1.0f / cast(float) tickRate;
		uptime += 1.0 / tickRate;
		saveTimer += 1.0f / cast(float) tickRate;
		if (saveTimer >= 15) {
			saveTimer = 0;
			state.save(this);
		}
		timeBroadcast += 1.0f / cast(float) tickRate;
		if (timeBroadcast >= 2.0f) {
			timeBroadcast = 0;
			float tm = time;
			broadcast(MsgType.timeUpdate, (ref Writer w) { w.f32(tm); });
		}
		simTimer += 1.0f / cast(float) tickRate;
		if (simTimer >= 0.1f) {
			simTimer = 0;
			simulateRedstone();
			growPlants();
		}
		entityTimer += 1.0f / cast(float) tickRate;
		if (entityTimer >= 0.05f) {
			simulateEntities(entityTimer);
			updateSurvival(this, entityTimer);
			entityTimer = 0;
		}
		acceptClients();
		foreach (i; 0 .. maxClients) {
			ServerClient* c = clients[i];
			if (c is null) continue;
			c.age += 1.0f / cast(float) tickRate;
			if (!c.joined && c.age > 10.0f) c.connection.close(); // no hello
			c.connection.receive();
			MsgType type;
			const(ubyte)[] payload;
			while (!c.connection.closed && c.connection.next(type, payload)) {
				handleMessage(c, type, payload);
			}
		}
		// positions of all players to everybody else
		foreach (c; clients) {
			if (c is null || !c.joined) continue;
			uint id = c.id;
			float x = c.x, y = c.y, z = c.z, yaw = c.yaw, pitch = c.pitch;
			broadcast(MsgType.playerPos, (ref Writer w) {
				w.u32(id);
				w.f32(x);
				w.f32(y);
				w.f32(z);
				w.f32(yaw);
				w.f32(pitch);
			}, c);
			ubyte item = c.survivor.shownItem();
			if (item != c.shownItem) {
				c.shownItem = item;
				broadcast(MsgType.held, (ref Writer w) { w.u32(id); w.u8(item); }, c);
			}
			if (!c.connection.closed) streamChunks(c);
		}
		foreach (i; 0 .. maxClients) {
			ServerClient* c = clients[i];
			if (c is null) continue;
			c.connection.flush();
			if (c.connection.closed) removeClient(i);
		}
	}
}

import core.stdc.signal : signal, SIGINT, SIGTERM;

private __gshared bool stopped;

extern (C) private void onStop(int) nothrow @nogc @system {
	stopped = true;
}

int main() {
	ushort port = cast(ushort) envInt("MC_PORT", defaultPort);
	uint seed = cast(uint) envInt("MC_SEED", 1337);
	Server server;
	server.seed = seed;
	server.commandsAllowed = envString("MC_COMMANDS", "1") != "0";
	server.entities.capacity = envInt("MC_ENTITIES", 48);
	server.time = 0;
	if (envString("MC_GAMEMODE", "creative") == "survival") server.defaultMode = GameMode.survival;
	auto worldPath = envString("MC_WORLD", "world.mcw");
	if (worldPath != "none" && !server.openWorld(worldPath)) {
		writeln(worldPath, " is not a world file");
		return 1;
	}
	if (worldPath != "none" && !server.state.load(server, worldPath)) return 1;
	if (!server.start(port)) {
		writeln("could not listen on port ", port);
		return 1;
	}
	writeln("server listening on port ", port, ", seed ", server.seed);
	signal(SIGINT, &onStop);
	signal(SIGTERM, &onStop);
	Timer timer;
	timer.update();
	double acc = 0;
	while (!stopped) {
		acc += timer.update();
		if (acc < 1.0 / tickRate) {
			sleepMs(2);
			continue;
		}
		acc = 0;
		server.tick();
		fflush(null);
	}
	server.state.save(server);
	writeln("server stopped");
	return 0;
}
