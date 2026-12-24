module flummiball.particles;

// Small glowing dots for impacts, gems, explosions. No influence on the game.

import flummiball.math;

struct Particle {
	Vec3 position, velocity, color;
	float life = 0, duration = 1; // seconds left, seconds at the start
	float size = 0;
}
enum int maxParticles = 512;
Particle[maxParticles] particles;
private int next = 0;

void particle(Vec3 position, Vec3 velocity, float duration, float size, Vec3 color) {
	particles[next] = Particle(position, velocity, color, duration, duration, size);
	next = (next + 1) % maxParticles;
}
void burst(Vec3 position, int count, float speed, Vec3 color) {
	foreach (i; 0 .. count) {
		particle(position, randomDirection() * random(speed * 0.3f, speed), random(0.3, 0.9), random(0.06, 0.16), color);
	}
}
void updateParticles(float dt) {
	foreach (ref p; particles) {
		if (p.life <= 0) continue;
		p.life -= dt;
		p.velocity *= max(0, 1 - 2.5f * dt);
		p.position += p.velocity * dt;
	}
}
void clearParticles() {
	foreach (ref p; particles) p.life = 0;
}
