module flummiball.game;

// Rules: states of a run, camera, items, power ups, moving parts. Physics is in marble.d, drawing in render.d.

import flummiball.math;
import flummiball.level;
import flummiball.levels;
import flummiball.marble;
import flummiball.particles;
import flummiball.platform;

enum State { menu, ready, playing, outOfBounds, finished }

enum float goTime = 1.6; // from the start of a run
enum float powerupDuration = 5;
enum float finishDelay = 1.5; // until the result is shown
enum float bumperRadius = 0.55;

struct Input {
	float right = 0, forward = 0; // -1 .. 1
	bool jump;
	bool use;
}

struct Camera {
	float yaw = 0; // 0 = forward, positive = right
	float pitch = 0.35; // positive = looking down
	Quaternion frame; // from the axes of the level to the current gravity
	Quaternion shownFrame; // follows frame, tilted in a looping
	float distance = 4;
	Vec3 position, right, up, back;
	Vec3 target;

	Vec3 forward(Quaternion q) { return q.rotate(Vec3(sinf(yaw), 0, -cosf(yaw))); }
	Vec3 side(Quaternion q) { return q.rotate(Vec3(cosf(yaw), 0, sinf(yaw))); }

	void turn(float x, float y) {
		yaw += x;
		if (yaw > pi) yaw -= 2 * pi;
		if (yaw < -pi) yaw += 2 * pi;
		pitch = clamp(pitch + y, -0.7, 1.45);
	}
	// tilt: what is up for the camera. In a looping this is the surface, otherwise it would be between ball and camera.
	void update(float dt, Vec3 ball, bool follow, Vec3 tilt) {
		Quaternion goal = Quaternion.between(frame.rotate(Vec3(0, 1, 0)), tilt, side(frame)) * frame;
		shownFrame = approach(shownFrame, goal, min(1, dt * 9));
		Vec3 levelUp = shownFrame.rotate(Vec3(0, 1, 0));
		right = side(shownFrame);
		if (follow) {
			back = forward(shownFrame) * -cosf(pitch) + levelUp * sinf(pitch);
			target = ball + levelUp * 0.35f;
			// not into walls
			float free = castRay(target, back, 4.5) - 0.25f;
			float wanted = clamp(free, 0.5, 4.2);
			distance = wanted < distance ? wanted : mix(distance, wanted, min(1, dt * 6));
			position = target + back * distance;
		} else {
			// stays where it is and watches
			back = normalize(position - ball);
			right = normalize(cross(levelUp, back));
			target = ball;
		}
		up = cross(back, right);
	}
}

struct Game {
	State state = State.menu;
	int levelIndex = -1;
	Marble marble;
	Camera camera;
	Input input;

	double levelTime = 0; // seconds, moves the platforms, also during the countdown
	float stateTime = 0;
	float clock = 0; // what counts
	float frozen = 0; // seconds until the clock goes on
	int gems = 0;
	int powerup = -1; // ItemKind or -1
	int activePowerup = -1;
	float activeTime = 0; // seconds left
	private float rest = 0; // time that is not simulated yet
	private int countdown = 0;
	private int shownHint = -1;
	private float hintTime = 0;
	private float noGemsMessage = 0;
	private bool resultShown;
	private Vec3 loopNormal; // of the looping the ball is in
	private float loopTime = 0; // seconds until the camera forgets it

	// position between the last two physics steps
	float interpolation() { return rest / stepTime; }
	Vec3 ballPosition() { return mix(marble.lastPosition, marble.position, interpolation); }

	void load(int index) {
		levelIndex = index;
		loadLevel(index);
		restart();
	}
	void preview(int index) {
		load(index);
		state = State.menu;
	}
	void restart() {
		state = State.ready;
		stateTime = 0;
		levelTime = 0;
		clock = 0;
		frozen = 0;
		gems = 0;
		powerup = -1;
		activePowerup = -1;
		activeTime = 0;
		rest = 0;
		countdown = 0;
		shownHint = -1;
		resultShown = false;
		loopTime = 0;
		marble.reset(level.start + Vec3(0, radius, 0));
		camera = Camera.init;
		foreach (ref item; level.items[]) {
			item.taken = false;
			item.timer = 0;
		}
		foreach (ref b; level.bodies[]) b.touched = -1;
		moveBodies();
		foreach (ref b; level.bodies[]) {
			b.lastOffset = b.offset;
			b.velocity = Vec3(0, 0, 0);
		}
		clearParticles();
		uiHint("");
		uiMessage("");
	}

	void update(float dt) {
		if (state == State.menu) {
			updateMenu(dt);
			return;
		}
		rest += dt;
		while (rest >= stepTime) {
			rest -= stepTime;
			step();
		}
		updateParticles(dt);
		camera.update(dt, ballPosition, state != State.outOfBounds, loopTime > 0 ? loopNormal : marble.up);
		if (state == State.finished) camera.turn(dt * 0.4f, 0);
	}
	private void updateMenu(float dt) {
		// flies around the level
		stateTime += dt;
		levelTime += dt;
		foreach (ref b; level.bodies[]) b.lastOffset = b.offset;
		moveBodies();
		Vec3 center = (level.low + level.high) * 0.5f;
		float size = (level.high - level.low).length;
		float angle = 0.8f + stateTime * 0.08f;
		camera.position = center + Vec3(sinf(angle), 0.5, cosf(angle)) * (size * 0.4f + 8);
		camera.back = normalize(camera.position - center);
		camera.right = normalize(cross(Vec3(0, 1, 0), camera.back));
		camera.up = cross(camera.back, camera.right);
		// the list of levels covers the left part of the screen
		camera.position -= camera.right * (size * 0.16f + 2);
	}

	private void setState(State s) {
		state = s;
		stateTime = 0;
	}

	// ---- one physics step ----------------------------------------------------

	private void step() {
		levelTime += stepTime;
		stateTime += stepTime;
		foreach (ref b; level.bodies[]) b.lastOffset = b.offset;
		moveBodies();
		foreach (ref b; level.bodies[]) {
			b.velocity = (b.offset - b.lastOffset) * (1 / stepTime);
			if (b.velocity.length > maxSpeed) b.velocity = Vec3(0, 0, 0); // a trapdoor came back
		}

		switch (state) {
			case State.ready:
				countDown();
				marble.lastPosition = marble.position;
				return;
			case State.playing:
				if (frozen > 0) frozen -= stepTime; else clock += stepTime;
				break;
			case State.outOfBounds:
				if (stateTime > 1.6f) {
					restart();
					return;
				}
				break;
			case State.finished:
				// hovers over the finish
				Vec3 goal = level.finish + level.finishUp * 1.2f;
				marble.velocity += ((goal - marble.position) * 30 - marble.velocity * 5) * stepTime + marble.up * (gravityStrength * stepTime);
				if (stateTime > finishDelay && !resultShown) {
					resultShown = true;
					uiResult(clock);
				}
				if (stateTime < 2.5f && random(0, 1) < 0.02f) {
					burst(level.finish + level.finishUp * 2 + randomDirection() * 1.5f, 14, 4,
						Vec3(random(0.3, 1), random(0.3, 1), random(0.3, 1)));
				}
				break;
			default: break;
		}

		Vec3 move;
		bool jump = false;
		if (state == State.playing) {
			move = camera.forward(camera.frame) * input.forward + camera.side(camera.frame) * input.right;
			float l = move.length;
			if (l > 1) move *= 1 / l;
			jump = input.jump;
			if (input.use && powerup >= 0) usePowerup();
		}
		input.use = false;
		updateActivePowerup();
		marble.step(move, jump);
		contactEffects();
		updateItems();
		if (state == State.playing) {
			checkFinish();
			checkBounds();
			updateHints();
		}
	}

	private void countDown() {
		static immutable string[2] texts = ["Ready", "Set"];
		if (countdown < 2 && stateTime >= countdown * goTime / 2) {
			uiMessage(texts[countdown]);
			playSound(Sound.count, 1, 1);
			countdown++;
		}
		if (stateTime >= goTime) {
			uiMessage("Go!");
			playSound(Sound.count, 1, 2);
			setState(State.playing);
		}
	}

	private void moveBodies() {
		foreach (i, ref b; level.bodies[]) {
			if (b.kind == BodyKind.mover) {
				double cycles = levelTime / b.period + b.phase;
				float t = cast(float)(cycles - cast(long)cycles) * 2;
				if (t > 1) t = 2 - t;
				// waits at both ends
				t = clamp((t - 0.12f) / 0.76f, 0, 1);
				b.offset = b.travel * (t * t * (3 - 2 * t));
			} else if (b.kind == BodyKind.trapdoor) {
				if (b.touched < 0) {
					b.offset = Vec3(0, 0, 0);
					continue;
				}
				b.touched += stepTime;
				enum float delay = 0.45;
				if (b.touched < delay) {
					b.offset = Vec3(0, -0.03f * (0.5f + 0.5f * sinf(b.touched * 70)), 0);
				} else if (b.touched < 5) {
					float t = min(b.touched - delay, 2.5);
					b.offset = Vec3(0, -10 * t * t, 0);
				} else {
					b.touched = -1;
				}
			}
		}
	}

	private void contactEffects() {
		if (marble.jumped) playSound(Sound.jump, 0.5, random(0.95, 1.05));
		if (marble.impact > 1.5f) {
			float strength = clamp(marble.impact / 14, 0.05, 1);
			playSound(marble.rubberImpact ? Sound.rubber : Sound.bounce, strength, random(0.9, 1.1));
			if (marble.impact > 9) burst(marble.position - marble.up * radius, 10, 3, Vec3(0.5, 0.5, 0.45));
		}
		if (loopTime > 0) loopTime -= stepTime;
		foreach (ref c; marble.contacts[0 .. marble.contactCount]) {
			if (c.surface == Surface.loop) {
				loopNormal = c.normal;
				loopTime = 0.25;
			}
			Body* b = &level.bodies[c.body_];
			if (b.kind == BodyKind.trapdoor && b.touched < 0) {
				b.touched = 0;
				playSound(Sound.trapdoor, 0.6, 1);
			}
		}
		if (state == State.playing && marble.velocity.length > 20) {
			particle(marble.position, randomDirection() * 0.3f, 0.35, 0.16, Vec3(0.9, 0.5, 0.15));
		}
	}

	// ---- power ups -------------------------------------------------------------

	private void usePowerup() {
		int kind = powerup;
		powerup = -1;
		switch (kind) {
			case ItemKind.superJump:
				float along = dot(marble.velocity, marble.up);
				marble.velocity += marble.up * (max(along, 0) + 19 - along);
				burst(marble.position, 30, 4, Vec3(0.2, 1, 0.3));
				playSound(Sound.superJump, 1, 1);
				break;
			case ItemKind.superSpeed:
				Vec3 direction = camera.forward(camera.frame);
				// along the surface, not into it
				foreach (ref c; marble.contacts[0 .. marble.contactCount]) direction = normalize(tangential(direction, c.normal));
				marble.velocity += direction * 18;
				// already rolls that fast, otherwise the friction would take a part of it away
				if (marble.grounded) marble.spin += cross(marble.up, direction) * (18 / radius);
				burst(marble.position, 30, 4, Vec3(1, 0.7, 0.1));
				playSound(Sound.superSpeed, 1, 1);
				break;
			case ItemKind.superBounce:
			case ItemKind.shockAbsorber:
			case ItemKind.gyrocopter:
				activePowerup = kind;
				activeTime = powerupDuration;
				playSound(Sound.activate, 1, 1);
				break;
			default: break; // the others cannot be held
		}
	}
	private void updateActivePowerup() {
		if (activeTime > 0) {
			activeTime -= stepTime;
			if (activeTime <= 0) activePowerup = -1;
		}
		marble.gravityScale = activePowerup == ItemKind.gyrocopter ? 0.25 : 1;
		marble.bounceOverride = activePowerup == ItemKind.superBounce ? 0.92 : activePowerup == ItemKind.shockAbsorber ? 0 : -1;
	}

	// ---- items -----------------------------------------------------------------

	private void updateItems() {
		marble.wind = Vec3(0, 0, 0);
		foreach (ref item; level.items[]) {
			if (item.timer > 0) {
				item.timer -= stepTime;
				if (item.timer <= 0) item.taken = false;
			}
			if (item.taken || state != State.playing) continue;
			Vec3 d = marble.position - item.position;
			float distance = d.length;
			switch (item.kind) {
				case ItemKind.bumper:
					if (distance < bumperRadius + radius) {
						Vec3 n = normalize(tangential(d, marble.up) + marble.up * 0.05f);
						marble.velocity += n * (11 - min(dot(marble.velocity, n), 11));
						item.timer = 0.25; // for the animation
						playSound(Sound.bumper, 0.8, random(0.95, 1.1));
						burst(item.position + n * bumperRadius, 8, 3, Vec3(1, 0.3, 0.5));
					}
					break;
				case ItemKind.mine:
					if (distance < 0.25f + radius) {
						marble.velocity += normalize(normalize(d) + marble.up * 0.8f) * 13;
						item.taken = true;
						item.timer = 5;
						playSound(Sound.explosion, 1, 1);
						burst(item.position, 60, 8, Vec3(1, 0.45, 0.1));
					}
					break;
				case ItemKind.fan:
					float height = dot(d, item.direction);
					enum float reach = 8;
					if (height > 0 && height < reach && (d - item.direction * height).length < 1.1f + height * 0.12f) {
						marble.wind += item.direction * (42 * (1 - height / reach));
					}
					break;
				default:
					if (distance < 0.45f + radius) pickUp(item);
					break;
			}
		}
	}
	private void pickUp(ref Item item) {
		if (item.kind == ItemKind.gem) {
			item.taken = true;
			gems++;
			burst(item.position, 16, 3, gemColor(item.position));
			if (gems == level.gemCount) {
				playSound(Sound.allGems, 1, 1);
				uiMessage("All gems! Go to the finish.");
			} else {
				playSound(Sound.gem, 0.8, 1 + gems * 0.06f);
			}
		} else if (item.kind == ItemKind.timeTravel) {
			item.taken = true; // does not come back, that would be free time
			frozen += 5;
			playSound(Sound.timeTravel, 1, 1);
			burst(item.position, 20, 3, Vec3(0.2, 0.9, 1));
		} else if (item.kind == ItemKind.gravity) {
			if (dot(item.direction, marble.up) > 0.99f) return;
			camera.frame = Quaternion.between(marble.up, item.direction, camera.side(camera.frame)) * camera.frame;
			marble.up = item.direction;
			playSound(Sound.gravity, 1, 1);
			burst(item.position, 24, 3, Vec3(0.7, 0.3, 1));
		} else if (powerup != item.kind) {
			item.taken = true;
			item.timer = 7;
			powerup = item.kind;
			playSound(Sound.pickup, 0.8, 1);
			burst(item.position, 12, 2, Vec3(1, 1, 0.8));
		}
	}

	// ---- end of a run ------------------------------------------------------------

	private void checkFinish() {
		if (noGemsMessage > 0) noGemsMessage -= stepTime;
		Vec3 d = marble.position - level.finish;
		float height = dot(d, level.finishUp);
		if (height < 0 || height > 1.5f || (d - level.finishUp * height).length > 1.6f) return;
		if (dot(marble.up, level.finishUp) < 0.5f) return;
		if (gems < level.gemCount) {
			if (noGemsMessage <= 0) {
				uiMessage("You need all the gems first!");
				playSound(Sound.denied, 0.8, 1);
			}
			noGemsMessage = 1.5;
			return;
		}
		setState(State.finished);
		uiMessage("Finished!");
		uiHint("");
		playSound(Sound.finish, 1, 1);
	}
	private void checkBounds() {
		Vec3 p = marble.position;
		// the closest point of the box around the level
		Vec3 inside = maximum(level.low, minimum(level.high, p));
		Vec3 d = p - inside;
		float below = -dot(d, marble.up);
		if (below > 7 || (d + marble.up * below).length > 60 || below < -80 || fallsForever) {
			setState(State.outOfBounds);
			uiMessage("Out of bounds");
			playSound(Sound.outOfBounds, 0.9, 1);
		}
	}
	// In high levels the ball would fall for a long time: nothing below and already fast.
	private bool fallsForever() {
		if (dot(marble.velocity, marble.up) > -16) return false;
		Vec3 direction = normalize(marble.velocity);
		return castRay(marble.position, -marble.up, 200) >= 200 && castRay(marble.position, direction, 200) >= 200;
	}

	private void updateHints() {
		int current = -1;
		foreach (i, ref h; level.hints[]) {
			if ((marble.position - h.position).length < h.radius) current = cast(int)i;
		}
		if (current >= 0) {
			hintTime = 3;
		} else if (shownHint >= 0) {
			hintTime -= stepTime;
			if (hintTime > 0) return;
		}
		if (current != shownHint) {
			shownHint = current;
			uiHint(current >= 0 ? level.hints[current].text : "");
		}
	}
}

Vec3 gemColor(Vec3 position) {
	static immutable Vec3[5] colors = [Vec3(1, 0.1, 0.15), Vec3(0.1, 0.45, 1), Vec3(1, 0.75, 0.05), Vec3(0.1, 0.85, 0.3), Vec3(0.75, 0.2, 1)];
	int hash = cast(int)(abs(position.x * 3 + position.z * 5 + position.y * 7) + 0.5f);
	return colors[hash % 5];
}
