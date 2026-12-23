module mc.gunplay;

// The client side of the guns: when one fires, recoil, aiming, reloading, the gun in front of the camera and the
// traces of bullets. The server decides what is hit (server_survival.d) and says it with a shot message.

import mc.world;
import mc.items;
import mc.guns;
import mc.gun_models;
import mc.client_net;
import mc.protocol;
import mc.mesh;
import mc.particles;
import mc.vmath;
import core.stdc.math : sinf, cosf, sqrtf, expf, atan2f;

private enum uint heldFlag = 0x100; // of the material, as in shaders/detail.glsl

// a bullet on its way
private struct Tracer {
	Vec3 from, direction;
	float length = 0, age = 0;
}

struct GunPlay {
	float aim = 0; // 0: from the hip, 1: through the sights
	float reloading = 0; // seconds that are left, 0: does not reload
	float hitTime = 0; // seconds that the hit marker is still shown
	bool headShot;
	private ubyte held;
	private float cooldown = 0;
	private float raise = 0; // 1: just taken into the hand
	private float kick = 0, flash = 0;
	private float rise = 0, fall = 0; // recoil that moves the view
	private bool wasDown;
	private Tracer[64] tracers;
	private int tracerCount;
	private uint[16] flashing; // other players who just fired
	private float[16] flashTime = 0;

	// for every step, also without a gun
	void update(ref GameClient net, ubyte item, int slot, float dt, ref float pitch) {
		if (item != held) {
			held = item;
			raise = 1;
			reloading = kick = flash = rise = fall = 0;
			wasDown = true; // a button that is still held does not fire the new gun
			if (cooldown < 0.25f) cooldown = 0.25f;
		}
		if (reloading > 0) {
			reloading -= dt;
			if (reloading <= 0) {
				reloading = 0;
				loadGun(net.inventory, slot); // the server does the same
			}
		}
		cooldown -= dt;
		flash -= dt;
		hitTime -= dt;
		foreach (ref t; flashTime) t -= dt;
		raise *= expf(-9 * dt);
		kick *= expf(-11 * dt);
		float up = rise * (1 - expf(-30 * dt));
		rise -= up;
		fall += up * 0.65f;
		float down = rise > 0.002f ? 0 : fall * (1 - expf(-7 * dt));
		fall -= down;
		pitch += up - down;
		if (pitch > 1.55f) pitch = 1.55f;
		foreach_reverse (i; 0 .. tracerCount) {
			tracers[i].age += dt;
			if (tracers[i].age * speed > tracers[i].length + trail) tracers[i] = tracers[--tracerCount];
		}
	}

	// one bigger number: everything on the screen gets bigger
	float zoom() const {
		return isGun(held) ? 1 + (gunType(held).zoom - 1) * aim : 1;
	}

	void aimTowards(bool wanted, float dt) {
		if (reloading > 0 || !isGun(held)) wanted = false;
		aim += ((wanted ? 1 : 0) - aim) * (1 - expf(-14 * dt));
		if (aim < 0.001f) aim = 0;
	}

	// down: the left mouse button. survival: there are only the bullets of the inventory
	void trigger(ref GameClient net, bool down, bool survival, int slot, Vec3 direction, float dt) {
		bool clicked = down && !wasDown;
		wasDown = down;
		if (!isGun(held)) return;
		if (reloading > 0 || !down || cooldown > 0 || !(clicked || gunType(held).automatic)) return;
		Stack* gun = &net.inventory.slots[slot];
		if (survival && loaded(*gun) == 0) {
			if (clicked) reload(net, slot);
			return;
		}
		if (survival) gun.wear++;
		net.sendShoot(held, aim > 0.6f, direction.x, direction.y, direction.z);
		// not later than it could be, so that the rate does not depend on the length of the frames
		cooldown = (cooldown < -dt ? 0 : cooldown) + gunType(held).interval;
		flash = 0.045f;
		kick = 1;
		rise += gunType(held).recoil * (1 - 0.35f * aim);
	}

	void reload(ref GameClient net, int slot) {
		if (!isGun(held) || reloading > 0 || net.inventory.slots[slot].wear == 0) return;
		if (net.inventory.countOf(Item.bullets) == 0) return;
		reloading = gunType(held).reload;
		net.sendReload();
	}

	// what the server said about the shots of everybody. eye: of this player
	void show(ref GameClient net, ref Particles particles, ref const Camera eye) {
		foreach (ref s; net.shots[0 .. net.shotCount]) {
			Vec3 end = Vec3(s.x, s.y, s.z), from;
			if (s.player == net.playerId) {
				from = add(eye.pos, add(mul(eye.right, 0.2f * (1 - aim)), add(mul(eye.up, -0.14f), mul(eye.forward, 0.9f))));
				if (s.hit >= ShotHit.body_) {
					if (hitTime <= 0) headShot = false;
					hitTime = 0.22f;
					if (s.hit == ShotHit.head) headShot = true;
				}
			} else {
				RemotePlayer* p = net.findPlayer(s.player);
				if (p is null) continue;
				Vec3 forward = forwardVector(p.yaw, p.pitch);
				from = add(Vec3(p.x + cosf(p.yaw) * 0.2f, p.y + 1.25f, p.z - sinf(p.yaw) * 0.2f), mul(forward, 1.0f));
				if (s.first) {
					flashing[s.player % flashing.length] = s.player;
					flashTime[s.player % flashing.length] = 0.06f;
				}
			}
			Vec3 way = sub(end, from);
			float length = sqrtf(dot(way, way));
			if (length > 1 && tracerCount < tracers.length) tracers[tracerCount++] = Tracer(from, mul(way, 1 / length), length);
			if (s.hit != ShotHit.block) continue;
			// the block behind the point
			Vec3 inside = add(end, mul(way, 0.02f / (length + 0.01f)));
			particles.impact(end, mul(way, -1 / (length + 0.01f)), net.world.getBlock(floorOf(inside.x), floorOf(inside.y), floorOf(inside.z)));
		}
		net.shotCount = 0;
	}

	bool flashes(uint player) const {
		return flashing[player % flashing.length] == player && flashTime[player % flashing.length] > 0;
	}

	private enum float speed = 160, trail = 3.5f; // blocks per second, blocks

	void buildTracers(ref VertexBuilder out_) {
		foreach (ref t; tracers[0 .. tracerCount]) {
			float head = t.age * speed, tail = head - trail;
			if (head > t.length) head = t.length;
			if (tail < 0) tail = 0;
			if (head - tail < 0.05f) continue;
			size_t start = out_.length;
			out_.material = Material.plain;
			enum float w = 0.012f;
			pushBox(out_, Vec3(-w, -w, -head), Vec3(w, w, -tail), -1.0f, -0.80f, -0.40f);
			float flat = sqrtf(t.direction.x * t.direction.x + t.direction.z * t.direction.z);
			float yaw = atan2f(-t.direction.x, -t.direction.z), pitch = atan2f(t.direction.y, flat);
			float s = sinf(pitch), c = cosf(pitch), sy = sinf(yaw), cy = cosf(yaw);
			foreach (ref v; out_.data[start .. out_.length]) {
				float y = v.y * c - v.z * s, z = v.y * s + v.z * c, x = v.x;
				v.x = t.from.x + x * cy + z * sy;
				v.y = t.from.y + y;
				v.z = t.from.z - x * sy + z * cy;
			}
		}
	}

	// the gun in front of the camera. sky, glow: the light where the player is (0 .. 15)
	void buildHeld(ref VertexBuilder out_, ref const Camera camera, int sky, int glow) {
		out_.clear();
		if (!isGun(held)) return;
		// 0 .. 1 .. 0 while reloading
		float total = gunType(held).reload, turned = 0, out__ = 0;
		if (reloading > 0) {
			float t = 1 - reloading / total;
			turned = smoothstep(0, 0.2f, t) * (1 - smoothstep(0.8f, 1, t));
			out__ = smoothstep(0.15f, 0.4f, t) * (1 - smoothstep(0.5f, 0.75f, t));
		}
		float slide = kick > 0.25f ? kick : 0;
		if (held == Item.shotgun) {
			// it is pumped a moment after the shot
			float since = gunType(held).interval - cooldown;
			slide = cooldown > 0 ? smoothstep(0.25f, 0.4f, since) * (1 - smoothstep(0.5f, 0.7f, since)) : 0;
		}
		meshGun(out_, held, slide, out__);
		GunShape shape = gunShape(held);
		if (flash > 0) meshFlash(out_, shape.muzzle, flash / 0.045f);
		// close to the eye and small instead of far away and large, so that it does not reach into walls
		enum float size = 0.3f;
		float hip = 1 - aim;
		Vec3 place = Vec3(0.19f * hip, -0.24f * hip - shape.sight * aim - raise * 0.35f - turned * 0.05f, -0.52f + 0.10f * aim + kick * 0.06f);
		float pitch = kick * 0.10f * (1 - 0.8f * aim) - raise * 0.6f + turned * 0.25f, roll = turned * 0.55f;
		float s = sinf(pitch), c = cosf(pitch), sr = sinf(roll), cr = cosf(roll);
		foreach (ref v; out_.data[0 .. out_.length]) {
			float x = v.x * cr + v.y * sr, y0 = v.y * cr - v.x * sr;
			float y = y0 * c - v.z * s, z = y0 * s + v.z * c;
			x = (x + place.x) * size;
			y = (y + place.y) * size;
			z = (z + place.z) * size;
			v.x = camera.pos.x + camera.right.x * x + camera.up.x * y - camera.forward.x * z;
			v.y = camera.pos.y + camera.right.y * x + camera.up.y * y - camera.forward.y * z;
			v.z = camera.pos.z + camera.right.z * x + camera.up.z * y - camera.forward.z * z;
			v.sky = cast(ushort) (sky * 65535 / 15);
			v.blockLight = cast(ushort) (glow * 65535 / 15);
			v.material |= heldFlag;
		}
	}
}

private int floorOf(float v) {
	int i = cast(int) v;
	return v < i ? i - 1 : i;
}
