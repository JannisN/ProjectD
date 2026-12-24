module sandbox.effects;

// Small pieces that only look nice: dirt, splashes, sparks, smoke, splinters.

import object;
import sandbox.math;
import sandbox.terrain;

enum Look : ubyte { solid, water, mist, smoke } // solid ones are little cubes, the others soft spots

struct Particle {
	Vec3 position, velocity;
	Vec3 color;
	float size = 0.05f;
	float life = 1; // seconds
	float weight = 1; // of gravity, negative rises
	bool collides;
	Look look;
	float total = 1; // seconds that it lives
}
__gshared List!Particle particles;
private enum int maxParticles = 4000;

void burst(Vec3 at, int count, float speed, Vec3 color, float size, float life, float weight = 1, Vec3 direction = Vec3(0, 0, 0), Look look = Look.solid) {
	foreach (i; 0 .. count) {
		if (particles.length >= maxParticles) return;
		Particle p;
		p.velocity = randomDirection() * random(0.2f, 1) * speed + direction * random(0.4f, 1);
		p.position = at + p.velocity * 0.02f;
		p.color = color * random(0.8f, 1.15f);
		p.size = size * random(0.5f, 1.3f);
		p.life = life * random(0.5f, 1);
		p.weight = weight;
		p.collides = weight > 0.1f;
		p.look = look;
		p.total = p.life;
		particles.put(p);
	}
}

void stepParticles(float dt) {
	for (int i = 0; i < particles.length; i++) {
		Particle* p = &particles[i];
		p.life -= dt;
		if (p.life <= 0) {
			particles.removeSwap(i--);
			continue;
		}
		p.velocity.y -= 9.81f * p.weight * dt;
		p.velocity *= 1 - (p.weight > 0.1f ? 0.3f : 2) * dt;
		p.position += p.velocity * dt;
		if (p.collides && distanceAt(p.position) < 0) {
			Vec3 n = normalAt(p.position);
			float s = dot(p.velocity, n);
			if (s < 0) p.velocity = (p.velocity - n * (1.2f * s)) * 0.5f;
			p.position += n * 0.02f;
		}
	}
}
