module mc.server_commands;

// The commands that the server executes. Anyone who is connected can use them,
// MC_COMMANDS=0 turns off the ones that change the world.

import mc.entity;
import mc.items;
import mc.server_survival : setMode;
import core.stdc.math : sinf, cosf;
import functions;
import utils;
import mc.world;
import mc.commands;
import mc.protocol;
import mc.terrain;
import mc.structures;
import mc.server;
import core.stdc.stdio : snprintf;

enum int maxFill = 4096; // blocks of one /fill

// sends a formatted line to one player
void reply(Args...)(ServerClient* c, const(char)* format, Args args) {
	char[256] line = void;
	int n = snprintf(line.ptr, line.length, format, args);
	if (n < 0) return;
	if (n > 255) n = 255;
	const(char)[] text = line[0 .. n];
	c.connection.send(MsgType.chatMessage, (ref Writer w) { w.str(text); });
}

// y above the highest block of a column
private float surface(ref Server server, int x, int z) {
	server.chunkAt(floorDiv(x, chunkSize), floorDiv(z, chunkSize));
	int y = chunkHeight - 1;
	while (y > 0 && server.world.getBlock(x, y, z) == Block.air) y--;
	return y + 1.01f;
}

void runCommand(ref Server server, ServerClient* c, const(char)[] line) {
	Command cmd = parseCommand(line);
	auto name = cmd.name;
	bool changes = name == "time" || name == "tp" || name == "spawn" || name == "setblock" || name == "fill" || name == "summon" || name == "give" || name == "gamemode";
	// asking for the time changes nothing
	if (name == "time" && cmd.count == 0) changes = false;
	if (changes && !server.commandsAllowed) {
		reply(c, "commands that change something are turned off on this server");
		return;
	}
	if (cmd.tooMany) {
		reply(c, "too many arguments");
		return;
	}

	if (name == "help") {
		reply(c, "/list  /seed  /time [day|noon|night|midnight|seconds]  /spawn");
		reply(c, "/tp <player>  /tp <x> <z>  /tp <x> <y> <z>  (~ is your position)");
		reply(c, "/setblock <x> <y> <z> <block>  /fill <from x y z> <to x y z> <block>");
		reply(c, "/locate <structure>  /summon <creature or minecart>");
		reply(c, "/gamemode <creative|survival> [player]  /give <item> [count]");
	} else if (name == "gamemode") {
		gameMode(server, c, cmd);
	} else if (name == "give") {
		give(server, c, cmd);
	} else if (name == "summon") {
		summon(server, c, cmd);
	} else if (name == "list") {
		foreach (o; server.clients) {
			if (o !is null && o.joined) reply(c, "%.*s at %d %d %d", cast(int) o.name.length, o.name[].ptr, cast(int) o.x, cast(int) o.y, cast(int) o.z);
		}
	} else if (name == "seed") {
		reply(c, "seed: %u", server.seed);
	} else if (name == "time") {
		setTime(server, c, cmd);
	} else if (name == "spawn") {
		float x, y, z;
		server.spawnPoint(x, y, z);
		server.teleport(c, x, y, z);
	} else if (name == "tp") {
		teleportCommand(server, c, cmd);
	} else if (name == "setblock") {
		int x, y, z;
		ubyte block;
		if (cmd.count != 4 || !parsePosition(cmd, 0, c.x, c.y, c.z, x, y, z) || !blockByName(cmd.args[3], block)) {
			reply(c, "usage: /setblock <x> <y> <z> <block>, block names like stone, planks, water, leverOff");
		} else if (y < 0 || y >= chunkHeight) {
			reply(c, "y has to be between 0 and %d", chunkHeight - 1);
		} else {
			reply(c, server.editBlock(x, y, z, block) ? "block set" : "nothing changed");
		}
	} else if (name == "fill") {
		fill(server, c, cmd);
	} else if (name == "locate") {
		locate(server, c, cmd);
	} else {
		reply(c, "unknown command /%.*s, try /help", cast(int) name.length, name.ptr);
	}
}

private void gameMode(ref Server server, ServerClient* c, ref const Command cmd) {
	bool survival = cmd.count >= 1 && cmd.args[0] == "survival";
	if (cmd.count < 1 || cmd.count > 2 || (!survival && cmd.args[0] != "creative")) {
		reply(c, "usage: /gamemode <creative|survival> [player]");
		return;
	}
	ServerClient* who = c;
	if (cmd.count == 2) {
		who = null;
		foreach (o; server.clients) {
			if (o !is null && o.joined && o.name[] == cmd.args[1]) who = o;
		}
		if (who is null) {
			reply(c, "no player with that name");
			return;
		}
	}
	setMode(server, who, survival ? GameMode.survival : GameMode.creative);
	server.announce(who.name[], survival ? " plays in survival mode" : " plays in creative mode");
}

private void give(ref Server server, ServerClient* c, ref const Command cmd) {
	float count = 1;
	ubyte item;
	if (cmd.count < 1 || cmd.count > 2 || !itemByName(cmd.args[0], item) || (cmd.count == 2 && !parseNumber(cmd.args[1], count)) || !(count >= 1 && count <= 640)) {
		reply(c, "usage: /give <item> [count], names like planks, torch, coal, ironPickaxe, minecart");
		return;
	}
	if (c.survivor.mode != GameMode.survival) {
		reply(c, "only in the survival mode, in creative mode everything is in the inventory");
		return;
	}
	int left = cast(int) count;
	while (left > 0) {
		int n = left < maxStack(item) ? left : maxStack(item);
		int over = c.survivor.inventory.add(Stack(item, cast(ubyte) n));
		left -= n - over;
		if (over > 0) break;
	}
	c.survivor.inventoryChanged = true;
	reply(c, left > 0 ? "the inventory is full" : "done");
}

private void summon(ref Server server, ServerClient* c, ref const Command cmd) {
	int kind = -1;
	foreach (i; 0 .. EntityKind.item) {
		if (cmd.count == 1 && entityTypes[i].name == cmd.args[0]) kind = i;
	}
	if (kind < 0) {
		reply(c, "usage: /summon <human|sheep|pig|chicken|cow|zombie|skeleton|spider|creeper|minecart>");
		return;
	}
	// two blocks in front of the player
	float x = c.x - sinf(c.yaw) * 2, z = c.z - cosf(c.yaw) * 2;
	reply(c, server.summon(cast(ubyte) kind, x, c.y, z) ? "summoned" : "there are too many entities");
}

private void setTime(ref Server server, ServerClient* c, ref const Command cmd) {
	if (cmd.count == 0) {
		reply(c, "time of day: %.0f of %.0f", server.time % dayLength, dayLength);
		return;
	}
	auto arg = cmd.count >= 2 && cmd.args[0] == "set" ? cmd.args[1] : cmd.args[0];
	float t;
	// see sunDirection: the angle of the sun is 0.5 + 2 pi t / dayLength
	if (arg == "day") t = 0.02f * dayLength;
	else if (arg == "noon") t = 0.17f * dayLength;
	else if (arg == "night") t = 0.55f * dayLength;
	else if (arg == "midnight") t = 0.67f * dayLength;
	else if (!parseNumber(arg, t) || !(t >= 0 && t < 1e6f)) {
		reply(c, "usage: /time [day|noon|night|midnight|seconds]");
		return;
	}
	server.setTime(t);
	reply(c, "time set");
}

private void teleportCommand(ref Server server, ServerClient* c, ref const Command cmd) {
	if (cmd.count == 1) {
		foreach (o; server.clients) {
			if (o !is null && o.joined && o.name[] == cmd.args[0]) {
				server.teleport(c, o.x, o.y, o.z);
				return;
			}
		}
		reply(c, "no player with that name");
		return;
	}
	float x, y, z;
	bool ok;
	if (cmd.count == 2) {
		ok = parseCoordinate(cmd.args[0], c.x, x) && parseCoordinate(cmd.args[1], c.z, z);
	} else if (cmd.count == 3) {
		ok = parseCoordinate(cmd.args[0], c.x, x) && parseCoordinate(cmd.args[1], c.y, y) && parseCoordinate(cmd.args[2], c.z, z);
	}
	if (!ok || !(x > -1e6f && x < 1e6f && z > -1e6f && z < 1e6f) || (cmd.count == 3 && !(y > -20 && y < 500))) {
		reply(c, "usage: /tp <player>, /tp <x> <z> or /tp <x> <y> <z>");
		return;
	}
	import core.stdc.math : floorf;
	if (cmd.count == 2) y = surface(server, cast(int) floorf(x), cast(int) floorf(z));
	server.teleport(c, x, y, z);
}

private void fill(ref Server server, ServerClient* c, ref const Command cmd) {
	int x0, y0, z0, x1, y1, z1;
	ubyte block;
	if (cmd.count != 7 || !parsePosition(cmd, 0, c.x, c.y, c.z, x0, y0, z0) || !parsePosition(cmd, 3, c.x, c.y, c.z, x1, y1, z1) || !blockByName(cmd.args[6], block)) {
		reply(c, "usage: /fill <x> <y> <z> <x> <y> <z> <block>");
		return;
	}
	static void order(ref int a, ref int b) {
		if (a > b) {
			int t = a;
			a = b;
			b = t;
		}
	}
	order(x0, x1);
	order(y0, y1);
	order(z0, z1);
	if (y0 < 0) y0 = 0;
	if (y1 >= chunkHeight) y1 = chunkHeight - 1;
	if (y0 > y1 || cast(long) (x1 - x0 + 1) > maxFill || cast(long) (z1 - z0 + 1) > maxFill
			|| cast(long) (x1 - x0 + 1) * (y1 - y0 + 1) * (z1 - z0 + 1) > maxFill) {
		reply(c, "at most %d blocks, within the height of the world", maxFill);
		return;
	}
	int changed = 0;
	foreach (y; y0 .. y1 + 1) {
		foreach (z; z0 .. z1 + 1) {
			foreach (x; x0 .. x1 + 1) {
				if (server.editBlock(x, y, z, block)) changed++;
			}
		}
	}
	reply(c, "%d blocks changed", changed);
}

// the nearest instance of a structure
private void locate(ref Server server, ServerClient* c, ref const Command cmd) {
	loadStructures();
	int which = -1;
	foreach (s; 0 .. activeStructures()) {
		if (cmd.count == 1 && structures[s].name == cmd.args[0]) which = s;
	}
	if (which < 0) {
		char[200] names = 0;
		int n = 0;
		foreach (s; 0 .. activeStructures()) {
			n += snprintf(names.ptr + n, names.length - n, "%s%.*s", n > 0 ? "|".ptr : "".ptr, cast(int) structures[s].name.length, structures[s].name.ptr);
			if (n >= names.length) break;
		}
		reply(c, "usage: /locate <%s>", names.ptr);
		return;
	}
	int spacing = structures[which].spacing;
	int cellX = floorDiv(cast(int) c.x, spacing), cellZ = floorDiv(cast(int) c.z, spacing);
	long best = long.max;
	int nearestX, nearestZ;
	foreach (dz; -12 .. 13) {
		foreach (dx; -12 .. 13) {
			const(Layout)* layout = structureInCell(which, cellX + dx, cellZ + dz, server.seed);
			if (layout is null) continue;
			Part p = layout.parts[0];
			long ex = p.x + p.sizeX / 2 - cast(int) c.x, ez = p.z + p.sizeZ / 2 - cast(int) c.z;
			long distance = ex * ex + ez * ez;
			if (distance < best) {
				best = distance;
				nearestX = p.x - 2;
				nearestZ = p.z - 2;
			}
		}
	}
	if (best == long.max) {
		reply(c, "none found nearby");
		return;
	}
	reply(c, "nearest %.*s: /tp %d %d", cast(int) cmd.args[0].length, cmd.args[0].ptr, nearestX, nearestZ);
}
