module mc.bot;

// Headless test client, configured with MC_HOST, MC_PORT, MC_NAME, MC_SECONDS.
// With MC_PLACE=1 it breaks and places a block next to its spawn and reports what it sees.

import functions;
import utils;
import mc.world;
import mc.protocol;
import mc.net;
import mc.client_net;
import mc.config;

int main() {
	bool place = envFlag("MC_PLACE");
	int seconds = envInt("MC_SECONDS", 5);
	auto name = envString("MC_NAME", "bot");
	GameClient client;
	if (!client.connect(envString("MC_HOST", "localhost"), cast(ushort) envInt("MC_PORT", defaultPort), name)) {
		writeln("bot ", name, ": connect failed");
		return 1;
	}
	Timer timer;
	timer.update();
	double total = 0, acc = 0;
	bool done = false;
	int placeX = 0, placeY = 0, placeZ = 0;
	bool placed = false;
	uint lastPlayers = 0;
	const(char)[] chat = envString("MC_CHAT", "");
	bool redstoneTest = envFlag("MC_REDSTONE");
	double redstoneTimer = 0;
	int stage = 0;
	while (total < seconds && client.connected) {
		double dt = timer.update();
		total += dt;
		acc += dt;
		client.update();
		if (client.welcomed && acc > 0.05) {
			acc = 0;
			float t = cast(float) total;
			client.sendPosition(client.spawnX + t, client.spawnY, client.spawnZ, t, 0);
			if (place && !placed && client.chunksReceived >= 9) {
				placeX = cast(int) client.spawnX;
				placeZ = cast(int) client.spawnZ;
				placeY = cast(int) client.spawnY + 2;
				client.sendSetBlock(placeX, placeY, placeZ, Block.planks);
				placed = true;
			}
		}
		if (redstoneTest && client.welcomed && client.chunksReceived >= 9) {
			// lever - wire - wire - lamp in a row, then toggle the lever
			int bx = cast(int) client.spawnX, by = cast(int) client.spawnY + 1, bz = cast(int) client.spawnZ;
			redstoneTimer += dt;
			if (stage == 0) {
				client.sendSetBlock(bx, by, bz, Block.leverOff);
				client.sendSetBlock(bx + 1, by, bz, Block.wireOff);
				client.sendSetBlock(bx + 2, by, bz, Block.wireOff);
				client.sendSetBlock(bx + 3, by, bz, Block.redstoneLampOff);
				stage = 1;
				redstoneTimer = 0;
			} else if (stage == 1 && redstoneTimer > 0.5) {
				writeln("lamp before: ", client.world.getBlock(bx + 3, by, bz) == Block.redstoneLampOn ? "on" : "off");
				client.sendInteract(bx, by, bz);
				stage = 2;
				redstoneTimer = 0;
			} else if (stage == 2 && redstoneTimer > 0.6) {
				writeln("lamp after lever on: ", client.world.getBlock(bx + 3, by, bz) == Block.redstoneLampOn ? "on" : "off");
				client.sendInteract(bx, by, bz);
				stage = 3;
				redstoneTimer = 0;
			} else if (stage == 3 && redstoneTimer > 0.6) {
				writeln("lamp after lever off: ", client.world.getBlock(bx + 3, by, bz) == Block.redstoneLampOn ? "on" : "off");
				stage = 4;
			}
		}
		// MC_CHAT: lines separated by ;, sent once the world has arrived
		if (chat.length > 0 && client.welcomed && client.chunksReceived >= 9) {
			size_t start = 0;
			foreach (i; 0 .. chat.length + 1) {
				if (i == chat.length || chat[i] == ';') {
					client.sendChat(chat[start .. i]);
					start = i + 1;
				}
			}
			chat = null;
		}
		if (client.teleported) {
			client.teleported = false;
			writeln("teleported to ", client.teleportX, " ", client.teleportY, " ", client.teleportZ);
		}
		sleepMs(5);
	}
	foreach_reverse (i; 0 .. client.chat.count()) {
		double when;
		writeln("chat: ", client.chat.get(i, when));
	}
	writeln("bot ", name, ": id=", client.playerId, " connected=", client.connected, " chunks=", client.chunksReceived,
		" blockUpdates=", client.blockUpdates, " others=", client.players.length, " time=", client.time,
		" spawnY=", client.spawnY, " block(8,spawn+2,8)=", client.world.getBlock(cast(int) client.spawnX, cast(int) client.spawnY + 2, cast(int) client.spawnZ), " block under spawn=", client.world.getBlock(cast(int) client.spawnX, cast(int) client.spawnY - 1, cast(int) client.spawnZ));
	foreach (ref p; client.players) {
		writeln("  sees ", p.name[], " id=", p.id, " x=", p.x);
	}
	if (client.disconnectReason.length > 0) writeln("  disconnected: ", client.disconnectReason[]);
	return 0;
}
