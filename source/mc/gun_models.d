module mc.gun_models;

// The guns as boxes. They point along -z, the hand is at the origin, one unit is a block.

import mc.items;
import mc.mesh;
import mc.vmath;
import core.stdc.math : sinf, cosf;

struct GunShape {
	Vec3 muzzle;
	float sight; // height of the line of sight above the hand
}

GunShape gunShape(ubyte item) {
	switch (item) {
		case Item.rifle: return GunShape(Vec3(0, 0.075f, -0.72f), 0.165f);
		case Item.shotgun: return GunShape(Vec3(0, 0.080f, -0.70f), 0.125f);
		default: return GunShape(Vec3(0, 0.080f, -0.30f), 0.125f);
	}
}

private immutable float[3] dark = [0.022f, 0.022f, 0.025f], metal = [0.055f, 0.057f, 0.063f], light = [0.13f, 0.135f, 0.145f], wood = [0.20f, 0.10f, 0.045f];

// slide: how far the moving part is back, 0 .. 1. out: how far the magazine hangs out, 0 .. 1
void meshGun(ref VertexBuilder o, ubyte item, float slide, float out_) {
	void box(float x, float y0, float y1, float z0, float z1, ref immutable float[3] c, Material material = Material.metal) {
		o.material = material;
		pushBox(o, Vec3(-x, y0, z0), Vec3(x, y1, z1), c[0], c[1], c[2]);
	}
	// a part that leans back
	void leaning(float x, float y0, float y1, float z0, float z1, float slope, ref immutable float[3] c, Material material) {
		size_t start = o.length;
		box(x, y0, y1, z0, z1, c, material);
		foreach (ref v; o.data[start .. o.length]) v.z -= (v.y - y1) * slope;
	}
	if (item == Item.rifle) {
		leaning(0.022f, -0.10f, 0.03f, -0.02f, 0.045f, 0.35f, dark, Material.plain); // grip
		box(0.028f, 0.03f, 0.115f, -0.26f, 0.10f, metal); // body
		box(0.024f, 0.045f, 0.105f, -0.48f, -0.26f, wood, Material.wood); // where the other hand holds it
		box(0.011f, 0.064f, 0.086f, -0.66f, -0.48f, light); // barrel
		box(0.017f, 0.058f, 0.092f, -0.72f, -0.66f, dark);
		leaning(0.018f, -0.13f - out_ * 0.12f, 0.03f - out_ * 0.12f, -0.17f, -0.10f, -0.25f, dark, Material.plain); // magazine
		box(0.022f, -0.01f, 0.095f, 0.10f, 0.34f, wood, Material.wood); // stock
		box(0.024f, -0.03f, 0.105f, 0.34f, 0.365f, dark, Material.plain);
		box(0.034f, 0.085f, 0.100f, -0.06f + slide * 0.09f, -0.03f + slide * 0.09f, light); // bolt
		// sights: two posts at the back, one in front
		o.material = Material.plain;
		foreach (side; 0 .. 2) {
			float x = side ? 0.009f : -0.017f;
			pushBox(o, Vec3(x, 0.115f, 0.0f), Vec3(x + 0.008f, 0.170f, 0.015f), dark[0], dark[1], dark[2]);
		}
		box(0.003f, 0.086f, 0.165f, -0.62f, -0.605f, dark, Material.plain);
	} else if (item == Item.shotgun) {
		leaning(0.021f, -0.07f, 0.04f, 0.02f, 0.085f, 0.75f, wood, Material.wood); // grip
		box(0.027f, 0.03f, 0.115f, -0.20f, 0.09f, metal);
		box(0.016f, 0.074f, 0.106f, -0.70f, -0.20f, light); // barrel
		box(0.013f, 0.038f, 0.066f, -0.62f, -0.20f, dark); // the magazine is a tube
		box(0.026f, 0.026f, 0.074f, -0.48f + slide * 0.16f, -0.32f + slide * 0.16f, wood, Material.wood); // pump
		leaning(0.021f, -0.05f, 0.09f, 0.09f, 0.33f, 0.0f, wood, Material.wood);
		box(0.004f, 0.106f, 0.125f, -0.69f, -0.675f, light, Material.plain);
	} else {
		leaning(0.018f, -0.11f, 0.05f, -0.02f, 0.045f, 0.25f, wood, Material.wood);
		leaning(0.013f, -0.12f - out_ * 0.10f, 0.0f - out_ * 0.10f, -0.01f, 0.035f, 0.25f, dark, Material.plain);
		box(0.020f, 0.045f, 0.075f, -0.27f, 0.055f, dark);
		box(0.021f, 0.075f, 0.112f, -0.28f + slide * 0.06f, 0.06f + slide * 0.06f, light); // slide
		box(0.009f, 0.080f, 0.104f, -0.30f, -0.28f, dark, Material.plain);
		box(0.004f, 0.005f, 0.045f, -0.075f, -0.067f, dark, Material.plain); // trigger guard
		box(0.003f, 0.112f, 0.125f, -0.265f, -0.255f, dark, Material.plain);
		o.material = Material.plain;
		foreach (side; 0 .. 2) {
			float x = side ? 0.007f : -0.013f;
			pushBox(o, Vec3(x, 0.112f, 0.035f), Vec3(x + 0.006f, 0.128f, 0.045f), dark[0], dark[1], dark[2]);
		}
	}
}

// what flashes at the end of the barrel. size: 0 .. 1
void meshFlash(ref VertexBuilder o, Vec3 at, float size) {
	o.material = Material.plain;
	float s = 0.022f + 0.02f * size;
	pushBox(o, Vec3(at.x - s, at.y - s, at.z - s * 5), Vec3(at.x + s, at.y + s, at.z), -1.0f, -0.75f, -0.3f);
	pushBox(o, Vec3(at.x - s * 2.4f, at.y - s * 0.5f, at.z - s * 2), Vec3(at.x + s * 2.4f, at.y + s * 0.5f, at.z - s), -1.0f, -0.55f, -0.12f);
	pushBox(o, Vec3(at.x - s * 0.5f, at.y - s * 2.4f, at.z - s * 2), Vec3(at.x + s * 0.5f, at.y + s * 2.4f, at.z - s), -1.0f, -0.55f, -0.12f);
}

// in the hands of another player: call it before the model is moved to its place. pitch: where the player looks
void meshCarriedGun(ref VertexBuilder o, ubyte item, float pitch, bool flash) {
	enum Vec3 hand = Vec3(0.20f, 1.16f, -0.36f);
	size_t start = o.length;
	meshGun(o, item, 0, 0);
	if (flash) meshFlash(o, gunShape(item).muzzle, 1);
	// the arms
	o.material = Material.cloth;
	pushBox(o, Vec3(-0.05f, -0.06f, 0.02f), Vec3(0.09f, 0.06f, 0.34f), 0.85f, 0.70f, 0.55f);
	if (item != Item.pistol) pushBox(o, Vec3(-0.12f, -0.07f, -0.34f), Vec3(0.0f, 0.03f, 0.02f), 0.85f, 0.70f, 0.55f);
	float s = sinf(pitch), c = cosf(pitch);
	foreach (ref v; o.data[start .. o.length]) {
		float y = v.y, z = v.z;
		v.x += hand.x;
		v.y = hand.y + y * c - z * s;
		v.z = hand.z + y * s + z * c;
	}
}
