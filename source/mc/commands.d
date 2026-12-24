module mc.commands;

// Parsing of chat commands like "/tp 10 ~ -3". server.d and client.d execute them.

import functions;
import mc.world;
import mc.items : Item, isItem, itemOfBlock;
import core.stdc.math : floorf;

enum int maxArguments = 10;

struct Command {
	const(char)[] name; // without the slash
	const(char)[][maxArguments] args;
	int count;
	bool tooMany;
}

// splits a line starting with / into words
Command parseCommand(const(char)[] line) {
	Command c;
	size_t i = line.length > 0 && line[0] == '/' ? 1 : 0;
	bool first = true;
	while (i < line.length) {
		while (i < line.length && line[i] == ' ') i++;
		size_t start = i;
		while (i < line.length && line[i] != ' ') i++;
		if (i == start) break;
		if (first) {
			c.name = line[start .. i];
			first = false;
		} else if (c.count < maxArguments) {
			c.args[c.count++] = line[start .. i];
		} else {
			c.tooMany = true;
		}
	}
	return c;
}

// a plain decimal number like -12 or 3.5
bool parseNumber(const(char)[] s, ref float value) {
	size_t i = 0;
	bool negative = s.length > 0 && s[0] == '-';
	if (negative) i++;
	float v = 0, scale = 1;
	bool digits, point;
	for (; i < s.length; i++) {
		if (s[i] >= '0' && s[i] <= '9') {
			digits = true;
			v = v * 10 + (s[i] - '0');
			if (point) scale *= 10;
			if (v > 1e9f) return false;
		} else if (s[i] == '.' && !point) {
			point = true;
		} else {
			return false;
		}
	}
	if (!digits) return false;
	value = (negative ? -v : v) / scale;
	return true;
}

// a coordinate: a number, or ~ / ~number relative to base
bool parseCoordinate(const(char)[] s, float base, ref float value) {
	if (s.length > 0 && s[0] == '~') {
		float offset = 0;
		if (s.length > 1 && !parseNumber(s[1 .. $], offset)) return false;
		value = base + offset;
		return true;
	}
	return parseNumber(s, value);
}

// the block coordinates in args[first .. first + 3], relative to the player
bool parsePosition(ref const Command c, int first, float px, float py, float pz, ref int x, ref int y, ref int z) {
	if (first + 3 > c.count) return false;
	float fx, fy, fz;
	if (!parseCoordinate(c.args[first], px, fx) || !parseCoordinate(c.args[first + 1], py, fy) || !parseCoordinate(c.args[first + 2], pz, fz)) return false;
	if (!(fx > -1e6f && fx < 1e6f && fy > -1e6f && fy < 1e6f && fz > -1e6f && fz < 1e6f)) return false;
	x = cast(int) floorf(fx);
	y = cast(int) floorf(fy);
	z = cast(int) floorf(fz);
	return true;
}

// without looking at the case
private bool same(const(char)[] a, const(char)[] b) {
	if (a.length != b.length) return false;
	foreach (i; 0 .. a.length) {
		char x = a[i], y = b[i];
		if (x >= 'A' && x <= 'Z') x += 32;
		if (y >= 'A' && y <= 'Z') y += 32;
		if (x != y) return false;
	}
	return true;
}

// members of Item like "ironPickaxe", blocks like for blockByName, and some short names
bool itemByName(const(char)[] name, ref ubyte item) {
	static foreach (member; __traits(allMembers, Item)) {
		static if (member != "end") {
			if (same(name, member)) {
				item = __traits(getMember, Item, member);
				return true;
			}
		}
	}
	if (same(name, "rail")) item = Block.railNorthSouth;
	else if (same(name, "poweredRail")) item = Block.poweredRailNorthSouth;
	else if (same(name, "redstone")) item = Block.wireOff;
	else if (same(name, "door")) item = Block.doorSouth;
	else if (same(name, "piston")) item = Block.pistonUp;
	else if (same(name, "string")) item = Item.string_;
	else if (same(name, "bed")) item = Block.bedFootNorth;
	else if (same(name, "stickyPiston")) item = Block.stickyPistonUp;
	else {
		ubyte block;
		if (!blockByName(name, block)) return false;
		item = itemOfBlock(block);
	}
	return isItem(item);
}

// the names of the members of Block, like "planks" or "redstoneLampOff" (case does not matter)
bool blockByName(const(char)[] name, ref ubyte block) {
	static foreach (member; __traits(allMembers, Block)) {
		static if (member != "count") {
			if (same(name, member)) {
				block = __traits(getMember, Block, member);
				return true;
			}
		}
	}
	return false;
}
