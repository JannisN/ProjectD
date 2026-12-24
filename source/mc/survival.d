module mc.survival;

// State of one player in the survival mode: health, hunger, air, the inventory and what follows from moving
// around in the world. Knows nothing about the network, server_survival.d connects it to the server.

import mc.world;
import mc.items;
import mc.protocol : GameMode;
import core.stdc.math : floorf, sqrtf;

enum int maxHealth = 20, maxFood = 20;
enum float maxAir = 10; // seconds
private enum float safeFall = 3.2f; // blocks that do not hurt

enum Cause : ubyte { fall, drowning, hunger, zombie, explosion, abyss, shot, lava, cactus, skeleton, spider, creeper, campfire }
static immutable string[Cause.max + 1] causeTexts = [" fell from a high place", " drowned", " starved", " was killed by a zombie", " blew up", " fell out of the world", " was shot by ", " burned in lava", " hugged a cactus",
	" was shot by a skeleton", " was bitten by a spider", " was blown up by a creeper", " stood in a campfire"];

struct Survivor {
	GameMode mode;
	float health = maxHealth, food = maxFood, air = maxAir;
	bool dead;
	Inventory inventory;
	int selected; // slot of the hotbar in the hand
	ubyte creativeItem; // in the hand in the creative mode, the client says so
	double nextShot = 0; // when the gun is ready again
	double loadedAt = 0; // when reloading is finished, 0: does not reload
	bool inventoryChanged, statsChanged; // since the client was told
	// the block that is being broken
	bool breaking;
	int breakX, breakY, breakZ;
	double breakStart = 0;
	private float peak = 0; // height from which the player falls
	private float lastX = 0, lastY = 0, lastZ = 0;
	private bool placed; // the last position is known
	private float safeTimer = 0, healTimer = 0, hurtTimer = 0, burnTimer = 0;

	bool plays() const {
		return mode == GameMode.survival && !dead;
	}
	ubyte held() const {
		return mode == GameMode.survival ? inventory.slots[selected].item : 0;
	}

	// also in the creative mode, for the others to see
	ubyte shownItem() const {
		return dead ? 0 : mode == GameMode.survival ? held() : creativeItem;
	}

	// a new life, the inventory stays as it is
	void revive() {
		health = maxHealth;
		food = maxFood;
		air = maxAir;
		dead = false;
		placed = false;
		breaking = false;
		statsChanged = true;
		safeTimer = 2;
	}

	// the player was moved, that is not a fall
	void moved() {
		placed = false;
	}

	// a hit of a monster, a bullet or an explosion: the armor takes a part of it
	private float throughArmor(float amount) {
		ubyte worn = inventory.slots[armorSlot].item;
		if (!plays() || amount <= 0 || !isArmor(worn)) return amount;
		inventory.useUp(armorSlot);
		inventoryChanged = true;
		return amount * (1 - protection(worn));
	}
	bool hit(float amount) {
		return safeTimer <= 0 && damage(throughArmor(amount), true);
	}

	// true if that was the end. sudden: a hit, right after one the next does nothing
	bool damage(float amount, bool sudden) {
		if (!plays() || amount <= 0 || (sudden && safeTimer > 0)) return false;
		if (sudden) safeTimer = 0.5f;
		health -= amount;
		statsChanged = true;
		if (health > 0) return false;
		health = 0;
		dead = true;
		return true;
	}

	// a bullet: unlike other hits many of them can follow quickly. Nobody is shot right after a new start
	bool shoot(float amount) {
		return safeTimer <= 0.5f && damage(throughArmor(amount), false);
	}

	// the client says where it is. Returns the damage from falling
	float move(ref World world, float x, float y, float z) {
		if (!placed) {
			placed = true;
			peak = y;
			lastX = x;
			lastY = y;
			lastZ = z;
			return 0;
		}
		float dx = x - lastX, dz = z - lastZ;
		float walked = sqrtf(dx * dx + dz * dz);
		if (walked < 5) food -= walked / 160; // walking makes hungry
		float fell = 0;
		ubyte feet = world.getBlock(cast(int) floorf(x), cast(int) floorf(y), cast(int) floorf(z));
		if (isFluid(feet) || isLadder(feet) || feet == Block.cobweb) {
			peak = y;
		} else if (y > lastY + 0.001f || playerCollides(world, x, y - 0.1f, z)) {
			// it stands on something, or jumped up again since the last message
			fell = peak - (y > lastY + 0.001f ? lastY : y);
			peak = y;
		} else if (y > peak) {
			peak = y;
		}
		lastX = x;
		lastY = y;
		lastZ = z;
		return fell > safeFall ? cast(int) (fell - safeFall + 1) : 0;
	}

	// Hunger, healing and breathing. Returns true if the player died, of cause
	bool update(ref World world, float x, float y, float z, float dt, ref Cause cause) {
		if (!plays()) return false;
		int oldHealth = shown(health), oldFood = shown(food), oldAir = shown(air);
		if (safeTimer > 0) safeTimer -= dt;
		food -= dt / 90;
		if (food < 0) food = 0;
		bool died;
		// a full stomach heals, an empty one hurts
		if (food >= 16 && health < maxHealth) {
			healTimer += dt;
			if (healTimer >= 3) {
				healTimer = 0;
				health = health + 1 > maxHealth ? maxHealth : health + 1;
				food -= 0.4f;
			}
		} else {
			healTimer = 0;
		}
		bool under = world.getBlock(cast(int) floorf(x), cast(int) floorf(y + playerEye), cast(int) floorf(z)) == Block.water;
		air = under ? air - dt : maxAir;
		if (air < 0) air = 0;
		if (air <= 0 || (food <= 0 && health > 1)) {
			hurtTimer += dt;
			if (hurtTimer >= (air <= 0 ? 1.0f : 4.0f)) {
				hurtTimer = 0;
				cause = air <= 0 ? Cause.drowning : Cause.hunger;
				died = damage(air <= 0 ? 2 : 1, false);
			}
		} else {
			hurtTimer = 0;
		}
		// lava, and the spines of a cactus
		if (burnTimer > 0) burnTimer -= dt;
		if (burnTimer <= 0 && !died) {
			bool burns = touches(world, x, y, z, Block.lava, 0), pricked = !burns && touches(world, x, y, z, Block.cactus, 0.08f);
			bool campfire = !burns && !pricked && world.getBlock(cast(int) floorf(x), cast(int) floorf(y + 0.1f), cast(int) floorf(z)) == Block.campfire;
			if (burns || pricked || campfire) {
				burnTimer = 0.5f;
				cause = burns ? Cause.lava : pricked ? Cause.cactus : Cause.campfire;
				died = damage(burns ? 4 : 1, false);
			}
		}
		if (y < -10 && !died) {
			cause = Cause.abyss;
			if (damage(1000, false)) died = true;
		}
		if (shown(health) != oldHealth || shown(food) != oldFood || shown(air) != oldAir) statsChanged = true;
		return died;
	}

	private static bool touches(ref World world, float x, float y, float z, ubyte block, float extra) {
		float r = playerRadius + extra;
		foreach (by; cast(int) floorf(y - extra) .. cast(int) floorf(y + playerHeight) + 1) {
			foreach (bz; cast(int) floorf(z - r) .. cast(int) floorf(z + r) + 1) {
				foreach (bx; cast(int) floorf(x - r) .. cast(int) floorf(x + r) + 1) {
					if (world.getBlock(bx, by, bz) == block) return true;
				}
			}
		}
		return false;
	}

	// as the client sees it, rounded up
	static int shown(float v) {
		int i = cast(int) v;
		return v > i ? i + 1 : i;
	}
}
