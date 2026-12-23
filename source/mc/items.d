module mc.items;

// Items: everything that can be in a hand or an inventory. The numbers below Block.count are the blocks
// themselves, from 200 on there are things that cannot be placed. Also the rules of the survival mode that
// belong to them: stacks, tools, how long blocks take to break, what they drop, food and recipes.
// Used by the server (which decides) and the client (which shows it).

import mc.world;
import mc.redstone : isLamp, isInverter, isLever, isWire;
import mc.guns : isGun, gunType;
import core.stdc.math : fabsf, sqrtf;

enum Item : ubyte {
	minecart = 200,
	stick, coal, ironIngot,
	rawMeat, cookedMeat, apple,
	// three materials of every tool: wood, stone, iron
	woodPickaxe, woodAxe, woodShovel, woodSword,
	stonePickaxe, stoneAxe, stoneShovel, stoneSword,
	ironPickaxe, ironAxe, ironShovel, ironSword,
	// see guns.d
	pistol, rifle, shotgun, bullets,
	// (the numbers are stored in files, new ones go here)
	end
}
static assert(Block.count <= Item.min);

bool isItem(ubyte item) {
	return (item > Block.air && item < Block.count) || (item >= Item.min && item < Item.end);
}
bool isBlockItem(ubyte item) {
	return item < Block.count;
}

private static immutable string[Item.end - Item.min] otherNames = ["minecart", "stick", "coal", "iron ingot", "raw meat", "cooked meat", "apple",
	"wooden pickaxe", "wooden axe", "wooden shovel", "wooden sword", "stone pickaxe", "stone axe", "stone shovel", "stone sword",
	"iron pickaxe", "iron axe", "iron shovel", "iron sword", "pistol", "rifle", "shotgun", "bullets"];

string itemName(ubyte item) {
	if (item < Block.count) return blockNames[item];
	return isItem(item) ? otherNames[item - Item.min] : "";
}

// what the inventory of the creative mode offers, pistons, doors and rails are turned when they are placed
static immutable ubyte[32] creativeItems = [Block.grass, Block.dirt, Block.stone, Block.cobblestone, Block.wood, Block.leaves, Block.sand,
	Block.planks, Block.snow, Block.water, Block.coalOre, Block.ironOre, Block.redstoneOre, Block.craftingTable, Block.furnace,
	Block.torch, Block.lamp, Block.doorSouth, Block.tnt, Block.redstoneBlock, Block.leverOff, Block.wireOff, Block.redstoneLampOff,
	Block.inverterOff, Block.pistonUp, Block.stickyPistonUp, Block.railNorthSouth, Block.poweredRailNorthSouth, Item.minecart,
	Item.pistol, Item.rifle, Item.shotgun];

// the item that stands for a block in all of its states, 0 if there is none
ubyte itemOfBlock(ubyte block) {
	if (block == Block.air || block == Block.water || block >= Block.count) return 0;
	if (isPistonBlock(block)) return isStickyPiston(block) ? Block.stickyPistonUp : Block.pistonUp;
	if (isDoor(block)) return Block.doorSouth;
	if (isTnt(block)) return Block.tnt;
	if (isLever(block)) return Block.leverOff;
	if (isWire(block)) return Block.wireOff;
	if (isLamp(block)) return Block.redstoneLampOff;
	if (isInverter(block)) return Block.inverterOff;
	if (isPoweredRail(block)) return Block.poweredRailNorthSouth;
	if (isRail(block)) return Block.railNorthSouth;
	return block;
}

// ---- tools ----

enum Tool : ubyte { none, pickaxe, axe, shovel, sword }

Tool toolOf(ubyte item) {
	return item >= Item.woodPickaxe && item <= Item.ironSword ? cast(Tool) (1 + (item - Item.woodPickaxe) % 4) : Tool.none;
}
// 0: no tool, 1 wood, 2 stone, 3 iron
int tierOf(ubyte item) {
	return toolOf(item) == Tool.none ? 0 : 1 + (item - Item.woodPickaxe) / 4;
}
int maxStack(ubyte item) {
	return toolOf(item) != Tool.none || item == Item.minecart || isGun(item) ? 1 : 64;
}
// how often it can be used
int durability(ubyte item) {
	static immutable int[4] uses = [0, 60, 130, 250];
	return uses[tierOf(item)];
}
// health that a hit takes
int damageOf(ubyte item) {
	Tool t = toolOf(item);
	return t == Tool.sword ? 3 + tierOf(item) : t == Tool.none ? 1 : 1 + tierOf(item);
}

// which tool is made for a block
Tool toolFor(ubyte b) {
	if (isDoor(b)) return Tool.axe;
	if (isPistonBlock(b) || isRail(b)) return Tool.pickaxe;
	switch (b) {
		case Block.stone, Block.cobblestone, Block.coalOre, Block.ironOre, Block.redstoneOre, Block.furnace, Block.redstoneBlock: return Tool.pickaxe;
		case Block.wood, Block.planks, Block.craftingTable: return Tool.axe;
		case Block.grass, Block.dirt, Block.sand, Block.snow: return Tool.shovel;
		default: return Tool.none;
	}
}

// lowest tier of pickaxe that gets something out of the block, 0: every hand can
private int neededTier(ubyte b) {
	switch (b) {
		case Block.stone, Block.cobblestone, Block.coalOre, Block.furnace: return 1;
		case Block.ironOre, Block.redstoneOre, Block.redstoneBlock: return 2;
		default: return 0;
	}
}

private float hardness(ubyte b) {
	if (isDoor(b)) return 1.5f;
	if (isPistonBlock(b)) return 0.8f;
	if (isRail(b)) return 0.4f;
	if (isTnt(b) || isWire(b) || isInverter(b)) return 0;
	switch (b) {
		case Block.torch: return 0;
		case Block.leaves, Block.snow: return 0.2f;
		case Block.lamp, Block.leverOff, Block.leverOn, Block.redstoneLampOff, Block.redstoneLampOn: return 0.3f;
		case Block.dirt, Block.sand: return 0.5f;
		case Block.grass: return 0.6f;
		case Block.stone: return 1.5f;
		case Block.wood, Block.planks, Block.cobblestone, Block.craftingTable: return 2;
		case Block.furnace, Block.coalOre, Block.ironOre, Block.redstoneOre: return 3;
		case Block.redstoneBlock: return 4;
		default: return 1;
	}
}

// does breaking the block with this item in the hand give anything
bool canHarvest(ubyte block, ubyte held) {
	int tier = neededTier(block);
	return tier == 0 || (toolOf(held) == Tool.pickaxe && tierOf(held) >= tier);
}

// seconds that it takes in the survival mode
float breakTime(ubyte block, ubyte held) {
	static immutable float[4] speeds = [1, 2, 4, 6];
	float speed = toolOf(held) == toolFor(block) && toolFor(block) != Tool.none ? speeds[tierOf(held)] : 1;
	return hardness(block) * (canHarvest(block, held) ? 1.5f : 5.0f) / speed;
}

struct Stack {
	ubyte item; // 0: empty
	ubyte count;
	ubyte wear; // how often a tool has been used, shots that are missing in the magazine of a gun
}

// what lies on the ground after the block is broken. random: any number
Stack dropOf(ubyte block, uint random) {
	switch (block) {
		case Block.grass: return Stack(Block.dirt, 1);
		case Block.stone: return Stack(Block.cobblestone, 1);
		case Block.coalOre: return Stack(Item.coal, 1);
		case Block.redstoneOre: return Stack(Block.wireOff, cast(ubyte) (3 + random % 3));
		case Block.leaves:
			if (random % 12 == 0) return Stack(Item.apple, 1);
			if (random % 12 < 3) return Stack(Item.stick, 1);
			return Stack();
		default: {
			ubyte item = itemOfBlock(block);
			return item == 0 ? Stack() : Stack(item, 1);
		}
	}
}

// how much hunger it stills
int foodValue(ubyte item) {
	switch (item) {
		case Item.apple: return 4;
		case Item.rawMeat: return 3;
		case Item.cookedMeat: return 8;
		default: return 0;
	}
}

// ---- recipes ----

enum Station : ubyte { none, craftingTable, furnace }

struct Ingredient {
	ubyte item;
	ubyte count;
}

struct Recipe {
	ubyte item;
	ubyte count;
	Station station; // has to be close
	Ingredient[4] needs; // item 0: unused
}

private Recipe recipe(ubyte item, int count, Station station, Ingredient a, Ingredient b = Ingredient(), Ingredient c = Ingredient(), Ingredient d = Ingredient()) {
	Recipe r;
	r.item = item;
	r.count = cast(ubyte) count;
	r.station = station;
	r.needs = [a, b, c, d];
	return r;
}

private alias I = Ingredient;

static immutable Recipe[38] recipes = [
	recipe(Block.planks, 4, Station.none, I(Block.wood, 1)),
	recipe(Item.stick, 4, Station.none, I(Block.planks, 2)),
	recipe(Block.craftingTable, 1, Station.none, I(Block.planks, 4)),
	recipe(Block.torch, 4, Station.none, I(Item.stick, 1), I(Item.coal, 1)),
	recipe(Item.woodPickaxe, 1, Station.craftingTable, I(Block.planks, 3), I(Item.stick, 2)),
	recipe(Item.woodAxe, 1, Station.craftingTable, I(Block.planks, 3), I(Item.stick, 2)),
	recipe(Item.woodShovel, 1, Station.craftingTable, I(Block.planks, 1), I(Item.stick, 2)),
	recipe(Item.woodSword, 1, Station.craftingTable, I(Block.planks, 2), I(Item.stick, 1)),
	recipe(Block.furnace, 1, Station.craftingTable, I(Block.cobblestone, 8)),
	recipe(Item.stonePickaxe, 1, Station.craftingTable, I(Block.cobblestone, 3), I(Item.stick, 2)),
	recipe(Item.stoneAxe, 1, Station.craftingTable, I(Block.cobblestone, 3), I(Item.stick, 2)),
	recipe(Item.stoneShovel, 1, Station.craftingTable, I(Block.cobblestone, 1), I(Item.stick, 2)),
	recipe(Item.stoneSword, 1, Station.craftingTable, I(Block.cobblestone, 2), I(Item.stick, 1)),
	recipe(Item.ironPickaxe, 1, Station.craftingTable, I(Item.ironIngot, 3), I(Item.stick, 2)),
	recipe(Item.ironAxe, 1, Station.craftingTable, I(Item.ironIngot, 3), I(Item.stick, 2)),
	recipe(Item.ironShovel, 1, Station.craftingTable, I(Item.ironIngot, 1), I(Item.stick, 2)),
	recipe(Item.ironSword, 1, Station.craftingTable, I(Item.ironIngot, 2), I(Item.stick, 1)),
	recipe(Block.doorSouth, 1, Station.craftingTable, I(Block.planks, 6)),
	recipe(Item.ironIngot, 2, Station.furnace, I(Block.ironOre, 2), I(Item.coal, 1)),
	recipe(Item.cookedMeat, 2, Station.furnace, I(Item.rawMeat, 2), I(Item.coal, 1)),
	recipe(Item.coal, 1, Station.furnace, I(Block.wood, 2)),
	recipe(Block.stone, 4, Station.furnace, I(Block.cobblestone, 4), I(Item.coal, 1)),
	recipe(Block.lamp, 1, Station.craftingTable, I(Block.torch, 4), I(Block.sand, 1)),
	recipe(Block.railNorthSouth, 16, Station.craftingTable, I(Item.ironIngot, 3), I(Item.stick, 4)),
	recipe(Block.poweredRailNorthSouth, 6, Station.craftingTable, I(Item.ironIngot, 3), I(Item.stick, 1), I(Block.wireOff, 2)),
	recipe(Item.minecart, 1, Station.craftingTable, I(Item.ironIngot, 5)),
	recipe(Block.leverOff, 1, Station.none, I(Block.cobblestone, 1), I(Item.stick, 1)),
	recipe(Block.inverterOff, 1, Station.none, I(Item.stick, 1), I(Block.wireOff, 1), I(Block.cobblestone, 1)),
	recipe(Block.redstoneBlock, 1, Station.none, I(Block.wireOff, 9)),
	recipe(Block.wireOff, 9, Station.none, I(Block.redstoneBlock, 1)),
	recipe(Block.redstoneLampOff, 1, Station.craftingTable, I(Block.lamp, 1), I(Block.wireOff, 4)),
	recipe(Block.pistonUp, 1, Station.craftingTable, I(Block.planks, 3), I(Block.cobblestone, 4), I(Item.ironIngot, 1), I(Block.wireOff, 1)),
	recipe(Block.stickyPistonUp, 1, Station.craftingTable, I(Block.pistonUp, 1), I(Block.leaves, 4)),
	recipe(Block.tnt, 1, Station.craftingTable, I(Block.sand, 4), I(Item.coal, 4)),
	recipe(Item.pistol, 1, Station.craftingTable, I(Item.ironIngot, 4), I(Block.planks, 1)),
	recipe(Item.rifle, 1, Station.craftingTable, I(Item.ironIngot, 8), I(Block.planks, 2), I(Block.wireOff, 2)),
	recipe(Item.shotgun, 1, Station.craftingTable, I(Item.ironIngot, 6), I(Block.planks, 4)),
	recipe(Item.bullets, 16, Station.craftingTable, I(Item.ironIngot, 1), I(Item.coal, 1)),
];

// ---- pictures of the items that are not blocks: 16 x 16 pixels ----

// m: metal, l: light metal, d: dark metal, w: wood, v: dark wood, b: brass, c: copper
private static immutable string[16][4] gunPictures = [
	[
		"................",
		"................",
		"................",
		"................",
		".d..........d...",
		".lllllllllllll..",
		".mmmmmmmmmmmmm..",
		".dddddddddddmm..",
		"......d..dwwwm..",
		"......d..dwwwv..",
		"......dddd.wwv..",
		"...........wwwv.",
		"...........wwwv.",
		"...........wwwv.",
		"................",
		"................",
	],
	[
		"................",
		"................",
		"................",
		"........dddd....",
		".d......d..d....",
		".d...lllllllll..",
		"lllllmmmmmmmmmww",
		"mmmmwwwwmmmmmwww",
		"....vvvvdmmdvwww",
		".......mm.d.wwvv",
		"......lmm..dwv.v",
		"......mm...wwv..",
		".....lmm...wv...",
		".....mm.........",
		"................",
		"................",
	],
	[
		"................",
		"................",
		"................",
		"................",
		"................",
		"d...............",
		"lllllllllllm....",
		"mmmmmmmmmmmmm...",
		"llwwwwwllmmmww..",
		"ddvvvvvdddmdwwww",
		".........d.dvwww",
		".........dddvvww",
		"..............vv",
		"................",
		"................",
		"................",
	],
	[
		"................",
		"................",
		"...c............",
		"..ccc....c......",
		"..ccc...ccc.....",
		"..ccc...ccc..c..",
		"..bbb...ccc.ccc.",
		"..bby...bbb.ccc.",
		"..bby...bby.ccc.",
		"..bby...bby.bbb.",
		"..bby...bby.bby.",
		"..bby...bby.bby.",
		"..bbb...bby.bby.",
		"..yyy...bbb.bby.",
		"........yyy.bbb.",
		"............yyy.",
	],
];

private uint gunPixel(char c) {
	switch (c) {
		case 'm': return 0xff6a645f;
		case 'l': return 0xff9c958f;
		case 'd': return 0xff3a3633;
		case 'w': return 0xff2f5688;
		case 'v': return 0xff20395c;
		case 'b': return 0xff48b0dc;
		case 'y': return 0xff2c7aa6;
		case 'c': return 0xff4676b8;
		default: return 0;
	}
}

// 0xAABBGGRR like the icons of the blocks, 0 is transparent. y points down
uint itemPixel(ubyte item, int px, int py) {
	if (item >= Item.pistol && item <= Item.bullets) return gunPixel(gunPictures[item - Item.pistol][py][px]);
	float x = px + 0.5f, y = py + 0.5f;
	float[3] color;
	bool filled;
	void paint(float r, float g, float b, float light = 1) {
		color = [r * light, g * light, b * light];
		filled = true;
	}
	// along the diagonal from the lower left to the upper right corner, and across it
	float along = (x + (16 - y)) * 0.70711f, across = (x - (16 - y)) * 0.70711f;
	// a bit of light from the upper left
	float light = 1.0f - 0.06f * across + (((px * 7 + py * 13) % 5) - 2) * 0.03f;
	Tool tool = toolOf(item);
	if (tool != Tool.none) {
		static immutable float[3][4] materials = [[0, 0, 0], [0.62f, 0.45f, 0.24f], [0.52f, 0.52f, 0.53f], [0.86f, 0.86f, 0.90f]];
		float[3] m = materials[tierOf(item)];
		float end = tool == Tool.sword ? 8 : tool == Tool.shovel ? 14 : 18;
		if (fabsf(across) < 1.0f && along > 3 && along < end) paint(0.45f, 0.30f, 0.14f, across > 0 ? 0.75f : 1.1f);
		bool head;
		if (tool == Tool.sword) {
			head = fabsf(across) < 1.5f && along > 7.5f && along < 20.5f - fabsf(across) * 1.2f;
			if (along > 6.4f && along < 8.0f && fabsf(across) < 4) paint(0.30f, 0.22f, 0.12f);
		} else if (tool == Tool.pickaxe) {
			// a bow across the end of the handle
			float dx = along - 6.5f, r = sqrtf(dx * dx + across * across);
			head = fabsf(r - 10.3f) < 1.35f - fabsf(across) * 0.05f && dx > 0 && fabsf(across) < 7.5f;
		} else if (tool == Tool.axe) {
			head = along > 12 && along < 18.2f && across < 1.2f && across > -5.0f && fabsf(along - 15.1f) < 1.8f - across * 0.35f;
		} else {
			float a = along - 16.3f;
			head = a * a / 9.5f + across * across / 6.5f < 1;
		}
		if (head) paint(m[0], m[1], m[2], light);
	} else switch (item) {
		case Item.stick:
			if (fabsf(across) < 1.05f && along > 4 && along < 18.5f) paint(0.50f, 0.34f, 0.16f, across > 0 ? 0.75f : 1.1f);
			break;
		case Item.coal: {
			float dx = x - 8, dy = y - 8.5f;
			float r = 5.3f + (((px / 3) * 5 + (py / 3) * 3) % 4) * 0.5f;
			if (dx * dx + dy * dy < r * r) paint(0.16f, 0.16f, 0.18f, light * ((px + py * 2) % 7 < 2 ? 1.8f : 1));
			break;
		}
		case Item.ironIngot: {
			// a bar seen from above: the top is lighter than the front
			float slant = (y - 4) * 0.5f;
			if (y > 5 && y < 9 && x > 5 - slant * 0.9f && x < 14 - slant * 0.4f) paint(0.90f, 0.88f, 0.87f, light);
			if (y >= 9 && y < 12 && x > 2.2f && x < 12) paint(0.66f, 0.64f, 0.64f, light);
			if (y >= 7 && y < 12 && x >= 12 && x < 14) paint(0.50f, 0.49f, 0.50f);
			break;
		}
		case Item.rawMeat, Item.cookedMeat: {
			bool raw = item == Item.rawMeat;
			float dx = x - 8.5f, dy = y - 8;
			float d = dx * dx / 34 + (dy + dx * 0.25f) * (dy + dx * 0.25f) / 17;
			if (d < 1) {
				if (d > 0.72f) paint(raw ? 0.95f : 0.42f, raw ? 0.80f : 0.24f, raw ? 0.72f : 0.10f);
				else if (raw) paint(0.85f, 0.32f, 0.30f, light);
				else paint(0.62f, 0.36f, 0.17f, light);
				float bx = x - 6, by = y - 8.5f;
				if (bx * bx + by * by < 2) paint(0.95f, 0.92f, 0.82f);
			}
			break;
		}
		case Item.apple: {
			float dx = fabsf(x - 8) - 1.6f, dy = y - 9.3f;
			if (dx * dx + dy * dy < 17) paint(0.82f, 0.10f, 0.08f, x < 6 && y < 8 ? 1.4f : light);
			if (x > 7 && x < 9 && y > 2 && y < 6) paint(0.38f, 0.24f, 0.10f);
			if (x > 9 && x < 13 && y > 2 && y < 5 - (x - 9) * 0.4f + 0.6f) paint(0.25f, 0.60f, 0.15f);
			break;
		}
		case Item.minecart: {
			float slant = (y - 5) * 0.25f;
			if (y > 4 && y < 12 && x > 1 + slant && x < 15 - slant) {
				if (y < 6 || y > 10.5f || x < 2.6f + slant || x > 13.4f - slant) paint(0.66f, 0.67f, 0.71f, light);
				else paint(0.40f, 0.41f, 0.45f, light);
			}
			foreach (wheel; 0 .. 2) {
				float dx = x - (wheel ? 11.5f : 4.5f), dy = y - 12.5f;
				if (dx * dx + dy * dy < 2.9f) paint(0.20f, 0.20f, 0.22f);
			}
			break;
		}
		default: break;
	}
	if (!filled) return 0;
	uint result = 0xff000000u;
	foreach (i; 0 .. 3) {
		float value = color[i] * 255;
		result |= (value > 255 ? 255u : value < 0 ? 0u : cast(uint) value) << (8 * i);
	}
	return result;
}

// ---- inventory ----

enum int hotbarSlots = 9;
enum int inventorySlots = 36; // the first ones are the hotbar

struct Inventory {
	Stack[inventorySlots] slots;

	// puts as much as fits into the inventory and returns how many are left over
	int add(Stack s) {
		int left = s.count, most = maxStack(s.item);
		if (!isItem(s.item)) return 0;
		// to the same item first
		foreach (ref slot; slots) {
			if (left == 0) break;
			if (slot.item != s.item || slot.count >= most) continue;
			int n = most - slot.count < left ? most - slot.count : left;
			slot.count += n;
			left -= n;
		}
		foreach (ref slot; slots) {
			if (left == 0) break;
			if (slot.item != 0) continue;
			int n = most < left ? most : left;
			slot = Stack(s.item, cast(ubyte) n, s.wear);
			left -= n;
		}
		return left;
	}
	bool fits(Stack s) {
		Inventory copy = this;
		return copy.add(s) == 0;
	}
	int countOf(ubyte item) const {
		int n = 0;
		foreach (ref slot; slots) {
			if (slot.item == item) n += slot.count;
		}
		return n;
	}
	void take(int slot, int n) {
		if (slots[slot].count <= n) slots[slot] = Stack();
		else slots[slot].count -= n;
	}
	void remove(ubyte item, int n) {
		// the hotbar is used up last
		foreach_reverse (i; 0 .. inventorySlots) {
			if (n == 0) return;
			if (slots[i].item != item) continue;
			int part = slots[i].count < n ? slots[i].count : n;
			take(i, part);
			n -= part;
		}
	}
	bool canCraft(ref const Recipe r) const {
		foreach (ref need; r.needs) {
			if (need.item != 0 && countOf(need.item) < need.count) return false;
		}
		return true;
	}
	// does not look for the station
	bool craft(ref const Recipe r) {
		if (!canCraft(r)) return false;
		Inventory after = this;
		foreach (ref need; r.needs) {
			if (need.item != 0) after.remove(need.item, need.count);
		}
		// new guns are empty
		if (after.add(Stack(r.item, r.count, cast(ubyte) (isGun(r.item) ? gunType(r.item).magazine : 0))) != 0) return false; // no room
		this = after;
		return true;
	}
	// moves a stack or, with one set, a single piece. Different items change places
	bool move(int from, int to, bool one) {
		if (from == to || from < 0 || to < 0 || from >= inventorySlots || to >= inventorySlots || slots[from].item == 0) return false;
		Stack* a = &slots[from], b = &slots[to];
		if (b.item == 0 || (b.item == a.item && maxStack(a.item) > 1)) {
			int n = one ? 1 : a.count, room = maxStack(a.item) - b.count;
			if (n > room) n = room;
			if (n <= 0) return false;
			b.item = a.item;
			b.count += n;
			b.wear = a.wear;
			take(from, n);
			return true;
		}
		if (one) return false;
		Stack swap = *a;
		*a = *b;
		*b = swap;
		return true;
	}
	// a tool was used, true if it broke
	bool wearOut(int slot) {
		if (toolOf(slots[slot].item) == Tool.none) return false;
		slots[slot].wear++;
		if (slots[slot].wear < durability(slots[slot].item)) return false;
		slots[slot] = Stack();
		return true;
	}
}

// is a block of this kind close to somebody at (x, y, z)
bool stationNear(ref World world, Station station, float x, float y, float z) {
	if (station == Station.none) return true;
	ubyte block = station == Station.craftingTable ? Block.craftingTable : Block.furnace;
	int bx = cast(int) x - 5, by = cast(int) y - 3, bz = cast(int) z - 5;
	foreach (dy; 0 .. 8) {
		foreach (dz; 0 .. 11) {
			foreach (dx; 0 .. 11) {
				if (world.getBlock(bx + dx, by + dy, bz + dz) == block) return true;
			}
		}
	}
	return false;
}
