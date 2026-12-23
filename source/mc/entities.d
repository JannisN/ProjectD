module mc.entities;

// Server side of the entities: where they appear, how they move and when they disappear. Only changes the
// entities and reports what happened, the server tells the clients.

import utils;
import mc.world;
import mc.entity;
import mc.items : Stack, isItem;
import mc.models : hasCollision;
import mc.rails;
import core.stdc.math : sinf, cosf, floorf, sqrtf, atan2f, expf, fabsf;

enum float spawnMin = 12, spawnMax = 56; // distance to a player at which new ones appear
enum float despawnDistance = 110; // of the nearest player
enum int perPlayer = 12; // new ones appear until there are this many around a player
enum int zombiesPerPlayer = 6; // at night and in dark places, only around players of the survival mode
enum int maxCarts = 64, maxItems = 150;
private enum float sight = 18; // how far zombies see a player
private enum float gravity = 26, jumpSpeed = 8.5f;

struct Mob {
	uint id;
	ubyte kind;
	uint look; // decides the colors of the model
	float x = 0, y = 0, z = 0, yaw = 0;
	float velocityY = 0;
	float knockX = 0, knockZ = 0; // speed from explosions
	float targetYaw = 0;
	float timer = 0; // seconds until it decides something new
	bool walking;
	bool onGround;
	bool changed; // moved since the clients were told
	float panic = 0; // seconds that it runs away
	float health = 1;
	float safeTimer = 0; // seconds in which it cannot be hit again
	float attackTimer = 0; // zombies: seconds until the next attack
	float age = 0; // of items, seconds
	ubyte wear; // of an item
	// minecarts. Without rails they move with knockX, knockZ
	bool onRail;
	Track track;
	float speed = 0; // towards the second end of the rail
	uint rider; // id of the player that sits in it, 0: nobody
	float steer = 0; // the rider pushes forward or back, -1 .. 1
	float steerYaw = 0;
	float forwardX = 0, forwardZ = -1; // of the rail, towards its second end
}

// where a player is
struct Position {
	float x, y, z;
	uint id;
	bool prey; // zombies hunt it
	bool riding;
}

enum RemoveReason : ubyte { vanished, died, collected }

struct Removed {
	uint id;
	RemoveReason reason;
}

// a zombie hit a player
struct Attack {
	uint player;
	float damage;
	float dx, dz; // direction of the hit
}

// what happened during a step
struct EntityEvents {
	Vector!Removed removed;
	Vector!Attack attacks;
}

enum HitResult { missed, hurt, killed }

struct Entities {
	Vector!Mob mobs; // only the first count are valid
	size_t count;
	int capacity = 48; // creatures of all players together
	uint nextId = 1;
	uint state = 0x2545f491; // random numbers
	float spawnTimer = 0;

	@disable this(ref return scope Entities rhs);

	private uint random() {
		state ^= state << 13;
		state ^= state >> 17;
		state ^= state << 5;
		return state;
	}
	// 0 .. 1
	private float chance() {
		return (random() & 0xffffff) / cast(float) 0x1000000;
	}

	// null if there are too many already
	Mob* spawn(ubyte kind, float x, float y, float z) {
		if (kind >= EntityKind.count || countKind(kind) >= (isCreature(kind) ? capacity : kind == EntityKind.item ? maxItems : maxCarts)) return null;
		if (count >= mobs.length) mobs.resize(count + 16);
		Mob m;
		m.id = nextId++;
		m.kind = kind;
		m.look = random();
		m.x = x;
		m.y = y;
		m.z = z;
		m.yaw = m.targetYaw = chance() * 6.2831853f;
		m.timer = 1 + chance() * 2;
		m.health = entityTypes[kind].health;
		m.changed = true;
		mobs[count] = m;
		return &mobs[count++];
	}

	// how many there are, all creatures together
	int countKind(ubyte kind) {
		int n = 0;
		foreach (ref m; mobs[0 .. count]) {
			if (m.kind == kind || (isCreature(kind) && isCreature(m.kind))) n++;
		}
		return n;
	}

	Mob* find(uint id) {
		foreach (ref m; mobs[0 .. count]) {
			if (m.id == id) return &m;
		}
		return null;
	}

	// something that can be picked up, it jumps a bit
	Mob* spawnItem(Stack s, float x, float y, float z) {
		if (!isItem(s.item) || s.count == 0) return null;
		Mob* m = spawn(EntityKind.item, x, y, z);
		if (m is null) return null;
		m.look = s.item | (s.count << 8);
		m.wear = s.wear;
		m.knockX = (chance() - 0.5f) * 3;
		m.knockZ = (chance() - 0.5f) * 3;
		m.velocityY = 3;
		return m;
	}

	void remove(uint id, RemoveReason reason, ref Vector!Removed removed) {
		foreach (i; 0 .. count) {
			if (mobs[i].id != id) continue;
			removeAt(i, reason, removed);
			return;
		}
	}

	private void removeAt(size_t i, RemoveReason reason, ref Vector!Removed removed) {
		removed.resize(removed.length + 1);
		removed[removed.length - 1] = Removed(mobs[i].id, reason);
		mobs[i] = mobs[--count];
	}

	// a random place to stand on in the loaded world, false if the chosen one is no good
	private bool findPlace(ref World world, Position near, ref Position place, ref ubyte kind) {
		float angle = chance() * 6.2831853f, distance = spawnMin + chance() * (spawnMax - spawnMin);
		int x = cast(int) floorf(near.x + cosf(angle) * distance), z = cast(int) floorf(near.z + sinf(angle) * distance);
		if (world.find(floorDiv(x, chunkSize), floorDiv(z, chunkSize)) is null) return false;
		// the highest block of the column, on the surface and not on water or in a tree
		int y = chunkHeight - 3;
		while (y > 0 && world.getBlock(x, y, z) == Block.air) y--;
		ubyte ground = world.getBlock(x, y, z);
		if (y <= 0 || !isOpaqueCube(ground) || ground == Block.leaves || ground == Block.wood) return false;
		place = Position(x + 0.5f, y + 1.0f, z + 0.5f);
		// animals live on grass and snow
		kind = EntityKind.human;
		if (ground == Block.grass || ground == Block.snow) {
			if (random() % 10 >= 3) kind = cast(ubyte) (EntityKind.sheep + random() % 3);
			return true;
		}
		// only some on other ground, so that there is room for animals where there is little grass
		return random() % 10 < 2;
	}

	// a dark place around a player where a zombie can stand: under a roof and without a lamp nearby
	private bool findDark(ref World world, Position near, ref Position place) {
		float angle = chance() * 6.2831853f, distance = 10 + chance() * 14;
		int x = cast(int) floorf(near.x + cosf(angle) * distance), z = cast(int) floorf(near.z + sinf(angle) * distance);
		if (world.find(floorDiv(x, chunkSize), floorDiv(z, chunkSize)) is null) return false;
		int y = cast(int) floorf(near.y) + 4;
		if (y > chunkHeight - 3) return false;
		foreach (i; 0 .. 10) {
			if (y < 2) return false;
			if (isOpaqueCube(world.getBlock(x, y - 1, z)) && world.getBlock(x, y, z) == Block.air && world.getBlock(x, y + 1, z) == Block.air) {
				if (skyAbove(world, x, y, z)) return false;
				foreach (dy; -5 .. 6) {
					foreach (dz; -6 .. 7) {
						foreach (dx; -6 .. 7) {
							if (lightEmission(world.getBlock(x + dx, y + dy, z + dz)) > 0) return false;
						}
					}
				}
				place = Position(x + 0.5f, y, z + 0.5f);
				return true;
			}
			y--;
		}
		return false;
	}

	private static bool skyAbove(ref World world, int x, int y, int z) {
		foreach (above; y + 1 .. chunkHeight) {
			if (blocksLight(world.getBlock(x, above, z))) return false;
		}
		return true;
	}

	// players: where the players are, night: zombies come out
	void update(ref World world, const(Position)[] players, bool night, float dt, ref EntityEvents events) {
		for (size_t i = 0; i < count;) {
			Mob* m = &mobs[i];
			m.age += dt;
			if (m.safeTimer > 0) m.safeTimer -= dt;
			bool near = !isCreature(m.kind) && !(m.kind == EntityKind.item && m.age > 300);
			// far away from everybody
			foreach (p; players) {
				float dx = m.x - p.x, dz = m.z - p.z;
				if (isCreature(m.kind) && dx * dx + dz * dz < despawnDistance * despawnDistance) near = true;
			}
			if (m.kind == EntityKind.zombie && !night && random() % 16 == 0
					&& skyAbove(world, cast(int) floorf(m.x), cast(int) floorf(m.y) + 1, cast(int) floorf(m.z))) m.health -= 3; // the sun burns them
			if (!near || m.y < -10) removeAt(i, RemoveReason.vanished, events.removed);
			else if (m.health <= 0) removeAt(i, RemoveReason.died, events.removed);
			else i++;
		}
		spawnTimer += dt;
		if (spawnTimer >= 0.5f) {
			spawnTimer = 0;
			foreach (p; players) {
				int around = 0, zombies = 0;
				foreach (ref m; mobs[0 .. count]) {
					float dx = m.x - p.x, dz = m.z - p.z;
					if (!isCreature(m.kind) || dx * dx + dz * dz >= spawnMax * spawnMax) continue;
					if (m.kind == EntityKind.zombie) zombies++;
					else around++;
				}
				Position place;
				ubyte kind;
				if (around < perPlayer && findPlace(world, p, place, kind)) spawn(kind, place.x, place.y, place.z);
				if (!p.prey || zombies >= zombiesPerPlayer) continue;
				if (findDark(world, p, place) || (night && random() % 4 == 0 && findPlace(world, p, place, kind))) spawn(EntityKind.zombie, place.x, place.y, place.z);
			}
		}
		foreach (ref m; mobs[0 .. count]) {
			if (m.kind == EntityKind.minecart) moveCart(world, m, players, dt);
			else if (m.kind == EntityKind.item) moveItem(world, m, dt);
			else {
				if (m.kind == EntityKind.zombie) hunt(m, players, dt, events);
				move(world, m, dt);
			}
		}
		collideCarts();
	}

	// a zombie goes for the nearest player that it sees
	private void hunt(ref Mob m, const(Position)[] players, float dt, ref EntityEvents events) {
		if (m.attackTimer > 0) m.attackTimer -= dt;
		m.panic = 0;
		float best = sight * sight;
		const(Position)* target;
		foreach (ref p; players) {
			float dx = p.x - m.x, dy = p.y - m.y, dz = p.z - m.z;
			if (!p.prey || dx * dx + dy * dy + dz * dz >= best) continue;
			best = dx * dx + dy * dy + dz * dz;
			target = &p;
		}
		if (target is null) return;
		float dx = target.x - m.x, dy = target.y - m.y, dz = target.z - m.z;
		m.panic = 0.1f; // hurries
		m.walking = dx * dx + dz * dz > 0.6f;
		m.timer = 1;
		m.targetYaw = atan2f(-dx, -dz);
		if (dx * dx + dz * dz < 1.3f * 1.3f && dy > -1.6f && dy < 1.8f && m.attackTimer <= 0) {
			m.attackTimer = 1;
			float distance = sqrtf(dx * dx + dz * dz) + 0.01f;
			events.attacks.resize(events.attacks.length + 1);
			events.attacks[events.attacks.length - 1] = Attack(target.id, 3, dx / distance, dz / distance);
		}
	}

	private void moveItem(ref World world, ref Mob m, float dt) {
		if (world.find(floorDiv(cast(int) floorf(m.x), chunkSize), floorDiv(cast(int) floorf(m.z), chunkSize)) is null) return;
		const EntityType* type = &entityTypes[m.kind];
		float oldX = m.x, oldY = m.y, oldZ = m.z;
		if (playerCollides(world, m.x, m.y, m.z, type.radius, type.height)) {
			m.y += 0.25f; // out of a block that was placed over it
			m.changed = true;
			return;
		}
		m.velocityY -= gravity * 0.6f * dt;
		if (world.getBlock(cast(int) floorf(m.x), cast(int) floorf(m.y + 0.15f), cast(int) floorf(m.z)) == Block.water) m.velocityY = 0.8f;
		if (m.velocityY < -20) m.velocityY = -20;
		bool ground;
		moveWithCollision(world, m.x, m.y, m.z, m.knockX * dt, m.velocityY * dt, m.knockZ * dt, ground, type.radius, type.height);
		if (ground) m.velocityY = 0;
		float fade = expf(ground ? -10 * dt : -dt);
		m.knockX *= fade;
		m.knockZ *= fade;
		float dx = m.x - oldX, dy = m.y - oldY, dz = m.z - oldZ;
		if (dx * dx + dy * dy + dz * dz > 1e-7f) m.changed = true;
	}

	// ---- minecarts ----

	// puts a cart onto the rail at (x, y, z), null if there is none or there are too many carts
	Mob* spawnCart(ref World world, int x, int y, int z) {
		if (!isRail(world.getBlock(x, y, z))) return null;
		Mob* m = spawn(EntityKind.minecart, x + 0.5f, y, z + 0.5f);
		if (m is null) return null;
		m.onRail = true;
		m.track = Track(x, y, z, 0.5f);
		m.look = 0;
		m.yaw = 0;
		placeOnTrack(world, *m);
		return m;
	}

	private void placeOnTrack(ref World world, ref Mob m) {
		float[3] p, d;
		trackPosition(world, m.track, p, d);
		m.forwardX = d[0];
		m.forwardZ = d[2];
		m.x = p[0];
		m.y = p[1];
		m.z = p[2];
		// front and back look the same, so it never has to turn by more than a quarter
		float yaw = atan2f(-d[0], -d[2]);
		float turn = yaw - m.yaw;
		if (cosf(turn) < 0) yaw += 3.1415927f;
		m.yaw = m.yaw + atan2f(sinf(yaw - m.yaw), cosf(yaw - m.yaw));
	}

	private void moveCart(ref World world, ref Mob m, const(Position)[] players, float dt) {
		if (world.find(floorDiv(cast(int) floorf(m.x), chunkSize), floorDiv(cast(int) floorf(m.z), chunkSize)) is null) return;
		float oldX = m.x, oldY = m.y, oldZ = m.z, oldYaw = m.yaw;
		if (m.onRail && !isRail(world.getBlock(m.track.x, m.track.y, m.track.z))) m.onRail = false; // somebody took it away
		if (!m.onRail) {
			// did it roll onto a rail
			int x = cast(int) floorf(m.x), y = cast(int) floorf(m.y + 0.3f), z = cast(int) floorf(m.z);
			if (!isRail(world.getBlock(x, y, z)) && isRail(world.getBlock(x, y - 1, z)) && m.y - y < 0.2f) y--;
			if (isRail(world.getBlock(x, y, z))) {
				m.onRail = true;
				m.track = trackAt(world, x, y, z, m.x, m.z);
				float[3] p, d;
				trackPosition(world, m.track, p, d);
				m.speed = m.knockX * d[0] + m.knockZ * d[2];
				m.velocityY = 0;
			}
		}
		// somebody walks into it
		float pushX = 0, pushZ = 0;
		foreach (ref p; players) {
			if (p.riding) continue;
			float dx = m.x - p.x, dy = m.y - p.y, dz = m.z - p.z;
			float distance = sqrtf(dx * dx + dz * dz);
			if (distance > 0.85f || distance < 0.01f || dy > 1.6f || dy < -0.8f) continue;
			pushX += dx / distance * 9;
			pushZ += dz / distance * 9;
		}
		if (m.onRail) {
			float[3] p, d;
			trackPosition(world, m.track, p, d);
			float push = pushX * d[0] + pushZ * d[2];
			if (m.rider != 0 && m.steer != 0 && fabsf(m.speed) < 3) push += m.steer * 4 * (-sinf(m.steerYaw) * d[0] - cosf(m.steerYaw) * d[2]);
			bool rolls = followTrack(world, m.track, m.speed, push, m.rider != 0, dt);
			trackPosition(world, m.track, p, d);
			m.knockX = d[0] * m.speed;
			m.knockZ = d[2] * m.speed;
			placeOnTrack(world, m);
			if (!rolls) {
				// over the end of the last rail
				m.onRail = false;
				float k = m.speed > 0 ? 0.08f : -0.08f;
				m.x += d[0] * k;
				m.z += d[2] * k;
				m.velocityY = 0;
			}
		} else {
			const EntityType* type = &entityTypes[m.kind];
			m.knockX += pushX * dt;
			m.knockZ += pushZ * dt;
			m.velocityY -= gravity * dt;
			if (m.velocityY < -30) m.velocityY = -30;
			bool swims = world.getBlock(cast(int) floorf(m.x), cast(int) floorf(m.y + 0.3f), cast(int) floorf(m.z)) == Block.water;
			if (swims && m.velocityY < -2) m.velocityY = -2;
			if (playerCollides(world, m.x, m.y, m.z, 0.3f, type.height)) {
				m.y += 0.25f;
				m.velocityY = 0;
			} else {
				bool ground;
				moveWithCollision(world, m.x, m.y, m.z, m.knockX * dt, m.velocityY * dt, m.knockZ * dt, ground, 0.3f, type.height);
				if (ground) m.velocityY = 0;
				float fade = expf((ground || swims ? -4.0f : -0.2f) * dt);
				m.knockX *= fade;
				m.knockZ *= fade;
			}
		}
		if (m.x != oldX || m.y != oldY || m.z != oldZ || m.yaw != oldYaw) m.changed = true;
	}

	// carts that touch pass on their speed
	private void collideCarts() {
		foreach (i; 0 .. count) {
			if (mobs[i].kind != EntityKind.minecart) continue;
			foreach (j; i + 1 .. count) {
				if (mobs[j].kind != EntityKind.minecart) continue;
				Mob* a = &mobs[i], b = &mobs[j];
				float dx = b.x - a.x, dy = b.y - a.y, dz = b.z - a.z;
				float distance = sqrtf(dx * dx + dy * dy + dz * dz);
				if (distance >= 1.1f || distance < 0.01f) continue;
				dx /= distance;
				dz /= distance;
				float va = a.knockX * dx + a.knockZ * dz, vb = b.knockX * dx + b.knockZ * dz;
				float exchange = va > vb ? (va - vb) * 0.95f : 0;
				exchange += (1.1f - distance) * 0.6f; // apart
				accelerate(*a, -dx * exchange, -dz * exchange);
				accelerate(*b, dx * exchange, dz * exchange);
			}
		}
	}

	private static void accelerate(ref Mob m, float dx, float dz) {
		if (m.onRail) {
			m.speed += dx * m.forwardX + dz * m.forwardZ;
			m.knockX = m.forwardX * m.speed;
			m.knockZ = m.forwardZ * m.speed;
		} else {
			m.knockX += dx;
			m.knockZ += dz;
		}
	}

	// somebody at (x, y, z) hit one: it is pushed away and flees. The caller removes it when it was killed
	HitResult hit(uint id, float x, float y, float z, float damage) {
		Mob* m = find(id);
		if (m is null || m.kind == EntityKind.item) return HitResult.missed;
		float dx = m.x - x, dz = m.z - z;
		float distance = sqrtf(dx * dx + dz * dz);
		if (distance > 9 || m.safeTimer > 0) return HitResult.missed;
		if (m.kind == EntityKind.minecart) return HitResult.killed;
		if (distance < 0.1f) distance = 0.1f;
		m.safeTimer = 0.3f;
		m.health -= damage;
		m.knockX = dx / distance * 9;
		m.knockZ = dz / distance * 9;
		m.velocityY = 6;
		m.panic = 4;
		m.walking = true;
		m.timer = 4;
		m.targetYaw = atan2f(-dx, -dz);
		return m.health <= 0 ? HitResult.killed : HitResult.hurt;
	}

	// a bullet hit one, dx, dz: its direction. Things are not hurt by them. The caller removes it when it was killed
	HitResult shoot(uint id, float dx, float dz, float damage) {
		Mob* m = find(id);
		if (m is null || !isCreature(m.kind) || m.health <= 0) return HitResult.missed;
		m.health -= damage;
		m.knockX += dx * damage * 0.4f;
		m.knockZ += dz * damage * 0.4f;
		m.panic = 4;
		m.walking = true;
		m.timer = 4;
		m.targetYaw = atan2f(-dx, -dz);
		return m.health <= 0 ? HitResult.killed : HitResult.hurt;
	}

	// an explosion throws them away and hurts them
	void knock(float x, float y, float z) {
		foreach (ref m; mobs[0 .. count]) {
			float dx = m.x - x, dy = m.y + 0.9f - y, dz = m.z - z;
			float distance = sqrtf(dx * dx + dy * dy + dz * dz);
			if (distance >= 8) continue;
			float strength = (1 - distance / 8) * 18 / (distance > 0.5f ? distance : 0.5f);
			if (m.kind == EntityKind.minecart) {
				accelerate(m, dx * strength * 0.5f, dz * strength * 0.5f);
				continue;
			}
			m.knockX += dx * strength;
			m.knockZ += dz * strength;
			m.velocityY += (dy + 1) * strength * 0.5f;
			if (m.velocityY > 14) m.velocityY = 14;
			if (isCreature(m.kind)) m.health -= (1 - distance / 8) * 22;
		}
	}

	// can it walk in this direction without falling deep or into water
	private bool safe(ref World world, ref const Mob m, float yaw) {
		int x = cast(int) floorf(m.x - sinf(yaw) * 0.8f), z = cast(int) floorf(m.z - cosf(yaw) * 0.8f);
		int y = cast(int) floorf(m.y + 0.1f);
		if (world.find(floorDiv(x, chunkSize), floorDiv(z, chunkSize)) is null) return false;
		foreach (down; 0 .. 4) {
			ubyte b = world.getBlock(x, y - down, z);
			if (b == Block.water) return false;
			if (isSolid(b)) return true;
		}
		return false;
	}

	// walking around without a goal: walk for a while, stand and look around, walk somewhere else
	private void wander(ref World world, ref Mob m, float dt) {
		m.timer -= dt;
		if (m.timer <= 0) {
			m.walking = !m.walking || chance() < 0.3f;
			m.timer = m.walking ? 2 + chance() * 6 : 1 + chance() * 3;
			m.targetYaw = m.yaw + (chance() - 0.5f) * (m.walking ? 4.0f : 2.0f);
		}
		if (m.walking && m.onGround && !safe(world, m, m.targetYaw)) {
			m.targetYaw += 1.6f + chance() * 3;
		}
		// turn towards the target, the shorter way
		float turn = m.targetYaw - m.yaw;
		turn = atan2f(sinf(turn), cosf(turn));
		float most = 4 * dt;
		if (turn > most) turn = most;
		if (turn < -most) turn = -most;
		m.yaw += turn;
	}

	private void move(ref World world, ref Mob m, float dt) {
		// nothing happens where the world is not loaded
		if (world.find(floorDiv(cast(int) floorf(m.x), chunkSize), floorDiv(cast(int) floorf(m.z), chunkSize)) is null) return;
		const EntityType* type = &entityTypes[m.kind];
		float oldX = m.x, oldY = m.y, oldZ = m.z, oldYaw = m.yaw;
		wander(world, m, dt);
		// somebody built where it stands
		if (playerCollides(world, m.x, m.y, m.z, type.radius, type.height)) {
			m.y += 0.25f;
			m.velocityY = 0;
			m.changed = true;
			return;
		}
		float dx = m.knockX * dt, dz = m.knockZ * dt;
		float fade = 1 - 5 * dt;
		m.knockX *= fade;
		m.knockZ *= fade;
		bool forward = m.walking && safe(world, m, m.yaw);
		float speed = type.speed * (m.panic > 0 ? 2.5f : 1);
		if (m.panic > 0) m.panic -= dt;
		if (forward) {
			dx -= sinf(m.yaw) * speed * dt;
			dz -= cosf(m.yaw) * speed * dt;
		}
		int cx = cast(int) floorf(m.x), cz = cast(int) floorf(m.z);
		bool swimming = world.getBlock(cx, cast(int) floorf(m.y + 0.6f), cz) == Block.water;
		m.velocityY -= gravity * dt;
		if (swimming) m.velocityY = 1.5f; // floats up
		if (m.velocityY < -30) m.velocityY = -30;
		if (m.kind == EntityKind.chicken && m.velocityY < -3) m.velocityY = -3; // flaps its wings
		// a step in the way: jump onto it
		if (forward && m.onGround && playerCollides(world, m.x + dx * 3, m.y + 0.05f, m.z + dz * 3, type.radius, type.height)) {
			if (!playerCollides(world, m.x + dx * 3, m.y + 1.1f, m.z + dz * 3, type.radius, type.height)) {
				m.velocityY = jumpSpeed;
			} else {
				m.targetYaw = m.yaw + 1.6f + chance() * 3; // a wall
			}
		}
		float dy = m.velocityY * dt;
		bool ground;
		moveWithCollision(world, m.x, m.y, m.z, dx, dy, dz, ground, type.radius, type.height);
		m.onGround = ground;
		if (ground) {
			// stand exactly on the block
			float floor = floorf(m.y);
			if (!playerCollides(world, m.x, floor, m.z, type.radius, type.height)) m.y = floor;
			m.velocityY = 0;
		} else if (dy > 0 && playerCollides(world, m.x, m.y + dy, m.z, type.radius, type.height)) {
			m.velocityY = 0;
		}
		if (m.x != oldX || m.y != oldY || m.z != oldZ || m.yaw != oldYaw) m.changed = true;
	}
}
