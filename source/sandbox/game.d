module sandbox.game;

// What the player can do: the tools and their settings. Draws them and the world into a Scene.

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.solver;
import sandbox.structures;
import sandbox.terrain;
import sandbox.water;
import sandbox.effects;
import sandbox.simulation;
import sandbox.trees;
import sandbox.player;
import sandbox.hud;
import sandbox.renderer : Scene, Camera, Instance3D, Sprite;

enum Tool { dig, level, water, build, spawn, grab, bomb }
enum int toolCount = Tool.max + 1;
immutable string[toolCount] toolNames = ["Dig", "Level", "Water", "Build", "Objects", "Grab", "Bomb"];
immutable string[toolCount] toolHelp = [
	"Left: dig   Right: add ground   Wheel: size   Q/E: material",
	"Left: flatten to the height where you start   Right: smooth   Wheel: size",
	"Left: pour   Right: remove   Wheel: amount   Q/E: pour / spring",
	"Left: place   Right: remove   Q/E: piece   X: material\nR: turn   T: tilt   C: anchored/loose   Shift: no grid",
	"Left: throw   Right: put down   Wheel: speed   Q/E: object",
	"Left (hold): carry   Right: throw   Wheel: distance   R: turn",
	"Left: throw a bomb   Right: explosion where you look   Wheel: speed",
];

struct ObjectInfo {
	string name;
	ShapeKind shape;
	Material material;
	Vec3 half;
}
immutable ObjectInfo[9] objects = [
	ObjectInfo("Crate", ShapeKind.box, Material.wood, Vec3(0.4f, 0.4f, 0.4f)),
	ObjectInfo("Barrel", ShapeKind.cylinder, Material.wood, Vec3(0.35f, 0.5f, 0.35f)),
	ObjectInfo("Log", ShapeKind.cylinder, Material.wood, Vec3(0.25f, 1.6f, 0.25f)),
	ObjectInfo("Rock", ShapeKind.rock, Material.stone, Vec3(0.5f, 0.42f, 0.55f)),
	ObjectInfo("Boulder", ShapeKind.ball, Material.stone, Vec3(1.2f, 1.2f, 1.2f)),
	ObjectInfo("Cannon ball", ShapeKind.ball, Material.metal, Vec3(0.25f, 0.25f, 0.25f)),
	ObjectInfo("Anvil", ShapeKind.box, Material.metal, Vec3(0.5f, 0.3f, 0.3f)),
	ObjectInfo("Beach ball", ShapeKind.ball, Material.foam, Vec3(0.5f, 0.5f, 0.5f)),
	ObjectInfo("Explosive barrel", ShapeKind.cylinder, Material.explosive, Vec3(0.3f, 0.45f, 0.3f)),
];

// what happened since the last step of the simulation
struct Input {
	Controls move;
	bool left, right; // held
	bool leftPressed, rightPressed;
	bool shift;
	int wheel; // steps
	int variant; // E: +1, Q: -1
	int tool = -1;
	bool turn, tilt, material, anchor; // pressed

	// everything that is used up by a step
	void used() {
		leftPressed = rightPressed = turn = tilt = material = anchor = false;
		wheel = variant = 0;
		tool = -1;
	}
}

struct Game {
	Player player;
	Tool tool = Tool.dig;
	float brush = 1.6f; // radius
	int groundKind = Ground.soil;
	float pour = 2; // m^3/s
	bool spring;
	int piece, pieceYaw, pieceTilt;
	Material pieceMaterial = Material.wood;
	bool anchored = true;
	int object;
	float throwSpeed = 14, carryDistance = 3.5f;
	float flattenHeight = 0;
	float repeat = 0; // seconds until a held button works again
	Placement placement;
	const(char)[] message;
	float messageTime = 0;
	bool paused, showHelp = true, showStatistics;
	float lookDistance = 0;

	void start() {
		initShapes();
		restart();
	}
	void restart() {
		createWorld();
		foreach (i; 0 .. 60) step(); // the brook begins to flow
		plantTrees();
		player = Player.init;
		player.position = Vec3(spawnPlace.x, heightAt(spawnPlace.x, spawnPlace.z) + 0.05f, spawnPlace.z);
		player.lastPosition = player.position;
		player.yaw = 0.15f;
		player.pitch = -0.08f;
		// something to play with
		foreach (i; 0 .. 4) spawnObject(i == 3 ? 7 : i, player.position + Vec3(-3.5f + i * 1.6f, 1, -6));
	}

	void say(const(char)[] text) {
		message = text;
		messageTime = 3;
	}

	int spawnObject(int kind, Vec3 at) {
		const ObjectInfo* o = &objects[kind];
		return addBody(o.shape, o.material, o.half, at, Quaternion.rotation(Vec3(0, 1, 0), player.yaw));
	}

	void update(ref const Input input) {
		if (input.tool >= 0 && input.tool < toolCount && input.tool != tool) {
			tool = cast(Tool)input.tool;
			grab.index = -1;
		}
		messageTime -= timeStep;
		if (paused) {
			player.lastPosition = player.position;
			foreach (ref b; bodies[]) {
				b.lastPosition = b.position;
				b.lastRotation = b.rotation;
			}
			return;
		}
		useTool(input);
		waterFocus = player.position;
		step();
		foreach (ref b; blasts[]) {
			Vec3 o = player.position + Vec3(0, 1, 0) - b.position;
			float d = o.length;
			if (d < b.radius && !player.flying) player.velocity += normalize(o + Vec3(0, 1, 0)) * (14 * (1 - d / b.radius));
		}
		blasts.clear();
		player.step(input.move, timeStep);
	}

	private void useTool(ref const Input input) {
		Vec3 eye = player.eye(1), look = player.forward;
		repeat -= timeStep;
		bool again = repeat <= 0;
		float ground = raycastTerrain(eye, look, 60);
		BodyHit hit = raycastBodies(eye, look, ground >= 0 ? ground : 60, grab.index);
		lookDistance = hit.index >= 0 ? hit.distance : ground;
		Vec3 aim = eye + look * lookDistance;
		placement.visible = false;
		enum float reach = 14;
		if (tool != Tool.grab) grab.index = -1;

		switch (tool) { // (final switch needs a part of druntime that is not there)
			case Tool.dig:
				brush = clamp(brush * (1 + 0.12f * input.wheel), 0.6f, 5);
				groundKind = (groundKind + input.variant + 4) % 4;
				if (ground < 0 || ground > reach + brush || hit.index >= 0) break;
				Vec3 n = normalAt(aim);
				if (input.left) {
					Ground g = groundAt(aim + look * 0.2f);
					float bite = 0.09f / hardness[g];
					carve(aim - normalize(n - look) * (brush - bite), brush);
					if (random(0, 1) < 0.4f) burst(aim, 2, 2, groundColors[g], 0.07f, 0.8f, 1, n * 2);
				} else if (input.right) {
					Vec3 center = aim - n * (brush - 0.09f);
					if ((player.position + Vec3(0, 0.9f, 0) - center).length > brush + 1) deposit(center, brush, cast(Ground)groundKind);
				}
				break;
			case Tool.level:
				brush = clamp(brush * (1 + 0.12f * input.wheel), 0.6f, 6);
				if (input.leftPressed) flattenHeight = player.position.y;
				if (ground < 0 || ground > reach + brush || hit.index >= 0) break;
				if (input.left) flatten(Vec3(aim.x, flattenHeight, aim.z), brush, 0.12f, groundAt(aim));
				else if (input.right) smoothGround(aim, brush * 1.3f, 0.4f);
				break;
			case Tool.water:
				pour = clamp(pour * (1 + 0.2f * input.wheel), 0.2f, 40);
				if (input.variant != 0) spring = !spring;
				if (lookDistance < 0) break;
				Vec3 at = aim - look * 0.1f + Vec3(0, 0.1f, 0);
				if (input.left && !spring) {
					addWater(at, 0.8f, pour * timeStep);
					burst(eye + look * 0.8f + Vec3(0, -0.4f, 0), 3, 0.5f, Vec3(0.6f, 0.8f, 0.9f), 0.05f, 0.7f, 1, look * min(lookDistance * 1.6f, 16) + Vec3(0, 1.5f, 0), Look.water);
				}
				if (input.leftPressed && spring) {
					springs.put(Spring(at, pour));
					say("A spring");
				}
				if (input.right) {
					addWater(surfaceUnder(eye, look, aim), 1, -pour * 4 * timeStep);
					for (int i = 0; i < springs.length; i++) {
						if ((springs[i].position - aim).length > 1.5f) continue;
						springs.removeSwap(i--);
						say("The spring is gone");
					}
				}
				break;
			case Tool.build:
				piece = (piece + input.variant + cast(int)pieces.length) % cast(int)pieces.length;
				if (input.material) pieceMaterial = cast(Material)((pieceMaterial + 1) % 3);
				if (input.turn) pieceYaw = (pieceYaw + 1) % 4;
				if (input.tilt) pieceTilt = (pieceTilt + 1) % 4;
				if (input.anchor) {
					anchored = !anchored;
					say(anchored ? "New structures are anchored in the ground" : "New structures are loose, for rafts and other things that move");
				}
				placement = findPlacement(eye, look, 12, piece, pieceMaterial, pieceYaw, pieceTilt, player.yaw, anchored, input.shift);
				if (placement.valid && insidePlayer(placement)) {
					placement.valid = false;
					placement.problem = "You are in the way";
				}
				if (input.leftPressed || (input.left && again)) {
					repeat = 0.25f;
					if (placement.visible && !placement.valid) say(placement.problem);
					place(placement);
				}
				if ((input.rightPressed || (input.right && again)) && hit.index >= 0 && hit.distance < 12) {
					repeat = 0.25f;
					burst(hit.point, 6, 1.5f, materials[bodies[hit.index].parts[hit.part].material].color, 0.06f, 0.8f);
					removePart(hit.index, hit.part);
				}
				break;
			case Tool.spawn:
				object = (object + input.variant + cast(int)objects.length) % cast(int)objects.length;
				throwSpeed = clamp(throwSpeed + 2 * input.wheel, 0, 50);
				float size = objects[object].half.length;
				if (input.leftPressed || (input.left && again)) {
					repeat = 0.22f;
					Vec3 at = eye + look * (size + 0.7f);
					if (distanceAt(at) < size * 0.6f) {
						if (input.leftPressed) say("Not enough space");
						break;
					}
					int b = spawnObject(object, at);
					bodies[b].velocity = look * throwSpeed + player.velocity;
				}
				if (input.rightPressed && lookDistance >= 0 && lookDistance < 40) {
					Vec3 n = hit.index >= 0 ? hit.normal : normalAt(aim);
					spawnObject(object, aim + n * (size * 0.8f) + Vec3(0, 0.1f, 0));
				}
				break;
			case Tool.grab:
				throwSpeed = clamp(throwSpeed, 5, 50);
				if (input.leftPressed && hit.index >= 0 && hit.distance < reach) {
					if (bodies[hit.index].fixed) {
						say("This is anchored in the ground");
					} else {
						grab.index = hit.index;
						grab.local = bodies[hit.index].toLocal(hit.point);
						carryDistance = clamp(hit.distance, 1.5f, 10);
					}
				}
				if (grab.index >= 0 && !bodies[grab.index].used) grab.index = -1;
				if (grab.index < 0) break;
				Body* b = &bodies[grab.index];
				b.wake();
				carryDistance = clamp(carryDistance + 0.5f * input.wheel, 1.2f + b.radius * 0.5f, 12);
				grab.target = eye + look * carryDistance;
				grab.force = 60_000; // carries about 6 t
				if (input.turn) b.spin += Vec3(0, 6, 0);
				if (input.rightPressed) {
					// light things fly far
					b.velocity = look * min(20, 60_000 * b.inverseMass) + player.velocity;
					grab.index = -1;
				} else if (!input.left) {
					grab.index = -1;
				}
				break;
			case Tool.bomb:
				throwSpeed = clamp(throwSpeed + 2 * input.wheel, 0, 50);
				if (input.leftPressed) {
					int b = addBody(ShapeKind.ball, Material.explosive, Vec3(0.18f, 0.18f, 0.18f), eye + look * 0.6f);
					bodies[b].velocity = look * throwSpeed + player.velocity;
					bodies[b].fuse = 2.5f;
				}
				if (input.rightPressed && lookDistance >= 0) explode(aim, 7);
				break;
			default:
		}
	}

	// the first water along the line of sight, or its end
	private static Vec3 surfaceUnder(Vec3 eye, Vec3 look, Vec3 aim) {
		float range = (aim - eye).length;
		for (float t = 0; t < range; t += 0.25f) {
			Vec3 p = eye + look * t;
			WaterState w = waterAt(p);
			if (w.wet && p.y < w.level) return p;
		}
		return aim + Vec3(0, 0.1f, 0);
	}

	private bool insidePlayer(ref const Placement p) const {
		WorldHull h = void;
		h.place(p.part.shape, p.part.half, p.position + p.rotation.rotate(p.part.center), p.rotation * p.part.rotation);
		foreach (i; 0 .. 3) {
			Vec3 closest, n;
			if (closestPoint(h, player.position + Vec3(0, playerRadius + i * 0.58f, 0), playerRadius, closest, n) < playerRadius - 0.05f) return true;
		}
		return false;
	}

	// ---- picture ----

	private static Instance3D instanceOf(Vec3 position, Quaternion q, ShapeKind shape, Vec3 half, Vec3 color, float alpha = 1) {
		return Instance3D(position, q.rotate(Vec3(half.x, 0, 0)), q.rotate(Vec3(0, half.y, 0)), q.rotate(Vec3(0, 0, half.z)), color, alpha);
	}

	// t: how much of the time to the next step has passed
	void describe(ref Scene scene, ref Hud hud, float t, float framesPerSecond, uint triangles, float gpuMilliseconds, float scale) {
		scene.clear();
		Camera* c = &scene.camera;
		c.position = player.eye(t);
		c.forward = player.forward;
		c.right = Vec3(cosf(player.yaw), 0, -sinf(player.yaw));
		c.up = cross(c.right, c.forward);
		c.tanHalfFov = 0.68f;
		scene.sun = normalize(Vec3(0.55f, 0.62f, 0.42f));
		scene.seaLevel = seaLevel;
		scene.time = time + t * timeStep;
		WaterState w = waterAt(c.position);
		bool underWater = w.wet && c.position.y < w.level;
		scene.fogDistance = underWater ? 22 : 330;
		scene.underWater = underWater;

		foreach (int i, ref b; bodies[]) {
			if (!b.used) continue;
			Vec3 position = mix(b.lastPosition, b.position, t);
			Quaternion rotation = b.fixed || b.asleep ? b.rotation : approach(b.lastRotation, b.rotation, t);
			foreach (int k, ref p; b.parts[]) {
				Vec3 color = materials[p.material].color;
				// single parts can be told apart
				uint h = (cast(uint)(p.center.x * 64) * 73_856_093u ^ cast(uint)(p.center.y * 64) * 19_349_663u ^ cast(uint)(p.center.z * 64) * 83_492_791u ^ i * 2_654_435_761u) >> 7;
				color = color * (0.88f + (h & 31) * 0.008f);
				if (b.fuse >= 0 && (cast(int)(b.fuse * 8) & 1)) color = Vec3(1, 0.25f, 0.1f);
				if (i == grab.index) color = color * 1.35f;
				Vec3 at = position + rotation.rotate(p.center - b.middle);
				if (p.material == Material.leaves) {
					float away = (at - c.position).length - p.half.x;
					Instance3D leaves = instanceOf(at, rotation * p.rotation, p.shape, p.half, color, (h & 1023) / 1023.0f);
					scene.leaves[away < 16 ? 0 : away < 40 ? 1 : 2].put(leaves);
					// a branch that leads there
					Vec3 foot = p.center * 1.0f;
					foreach (ref q; b.parts[]) if (q.material == Material.bark) {
						Vec3 upper = q.center + Vec3(0, q.half.y, 0);
						if (upper.y < p.center.y - 0.2f) foot = upper;
					}
					Vec3 along = rotation.rotate(p.center - foot) * 0.5f;
					if (away < 40 && along.lengthSquared > 0.02f) {
						Vec3 side = anyPerpendicular(normalize(along)), other = cross(side, normalize(along));
						float r = 0.065f * p.half.x;
						scene.trunks.put(Instance3D(at - along, side * r, along, other * r, materials[Material.bark].color * 0.9f, 2 + Material.bark));
						// and thinner ones from there into the ball
						if (away < 25) foreach (j; 0 .. 5) {
							float turn = j * 2.4f + (h & 63) * 0.1f, high = -0.25f + 0.3f * j;
							Vec3 to = at + rotation.rotate(normalize(Vec3(cosf(turn), high, sinf(turn)))) * (p.half.x * 0.78f);
							Vec3 from = at + along * (-0.75f + 0.3f * j), half = (to - from) * 0.5f;
							Vec3 one = anyPerpendicular(normalize(half)), two = cross(one, normalize(half));
							scene.trunks.put(Instance3D((from + to) * 0.5f, one * (r * 0.42f), half, two * (r * 0.42f), materials[Material.bark].color * 0.9f, 2 + Material.bark));
						}
					}
					continue;
				}
				if (p.material == Material.bark) {
					scene.trunks.put(instanceOf(at, rotation * p.rotation, p.shape, p.half, color, 2 + Material.bark + (p.center.y - floor(p.center.y)) * 0.499f));
					continue;
				}
				scene.solid[p.shape].put(instanceOf(position + rotation.rotate(p.center - b.middle), rotation * p.rotation, p.shape, p.half, color, 2 + p.material + (h >> 5 & 63) / 128.0f));
			}
		}
		foreach (ref p; particles[]) {
			float s = p.size * min(p.life * 3, 1) * 0.5f;
			if (p.look != Look.solid) {
				// mist and smoke grow and fade
				float age = 1 - p.life / p.total;
				bool drop = p.look == Look.water;
				Vec3 c_ = p.color;
				scene.sprites.put(Sprite(p.position, drop ? s * 0.7f : p.size * (0.5f + age), [c_.x, c_.y, c_.z, drop ? 0.65f : (1 - age) * min(age * 8, 1) * (p.look == Look.smoke ? 0.55f : 0.16f)], p.velocity, drop ? 1 : 0));
				continue;
			}
			scene.solid[ShapeKind.box].put(Instance3D(p.position, Vec3(s, 0, 0), Vec3(0, s, 0), Vec3(0, 0, s), p.color));
		}
		foreach (ref s; springs[]) scene.solid[ShapeKind.rock].put(Instance3D(s.position + Vec3(0, -0.15f, 0), Vec3(0.3f, 0, 0), Vec3(0, 0.2f, 0), Vec3(0, 0, 0.3f), Vec3(0.3f, 0.5f, 0.7f)));
		if (tool == Tool.build && placement.visible) {
			Vec3 color = !placement.valid ? Vec3(1, 0.2f, 0.15f) : placement.supported ? Vec3(0.4f, 1, 0.5f) : Vec3(1, 0.8f, 0.2f);
			scene.ghosts[placement.part.shape].put(instanceOf(placement.position + placement.rotation.rotate(placement.part.center),
				placement.rotation * placement.part.rotation, placement.part.shape, placement.part.half * 1.004f, color, 0.55f));
		}
		if ((tool == Tool.dig || tool == Tool.level) && lookDistance >= 0 && lookDistance < 14 + brush) {
			Vec3 at = c.position + c.forward * lookDistance;
			scene.ghosts[ShapeKind.ball].put(Instance3D(at, Vec3(brush, 0, 0), Vec3(0, brush, 0), Vec3(0, 0, brush), Vec3(1, 1, 1), 0.10f));
		}
		drawHud(hud, underWater, framesPerSecond, triangles, gpuMilliseconds, scale);
		scene.hud = hud.vertices[];
	}

	private const(char)[] toolState(ref char[256] buffer) {
		switch (tool) { // (final switch needs a part of druntime that is not there)
			case Tool.dig: return format(buffer, "%.1f m   adds %s", brush, groundNames[groundKind].ptr);
			case Tool.level: return format(buffer, "%.1f m", brush);
			case Tool.water: return format(buffer, "%s   %.1f m3/s", spring ? "Spring".ptr : "Pour".ptr, pour);
			case Tool.build: return format(buffer, "%s   %s   %s", pieces[piece].name.ptr, materials[pieceMaterial].name.ptr, anchored ? "anchored".ptr : "loose".ptr);
			case Tool.spawn: return format(buffer, "%s   %.0f m/s", objects[object].name.ptr, throwSpeed);
			case Tool.grab: return grab.index >= 0 ? format(buffer, "%.0f kg   %.1f m", bodies[grab.index].mass, carryDistance) : "nothing";
			default: return format(buffer, "%.0f m/s", throwSpeed);
		}
	}

	private void drawHud(ref Hud hud, bool underWater, float framesPerSecond, uint triangles, float gpuMilliseconds, float scale) {
		float p = hud.p, w = hud.width, h = hud.height;
		char[256] buffer;
		if (underWater) hud.rect(0, 0, w, h, Vec3(0.02f, 0.16f, 0.22f), 0.12f);
		// crosshair
		hud.rect(floor(w / 2) - 5 * p, floor(h / 2) - p / 2, 10 * p, p, Vec3(1, 1, 1), 0.8f);
		hud.rect(floor(w / 2) - p / 2, floor(h / 2) - 5 * p, p, 10 * p, Vec3(1, 1, 1), 0.8f);
		// tools
		enum float slot = 82;
		float left = floor(w / 2 - toolCount * slot * p / 2), top = h - 22 * p;
		foreach (int i; 0 .. toolCount) {
			bool active = i == tool;
			hud.rect(left + i * slot * p + p, top, (slot - 2) * p, 18 * p, active ? Vec3(0.95f, 0.65f, 0.2f) : Vec3(0, 0, 0), active ? 0.85f : 0.45f);
			hud.text(format(buffer, "%d %s", i + 1, toolNames[i].ptr), left + (i * slot + 5) * p, top + 2 * p);
		}
		void centered(const(char)[] s, float y, Vec3 color = Vec3(1, 1, 1)) {
			hud.text(s, floor((w - hud.textWidth(s)) / 2), y, color);
		}
		centered(toolState(buffer), top - 18 * p, Vec3(1, 0.85f, 0.5f));
		if (showHelp) {
			// one or two lines
			const(char)[] help = toolHelp[tool];
			int split = 0;
			while (split < help.length && help[split] != '\n') split++;
			bool two = split < help.length;
			centered(help[0 .. split], top - (two ? 48 : 34) * p, Vec3(0.85f, 0.9f, 0.95f));
			if (two) centered(help[split + 1 .. help.length], top - 34 * p, Vec3(0.85f, 0.9f, 0.95f));
		}
		if (messageTime > 0) centered(message, h * 0.6f, Vec3(1, 0.9f, 0.6f));
		else if (tool == Tool.build && placement.visible && placement.problem.length > 0) centered(placement.problem, h * 0.6f, Vec3(1, 0.75f, 0.4f));
		if (paused) centered("Paused (P)", h * 0.3f);
		float y = 4 * p;
		void line(const(char)[] s) {
			hud.rect(2 * p, y - p, hud.textWidth(s) + 6 * p, 15 * p, Vec3(0, 0, 0), 0.35f);
			hud.text(s, 5 * p, y);
			y += 15 * p;
		}
		if (showHelp) {
			line("WASD move   Space jump/up   Ctrl down   Shift run");
			line("F fly   P pause   G erosion   1-7 or Tab tools");
			line("F1 help   F2 picture   F3 statistics   F5 save   F9 load");
			line("Backspace new island   Esc release the mouse / quit");
		}
		if (showStatistics) {
			int count = 0, awake = 0, parts = 0;
			foreach (ref b; bodies[]) {
				if (!b.used) continue;
				count++;
				awake += b.moving;
				parts += b.parts.length;
			}
			line(format(buffer, "%.0f fps   %u triangles   graphics %.1f ms at %.0f%% size", framesPerSecond, triangles, gpuMilliseconds, scale * 100));
			line(format(buffer, "%d bodies (%d awake)   %d parts   %d contacts", count, awake, parts, contacts.length));
			line(format(buffer, "simulation %.1f ms   water %.0f m3   erosion %s", simulationTime, totalWater(), erosion ? "on".ptr : "off".ptr));
			line(format(buffer, "%.1f %.1f %.1f", player.position.x, player.position.y, player.position.z));
		}
	}
	float simulationTime = 0;
}
