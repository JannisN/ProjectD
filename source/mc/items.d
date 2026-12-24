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
	goldIngot, diamond,
	diamondPickaxe, diamondAxe, diamondShovel, diamondSword,
	bucket, waterBucket, lavaBucket,
	wheat, bread, goldenApple, mushroomStew, pumpkinPie, book,
	seeds, hoe, bone, gunpowder, feather, leather, string_, bow, arrow,
	leatherArmor, ironArmor, goldArmor, diamondArmor,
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
	"iron pickaxe", "iron axe", "iron shovel", "iron sword", "pistol", "rifle", "shotgun", "bullets",
	"gold ingot", "diamond", "diamond pickaxe", "diamond axe", "diamond shovel", "diamond sword", "bucket", "bucket of water", "bucket of lava",
	"wheat", "bread", "golden apple", "mushroom stew", "pumpkin pie", "book",
	"seeds", "hoe", "bone", "gunpowder", "feather", "leather", "string", "bow", "arrow",
	"leather armor", "iron armor", "golden armor", "diamond armor"];

string itemName(ubyte item) {
	if (item < Block.count) return blockNames[item];
	return isItem(item) ? otherNames[item - Item.min] : "";
}

// what the inventory of the creative mode offers, pistons, doors, rails, stairs and ladders are turned when they are placed
static immutable ubyte[99] creativeItems = [Block.grass, Block.dirt, Block.stone, Block.cobblestone, Block.wood, Block.leaves, Block.sand,
	Block.planks, Block.snow, Block.water, Block.coalOre, Block.ironOre, Block.redstoneOre, Block.craftingTable, Block.furnace,
	Block.torch, Block.lamp, Block.doorSouth, Block.tnt, Block.redstoneBlock, Block.leverOff, Block.wireOff, Block.redstoneLampOff,
	Block.inverterOff, Block.pistonUp, Block.stickyPistonUp, Block.railNorthSouth, Block.poweredRailNorthSouth, Item.minecart,
	Item.pistol, Item.rifle, Item.shotgun,
	Block.gravel, Block.clay, Block.sandstone, Block.mossyCobblestone, Block.stoneBricks, Block.mossyStoneBricks, Block.bricks,
	Block.obsidian, Block.ice, Block.lava, Block.glowstone, Block.glass, Block.goldOre, Block.diamondOre,
	Block.ironBlock, Block.goldBlock, Block.diamondBlock, Block.birchWood, Block.birchLeaves, Block.birchPlanks, Block.spruceWood,
	Block.spruceLeaves, Block.sprucePlanks, Block.woolWhite, Block.woolRed, Block.woolYellow, Block.woolGreen, Block.woolBlue,
	Block.woolBlack, Block.bookshelf, Block.hay, Block.pumpkin, Block.jackOLantern, Block.treasureChest, Block.lantern,
	Block.fence, Block.ladderNorth, Block.planksSlab, Block.cobblestoneSlab, Block.stoneBrickSlab, Block.sandstoneSlab, Block.planksStairsNorth,
	Block.cobblestoneStairsNorth, Block.stoneBrickStairsNorth, Block.sandstoneStairsNorth, Block.cactus, Block.tallGrass, Block.poppy, Block.dandelion,
	Block.cornflower, Block.deadBush, Block.redMushroom, Block.brownMushroom, Item.bucket, Item.waterBucket, Item.lavaBucket,
	Block.bedFootNorth, Block.campfire, Block.cobweb, Block.lilyPad, Block.oakSapling, Block.birchSapling, Block.spruceSapling,
	Item.hoe, Item.seeds, Item.bone, Item.bow];

// the item that stands for a block in all of its states, 0 if there is none
ubyte itemOfBlock(ubyte block) {
	if (block == Block.air || isFluid(block) || block >= Block.count) return 0;
	if (isPistonBlock(block)) return isStickyPiston(block) ? Block.stickyPistonUp : Block.pistonUp;
	if (isDoor(block)) return Block.doorSouth;
	if (isTnt(block)) return Block.tnt;
	if (isLever(block)) return Block.leverOff;
	if (isWire(block)) return Block.wireOff;
	if (isLamp(block)) return Block.redstoneLampOff;
	if (isInverter(block)) return Block.inverterOff;
	if (isPoweredRail(block)) return Block.poweredRailNorthSouth;
	if (isRail(block)) return Block.railNorthSouth;
	if (isLadder(block) || isStairs(block)) return withSide(block, 0);
	if (isBed(block)) return Block.bedFootNorth;
	if (isCrop(block)) return Item.seeds;
	return block;
}

// ---- tools ----

enum Tool : ubyte { none, pickaxe, axe, shovel, sword }

Tool toolOf(ubyte item) {
	if (item >= Item.diamondPickaxe && item <= Item.diamondSword) return cast(Tool) (1 + item - Item.diamondPickaxe);
	return item >= Item.woodPickaxe && item <= Item.ironSword ? cast(Tool) (1 + (item - Item.woodPickaxe) % 4) : Tool.none;
}
// 0: no tool, 1 wood, 2 stone, 3 iron, 4 diamond
int tierOf(ubyte item) {
	return toolOf(item) == Tool.none ? 0 : item >= Item.diamondPickaxe ? 4 : 1 + (item - Item.woodPickaxe) / 4;
}
int maxStack(ubyte item) {
	return toolOf(item) != Tool.none || item == Item.minecart || item == Item.waterBucket || item == Item.lavaBucket || isGun(item) || item == Item.hoe || item == Item.bow || isArmor(item) || item == Block.bedFootNorth ? 1 : item == Item.bucket ? 16 : 64;
}
// how often it can be used. (Has to fit into a byte, tools of diamond only wear every fourth time)
int durability(ubyte item) {
	if (item == Item.hoe) return 100;
	if (item == Item.bow) return 200;
	if (isArmor(item)) {
		static immutable int[4] hits = [60, 180, 90, 250];
		return hits[item - Item.leatherArmor];
	}
	static immutable int[5] uses = [0, 60, 130, 250, 250];
	return uses[tierOf(item)];
}
bool isArmor(ubyte item) { return item >= Item.leatherArmor && item <= Item.diamondArmor; }
// the part of a hit that it keeps away
float protection(ubyte item) {
	static immutable float[4] parts = [0.25f, 0.50f, 0.40f, 0.70f];
	return isArmor(item) ? parts[item - Item.leatherArmor] : 0;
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
	if (isSlab(b) || isStairs(b)) return toolFor(wholeBlock(b));
	if (isLog(b) || isPlanks(b) || isLadder(b)) return Tool.axe;
	switch (b) {
		case Block.stone, Block.cobblestone, Block.coalOre, Block.ironOre, Block.redstoneOre, Block.furnace, Block.redstoneBlock: return Tool.pickaxe;
		case Block.sandstone, Block.mossyCobblestone, Block.stoneBricks, Block.mossyStoneBricks, Block.bricks, Block.obsidian, Block.ice, Block.glowstone,
			Block.goldOre, Block.diamondOre, Block.ironBlock, Block.goldBlock, Block.diamondBlock, Block.lantern: return Tool.pickaxe;
		case Block.craftingTable, Block.bookshelf, Block.pumpkin, Block.jackOLantern, Block.treasureChest, Block.fence, Block.campfire: return Tool.axe;
		case Block.cobweb: return Tool.sword;
		case Block.grass, Block.dirt, Block.sand, Block.snow, Block.gravel, Block.clay, Block.farmland: return Tool.shovel;
		default: return Tool.none;
	}
}

// lowest tier of pickaxe that gets something out of the block, 0: every hand can
private int neededTier(ubyte b) {
	if (isSlab(b) || isStairs(b)) return neededTier(wholeBlock(b));
	switch (b) {
		case Block.stone, Block.cobblestone, Block.coalOre, Block.furnace: return 1;
		case Block.sandstone, Block.mossyCobblestone, Block.stoneBricks, Block.mossyStoneBricks, Block.bricks: return 1;
		case Block.ironOre, Block.redstoneOre, Block.redstoneBlock, Block.ironBlock: return 2;
		case Block.goldOre, Block.diamondOre, Block.goldBlock, Block.diamondBlock: return 3;
		case Block.obsidian: return 4;
		default: return 0;
	}
}

private float hardness(ubyte b) {
	if (isDoor(b)) return 1.5f;
	if (isPistonBlock(b)) return 0.8f;
	if (isRail(b)) return 0.4f;
	if (isTnt(b) || isWire(b) || isInverter(b)) return 0;
	if (isSlab(b) || isStairs(b)) return hardness(wholeBlock(b));
	if (isLeaves(b)) return 0.2f;
	if (isLog(b) || isPlanks(b)) return 2;
	if (isWool(b)) return 0.8f;
	if (isPlant(b)) return b == Block.cactus ? 0.4f : 0;
	if (isLadder(b)) return 0.4f;
	if (isBed(b)) return 0.3f;
	switch (b) {
		case Block.torch: return 0;
		case Block.snow: return 0.2f;
		case Block.lamp, Block.leverOff, Block.leverOn, Block.redstoneLampOff, Block.redstoneLampOn, Block.glass, Block.glowstone: return 0.3f;
		case Block.dirt, Block.sand, Block.ice, Block.hay: return 0.5f;
		case Block.grass, Block.gravel, Block.clay, Block.farmland: return 0.6f;
		case Block.sandstone: return 0.8f;
		case Block.stone, Block.stoneBricks, Block.mossyStoneBricks, Block.bookshelf, Block.cobweb: return 1.5f;
		case Block.cobblestone, Block.mossyCobblestone, Block.bricks, Block.craftingTable, Block.treasureChest, Block.fence: return 2;
		case Block.furnace, Block.coalOre, Block.ironOre, Block.redstoneOre, Block.goldOre, Block.diamondOre: return 3;
		case Block.redstoneBlock, Block.ironBlock, Block.goldBlock, Block.diamondBlock: return 4;
		case Block.obsidian: return 15;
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
	static immutable float[5] speeds = [1, 2, 4, 6, 8];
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
		case Block.grass, Block.farmland: return Stack(Block.dirt, 1);
		case Block.stone: return Stack(Block.cobblestone, 1);
		case Block.coalOre: return Stack(Item.coal, 1);
		case Block.redstoneOre: return Stack(Block.wireOff, cast(ubyte) (3 + random % 3));
		case Block.diamondOre: return Stack(Item.diamond, 1);
		case Block.bookshelf: return Stack(Item.book, 3);
		case Block.glass, Block.ice: return Stack();
		case Block.tallGrass: return random % 8 == 0 ? Stack(Item.wheat, 1) : random % 8 < 4 ? Stack(Item.seeds, 1) : random % 8 == 4 ? Stack(Block.tallGrass, 1) : Stack();
		case Block.wheatRipe: return random % 5 < 2 ? Stack(Item.seeds, cast(ubyte) (1 + random % 2)) : Stack(Item.wheat, cast(ubyte) (1 + random % 2));
		case Block.cobweb: return Stack(Item.string_, 1);
		case Block.campfire: return Stack(Item.coal, 1);
		case Block.deadBush: return Stack(Item.stick, 1);
		case Block.treasureChest: return treasure(random);
		case Block.leaves, Block.birchLeaves, Block.spruceLeaves:
			if (random % 12 == 0) return Stack(Item.apple, 1);
			if (random % 12 < 3) return Stack(Item.stick, 1);
			if (random % 12 == 3) return Stack(block == Block.leaves ? Block.oakSapling : block == Block.birchLeaves ? Block.birchSapling : Block.spruceSapling, 1);
			return Stack();
		default: {
			ubyte item = itemOfBlock(block);
			return item == 0 ? Stack() : Stack(item, 1);
		}
	}
}

// how often dropOf is asked for what is in a block
int dropsOf(ubyte block, uint random) {
	return block == Block.treasureChest ? 4 + random % 3 : block == Block.wheatRipe ? 3 : 1;
}

// one of the things in a treasure chest
private Stack treasure(uint random) {
	struct Loot {
		ubyte item;
		int least, most, weight;
	}
	static immutable Loot[24] loot = [
		Loot(Item.ironIngot, 2, 6, 14), Loot(Item.goldIngot, 1, 5, 10), Loot(Item.diamond, 1, 3, 6), Loot(Item.coal, 4, 10, 10),
		Loot(Item.bread, 2, 5, 12), Loot(Item.apple, 2, 5, 8), Loot(Item.goldenApple, 1, 2, 4), Loot(Item.bullets, 12, 32, 8),
		Loot(Item.book, 1, 4, 5), Loot(Block.wireOff, 4, 12, 6), Loot(Block.tnt, 1, 4, 4), Loot(Block.torch, 6, 16, 8),
		Loot(Item.bucket, 1, 1, 3), Loot(Item.ironPickaxe, 1, 1, 4), Loot(Item.ironSword, 1, 1, 4), Loot(Item.diamondPickaxe, 1, 1, 1),
		Loot(Item.diamondSword, 1, 1, 1), Loot(Block.railNorthSouth, 8, 24, 4),
		Loot(Item.bow, 1, 1, 3), Loot(Item.arrow, 8, 24, 7), Loot(Item.string_, 2, 6, 4), Loot(Item.ironArmor, 1, 1, 3), Loot(Item.goldArmor, 1, 1, 2),
		Loot(Item.diamondArmor, 1, 1, 1),
	];
	int total = 0;
	foreach (ref l; loot) total += l.weight;
	int choice = random % total;
	foreach (ref l; loot) {
		choice -= l.weight;
		if (choice < 0) return Stack(l.item, cast(ubyte) (l.least + (random >> 12) % (l.most - l.least + 1)));
	}
	return Stack();
}

// how much hunger it stills
int foodValue(ubyte item) {
	switch (item) {
		case Item.apple: return 4;
		case Item.rawMeat: return 3;
		case Item.cookedMeat: return 8;
		case Item.bread: return 6;
		case Item.goldenApple: return 6;
		case Item.mushroomStew: return 8;
		case Item.pumpkinPie: return 7;
		default: return 0;
	}
}
// health that it gives back at once
int healingOf(ubyte item) {
	return item == Item.goldenApple ? 10 : 0;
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

static immutable Recipe[95] recipes = [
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
	recipe(Block.birchPlanks, 4, Station.none, I(Block.birchWood, 1)),
	recipe(Block.sprucePlanks, 4, Station.none, I(Block.spruceWood, 1)),
	recipe(Block.planks, 1, Station.none, I(Block.birchPlanks, 1)),
	recipe(Block.planks, 1, Station.none, I(Block.sprucePlanks, 1)),
	recipe(Item.goldIngot, 2, Station.furnace, I(Block.goldOre, 2), I(Item.coal, 1)),
	recipe(Item.diamondPickaxe, 1, Station.craftingTable, I(Item.diamond, 3), I(Item.stick, 2)),
	recipe(Item.diamondAxe, 1, Station.craftingTable, I(Item.diamond, 3), I(Item.stick, 2)),
	recipe(Item.diamondShovel, 1, Station.craftingTable, I(Item.diamond, 1), I(Item.stick, 2)),
	recipe(Item.diamondSword, 1, Station.craftingTable, I(Item.diamond, 2), I(Item.stick, 1)),
	recipe(Item.bucket, 1, Station.craftingTable, I(Item.ironIngot, 3)),
	recipe(Item.bread, 1, Station.none, I(Item.wheat, 3)),
	recipe(Item.goldenApple, 1, Station.craftingTable, I(Item.apple, 1), I(Item.goldIngot, 4)),
	recipe(Item.mushroomStew, 1, Station.craftingTable, I(Block.redMushroom, 1), I(Block.brownMushroom, 1)),
	recipe(Item.pumpkinPie, 2, Station.furnace, I(Block.pumpkin, 1), I(Item.wheat, 1)),
	recipe(Item.book, 1, Station.none, I(Item.wheat, 3), I(Item.stick, 1)),
	recipe(Block.bookshelf, 1, Station.craftingTable, I(Block.planks, 6), I(Item.book, 3)),
	recipe(Block.glass, 4, Station.furnace, I(Block.sand, 4), I(Item.coal, 1)),
	recipe(Block.sandstone, 1, Station.none, I(Block.sand, 4)),
	recipe(Block.stoneBricks, 4, Station.craftingTable, I(Block.stone, 4)),
	recipe(Block.mossyStoneBricks, 4, Station.craftingTable, I(Block.stoneBricks, 4), I(Block.tallGrass, 1)),
	recipe(Block.mossyCobblestone, 4, Station.craftingTable, I(Block.cobblestone, 4), I(Block.tallGrass, 1)),
	recipe(Block.bricks, 4, Station.furnace, I(Block.clay, 4), I(Item.coal, 1)),
	recipe(Block.lantern, 1, Station.craftingTable, I(Item.ironIngot, 1), I(Block.torch, 1)),
	recipe(Block.jackOLantern, 1, Station.none, I(Block.pumpkin, 1), I(Block.torch, 1)),
	recipe(Block.hay, 1, Station.none, I(Item.wheat, 9)),
	recipe(Item.wheat, 9, Station.none, I(Block.hay, 1)),
	recipe(Block.fence, 4, Station.craftingTable, I(Block.planks, 4), I(Item.stick, 2)),
	recipe(Block.ladderNorth, 4, Station.none, I(Item.stick, 7)),
	recipe(Block.planksSlab, 6, Station.craftingTable, I(Block.planks, 3)),
	recipe(Block.cobblestoneSlab, 6, Station.craftingTable, I(Block.cobblestone, 3)),
	recipe(Block.stoneBrickSlab, 6, Station.craftingTable, I(Block.stoneBricks, 3)),
	recipe(Block.sandstoneSlab, 6, Station.craftingTable, I(Block.sandstone, 3)),
	recipe(Block.planksStairsNorth, 4, Station.craftingTable, I(Block.planks, 6)),
	recipe(Block.cobblestoneStairsNorth, 4, Station.craftingTable, I(Block.cobblestone, 6)),
	recipe(Block.stoneBrickStairsNorth, 4, Station.craftingTable, I(Block.stoneBricks, 6)),
	recipe(Block.sandstoneStairsNorth, 4, Station.craftingTable, I(Block.sandstone, 6)),
	recipe(Block.woolWhite, 1, Station.none, I(Item.wheat, 4)),
	recipe(Block.woolRed, 2, Station.none, I(Block.woolWhite, 2), I(Block.poppy, 1)),
	recipe(Block.woolYellow, 2, Station.none, I(Block.woolWhite, 2), I(Block.dandelion, 1)),
	recipe(Block.woolBlue, 2, Station.none, I(Block.woolWhite, 2), I(Block.cornflower, 1)),
	recipe(Block.woolGreen, 2, Station.none, I(Block.woolWhite, 2), I(Block.tallGrass, 1)),
	recipe(Block.woolBlack, 2, Station.none, I(Block.woolWhite, 2), I(Item.coal, 1)),
	recipe(Block.woolWhite, 1, Station.none, I(Item.string_, 4)),
	recipe(Block.bedFootNorth, 1, Station.craftingTable, I(Block.woolWhite, 3), I(Block.planks, 3)),
	recipe(Item.hoe, 1, Station.craftingTable, I(Block.cobblestone, 2), I(Item.stick, 2)),
	recipe(Item.seeds, 2, Station.none, I(Item.wheat, 1)),
	recipe(Item.bow, 1, Station.craftingTable, I(Item.stick, 3), I(Item.string_, 3)),
	recipe(Item.arrow, 8, Station.craftingTable, I(Block.cobblestone, 1), I(Item.stick, 2), I(Item.feather, 1)),
	recipe(Item.leatherArmor, 1, Station.craftingTable, I(Item.leather, 6)),
	recipe(Item.ironArmor, 1, Station.craftingTable, I(Item.ironIngot, 8)),
	recipe(Item.goldArmor, 1, Station.craftingTable, I(Item.goldIngot, 8)),
	recipe(Item.diamondArmor, 1, Station.craftingTable, I(Item.diamond, 8)),
	recipe(Block.campfire, 1, Station.craftingTable, I(Block.wood, 3), I(Item.stick, 3), I(Item.coal, 1)),
	recipe(Block.tnt, 1, Station.craftingTable, I(Block.sand, 4), I(Item.gunpowder, 3)),
	recipe(Block.ironBlock, 1, Station.craftingTable, I(Item.ironIngot, 9)),
	recipe(Block.goldBlock, 1, Station.craftingTable, I(Item.goldIngot, 9)),
	recipe(Block.diamondBlock, 1, Station.craftingTable, I(Item.diamond, 9)),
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
		static immutable float[3][5] materials = [[0, 0, 0], [0.62f, 0.45f, 0.24f], [0.52f, 0.52f, 0.53f], [0.86f, 0.86f, 0.90f], [0.36f, 0.86f, 0.84f]];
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
		case Item.ironIngot, Item.goldIngot: {
			bool gold = item == Item.goldIngot;
			// a bar seen from above: the top is lighter than the front
			float slant = (y - 4) * 0.5f;
			if (y > 5 && y < 9 && x > 5 - slant * 0.9f && x < 14 - slant * 0.4f) paint(gold ? 1.0f : 0.90f, gold ? 0.84f : 0.88f, gold ? 0.32f : 0.87f, light);
			if (y >= 9 && y < 12 && x > 2.2f && x < 12) paint(gold ? 0.90f : 0.66f, gold ? 0.64f : 0.64f, gold ? 0.12f : 0.64f, light);
			if (y >= 7 && y < 12 && x >= 12 && x < 14) paint(gold ? 0.68f : 0.50f, gold ? 0.45f : 0.49f, gold ? 0.08f : 0.50f);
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
		case Item.apple, Item.goldenApple: {
			bool gold = item == Item.goldenApple;
			float dx = fabsf(x - 8) - 1.6f, dy = y - 9.3f;
			if (dx * dx + dy * dy < 17) paint(gold ? 0.95f : 0.82f, gold ? 0.72f : 0.10f, gold ? 0.16f : 0.08f, x < 6 && y < 8 ? 1.4f : light);
			if (x > 7 && x < 9 && y > 2 && y < 6) paint(0.38f, 0.24f, 0.10f);
			if (x > 9 && x < 13 && y > 2 && y < 5 - (x - 9) * 0.4f + 0.6f) paint(0.25f, 0.60f, 0.15f);
			break;
		}
		case Item.diamond: {
			// a cut stone: a flat top and a point below
			float dx = fabsf(x - 8);
			if (y > 3 && y < 6.5f && dx < 3 + (y - 3)) paint(0.62f, 0.97f, 0.95f, dx < 2 ? 1 : 0.85f);
			else if (y >= 6.5f && dx < 6.5f - (y - 6.5f) * 0.95f) paint(0.30f, 0.80f, 0.78f, dx < 1.6f ? 1.2f : x < 8 ? 1.0f : 0.75f);
			break;
		}
		case Item.bucket, Item.waterBucket, Item.lavaBucket: {
			float dx = fabsf(x - 8), wall = 5.6f - (y - 5) * 0.18f;
			if (y > 5 && y < 14 && dx < wall) paint(0.68f, 0.69f, 0.73f, x < 6 ? 1.15f : x > 10 ? 0.75f : 0.95f);
			// the opening
			float oy = (y - 5.2f) * 2.4f;
			if (dx * dx + oy * oy < 31) paint(0.82f, 0.83f, 0.87f);
			if (dx * dx + oy * oy < 18) {
				if (item == Item.waterBucket) paint(0.20f, 0.42f, 0.88f);
				else if (item == Item.lavaBucket) paint(1.0f, 0.45f, 0.08f);
				else paint(0.28f, 0.28f, 0.31f);
			}
			break;
		}
		case Item.wheat:
			// three stalks with ears
			foreach (i; 0 .. 3) {
				float sx = 8 + (i - 1) * (1.2f + (14 - y) * 0.32f), dx = fabsf(x - sx);
				if (y > 7 && y < 15 && dx < 0.6f) paint(0.70f, 0.56f, 0.16f);
				if (y > 1.5f && y <= 8 && dx < 1.3f) paint(0.92f, 0.76f, 0.28f, (py & 1) ? 0.8f : 1.05f);
			}
			break;
		case Item.bread: {
			float a = along - 11.3f, d = a * a / 46 + across * across / 11;
			if (d < 1) paint(0.78f, 0.52f, 0.22f, d > 0.7f ? 0.7f : (cast(int) (along * 0.5f) % 2 == 0 && fabsf(across) < 1.6f) ? 1.25f : light);
			break;
		}
		case Item.mushroomStew: {
			float dx = x - 8, dy = y - 7;
			if (y >= 7 && dx * dx + dy * dy < 40) paint(0.48f, 0.30f, 0.14f, light);
			float oy = (y - 7) * 2.2f;
			if (dx * dx + oy * oy < 40) paint(0.60f, 0.40f, 0.20f);
			if (dx * dx + oy * oy < 26) paint(0.76f, 0.54f, 0.36f, light);
			if ((px == 6 && py == 7) || (px == 9 && py == 6)) paint(0.80f, 0.12f, 0.10f);
			break;
		}
		case Item.pumpkinPie: {
			float dx = x - 8, oy = (y - 8) * 1.5f;
			float d = dx * dx + oy * oy;
			if (y > 8 && dx * dx + (oy - 3) * (oy - 3) < 42) paint(0.62f, 0.40f, 0.18f);
			if (d < 42) paint(0.80f, 0.56f, 0.28f, ((px + py) & 1) ? 0.9f : 1.1f);
			if (d < 26) paint(0.88f, 0.46f, 0.12f, light);
			break;
		}
		case Item.seeds:
			foreach (i; 0 .. 6) {
				float dx = x - (4.5f + (i * 5 % 8)), dy = y - (5 + (i * 7 % 8));
				if (dx * dx * 0.7f + dy * dy < 1.9f) paint(0.46f, 0.62f, 0.20f, i % 2 ? 0.8f : 1.1f);
			}
			break;
		case Item.hoe:
			if (fabsf(across) < 1.0f && along > 3 && along < 18) paint(0.45f, 0.30f, 0.14f, across > 0 ? 0.75f : 1.1f);
			if (along > 15.5f && along < 18.2f && across < 1.2f && across > -5.5f) paint(0.52f, 0.52f, 0.53f, light);
			break;
		case Item.bone: {
			if (fabsf(across) < 1.1f && along > 5 && along < 17) paint(0.90f, 0.88f, 0.78f, light);
			foreach (i; 0 .. 4) {
				float a = along - (i & 1 ? 17 : 5), c = fabsf(across) - 1.5f;
				if (a * a + c * c < 2.6f) paint(0.93f, 0.91f, 0.82f, light);
			}
			break;
		}
		case Item.gunpowder: {
			float dx = x - 8, dy = (y - 10) * 1.5f;
			if (y < 13 && dx * dx + dy * dy < 34 && (y > 9 || fabsf(dx) < y - 4)) paint(0.32f, 0.32f, 0.33f, ((px * 5 + py * 3) % 4) * 0.2f + 0.7f);
			break;
		}
		case Item.feather:
			if (fabsf(across) < 0.6f && along > 3 && along < 19) paint(0.70f, 0.70f, 0.70f);
			else if (along > 7 && along < 19 && fabsf(across) < 3.2f - fabsf(along - 13) * 0.28f) paint(0.93f, 0.93f, 0.94f, (cast(int) along & 1) ? 0.88f : 1);
			break;
		case Item.leather: {
			float dx = fabsf(x - 8), dy = fabsf(y - 8);
			if (dx < 5.5f - (dy < 2 ? 1 : 0) && dy < 5.5f - (dx < 2 ? 1 : 0)) paint(0.62f, 0.36f, 0.18f, light);
			break;
		}
		case Item.string_: {
			float wave = 8 + 4 * ((py / 3) & 1 ? (y % 3) / 3 - 0.5f : 0.5f - (y % 3) / 3);
			if (y > 2 && y < 14 && fabsf(x - wave) < 0.9f) paint(0.88f, 0.89f, 0.90f, light);
			break;
		}
		case Item.bow: {
			// a bent stick and the string
			float dx = along - 5, r = sqrtf(dx * dx + across * across);
			if (fabsf(r - 8.6f) < 0.95f && dx > 1.5f) paint(0.48f, 0.30f, 0.13f, light);
			else if (fabsf(dx - 1.6f) < 0.5f && fabsf(across) < 8.4f) paint(0.85f, 0.85f, 0.86f);
			break;
		}
		case Item.arrow:
			if (fabsf(across) < 0.7f && along > 4 && along < 18) paint(0.50f, 0.34f, 0.16f);
			if (along >= 16 && along < 20 && fabsf(across) < (20 - along) * 0.6f) paint(0.60f, 0.60f, 0.62f);
			if (along > 3 && along < 7.5f && fabsf(across) > 0.6f && fabsf(across) < 2.2f) paint(0.93f, 0.93f, 0.94f);
			break;
		case Item.leatherArmor, Item.ironArmor, Item.goldArmor, Item.diamondArmor: {
			static immutable float[3][4] materials = [[0.60f, 0.34f, 0.17f], [0.84f, 0.84f, 0.88f], [0.97f, 0.76f, 0.20f], [0.36f, 0.86f, 0.84f]];
			const float[3] m = materials[item - Item.leatherArmor];
			float dx = fabsf(x - 8);
			bool body_ = y > 3 && y < 14 && dx < 4.2f, sleeve = y > 2.5f && y < 7.5f && dx < 6.8f, neck = dx < 2.3f && y < 5.2f;
			if ((body_ || sleeve) && !neck) paint(m[0], m[1], m[2], dx > 4 || y > 12 ? 0.75f : light);
			break;
		}
		case Item.book:
			if (x > 3 && x < 13 && y > 2 && y < 14) paint(0.55f, 0.16f, 0.12f, x < 5 ? 0.7f : light);
			if (x > 5 && x < 13 && y > 11 && y < 13) paint(0.92f, 0.90f, 0.82f);
			if (x > 6.5f && x < 11 && y > 4.5f && y < 7) paint(0.88f, 0.70f, 0.25f);
			break;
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
enum int armorSlot = inventorySlots; // what the player wears, nothing else fits in

struct Inventory {
	Stack[inventorySlots + 1] slots; // the last one is for the armor

	// puts as much as fits into the inventory and returns how many are left over
	int add(Stack s) {
		int left = s.count, most = maxStack(s.item);
		if (!isItem(s.item)) return 0;
		// to the same item first
		foreach (ref slot; slots[0 .. inventorySlots]) {
			if (left == 0) break;
			if (slot.item != s.item || slot.count >= most) continue;
			int n = most - slot.count < left ? most - slot.count : left;
			slot.count += n;
			left -= n;
		}
		foreach (ref slot; slots[0 .. inventorySlots]) {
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
		foreach (ref slot; slots[0 .. inventorySlots]) {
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
		if (from == to || from < 0 || to < 0 || from > armorSlot || to > armorSlot || slots[from].item == 0) return false;
		if ((to == armorSlot && !isArmor(slots[from].item)) || (from == armorSlot && slots[to].item != 0 && !isArmor(slots[to].item))) return false;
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
	// something was hit with a tool, or the armor was hit: like wearOut, for things that are no tools
	bool useUp(int slot) {
		if (slots[slot].item == 0 || durability(slots[slot].item) == 0) return false;
		slots[slot].wear++;
		if (slots[slot].wear < durability(slots[slot].item)) return false;
		slots[slot] = Stack();
		return true;
	}
	// a tool was used, true if it broke. random: any number
	bool wearOut(int slot, uint random) {
		if (toolOf(slots[slot].item) == Tool.none || (tierOf(slots[slot].item) == 4 && random % 4 != 0)) return false;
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
