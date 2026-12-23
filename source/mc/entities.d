module mc.entities;

// Server side of the entities: where they appear, how they move and when they disappear. Only changes the
// entities and reports what happened, the server tells the clients.

import utils;
import mc.world;
import mc.entity;
import core.stdc.math : sinf, cosf, floorf, sqrtf, atan2f;

enum float spawnMin = 12, spawnMax = 56; // distance to a player at which new ones appear
enum float despawnDistance = 110; // of the nearest player
enum int perPlayer = 8; // new ones appear until there are this many around a player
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
}

struct Position {
	float x, y, z;
}

struct Entities {
	Vector!Mob mobs; // only the first count are valid
	size_t count;
	int capacity = 48; // of all players together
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
		if (count >= capacity || kind >= EntityKind.count) return null;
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
		m.changed = true;
		mobs[count] = m;
		return &mobs[count++];
	}

	private void remove(size_t i, ref Vector!uint removed) {
		removed.resize(removed.length + 1);
		removed[removed.length - 1] = mobs[i].id;
		mobs[i] = mobs[--count];
	}

	// a random place to stand on in the loaded world, false if the chosen one is no good
	private bool findPlace(ref World world, Position near, ref Position place) {
		float angle = chance() * 6.2831853f, distance = spawnMin + chance() * (spawnMax - spawnMin);
		int x = cast(int) floorf(near.x + cosf(angle) * distance), z = cast(int) floorf(near.z + sinf(angle) * distance);
		if (world.find(floorDiv(x, chunkSize), floorDiv(z, chunkSize)) is null) return false;
		// the highest block of the column, on the surface and not on water or in a tree
		int y = chunkHeight - 3;
		while (y > 0 && world.getBlock(x, y, z) == Block.air) y--;
		ubyte ground = world.getBlock(x, y, z);
		if (y <= 0 || !isOpaqueCube(ground) || ground == Block.leaves || ground == Block.wood) return false;
		place = Position(x + 0.5f, y + 1.0f, z + 0.5f);
		return true;
	}

	// players: where the players are. Ids of entities that disappear are appended to removed
	void update(ref World world, const(Position)[] players, float dt, ref Vector!uint removed) {
		// far away from everybody
		for (size_t i = 0; i < count;) {
			bool near = false;
			foreach (p; players) {
				float dx = mobs[i].x - p.x, dz = mobs[i].z - p.z;
				if (dx * dx + dz * dz < despawnDistance * despawnDistance) near = true;
			}
			if (!near || mobs[i].y < -10) remove(i, removed);
			else i++;
		}
		spawnTimer += dt;
		if (spawnTimer >= 0.5f) {
			spawnTimer = 0;
			foreach (p; players) {
				int around = 0;
				foreach (ref m; mobs[0 .. count]) {
					float dx = m.x - p.x, dz = m.z - p.z;
					if (dx * dx + dz * dz < spawnMax * spawnMax) around++;
				}
				Position place;
				if (around < perPlayer && findPlace(world, p, place)) spawn(EntityKind.human, place.x, place.y, place.z);
			}
		}
		foreach (ref m; mobs[0 .. count]) move(world, m, dt);
	}

	// an explosion throws them away
	void knock(float x, float y, float z) {
		foreach (ref m; mobs[0 .. count]) {
			float dx = m.x - x, dy = m.y + 0.9f - y, dz = m.z - z;
			float distance = sqrtf(dx * dx + dy * dy + dz * dz);
			if (distance >= 8) continue;
			float strength = (1 - distance / 8) * 18 / (distance > 0.5f ? distance : 0.5f);
			m.knockX += dx * strength;
			m.knockZ += dz * strength;
			m.velocityY += (dy + 1) * strength * 0.5f;
			if (m.velocityY > 14) m.velocityY = 14;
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
		if (forward) {
			dx -= sinf(m.yaw) * type.speed * dt;
			dz -= cosf(m.yaw) * type.speed * dt;
		}
		int cx = cast(int) floorf(m.x), cz = cast(int) floorf(m.z);
		bool swimming = world.getBlock(cx, cast(int) floorf(m.y + 0.6f), cz) == Block.water;
		m.velocityY -= gravity * dt;
		if (swimming) m.velocityY = 1.5f; // floats up
		if (m.velocityY < -30) m.velocityY = -30;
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
