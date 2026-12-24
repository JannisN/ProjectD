module mc.server_survival;

// The survival mode and the minecarts on the server: messages about items, breaking blocks, damage and death,
// dropped items, riding. The rules are in survival.d and items.d.

import functions;
import utils;
import mc.world;
import mc.items;
import mc.entity;
import mc.entities;
import mc.models : hasCollision;
import mc.protocol;
import mc.survival;
import mc.server;
import mc.server_commands : reply;
import mc.guns;
import mc.vmath;
import mc.growth : grow;
import mc.redstone : Change;
import core.stdc.math : floorf, sqrtf, sinf, cosf;

void sendMode(ServerClient* c) {
	ubyte mode = c.survivor.mode;
	c.connection.send(MsgType.gameMode, (ref Writer w) { w.u8(mode); });
}

void setMode(ref Server server, ServerClient* c, GameMode mode) {
	c.survivor.mode = mode;
	c.survivor.revive();
	c.survivor.inventoryChanged = true;
	sendMode(c);
}

// tells the client what changed
void sendState(ServerClient* c) {
	Survivor* s = &c.survivor;
	if (s.mode != GameMode.survival) return;
	if (s.statsChanged) {
		s.statsChanged = false;
		c.connection.send(MsgType.health, (ref Writer w) {
			w.u8(cast(ubyte) Survivor.shown(s.health));
			w.u8(cast(ubyte) Survivor.shown(s.food < 0 ? 0 : s.food));
			w.u8(cast(ubyte) Survivor.shown(s.air));
		});
	}
	if (s.inventoryChanged) {
		s.inventoryChanged = false;
		c.connection.send(MsgType.inventory, (ref Writer w) {
			foreach (ref slot; s.inventory.slots) {
				w.u8(slot.item);
				w.u8(slot.count);
				w.u8(slot.wear);
			}
		});
	}
}

// something falls to the ground, the clients hear of it with the next step of the entities
void dropItem(ref Server server, Stack s, float x, float y, float z) {
	server.entities.spawnItem(s, x, y, z);
}

// what a block leaves behind that broke without a player, only when somebody can use it
void dropBlock(ref Server server, ubyte block, int x, int y, int z) {
	foreach (c; server.clients) {
		if (c is null || !c.joined || !c.survivor.plays()) continue;
		dropContents(server, block, x, y, z);
		return;
	}
}

private void dropContents(ref Server server, ubyte block, int x, int y, int z) {
	foreach (i; 0 .. dropsOf(block, server.random())) dropItem(server, dropOf(block, server.random()), x + 0.5f, y + 0.3f, z + 0.5f);
}

// a player opens the treasure chest at (x, y, z): it is gone, what was in it lies there
void openTreasure(ref Server server, ServerClient* c, int x, int y, int z) {
	if (!c.survivor.plays()) return;
	server.changeBlock(x, y, z, Block.air);
	dropContents(server, Block.treasureChest, x, y, z);
}

void hurt(ref Server server, ServerClient* c, float amount, Cause cause) {
	if (c.survivor.damage(amount, true)) die(server, c, cause);
}

// by a monster, an arrow or an explosion: armor helps
void hit(ref Server server, ServerClient* c, float amount, Cause cause, const(char)[] by = null) {
	if (c.survivor.hit(amount)) die(server, c, cause, by);
}

// by: who did it
void die(ref Server server, ServerClient* c, Cause cause, const(char)[] by = null) {
	server.announce(c.name[], causeTexts[cause], by);
	leaveCart(server, c, false);
	foreach (ref slot; c.survivor.inventory.slots) {
		if (slot.item != 0) dropItem(server, slot, c.x, c.y + 0.8f, c.z);
		slot = Stack();
	}
	c.survivor.inventoryChanged = true;
	c.survivor.statsChanged = true;
}

// ---- once per step of the entities ----

void updateSurvival(ref Server server, float dt) {
	foreach (c; server.clients) {
		if (c is null || !c.joined) continue;
		Cause cause;
		if (c.survivor.update(server.world, c.x, c.y, c.z, dt, cause)) die(server, c, cause);
		if (c.survivor.plays()) collect(server, c);
		finishReload(server, c);
		sendState(c);
	}
}

// picks up what lies close
private void collect(ref Server server, ServerClient* c) {
	EntityEvents events;
	for (size_t i = 0; i < server.entities.count;) {
		Mob* m = &server.entities.mobs[i];
		i++;
		if (m.kind != EntityKind.item || m.age < 0.8f) continue;
		float dx = m.x - c.x, dy = m.y - c.y, dz = m.z - c.z;
		if (dx * dx + dz * dz > 1.5f * 1.5f || dy < -1.2f || dy > 2) continue;
		Stack s = Stack(cast(ubyte) m.look, cast(ubyte) (m.look >> 8), m.wear);
		int left = c.survivor.inventory.add(s);
		if (left == s.count) continue;
		c.survivor.inventoryChanged = true;
		m.look = s.item | (left << 8);
		if (left > 0) continue;
		server.entities.remove(m.id, RemoveReason.collected, events.removed);
		i--; // another one took its place
	}
	server.tellRemoved(events.removed);
}

// ---- messages ----

private float distanceTo(ServerClient* c, float x, float y, float z) {
	float dx = x - c.x, dy = y - (c.y + playerEye), dz = z - c.z;
	return sqrtf(dx * dx + dy * dy + dz * dz);
}

// may the player change the block at (x, y, z) to block
bool mayEdit(ref Server server, ServerClient* c, int x, int y, int z, ubyte block) {
	Survivor* s = &c.survivor;
	if (s.mode == GameMode.creative) return true;
	if (s.dead) return false;
	ubyte old = server.world.getBlock(x, y, z);
	if (block != Block.air) {
		// only what is in the hand, and not into another block
		ubyte item = itemOfBlock(block);
		return item != 0 && item == s.held() && isReplaceable(old);
	}
	if (!isSolid(old)) return false;
	float needed = breakTime(old, s.held());
	if (needed <= 0) return true;
	if (!s.breaking || s.breakX != x || s.breakY != y || s.breakZ != z) return false;
	// a bit less because the messages do not arrive evenly
	return server.uptime - s.breakStart >= needed * 0.8 - 0.1;
}

// after the change: takes the block from the hand, or drops the old one
void edited(ref Server server, ServerClient* c, int x, int y, int z, ubyte old, ubyte block) {
	Survivor* s = &c.survivor;
	if (s.mode != GameMode.survival) return;
	s.inventoryChanged = true;
	if (block != Block.air) {
		s.inventory.take(s.selected, 1);
		return;
	}
	s.breaking = false;
	s.food -= 0.01f;
	if (canHarvest(old, s.held())) dropContents(server, old, x, y, z);
	if (breakTime(old, 0) > 0) s.inventory.wearOut(s.selected, server.random());
}

// false: the message is not one of these
bool handleSurvival(ref Server server, ServerClient* c, MsgType type, ref Reader r) {
	Survivor* s = &c.survivor;
	switch (type) {
		case MsgType.hitEntity: {
			uint id = r.u32();
			if (r.ok && !s.dead) hitEntity(server, c, id);
			return true;
		}
		case MsgType.interactEntity: {
			uint id = r.u32();
			if (!r.ok || s.dead) return true;
			if (id == 0) leaveCart(server, c, true);
			else enterCart(server, c, id);
			return true;
		}
		case MsgType.steer: {
			float forward = r.f32();
			if (!r.ok || !(forward >= -1 && forward <= 1)) return true;
			Mob* cart = c.riding == 0 ? null : server.entities.find(c.riding);
			if (cart !is null) cart.steer = forward;
			return true;
		}
		case MsgType.selectSlot: {
			ubyte slot = r.u8(), item = r.u8();
			if (r.ok && slot < hotbarSlots) {
				s.selected = slot;
				s.creativeItem = isItem(item) ? item : 0;
				s.breaking = false;
				s.loadedAt = 0;
			}
			return true;
		}
		case MsgType.shoot: {
			ubyte item = r.u8(), aimed = r.u8();
			Vec3 direction = Vec3(r.f32(), r.f32(), r.f32());
			float length = sqrtf(dot(direction, direction));
			if (r.ok && isGun(item) && length > 0.9f && length < 1.1f) shoot(server, c, item, aimed != 0, normalize(direction));
			return true;
		}
		case MsgType.reload: {
			if (!s.plays() || s.loadedAt > 0) return true;
			Stack gun = s.inventory.slots[s.selected];
			if (isGun(gun.item) && gun.wear > 0 && s.inventory.countOf(Item.bullets) > 0) s.loadedAt = server.uptime + gunType(gun.item).reload;
			return true;
		}
		case MsgType.startBreak: {
			int x = r.i32(), y = r.i32(), z = r.i32();
			if (!r.ok) return true;
			s.breaking = true;
			s.breakX = x;
			s.breakY = y;
			s.breakZ = z;
			s.breakStart = server.uptime;
			return true;
		}
		case MsgType.useItem: {
			ubyte item = r.u8();
			int x = r.i32(), y = r.i32(), z = r.i32();
			if (r.ok && !s.dead && (s.mode == GameMode.creative || s.held() == item)) useItem(server, c, item, x, y, z);
			return true;
		}
		case MsgType.moveSlot: {
			ubyte from = r.u8(), to = r.u8(), one = r.u8();
			if (!r.ok || !s.plays()) return true;
			s.inventory.move(from, to, one != 0);
			s.loadedAt = 0;
			s.breaking = false;
			s.inventoryChanged = true; // also when it failed, to correct the client
			return true;
		}
		case MsgType.craft: {
			ubyte which = r.u8();
			if (!r.ok || !s.plays() || which >= recipes.length) return true;
			if (!stationNear(server.world, recipes[which].station, c.x, c.y, c.z)) return true;
			s.inventory.craft(recipes[which]);
			s.breaking = false;
			s.inventoryChanged = true;
			return true;
		}
		case MsgType.dropItem: {
			ubyte slot = r.u8(), all = r.u8();
			if (!r.ok || !s.plays() || slot > armorSlot || s.inventory.slots[slot].item == 0) return true;
			Stack stack = s.inventory.slots[slot];
			if (!all) stack.count = 1;
			Mob* m = server.entities.spawnItem(stack, c.x, c.y + 1.3f, c.z);
			if (m is null) return true; // too many items lie around
			// in the direction in which the player looks, not picked up again right away
			m.knockX = -sinf(c.yaw) * 6;
			m.knockZ = -cosf(c.yaw) * 6;
			m.age = -1;
			s.inventory.take(slot, stack.count);
			s.inventoryChanged = true;
			s.loadedAt = 0;
			return true;
		}
		case MsgType.respawn: {
			if (!s.dead) return true;
			s.revive();
			respawnAt(server, c);
			return true;
		}
		default: return false;
	}
}

// next to the bed if there still is one
private void respawnAt(ref Server server, ServerClient* c) {
	float x, y, z;
	if (c.hasBed) {
		server.chunkAt(floorDiv(c.bedX, chunkSize), floorDiv(c.bedZ, chunkSize));
		if (isBed(server.world.getBlock(c.bedX, c.bedY, c.bedZ))) {
			// first on the ground around it, then on top of it
			foreach (radius; 1 .. 3) {
				foreach (dz; -radius .. radius + 1) {
					foreach (dx; -radius .. radius + 1) {
						x = c.bedX + dx + 0.5f;
						y = c.bedY + 0.01f;
						z = c.bedZ + dz + 0.5f;
						if (!hasCollision(server.world.getBlock(c.bedX + dx, c.bedY - 1, c.bedZ + dz)) || playerCollides(server.world, x, y, z)) continue;
						ubyte there = server.world.getBlock(c.bedX + dx, c.bedY, c.bedZ + dz);
						if (isFluid(there) || there == Block.campfire) continue;
						server.teleport(c, x, y, z);
						return;
					}
				}
			}
			server.teleport(c, c.bedX + 0.5f, c.bedY + 0.51f, c.bedZ + 0.5f);
			return;
		}
		c.hasBed = false;
		reply(c, "your bed is gone");
	}
	server.spawnPoint(x, y, z);
	server.teleport(c, x, y, z);
}

// the bed at (x, y, z) becomes the place to start again. At night the player sleeps: when at least half of all
// players do, it is morning
void useBed(ref Server server, ServerClient* c, int x, int y, int z) {
	if (c.survivor.dead) return;
	if (!c.hasBed || c.bedX != x || c.bedY != y || c.bedZ != z) {
		c.hasBed = true;
		c.bedX = x;
		c.bedY = y;
		c.bedZ = z;
		reply(c, "you start here again from now on");
	}
	if (!server.isNight()) {
		reply(c, "you can only sleep at night");
		return;
	}
	if (c.survivor.plays()) {
		foreach (ref m; server.entities.mobs[0 .. server.entities.count]) {
			float dx = m.x - c.x, dy = m.y - c.y, dz = m.z - c.z;
			if (!isMonster(m.kind) || dx * dx + dz * dz > 8 * 8 || dy > 5 || dy < -5) continue;
			reply(c, "you cannot sleep, there are monsters nearby");
			return;
		}
	}
	c.sleptAt = server.uptime;
	int all, asleep;
	foreach (o; server.clients) {
		if (o is null || !o.joined) continue;
		all++;
		if (server.uptime - o.sleptAt < 15) asleep++;
	}
	if (asleep * 2 < all) {
		server.announce(c.name[], " wants to sleep");
		return;
	}
	server.announce("good morning");
	float day = floorf(server.time / dayLength) + 1.02f;
	server.setTime(day * dayLength);
	foreach (o; server.clients) {
		if (o !is null) o.sleptAt = -1000;
	}
}

private void hitEntity(ref Server server, ServerClient* c, uint id) {
	Mob* m = server.entities.find(id);
	if (m is null || distanceTo(c, m.x, m.y + 0.5f, m.z) > 8) return;
	Mob before = *m;
	bool survival = c.survivor.mode == GameMode.survival;
	HitResult result = server.entities.hit(id, c.x, c.y, c.z, survival ? damageOf(c.survivor.held()) : 5);
	if (result == HitResult.missed) return;
	if (survival && before.kind != EntityKind.minecart && c.survivor.inventory.wearOut(c.survivor.selected, server.random())) c.survivor.inventoryChanged = true;
	if (result == HitResult.hurt) {
		server.broadcast(MsgType.entityHurt, (ref Writer w) { w.u32(id); });
		return;
	}
	removeKilled(server, before, survival);
}

// survival: leaves something behind
private void removeKilled(ref Server server, ref const Mob before, bool survival) {
	if (before.rider != 0) {
		foreach (o; server.clients) {
			if (o !is null && o.joined && o.id == before.rider) leaveCart(server, o, true);
		}
	}
	EntityEvents events;
	server.entities.remove(before.id, before.kind == EntityKind.minecart ? RemoveReason.collected : RemoveReason.died, events.removed);
	server.tellRemoved(events.removed);
	if (!survival) return;
	uint random = server.random();
	Stack loot, more;
	switch (before.kind) {
		case EntityKind.minecart: loot = Stack(Item.minecart, 1); break;
		case EntityKind.sheep:
			more = Stack(Block.woolWhite, cast(ubyte) (1 + (random >> 8) % 2));
			goto case EntityKind.pig;
		case EntityKind.pig: loot = Stack(Item.rawMeat, cast(ubyte) (1 + random % 2)); break;
		case EntityKind.cow:
			loot = Stack(Item.rawMeat, cast(ubyte) (1 + random % 3));
			more = Stack(Item.leather, cast(ubyte) (1 + (random >> 8) % 2));
			break;
		case EntityKind.chicken:
			loot = Stack(Item.rawMeat, 1);
			more = Stack(Item.feather, cast(ubyte) (1 + (random >> 8) % 2));
			break;
		case EntityKind.skeleton:
			loot = Stack(Item.bone, cast(ubyte) (random % 3));
			more = (random >> 8) % 12 == 0 ? Stack(Item.bow, 1, cast(ubyte) (100 + (random >> 12) % 80)) : Stack(Item.arrow, cast(ubyte) ((random >> 8) % 4));
			break;
		case EntityKind.spider: loot = Stack(Item.string_, cast(ubyte) (random % 3)); break;
		case EntityKind.creeper: loot = Stack(Item.gunpowder, cast(ubyte) (random % 3)); break;
		case EntityKind.zombie:
			if (random % 5 == 0) loot = Stack(random % 20 == 0 ? Item.goldIngot : Item.ironIngot, 1);
			break;
		default: break;
	}
	dropItem(server, loot, before.x, before.y + 0.4f, before.z);
	dropItem(server, more, before.x, before.y + 0.4f, before.z);
}

// ---- what the entities did ----

void monstersActed(ref Server server, ref EntityEvents events) {
	foreach (attack; events.attacks) {
		foreach (c; server.clients) {
			if (c is null || !c.joined || c.id != attack.player) continue;
			ServerClient* shooter = attack.shooter == 0 ? null : clientById(server, attack.shooter);
			Cause cause = attack.kind == EntityKind.spider ? Cause.spider : attack.kind != EntityKind.arrow ? Cause.zombie : shooter !is null ? Cause.shot : Cause.skeleton;
			hit(server, c, attack.damage, cause, shooter is null ? null : shooter.name[]);
			float k = attack.kind == EntityKind.arrow ? 3 : 6;
			float dx = attack.dx * k, dz = attack.dz * k;
			if (c.riding == 0) c.connection.send(MsgType.knock, (ref Writer w) { w.f32(dx); w.f32(k * 0.5f); w.f32(dz); });
		}
	}
	foreach (a; events.arrowHits) {
		Mob* m = server.entities.find(a.mob);
		if (m is null) continue;
		Mob before = *m;
		uint id = m.id;
		ServerClient* shooter = a.shooter == 0 ? null : clientById(server, a.shooter);
		HitResult result = server.entities.shoot(id, a.dx, a.dz, a.damage);
		if (result == HitResult.killed) removeKilled(server, before, shooter !is null && shooter.survivor.mode == GameMode.survival);
		else if (result == HitResult.hurt) server.broadcast(MsgType.entityHurt, (ref Writer w) { w.u32(id); });
	}
	foreach (id; events.hisses) {
		uint which = id;
		server.broadcast(MsgType.entityHurt, (ref Writer w) { w.u32(which); });
	}
	foreach (p; events.lost) server.entities.spawnItem(Stack(Item.arrow, 1), p.x, p.y, p.z);
	foreach (p; events.explosions) server.blowUp(cast(int) floorf(p.x), cast(int) floorf(p.y), cast(int) floorf(p.z), Cause.creeper);
}

private ServerClient* clientById(ref Server server, uint id) {
	foreach (c; server.clients) {
		if (c !is null && c.joined && c.id == id) return c;
	}
	return null;
}


// ---- guns ----

private void finishReload(ref Server server, ServerClient* c) {
	Survivor* s = &c.survivor;
	if (s.loadedAt == 0) return;
	if (!s.plays()) s.loadedAt = 0;
	else if (server.uptime >= s.loadedAt) {
		s.loadedAt = 0;
		loadGun(s.inventory, s.selected);
		s.inventoryChanged = true;
	}
}

private void shoot(ref Server server, ServerClient* c, ubyte item, bool aimed, Vec3 direction) {
	Survivor* s = &c.survivor;
	if (s.dead) return;
	bool survival = s.mode == GameMode.survival;
	immutable GunType* gun = &gunType(item);
	// the messages do not arrive evenly, but on average nobody shoots faster than the gun can
	enum double tolerance = 0.15;
	bool ready = server.uptime + tolerance >= s.nextShot;
	if (survival && (s.held() != item || loaded(s.inventory.slots[s.selected]) == 0 || s.loadedAt > 0)) ready = false;
	if (!ready) {
		s.inventoryChanged = true; // the client has counted it already
		return;
	}
	s.nextShot = (s.nextShot > server.uptime ? s.nextShot : server.uptime) + gun.interval;
	if (survival) {
		s.inventory.slots[s.selected].wear++;
		s.inventoryChanged = true;
	}
	Vec3 eye = Vec3(c.x, c.y + playerEye, c.z);
	Vec3[8] ends;
	ShotHit[8] hits;
	foreach (i; 0 .. gun.bullets) {
		float a = (server.random() & 0xffff) / 65536.0f, b = (server.random() & 0xffff) / 65536.0f;
		Vec3 d = scatter(direction, gun.spread * (aimed ? 0.33f : 1), a, b);
		hits[i] = bullet(server, c, *gun, eye, d, ends[i]);
	}
	uint id = c.id;
	server.broadcast(MsgType.shot, (ref Writer w) {
		w.u32(id);
		w.u8(item);
		w.u8(cast(ubyte) gun.bullets);
		foreach (i; 0 .. gun.bullets) {
			w.f32(ends[i].x);
			w.f32(ends[i].y);
			w.f32(ends[i].z);
			w.u8(hits[i]);
		}
	});
}

// where the ray enters the box of somebody who stands at (x, y, z), if that is closer than best
private bool meets(Vec3 o, Vec3 d, float x, float y, float z, float radius, float height, ref float best) {
	enum float extra = 0.08f; // the clients see everybody a moment later
	float[3] origin = [o.x, o.y, o.z], direction = [d.x, d.y, d.z];
	float[3] lo = [x - radius - extra, y, z - radius - extra], hi = [x + radius + extra, y + height + extra, z + radius + extra];
	float t;
	int axis;
	if (!rayBox(origin, direction, lo, hi, t, axis) || t >= best) return false;
	best = t;
	return true;
}

// follows one bullet, end: where it stops
private ShotHit bullet(ref Server server, ServerClient* c, ref immutable GunType gun, Vec3 eye, Vec3 d, ref Vec3 end) {
	enum float headHeight = 1.42f; // of players, humans and zombies
	RayHit wall = raycast(server.world, eye.x, eye.y, eye.z, d.x, d.y, d.z, gunRange);
	float best = wall.hit ? wall.distance : gunRange;
	Mob* mob;
	foreach (ref m; server.entities.mobs[0 .. server.entities.count]) {
		if (m.kind == EntityKind.item || m.kind == EntityKind.arrow || m.id == c.riding) continue;
		const EntityType* type = &entityTypes[m.kind];
		if (meets(eye, d, m.x, m.y, m.z, type.radius, type.height, best)) mob = &m;
	}
	ServerClient* player;
	foreach (o; server.clients) {
		if (o is null || o is c || !o.joined || o.survivor.dead) continue;
		if (meets(eye, d, o.x, o.y, o.z, playerRadius, playerHeight, best)) player = o;
	}
	end = add(eye, mul(d, best));
	float damage = bulletDamage(gun, best);
	float flat = sqrtf(d.x * d.x + d.z * d.z) + 0.001f;
	if (player !is null) {
		bool head = end.y > player.y + headHeight;
		if (player.survivor.mode == GameMode.creative) return ShotHit.block; // cannot be hurt
		if (player.survivor.shoot(head ? damage * headFactor : damage)) die(server, player, Cause.shot, c.name[]);
		else if (player.riding == 0) player.connection.send(MsgType.knock, (ref Writer w) { w.f32(d.x / flat * 1.5f); w.f32(0); w.f32(d.z / flat * 1.5f); });
		return head ? ShotHit.head : ShotHit.body_;
	}
	if (mob !is null) {
		if (!isCreature(mob.kind)) return ShotHit.block; // minecarts are bullet proof
		Mob before = *mob;
		bool head = (mob.kind == EntityKind.human || mob.kind == EntityKind.zombie || mob.kind == EntityKind.skeleton) && end.y > mob.y + headHeight;
		HitResult result = server.entities.shoot(mob.id, d.x / flat, d.z / flat, head ? damage * headFactor : damage);
		if (result == HitResult.killed) removeKilled(server, before, c.survivor.mode == GameMode.survival);
		else server.broadcast(MsgType.entityHurt, (ref Writer w) { w.u32(before.id); });
		return head ? ShotHit.head : ShotHit.body_;
	}
	if (!wall.hit) return ShotHit.nothing;
	if (server.world.getBlock(wall.x, wall.y, wall.z) == Block.tnt) server.light(wall.x, wall.y, wall.z, 0.6f);
	return ShotHit.block;
}

private void useItem(ref Server server, ServerClient* c, ubyte item, int x, int y, int z) {
	Survivor* s = &c.survivor;
	bool survival = s.mode == GameMode.survival;
	if (item == Item.minecart) {
		if (distanceTo(c, x + 0.5f, y + 0.5f, z + 0.5f) > 8 || server.entities.spawnCart(server.world, x, y, z) is null) return;
		if (survival) s.inventory.take(s.selected, 1);
		s.inventoryChanged = true;
	} else if (item == Item.bucket || item == Item.waterBucket || item == Item.lavaBucket) {
		useBucket(server, c, item, x, y, z);
	} else if (item == Item.bow) {
		shootArrow(server, c);
	} else if (isArmor(item)) {
		// what was worn before goes into the hand
		if (survival) s.inventory.move(s.selected, armorSlot, false);
		s.inventoryChanged = true;
	} else if (item == Item.hoe || item == Item.seeds || item == Item.bone) {
		farm(server, c, item, x, y, z);
	} else if (survival && foodValue(item) > 0 && (s.food <= maxFood - 1 || (healingOf(item) > 0 && s.health < maxHealth))) {
		s.health = s.health + healingOf(item) > maxHealth ? maxHealth : s.health + healingOf(item);
		s.food = s.food + foodValue(item) > maxFood ? maxFood : s.food + foodValue(item);
		s.inventory.take(s.selected, 1);
		s.inventoryChanged = true;
		s.statsChanged = true;
	}
}

private void shootArrow(ref Server server, ServerClient* c) {
	Survivor* s = &c.survivor;
	bool survival = s.mode == GameMode.survival;
	s.inventoryChanged = true;
	if (server.uptime + 0.15 < s.nextShot || (survival && s.inventory.countOf(Item.arrow) == 0)) return;
	if (!(c.pitch >= -1.6f && c.pitch <= 1.6f)) return;
	float forward = 0.4f * cosf(c.pitch);
	if (server.entities.spawnArrow(c.x - sinf(c.yaw) * forward, c.y + playerEye - 0.1f, c.z - cosf(c.yaw) * forward, c.yaw, c.pitch, 28, c.id) is null) return;
	s.nextShot = (s.nextShot > server.uptime ? s.nextShot : server.uptime) + bowInterval;
	if (!survival) return;
	s.inventory.remove(Item.arrow, 1);
	s.inventory.useUp(s.selected);
}

// a hoe makes farmland, seeds go onto it, bones make plants grow
private void farm(ref Server server, ServerClient* c, ubyte item, int x, int y, int z) {
	Survivor* s = &c.survivor;
	s.inventoryChanged = true;
	if (y < 1 || y + 1 >= chunkHeight || distanceTo(c, x + 0.5f, y + 0.5f, z + 0.5f) > 8) return;
	server.chunkAt(floorDiv(x, chunkSize), floorDiv(z, chunkSize));
	ubyte old = server.world.getBlock(x, y, z), above = server.world.getBlock(x, y + 1, z);
	bool survival = s.mode == GameMode.survival;
	if (item == Item.hoe) {
		if ((old != Block.grass && old != Block.dirt) || !isReplaceable(above) || isFluid(above)) return;
		if (above != Block.air) server.changeBlock(x, y + 1, z, Block.air);
		server.changeBlock(x, y, z, Block.farmland);
		if (survival) s.inventory.useUp(s.selected);
	} else if (item == Item.seeds) {
		if (old != Block.farmland || above != Block.air) return;
		server.changeBlock(x, y + 1, z, Block.wheatSown);
		if (survival) s.inventory.take(s.selected, 1);
	} else {
		Vector!Change changes;
		if (!grow(server.world, x, y, z, server.seed, server.random(), changes)) return;
		server.apply(changes);
		if (survival) s.inventory.take(s.selected, 1);
	}
}

// an empty bucket takes the water or lava at (x, y, z), a full one is poured out there
private void useBucket(ref Server server, ServerClient* c, ubyte item, int x, int y, int z) {
	Survivor* s = &c.survivor;
	s.inventoryChanged = true;
	if (y < 1 || y >= chunkHeight || distanceTo(c, x + 0.5f, y + 0.5f, z + 0.5f) > 8) return;
	server.chunkAt(floorDiv(x, chunkSize), floorDiv(z, chunkSize));
	ubyte old = server.world.getBlock(x, y, z), after;
	if (item == Item.bucket) {
		if (!isFluid(old)) return;
		after = old == Block.water ? Item.waterBucket : Item.lavaBucket;
		// the sea does not get empty
		if (old == Block.lava || y > seaLevel || !server.touchesWater(x, y, z)) server.changeBlock(x, y, z, Block.air);
	} else {
		if (!isReplaceable(old)) return;
		after = Item.bucket;
		server.changeBlock(x, y, z, item == Item.waterBucket ? Block.water : Block.lava);
	}
	if (s.mode != GameMode.survival) return;
	s.inventory.take(s.selected, 1);
	int left = s.inventory.add(Stack(after, 1));
	if (left > 0) dropItem(server, Stack(after, 1), c.x, c.y + 1, c.z);
}

// ---- riding ----

private void enterCart(ref Server server, ServerClient* c, uint id) {
	Mob* m = server.entities.find(id);
	if (m is null || m.kind != EntityKind.minecart || m.rider != 0 || c.riding != 0 || distanceTo(c, m.x, m.y, m.z) > 6) return;
	m.rider = c.id;
	m.steer = 0;
	c.riding = id;
	c.connection.send(MsgType.mount, (ref Writer w) { w.u32(id); });
}

// place: look for a free place next to the cart
void leaveCart(ref Server server, ServerClient* c, bool place) {
	if (c.riding == 0) return;
	Mob* m = server.entities.find(c.riding);
	c.riding = 0;
	c.connection.send(MsgType.mount, (ref Writer w) { w.u32(0); });
	c.survivor.moved();
	if (m is null) return;
	m.rider = 0;
	m.steer = 0;
	if (!place) return;
	static immutable float[2][8] around = [[1, 0], [-1, 0], [0, 1], [0, -1], [1, 1], [-1, 1], [1, -1], [-1, -1]];
	static immutable int[3] heights = [0, 1, -1];
	foreach (dy; heights) {
		foreach (ref a; around) {
			float x = floorf(m.x) + 0.5f + a[0], z = floorf(m.z) + 0.5f + a[1], y = floorf(m.y + 0.2f) + dy;
			if (y < 1 || playerCollides(server.world, x, y + 0.01f, z)) continue;
			if (!hasCollision(server.world.getBlock(cast(int) floorf(x), cast(int) y - 1, cast(int) floorf(z)))) continue;
			server.teleport(c, x, y + 0.01f, z);
			return;
		}
	}
	server.teleport(c, m.x, m.y + 0.8f, m.z);
}

// riders are where their carts are
void carryRiders(ref Server server) {
	foreach (c; server.clients) {
		if (c is null || !c.joined || c.riding == 0) continue;
		Mob* m = server.entities.find(c.riding);
		if (m is null) {
			leaveCart(server, c, false);
			continue;
		}
		c.x = m.x;
		c.y = m.y + riderOffset;
		c.z = m.z;
		m.steerYaw = c.yaw;
	}
}
