module mc.particles;

// Little cubes that fly around when a block breaks or something explodes. Only for the eye, the client
// simulates them on its own.

import mc.world;
import mc.mesh;
import mc.list;
import mc.render_thread : MovingRange, MovingKind, movingId;
import mc.vmath;
import mc.models : hasCollision;
import core.stdc.math : floorf;

enum int maxParticles = 600;

private struct Particle {
	Vec3 pos, velocity;
	float[3] color;
	float life = 0; // seconds left
	float size = 0;
	float weight = 1; // part of the gravity
	bool glows;
	Material material;
	uint number; // to find it again in the next frame
}

struct Particles {
	Particle[maxParticles] items;
	int count;
	uint state = 0x9e3779b9;
	private uint created;

	// 0 .. 1
	private float random() {
		state ^= state << 13;
		state ^= state >> 17;
		state ^= state << 5;
		return (state & 0xffffff) / cast(float) 0x1000000;
	}

	private void add(Particle p) {
		if (count == maxParticles) return;
		p.number = created++;
		items[count++] = p;
	}

	// the pieces of a block
	void burst(int x, int y, int z, ubyte block) {
		foreach (i; 0 .. 18) {
			Particle p;
			Vec3 offset = Vec3(random() - 0.5f, random() - 0.5f, random() - 0.5f);
			p.pos = Vec3(x + 0.5f + offset.x * 0.8f, y + 0.5f + offset.y * 0.8f, z + 0.5f + offset.z * 0.8f);
			p.velocity = Vec3(offset.x * 3.5f, offset.y * 2 + 2.5f * random(), offset.z * 3.5f);
			float shade = 0.8f + 0.3f * random();
			p.color = [blockColors[block][0] * shade, blockColors[block][1] * shade, blockColors[block][2] * shade];
			p.material = materialOf(block);
			if (p.material == Material.grass) p.material = Material.plain;
			p.size = 0.05f + 0.06f * random();
			p.life = 0.4f + 0.5f * random();
			add(p);
		}
	}

	// where a bullet hits a block. away: back to where it came from
	void impact(Vec3 at, Vec3 away, ubyte block) {
		if (block == Block.air || block >= Block.count) return;
		foreach (i; 0 .. 5) {
			Particle p;
			Vec3 d = Vec3(random() - 0.5f, random() - 0.5f, random() - 0.5f);
			p.pos = add3(at, mul(away, 0.05f));
			p.velocity = add3(mul(away, 1.5f + 2 * random()), Vec3(d.x * 3, d.y * 3 + 1, d.z * 3));
			float shade = 0.7f + 0.3f * random();
			p.color = [blockColors[block][0] * shade, blockColors[block][1] * shade, blockColors[block][2] * shade];
			p.material = materialOf(block);
			if (p.material == Material.grass) p.material = Material.plain;
			p.size = 0.03f + 0.04f * random();
			p.life = 0.25f + 0.35f * random();
			add(p);
		}
	}

	// where a creature died
	void puff(float x, float y, float z) {
		foreach (i; 0 .. 20) {
			Particle p;
			Vec3 d = Vec3(random() - 0.5f, random() - 0.5f, random() - 0.5f);
			p.pos = Vec3(x + d.x * 0.7f, y + d.y, z + d.z * 0.7f);
			p.velocity = Vec3(d.x * 1.5f, 0.6f + random(), d.z * 1.5f);
			float grey = 0.75f + 0.2f * random();
			p.color = [grey, grey, grey];
			p.weight = -0.03f;
			p.size = 0.08f + 0.1f * random();
			p.life = 0.4f + 0.6f * random();
			add(p);
		}
	}

	// smoke and fire
	void explosion(float x, float y, float z) {
		foreach (i; 0 .. 120) {
			Particle p;
			Vec3 d = Vec3(random() - 0.5f, random() - 0.5f, random() - 0.5f);
			p.pos = Vec3(x + d.x, y + d.y, z + d.z);
			bool fire = i % 3 == 0;
			float speed = fire ? 12.0f : 5.0f;
			p.velocity = Vec3(d.x * speed, d.y * speed + 1, d.z * speed);
			float grey = 0.25f + 0.45f * random();
			if (fire) p.color = [1.0f, 0.4f + 0.4f * random(), 0.05f];
			else p.color = [grey, grey, grey];
			p.glows = fire;
			p.weight = fire ? 0.3f : -0.08f; // smoke rises
			p.size = fire ? 0.08f + 0.1f * random() : 0.15f + 0.25f * random();
			p.life = fire ? 0.2f + 0.3f * random() : 0.6f + 1.2f * random();
			add(p);
		}
	}

	void update(ref World world, float dt) {
		for (int i = 0; i < count;) {
			Particle* p = &items[i];
			p.life -= dt;
			if (p.life <= 0) {
				*p = items[--count];
				continue;
			}
			p.velocity.y -= 16 * p.weight * dt;
			Vec3 next = add3(p.pos, mul(p.velocity, dt));
			if (hasCollision(world.getBlock(cast(int) floorf(next.x), cast(int) floorf(next.y), cast(int) floorf(next.z)))) {
				p.velocity = mul(p.velocity, 0); // lies on the ground
			} else {
				p.pos = next;
			}
			i++;
		}
	}

	// light(x, y, z, sky, glow) gives the light at a place
	void build(Light)(ref VertexBuilder out_, ref List!MovingRange ranges, scope Light light) {
		foreach (ref p; items[0 .. count]) {
			int sky, glow;
			light(p.pos.x, p.pos.y, p.pos.z, sky, glow);
			// shrinking at the end
			float s = p.size * (p.life < 0.2f ? p.life * 5 : 1) * 0.5f;
			size_t start = out_.length;
			out_.material = p.material;
			float k = p.glows ? -1.0f : 1.0f;
			pushBox(out_, Vec3(p.pos.x - s, p.pos.y - s, p.pos.z - s), Vec3(p.pos.x + s, p.pos.y + s, p.pos.z + s),
					p.color[0] * k, p.color[1] * k, p.color[2] * k);
			foreach (i; start .. out_.length) {
				out_.data[i].sky = cast(ushort) (sky * 65535 / 15);
				out_.data[i].blockLight = cast(ushort) (glow * 65535 / 15);
			}
			ranges.add(MovingRange(movingId(MovingKind.particle, p.number), cast(uint) start, cast(uint) (out_.length - start)));
		}
	}
}

private Vec3 add3(Vec3 a, Vec3 b) {
	return Vec3(a.x + b.x, a.y + b.y, a.z + b.z);
}
