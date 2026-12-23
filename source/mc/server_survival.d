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
		dropItem(server, dropOf(block, server.random()), x + 0.5f, y + 0.3f, z + 0.5f);
		return;
	}
}

void hurt(ref Server server, ServerClient* c, float amount, Cause cause) {
	if (c.survivor.damage(amount, true)) die(server, c, cause);
}

void die(ref Server server, ServerClient* c, Cause cause) {
	server.announce(c.name[], causeTexts[cause]);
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
		return item != 0 && item == s.held() && !isSolid(old);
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
	if (canHarvest(old, s.held())) dropItem(server, dropOf(old, server.random()), x + 0.5f, y + 0.3f, z + 0.5f);
	if (breakTime(old, 0) > 0) s.inventory.wearOut(s.selected);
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
			ubyte slot = r.u8();
			if (r.ok && slot < hotbarSlots) {
				s.selected = slot;
				s.breaking = false;
			}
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
			if (!r.ok || !s.plays() || slot >= inventorySlots || s.inventory.slots[slot].item == 0) return true;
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
			return true;
		}
		case MsgType.respawn: {
			if (!s.dead) return true;
			s.revive();
			float x, y, z;
			server.spawnPoint(x, y, z);
			server.teleport(c, x, y, z);
			return true;
		}
		default: return false;
	}
}

private void hitEntity(ref Server server, ServerClient* c, uint id) {
	Mob* m = server.entities.find(id);
	if (m is null || distanceTo(c, m.x, m.y + 0.5f, m.z) > 8) return;
	Mob before = *m;
	bool survival = c.survivor.mode == GameMode.survival;
	HitResult result = server.entities.hit(id, c.x, c.y, c.z, survival ? damageOf(c.survivor.held()) : 5);
	if (result == HitResult.missed) return;
	if (survival && before.kind != EntityKind.minecart && c.survivor.inventory.wearOut(c.survivor.selected)) c.survivor.inventoryChanged = true;
	if (result == HitResult.hurt) {
		server.broadcast(MsgType.entityHurt, (ref Writer w) { w.u32(id); });
		return;
	}
	if (before.rider != 0) {
		foreach (o; server.clients) {
			if (o !is null && o.joined && o.id == before.rider) leaveCart(server, o, true);
		}
	}
	EntityEvents events;
	server.entities.remove(id, before.kind == EntityKind.minecart ? RemoveReason.collected : RemoveReason.died, events.removed);
	server.tellRemoved(events.removed);
	if (!survival) return;
	uint random = server.random();
	Stack loot;
	switch (before.kind) {
		case EntityKind.minecart: loot = Stack(Item.minecart, 1); break;
		case EntityKind.sheep, EntityKind.pig: loot = Stack(Item.rawMeat, cast(ubyte) (1 + random % 2)); break;
		case EntityKind.chicken: loot = Stack(Item.rawMeat, 1); break;
		case EntityKind.zombie:
			if (random % 5 == 0) loot = Stack(Item.ironIngot, 1);
			break;
		default: break;
	}
	dropItem(server, loot, before.x, before.y + 0.4f, before.z);
}

private void useItem(ref Server server, ServerClient* c, ubyte item, int x, int y, int z) {
	Survivor* s = &c.survivor;
	bool survival = s.mode == GameMode.survival;
	if (item == Item.minecart) {
		if (distanceTo(c, x + 0.5f, y + 0.5f, z + 0.5f) > 8 || server.entities.spawnCart(server.world, x, y, z) is null) return;
		if (survival) s.inventory.take(s.selected, 1);
		s.inventoryChanged = true;
	} else if (survival && foodValue(item) > 0 && s.food <= maxFood - 1) {
		s.food = s.food + foodValue(item) > maxFood ? maxFood : s.food + foodValue(item);
		s.inventory.take(s.selected, 1);
		s.inventoryChanged = true;
		s.statsChanged = true;
	}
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
