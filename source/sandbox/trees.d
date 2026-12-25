module sandbox.trees;

// Trees and bushes are structures like the ones that the player builds: a trunk of short pieces that stands in the
// ground, and balls of leaves that hang on it. So they fall when somebody digs below them, and break in explosions.
// Leaves stop bodies, but the player walks through them. Without wood they fall apart (dropLeaves).

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.structures;
import sandbox.terrain;
import sandbox.water;
import sandbox.effects;

enum float taper = 0.82f; // every piece of a trunk is that much thinner at its upper end, the next one goes on there

private int addTree(Vec3 at, scope void delegate(ref List!Part) fill) {
	int index = newBody();
	Body* b = &bodies[index];
	b.position = at;
	b.rotation = Quaternion.rotation(Vec3(0, 1, 0), random(0, 2 * pi));
	b.fixed = true;
	fill(b.parts);
	foreach (ref p; b.parts[]) p.anchored = p.material == Material.bark && stuckInGround(*b, p);
	updateMass(*b);
	b.lastPosition = b.position;
	b.lastRotation = b.rotation;
	surroundingsChanged(b.low, b.high);
	checkStructure(index);
	return index;
}

private void put(ref List!Part parts, ShapeKind shape, Material material, Vec3 center, Vec3 half) {
	Part p;
	p.shape = shape;
	p.material = material;
	p.center = center;
	p.half = half;
	parts.put(p);
}

int plantTree(Vec3 at, float size) {
	return addTree(at, (ref List!Part parts) {
		// the trunk
		float r = 0.21f * size, y = -0.6f, half = 0.62f * size;
		foreach (i; 0 .. 5) {
			put(parts, ShapeKind.cylinder, Material.bark, Vec3(0, y + half, 0), Vec3(r, half, r));
			y += 2 * half;
			r *= taper;
		}
		// the crown: one ball on the top, some around it
		put(parts, ShapeKind.ball, Material.leaves, Vec3(0, y + 0.25f * size, 0), Vec3(1, 1, 1) * (1.25f * size));
		int n = 5;
		float turn = random(0, 6);
		foreach (i; 0 .. n) {
			float a = turn + i * 2 * pi / n + random(-0.3f, 0.3f), s = random(0.95f, 1.3f) * size, out_ = random(1.05f, 1.4f) * size;
			put(parts, ShapeKind.ball, Material.leaves, Vec3(cosf(a) * out_, y - random(0.7f, 1.9f) * size, sinf(a) * out_), Vec3(s, s, s));
		}
	});
}

int plantBush(Vec3 at, float size) {
	return addTree(at, (ref List!Part parts) {
		put(parts, ShapeKind.cylinder, Material.bark, Vec3(0, 0, 0), Vec3(0.06f, 0.35f, 0.06f));
		put(parts, ShapeKind.ball, Material.leaves, Vec3(0, 0.36f * size, 0), Vec3(1, 1, 1) * (0.55f * size));
		if (size > 0.9f) put(parts, ShapeKind.ball, Material.leaves, Vec3(0.55f * size, 0.22f * size, 0.1f), Vec3(1, 1, 1) * (0.42f * size));
	});
}

// in small woods all over the island, but not where the player begins, nor in the way of the water
void plantTrees() {
	List!Vec3 taken;
	int trees = 0, bushes = 0;
	foreach (i; 0 .. 6000) {
		if (trees >= 64 && bushes >= 70) break;
		bool bush = trees >= 64 || i % 3 == 2;
		if (bush && bushes >= 70) continue;
		float x = random(4, worldX - 4), z = random(4, worldZ - 4);
		float wood = sinf(x * 0.09f + 1.3f) * cosf(z * 0.11f + 0.4f) + 0.6f * sinf(x * 0.21f - z * 0.17f);
		if (wood + random(-0.5f, 0.5f) < 0.45f) continue;
		float away(float cx, float cz) { return sqrt(square(x - cx) + square(z - cz)); }
		if (away(lakeCenter.x, lakeCenter.z) < 18 || away(spawnPlace.x, spawnPlace.z) < 9 || away(60, 82) < 9) continue;
		float y = heightAt(x, z);
		Vec3 at = Vec3(x, y, z);
		if (y < seaLevel + 2 || groundAt(at - Vec3(0, 0.2f, 0)) != Ground.grass || normalAt(at).y < 0.86f) continue;
		bool free = true;
		foreach (o; taken[]) free &= (o - at).length > (bush ? 1.8f : 3.6f);
		int cx = cast(int)(x / voxel + 0.5f), cz = cast(int)(z / voxel + 0.5f);
		foreach (dz; -5 .. 6) foreach (dx; -5 .. 6) {
			int c = clamp(cz + dz, 0, sizeZ - 1) * sizeX + clamp(cx + dx, 0, sizeX - 1);
			free &= !isWet(c);
		}
		if (!free) continue;
		if (bush) {
			plantBush(at, random(0.7f, 1.4f));
			bushes++;
		} else {
			plantTree(at, random(0.75f, 1.25f));
			trees++;
		}
		taken.put(at);
	}
	taken.free();
}

// leaves without a branch scatter
void dropLeaves() {
	foreach (int i, ref b; bodies[]) {
		if (!b.used || b.fixed || b.parts.length == 0) continue;
		bool wood = false;
		foreach (ref p; b.parts[]) wood |= p.material != Material.leaves;
		if (wood) continue;
		foreach (ref p; b.parts[]) {
			Vec3 c = b.toWorld(p.center);
			foreach (k; 0 .. cast(int)(40 * p.half.x)) burst(c + randomDirection() * (p.half.x * random(0.3f, 1)), 1, 0.8f, materials[Material.leaves].color, 0.09f, 4, 0.12f, b.velocity * 0.5f);
		}
		removeBody(i);
	}
}
