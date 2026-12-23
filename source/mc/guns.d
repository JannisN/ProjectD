module mc.guns;

// The guns: how much they hurt, how fast they shoot and how far they scatter. The server decides what a shot
// hits (server_survival.d), the client shows it (gunplay.d).
//
// A gun remembers in Stack.wear how many shots of its magazine are used up. In the creative mode there are
// always enough bullets.

import mc.items;
import mc.vmath;
import core.stdc.math : sinf, cosf, sqrtf;

struct GunType {
	float damage; // of one bullet, a player has 20 health
	int bullets; // that leave the barrel together
	float interval; // seconds between two shots
	bool automatic; // shoots as long as the button is held
	int magazine; // shots
	float reload; // seconds
	float spread; // radians, a third of that while aiming
	float near, far; // blocks: full damage up to near, a third of it from far on
	float recoil; // radians
	float zoom; // while aiming
}

private static immutable GunType[3] types = [
	GunType(5, 1, 0.22f, false, 12, 1.2f, 0.018f, 25, 70, 0.030f, 1.3f), // pistol
	GunType(6, 1, 0.11f, true, 30, 2.0f, 0.026f, 45, 100, 0.016f, 1.9f), // rifle
	GunType(3, 8, 0.85f, false, 6, 2.4f, 0.085f, 8, 35, 0.075f, 1.2f), // shotgun
];

enum float gunRange = 100; // blocks
enum float headFactor = 2; // hits on the head hurt more

bool isGun(ubyte item) {
	return item >= Item.pistol && item <= Item.shotgun;
}

ref immutable(GunType) gunType(ubyte item) {
	return types[item - Item.pistol];
}

// shots that are left in the magazine
int loaded(Stack gun) {
	return gun.wear >= gunType(gun.item).magazine ? 0 : gunType(gun.item).magazine - gun.wear;
}

float bulletDamage(ref immutable GunType g, float distance) {
	float t = (distance - g.near) / (g.far - g.near);
	t = t < 0 ? 0 : t > 1 ? 1 : t;
	return g.damage * (1 - t * 2 / 3);
}

// turns the direction by up to spread. a, b: random numbers 0 .. 1
Vec3 scatter(Vec3 direction, float spread, float a, float b) {
	Vec3 side = fabs(direction.y) > 0.9f ? Vec3(1, 0, 0) : Vec3(0, 1, 0);
	Vec3 u = normalize(cross(direction, side));
	Vec3 v = cross(u, direction);
	float radius = spread * sqrtf(a), angle = b * 6.2831853f;
	return normalize(add(direction, add(mul(u, radius * cosf(angle)), mul(v, radius * sinf(angle)))));
}

private float fabs(float v) {
	return v < 0 ? -v : v;
}

// puts bullets from the inventory into the gun in the slot, false if there is nothing to do
bool loadGun(ref Inventory inventory, int slot) {
	Stack* gun = &inventory.slots[slot];
	if (!isGun(gun.item)) return false;
	int n = gun.wear < inventory.countOf(Item.bullets) ? gun.wear : inventory.countOf(Item.bullets);
	if (n == 0) return false;
	inventory.remove(Item.bullets, n);
	gun.wear -= n;
	return true;
}
