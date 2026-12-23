module mc.client_net;

// Client side of the protocol, used by the graphical client and the headless bot.

import functions;
import utils;
import mc.world;
import mc.entity;
import mc.protocol;
import mc.net;
import mc.chat;
import mc.items : Inventory, isItem, Stack;
import mc.models : railShape;
import mc.guns : isGun;

struct RemotePlayer {
	uint id;
	String name;
	float x = 0, y = 0, z = 0, yaw = 0, pitch = 0;
	ubyte item; // in the hand
}

struct RemoteEntity {
	uint id;
	ubyte kind;
	uint look;
	float x = 0, y = 0, z = 0, yaw = 0; // as drawn, follows the server smoothly
	float targetX = 0, targetY = 0, targetZ = 0, targetYaw = 0; // as the server said
	float pitch = 0; // minecarts on slopes
	float hurt = 0; // seconds that it is still drawn red
	float age = 0;
	float phase = 0; // of the steps
	float swing = 0; // how far the legs swing, 0 .. 1
}

// a block that was destroyed, for the particles
struct Break {
	int x, y, z;
	ubyte block;
}

// one bullet of a player
struct Shot {
	uint player;
	ubyte item;
	bool first; // of those that were fired together
	float x, y, z; // where it ended
	ShotHit hit;
}

struct Death {
	float x, y, z;
}

struct GameClient {
	Connection connection;
	World world;
	bool connected;
	bool welcomed;
	uint playerId;
	uint seed;
	float spawnX = 0, spawnY = 0, spawnZ = 0;
	float time = 0; // time of the world in seconds, the server corrects it
	Vector!RemotePlayer players;
	Vector!RemoteEntity entities; // only the first entityCount are valid
	size_t entityCount;
	Break[64] breaks; // since the program looked the last time (it sets breakCount to 0)
	int breakCount;
	String disconnectReason;
	uint chunksReceived;
	uint blockUpdates;
	ChatLog chat;
	double uptime = 0; // seconds since the start, the age of the chat lines
	bool teleported; // set by the server, the program moves the player and resets this
	float teleportX = 0, teleportY = 0, teleportZ = 0;
	bool exploded; // set by the server, the program resets it
	float explosionX = 0, explosionY = 0, explosionZ = 0;
	uint riding; // the minecart in which the player sits, 0: none
	GameMode mode;
	int health = 20, food = 20, air = 10;
	double hurtTime = -10; // when the player was hurt last, on the clock uptime
	Inventory inventory;
	float knockX = 0, knockY = 0, knockZ = 0; // speed to add to the player, the program resets it
	Death[16] deaths; // where creatures died, like breaks
	int deathCount;
	Shot[128] shots; // like breaks
	int shotCount;
	bool worldChanged; // set whenever a chunk or block changed, the renderer resets this

	@disable this(ref return scope GameClient rhs);

	bool connect(const(char)[] host, ushort port, const(char)[] name) {
		netInit();
		Socket s = netConnect(host, port);
		if (s == invalidSocket) return false;
		connection.open(s);
		connected = true;
		connection.send(MsgType.hello, (ref Writer w) {
			w.u32(protocolVersion);
			w.str(name);
		});
		connection.flush();
		return true;
	}

	RemotePlayer* findPlayer(uint id) {
		foreach (ref p; players) {
			if (p.id == id) return &p;
		}
		return null;
	}

	void removePlayer(uint id) {
		foreach (i; 0 .. players.length) {
			if (players[i].id == id) {
				// move the last one into the gap
				size_t last = players.length - 1;
				if (i != last) {
					players[i].id = players[last].id;
					players[i].name = String(cast(char[]) players[last].name[]);
					players[i].x = players[last].x;
					players[i].y = players[last].y;
					players[i].z = players[last].z;
					players[i].yaw = players[last].yaw;
					players[i].pitch = players[last].pitch;
					players[i].item = players[last].item;
				}
				players.resize(last);
				return;
			}
		}
	}

	// receive and handle everything, then send what is queued
	void update() {
		if (!connected) return;
		connection.receive();
		MsgType type;
		const(ubyte)[] payload;
		while (connection.next(type, payload)) {
			handle(type, payload);
		}
		connection.flush();
		if (connection.closed) connected = false;
	}

	// remembers blocks that turn into air (not those that only move)
	private void noteBreak(int x, int y, int z, ubyte now) {
		if (now != Block.air || breakCount == breaks.length) return;
		ubyte old = world.getBlock(x, y, z);
		if (old == Block.air || old == Block.water || isFalling(old) || isPistonHead(old)) return;
		breaks[breakCount++] = Break(x, y, z, old);
	}

	RemoteEntity* findEntity(uint id) {
		foreach (i; 0 .. entityCount) {
			if (entities[i].id == id) return &entities[i];
		}
		return null;
	}

	// moves the entities towards where the server says they are and animates their steps
	void animateEntities(float dt) {
		import core.stdc.math : sinf, cosf, atan2f, sqrtf;
		float k = dt * 12;
		if (k > 1) k = 1;
		if (dt <= 0) return;
		foreach (i; 0 .. entityCount) {
			RemoteEntity* e = &entities[i];
			float dx = (e.targetX - e.x) * k, dz = (e.targetZ - e.z) * k;
			e.x += dx;
			e.y += (e.targetY - e.y) * k;
			e.z += dz;
			float turn = e.targetYaw - e.yaw;
			e.yaw += atan2f(sinf(turn), cosf(turn)) * k;
			float walked = sqrtf(dx * dx + dz * dz);
			e.phase += walked * 3.5f;
			float wanted = walked / dt / 1.5f;
			if (wanted > 1) wanted = 1;
			e.age += dt;
			if (e.hurt > 0) e.hurt -= dt;
			if (e.kind == EntityKind.minecart) e.pitch += (slopeAt(*e) - e.pitch) * k;
			e.swing += (wanted - e.swing) * (dt * 8 > 1 ? 1 : dt * 8);
		}
	}

	// how steep a minecart stands on its rail, positive: the front is up
	private float slopeAt(ref const RemoteEntity e) {
		import core.stdc.math : floorf, sinf, cosf;
		int x = cast(int) floorf(e.x), y = cast(int) floorf(e.y + 0.05f), z = cast(int) floorf(e.z);
		foreach (below; 0 .. 2) {
			ubyte b = world.getBlock(x, y - below, z);
			if (!isRail(b)) continue;
			int shape = railShape(b);
			float up = shape == 2 ? -sinf(e.yaw) : shape == 3 ? sinf(e.yaw) : shape == 4 ? cosf(e.yaw) : shape == 5 ? -cosf(e.yaw) : 0;
			return up * 0.7854f;
		}
		return 0;
	}

	private void handle(MsgType type, const(ubyte)[] payload) {
		Reader r = Reader(payload);
		switch (type) {
			case MsgType.welcome:
				playerId = r.u32();
				seed = r.u32();
				spawnX = r.f32();
				spawnY = r.f32();
				spawnZ = r.f32();
				time = r.f32();
				welcomed = r.ok;
				break;
			case MsgType.timeUpdate: {
				float t = r.f32();
				if (r.ok) time = t;
				break;
			}
			case MsgType.chunk: {
				int cx = r.i32(), cz = r.i32();
				if (!r.ok) break;
				Chunk* c = world.getOrCreate(cx, cz);
				if (decompressChunk(r.rest(), *c)) {
					c.meshDirty = true;
					// neighbours must hide/show faces at the border
					// (light crosses the borders, also diagonally)
					world.markNeighbours(cx, cz);
					chunksReceived++;
					worldChanged = true;
				}
				break;
			}
			case MsgType.blockUpdate: {
				int x = r.i32(), y = r.i32(), z = r.i32();
				ubyte b = r.u8();
				if (r.ok && b < Block.count) {
					noteBreak(x, y, z, b);
					world.setBlock(x, y, z, b);
					blockUpdates++;
					worldChanged = true;
				}
				break;
			}
			case MsgType.playerJoin: {
				uint id = r.u32();
				auto name = r.str();
				if (!r.ok || findPlayer(id) !is null) break;
				size_t n = players.length;
				players.resize(n + 1);
				players[n].id = id;
				players[n].name = String(cast(char[]) name);
				break;
			}
			case MsgType.playerLeave: {
				uint id = r.u32();
				if (r.ok) removePlayer(id);
				break;
			}
			case MsgType.playerPos: {
				uint id = r.u32();
				float x = r.f32(), y = r.f32(), z = r.f32(), yaw = r.f32(), pitch = r.f32();
				RemotePlayer* p = findPlayer(id);
				if (r.ok && p !is null) {
					p.x = x;
					p.y = y;
					p.z = z;
					p.yaw = yaw;
					p.pitch = pitch;
				}
				break;
			}
			case MsgType.chatMessage: {
				auto text = r.str();
				if (r.ok) chat.add(text, uptime);
				break;
			}
			case MsgType.entitySpawn: {
				RemoteEntity e;
				e.id = r.u32();
				e.kind = r.u8();
				e.look = r.u32();
				e.x = e.targetX = r.f32();
				e.y = e.targetY = r.f32();
				e.z = e.targetZ = r.f32();
				e.yaw = e.targetYaw = r.f32();
				if (!r.ok || e.kind >= EntityKind.count || findEntity(e.id) !is null) break;
				if (entityCount >= entities.length) entities.resize(entityCount + 16);
				entities[entityCount++] = e;
				break;
			}
			case MsgType.entityMove: {
				uint id = r.u32();
				float x = r.f32(), y = r.f32(), z = r.f32(), yaw = r.f32();
				RemoteEntity* e = findEntity(id);
				if (r.ok && e !is null) {
					e.targetX = x;
					e.targetY = y;
					e.targetZ = z;
					e.targetYaw = yaw;
				}
				break;
			}
			case MsgType.entityRemove: {
				uint id = r.u32();
				ubyte reason = r.u8();
				RemoteEntity* e = findEntity(id);
				if (!r.ok || e is null) break;
				if (reason == 1 && deathCount < deaths.length) deaths[deathCount++] = Death(e.x, e.y + 0.5f, e.z);
				*e = entities[--entityCount];
				break;
			}
			case MsgType.entityHurt: {
				RemoteEntity* e = findEntity(r.u32());
				if (r.ok && e !is null) e.hurt = 0.35f;
				break;
			}
			case MsgType.shot: {
				uint id = r.u32();
				ubyte item = r.u8(), n = r.u8();
				if (!isGun(item)) break;
				foreach (i; 0 .. n) {
					Shot s = Shot(id, item, i == 0, r.f32(), r.f32(), r.f32(), ShotHit.nothing);
					ubyte what = r.u8();
					if (!r.ok || what > ShotHit.max) break;
					s.hit = cast(ShotHit) what;
					if (shotCount < shots.length) shots[shotCount++] = s;
				}
				break;
			}
			case MsgType.held: {
				RemotePlayer* p = findPlayer(r.u32());
				ubyte item = r.u8();
				if (r.ok && p !is null) p.item = isItem(item) ? item : 0;
				break;
			}
			case MsgType.mount: {
				uint id = r.u32();
				if (r.ok) riding = id;
				break;
			}
			case MsgType.gameMode: {
				ubyte m = r.u8();
				if (r.ok && m <= GameMode.max) mode = cast(GameMode) m;
				break;
			}
			case MsgType.health: {
				ubyte h = r.u8(), f = r.u8(), a = r.u8();
				if (!r.ok) break;
				if (h < health) hurtTime = uptime;
				health = h;
				food = f;
				air = a;
				break;
			}
			case MsgType.inventory: {
				Inventory received;
				foreach (ref slot; received.slots) {
					ubyte item = r.u8(), count = r.u8(), wear = r.u8();
					if (isItem(item) && count > 0) slot = Stack(item, count, wear);
				}
				if (r.ok) inventory = received;
				break;
			}
			case MsgType.knock: {
				float x = r.f32(), y = r.f32(), z = r.f32();
				if (!r.ok) break;
				knockX += x;
				knockY += y;
				knockZ += z;
				break;
			}
			case MsgType.explosion: {
				float x = r.f32(), y = r.f32(), z = r.f32();
				if (r.ok) {
					explosionX = x;
					explosionY = y;
					explosionZ = z;
					exploded = true;
				}
				break;
			}
			case MsgType.teleport: {
				float x = r.f32(), y = r.f32(), z = r.f32();
				if (r.ok) {
					teleportX = x;
					teleportY = y;
					teleportZ = z;
					teleported = true;
				}
				break;
			}
			case MsgType.disconnect:
				disconnectReason = String(cast(char[]) r.str());
				connection.close();
				break;
			default:
				break;
		}
	}

	void sendChat(const(char)[] text) {
		if (!connected || text.length == 0) return;
		connection.send(MsgType.chat, (ref Writer w) { w.str(text); });
	}

	void sendPosition(float x, float y, float z, float yaw, float pitch) {
		if (!connected) return;
		connection.send(MsgType.position, (ref Writer w) {
			w.f32(x);
			w.f32(y);
			w.f32(z);
			w.f32(yaw);
			w.f32(pitch);
		});
	}

	void sendInteract(int x, int y, int z) {
		if (!connected) return;
		connection.send(MsgType.interact, (ref Writer w) {
			w.i32(x);
			w.i32(y);
			w.i32(z);
		});
	}

	void sendHitEntity(uint id) {
		if (!connected) return;
		connection.send(MsgType.hitEntity, (ref Writer w) { w.u32(id); });
	}

	// 0: get out of the minecart
	void sendInteractEntity(uint id) {
		if (!connected) return;
		connection.send(MsgType.interactEntity, (ref Writer w) { w.u32(id); });
	}

	void sendSteer(float forward) {
		if (!connected) return;
		connection.send(MsgType.steer, (ref Writer w) { w.f32(forward); });
	}

	void sendSelectSlot(int slot, ubyte item) {
		if (!connected) return;
		connection.send(MsgType.selectSlot, (ref Writer w) {
			w.u8(cast(ubyte) slot);
			w.u8(item);
		});
	}

	void sendShoot(ubyte item, bool aimed, float x, float y, float z) {
		if (!connected) return;
		connection.send(MsgType.shoot, (ref Writer w) {
			w.u8(item);
			w.u8(aimed ? 1 : 0);
			w.f32(x);
			w.f32(y);
			w.f32(z);
		});
	}

	void sendReload() {
		if (connected) connection.sendEmpty(MsgType.reload);
	}

	void sendUseItem(ubyte item, int x, int y, int z) {
		if (!connected) return;
		connection.send(MsgType.useItem, (ref Writer w) {
			w.u8(item);
			w.i32(x);
			w.i32(y);
			w.i32(z);
		});
	}

	void sendStartBreak(int x, int y, int z) {
		if (!connected) return;
		connection.send(MsgType.startBreak, (ref Writer w) {
			w.i32(x);
			w.i32(y);
			w.i32(z);
		});
	}

	// applied right away like setBlock
	void sendMoveSlot(int from, int to, bool one) {
		if (!connected) return;
		inventory.move(from, to, one);
		connection.send(MsgType.moveSlot, (ref Writer w) {
			w.u8(cast(ubyte) from);
			w.u8(cast(ubyte) to);
			w.u8(one ? 1 : 0);
		});
	}

	void sendCraft(int recipe) {
		if (!connected) return;
		connection.send(MsgType.craft, (ref Writer w) { w.u8(cast(ubyte) recipe); });
	}

	void sendDropItem(int slot, bool all) {
		if (!connected) return;
		connection.send(MsgType.dropItem, (ref Writer w) {
			w.u8(cast(ubyte) slot);
			w.u8(all ? 1 : 0);
		});
	}

	void sendRespawn() {
		if (connected) connection.sendEmpty(MsgType.respawn);
	}

	void sendViewDistance(int chunks) {
		if (!connected) return;
		connection.send(MsgType.viewDistance, (ref Writer w) { w.u8(cast(ubyte) chunks); });
	}

	// the change is applied locally right away, the server confirms or corrects it
	void sendSetBlock(int x, int y, int z, ubyte block) {
		if (!connected) return;
		noteBreak(x, y, z, block);
		world.setBlock(x, y, z, block);
		worldChanged = true;
		connection.send(MsgType.setBlock, (ref Writer w) {
			w.i32(x);
			w.i32(y);
			w.i32(z);
			w.u8(block);
		});
	}
}
