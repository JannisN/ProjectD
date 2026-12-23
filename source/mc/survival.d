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

enum Cause : ubyte { fall, drowning, hunger, zombie, explosion, abyss, shot }
static immutable string[Cause.max + 1] causeTexts = [" fell from a high place", " drowned", " starved", " was killed by a zombie", " blew up", " fell out of the world", " was shot by "];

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
	private float safeTimer = 0, healTimer = 0, hurtTimer = 0;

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
		return safeTimer <= 0.5f && damage(amount, false);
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
		if (world.getBlock(cast(int) floorf(x), cast(int) floorf(y), cast(int) floorf(z)) == Block.water) {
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
		if (y < -10) {
			cause = Cause.abyss;
			if (damage(1000, false)) died = true;
		}
		if (shown(health) != oldHealth || shown(food) != oldFood || shown(air) != oldAir) statsChanged = true;
		return died;
	}

	// as the client sees it, rounded up
	static int shown(float v) {
		int i = cast(int) v;
		return v > i ? i + 1 : i;
	}
}
