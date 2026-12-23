module mc.client_net;

// Client side of the protocol, used by the graphical client and the headless bot.

import functions;
import utils;
import mc.world;
import mc.protocol;
import mc.net;

struct RemotePlayer {
	uint id;
	String name;
	float x = 0, y = 0, z = 0, yaw = 0, pitch = 0;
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
	String disconnectReason;
	uint chunksReceived;
	uint blockUpdates;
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
					world.markDirty(cx - 1, cz);
					world.markDirty(cx + 1, cz);
					world.markDirty(cx, cz - 1);
					world.markDirty(cx, cz + 1);
					chunksReceived++;
					worldChanged = true;
				}
				break;
			}
			case MsgType.blockUpdate: {
				int x = r.i32(), y = r.i32(), z = r.i32();
				ubyte b = r.u8();
				if (r.ok && b < Block.count) {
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
			case MsgType.disconnect:
				disconnectReason = String(cast(char[]) r.str());
				connection.close();
				break;
			default:
				break;
		}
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

	// the change is applied locally right away, the server confirms or corrects it
	void sendSetBlock(int x, int y, int z, ubyte block) {
		if (!connected) return;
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
