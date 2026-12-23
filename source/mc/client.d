module mc.client;

// Graphical client. Configure with environment variables:
//   MC_HOST (default localhost), MC_PORT (default 25565), MC_NAME (default player),
//   MC_RENDERER = raster | pathtrace (default raster), MC_NO_RT=1 (never use ray tracing), MC_VALIDATION=1
// Controls: WASD move, mouse look, space jump (fly up), shift fly down, F toggle flying, left click break,
//   right click place, 1-9 / Q / E select block, right click a lever to toggle it, T toggle anti aliasing, G render scale, R switch rasterizer / path tracer, escape release mouse (twice: quit)
//
// Build (from source/, see mc/build.sh):
//   ldc2 -defaultlib= -debuglib= -preview=in -J../views -Jmc/shaders -I. -i mc/client.d object.d ... (libs)

import glfw3;
import glfw_vulkan_window;
import functions;
import utils;
import mc.world;
import mc.protocol;
import mc.net;
import mc.client_net;
import mc.mesh;
import mc.vmath;
import mc.renderer;
import mc.config;
import mc.redstone : isLever;
import core.stdc.math : sinf, cosf, floorf, fabsf, tanf;
import core.stdc.stdio : snprintf;

struct Events {
	bool closed;
	void send(T)(T event) {
		static if (is(T == WindowCloseEvent)) {
			closed = true;
		}
	}
}

enum float walkSpeed = 4.5f;
enum float flySpeed = 12.0f;
enum float gravity = 26.0f;
enum float jumpSpeed = 8.5f;
enum float reach = 6.0f;
enum float mouseSensitivity = 0.0025f;
enum float fieldOfView = 1.15f;

struct App {
	Events events;
	GlfwVulkanWindow!Events window;
	GameClient net;
	Renderer renderer;

	Vec3 pos; // feet
	float velocityY = 0;
	float yaw = 0, pitch = 0;
	bool onGround, flying, spawned;
	int hotbarIndex = 2; // index into hotbarBlocks
	bool mouseGrabbed;
	double lastMouseX, lastMouseY;
	bool haveMouse;
	bool[512] keyWasDown;
	bool escapeReleased;
	float actionCooldown = 0;
	float sendTimer = 0;
	bool resetHistory;
	float changeTimer = 0;
	float frameDelta = 0.016f;
	float titleTimer = 0;
	uint frames;
	VertexBuilder meshBuilder;
	VertexBuilder playerBuilder;

	@disable this(ref return scope App rhs);

	bool pressed(int key) {
		bool down = window.getKey(key);
		bool edge = down && !keyWasDown[key];
		keyWasDown[key] = down;
		return edge;
	}

	bool start() {
		auto host = envString("MC_HOST", "localhost");
		ushort port = cast(ushort) envInt("MC_PORT", defaultPort);
		auto name = envString("MC_NAME", "player");
		writeln("connecting to ", host, ":", port, " as ", name);
		if (!net.connect(host, port, name)) {
			writeln("could not connect to the server");
			return false;
		}
		window.initialize(events);
		glfwSetWindowSize(window.window, 1280, 720);
		glfwSetWindowTitle(window.window, "minecraft");
		renderer.renderScale = envInt("MC_SCALE", 100) / 100.0f;
		bool wantPathTracing = envString("MC_RENDERER", "raster") == "pathtrace";
		if (!renderer.initialize(window, wantPathTracing)) return false;
		if (wantPathTracing && !renderer.pathTracing) {
			writeln("ray tracing is not supported by this device, using the rasterizer");
		}
		writeln(renderer.pathTracing ? "renderer: path tracing" : "renderer: rasterizer", renderer.rtSupported ? " (ray tracing available, press R to switch)" : "");
		grabMouse(true);
		return true;
	}

	void grabMouse(bool grab) {
		mouseGrabbed = grab;
		haveMouse = false;
		glfwSetInputMode(window.window, GLFW_CURSOR, grab ? GLFW_CURSOR_DISABLED : GLFW_CURSOR_NORMAL);
	}

	void run() {
		Timer timer;
		timer.update();
		while (!events.closed && !window.shouldClose()) {
			window.update();
			float dt = cast(float) timer.update();
			if (dt > 0.1f) dt = 0.1f;
			frameDelta = dt;
			net.update();
			net.time += dt; // the server corrects this every few seconds
			if (!net.connected) {
				writeln("disconnected from the server");
				if (net.disconnectReason.length > 0) writeln("reason: ", net.disconnectReason[]);
				break;
			}
			if (net.welcomed && !spawned) {
				spawned = true;
				pos = Vec3(net.spawnX, net.spawnY, net.spawnZ);
				writeln("joined as player ", net.playerId);
			}
			handleInput(dt);
			if (spawned) {
				updatePhysics(dt);
				sendTimer += dt;
				if (sendTimer >= 0.05f) {
					sendTimer = 0;
					net.sendPosition(pos.x, pos.y, pos.z, yaw, pitch);
				}
			}
			updateMeshes();
			draw();
			frames++;
			updateTitle(dt);
		}
	}

	void handleInput(float dt) {
		if (pressed(GLFW_KEY_ESCAPE)) {
			if (mouseGrabbed) {
				grabMouse(false);
			} else {
				glfwSetWindowShouldClose(window.window, 1);
			}
		}
		if (!mouseGrabbed) {
			if (glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS) grabMouse(true);
			return;
		}
		double mx, my;
		glfwGetCursorPos(window.window, &mx, &my);
		if (haveMouse) {
			yaw -= cast(float) (mx - lastMouseX) * mouseSensitivity;
			pitch -= cast(float) (my - lastMouseY) * mouseSensitivity;
			if (pitch > 1.55f) pitch = 1.55f;
			if (pitch < -1.55f) pitch = -1.55f;
		}
		lastMouseX = mx;
		lastMouseY = my;
		haveMouse = true;

		if (pressed(GLFW_KEY_F)) flying = !flying;
		if (pressed(GLFW_KEY_R) && renderer.rtSupported) {
			renderer.pathTracing = !renderer.pathTracing;
			resetHistory = true;
			writeln(renderer.pathTracing ? "renderer: path tracing" : "renderer: rasterizer");
		}
		foreach (i; 0 .. 9) {
			if (pressed(GLFW_KEY_1 + i)) hotbarIndex = i;
		}
		enum int hotbarSize = cast(int) hotbarBlocks.length;
		if (pressed(GLFW_KEY_E)) hotbarIndex = (hotbarIndex + 1) % hotbarSize;
		if (pressed(GLFW_KEY_Q)) hotbarIndex = (hotbarIndex + hotbarSize - 1) % hotbarSize;
		if (pressed(GLFW_KEY_T)) {
			renderer.taaEnabled = !renderer.taaEnabled;
			writeln("anti aliasing: ", renderer.taaEnabled ? "on" : "off");
		}
		if (pressed(GLFW_KEY_G)) {
			// resolution of the scene: 100%, 75%, 50%
			float s = renderer.renderScale;
			renderer.setScale(s > 0.9f ? 0.75f : (s > 0.6f ? 0.5f : 1.0f));
			resetHistory = true;
			writeln("render scale: ", cast(int) (renderer.renderScale * 100), "%");
		}

		actionCooldown -= dt;
		bool left = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS;
		bool right = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_RIGHT) == GLFW_PRESS;
		if (spawned && actionCooldown <= 0 && (left || right)) {
			Vec3 eye = Vec3(pos.x, pos.y + playerEye, pos.z);
			Vec3 dir = forwardVector(yaw, pitch);
			RayHit hit = raycast(net.world, eye.x, eye.y, eye.z, dir.x, dir.y, dir.z, reach);
			if (hit.hit) {
				if (left) {
					if (hit.y > 0) net.sendSetBlock(hit.x, hit.y, hit.z, Block.air);
					actionCooldown = 0.2f;
				} else if (isLever(net.world.getBlock(hit.x, hit.y, hit.z))) {
					net.sendInteract(hit.x, hit.y, hit.z);
					actionCooldown = 0.25f;
				} else if (hit.py >= 0 && hit.py < chunkHeight && !blockIntersectsPlayer(hit.px, hit.py, hit.pz)) {
					net.sendSetBlock(hit.px, hit.py, hit.pz, hotbarBlocks[hotbarIndex]);
					actionCooldown = 0.2f;
				}
			}
		}
	}

	bool blockIntersectsPlayer(int bx, int by, int bz) {
		return bx + 1 > pos.x - playerRadius && bx < pos.x + playerRadius
			&& by + 1 > pos.y && by < pos.y + playerHeight
			&& bz + 1 > pos.z - playerRadius && bz < pos.z + playerRadius;
	}

	void updatePhysics(float dt) {
		// wait until the ground below the player has arrived
		if (net.world.find(floorDiv(cast(int) floorf(pos.x), chunkSize), floorDiv(cast(int) floorf(pos.z), chunkSize)) is null) return;
		float forward = 0, side = 0;
		if (mouseGrabbed) {
			if (window.getKey(GLFW_KEY_W)) forward += 1;
			if (window.getKey(GLFW_KEY_S)) forward -= 1;
			if (window.getKey(GLFW_KEY_D)) side += 1;
			if (window.getKey(GLFW_KEY_A)) side -= 1;
		}
		float speed = flying ? flySpeed : walkSpeed;
		if (mouseGrabbed && window.getKey(GLFW_KEY_LEFT_CONTROL)) speed *= 1.6f; // sprint
		// movement on the ground plane
		float fx = -sinf(yaw), fz = -cosf(yaw);
		float rx = cosf(yaw), rz = -sinf(yaw);
		float dx = (fx * forward + rx * side) * speed * dt;
		float dz = (fz * forward + rz * side) * speed * dt;
		float dy;
		if (flying) {
			float up = 0;
			if (mouseGrabbed) {
				if (window.getKey(GLFW_KEY_SPACE)) up += 1;
				if (window.getKey(GLFW_KEY_LEFT_SHIFT)) up -= 1;
			}
			velocityY = 0;
			dy = up * speed * dt;
		} else {
			if (onGround && mouseGrabbed && window.getKey(GLFW_KEY_SPACE)) velocityY = jumpSpeed;
			velocityY -= gravity * dt;
			if (velocityY < -50) velocityY = -50;
			dy = velocityY * dt;
		}
		bool ground;
		moveWithCollision(net.world, pos.x, pos.y, pos.z, dx, dy, dz, ground);
		if (!flying) {
			onGround = ground;
			if (ground || (dy > 0 && playerCollides(net.world, pos.x, pos.y + dy, pos.z))) velocityY = 0;
		}
		if (pos.y < -30) {
			pos = Vec3(net.spawnX, net.spawnY, net.spawnZ);
			velocityY = 0;
		}
	}

	// rebuilds the meshes of changed chunks and drops the ones that are far away
	void updateMeshes() {
		int pcx = floorDiv(cast(int) floorf(pos.x), chunkSize);
		int pcz = floorDiv(cast(int) floorf(pos.z), chunkSize);
		int budget = 3;
		foreach (c; net.world.table) {
			if (c is null) continue;
			int dx = c.cx - pcx, dz = c.cz - pcz;
			int dist = (dx < 0 ? -dx : dx) > (dz < 0 ? -dz : dz) ? (dx < 0 ? -dx : dx) : (dz < 0 ? -dz : dz);
			if (dist > viewDistance + 2) {
				if (c.mesh !is null) {
					renderer.destroyMesh(cast(GpuMesh*) c.mesh);
					c.mesh = null;
					c.meshDirty = true;
				}
				continue;
			}
			if (c.meshDirty && budget > 0) {
				budget--;
				meshChunk(net.world, c, meshBuilder);
				if (c.mesh !is null) renderer.destroyMesh(cast(GpuMesh*) c.mesh);
				c.mesh = renderer.createMesh(meshBuilder.slice());
				c.meshDirty = false;
				net.worldChanged = true;
			}
		}
	}

	void draw() {
		int pcx = floorDiv(cast(int) floorf(pos.x), chunkSize);
		int pcz = floorDiv(cast(int) floorf(pos.z), chunkSize);
		int w, h;
		glfwGetFramebufferSize(window.window, &w, &h);
		if (w <= 0 || h <= 0) {
			glfwWaitEvents(); // minimized
			return;
		}
		if (cast(uint) w != renderer.extent.width || cast(uint) h != renderer.extent.height) {
			renderer.resize(w, h);
			resetHistory = true;
		}
		Camera camera = makeCamera(Vec3(pos.x, pos.y + playerEye, pos.z), yaw, pitch, fieldOfView);
		// view frustum (the path tracer needs everything around the camera for shadows and bounces)
		float aspect = cast(float) w / cast(float) h;
		float tanV = tanf(fieldOfView * 0.5f), tanH = tanV * aspect;
		Vec3[4] planes;
		planes[0] = normalize(add(camera.right, mul(camera.forward, tanH)));
		planes[1] = normalize(add(mul(camera.right, -1), mul(camera.forward, tanH)));
		planes[2] = normalize(add(camera.up, mul(camera.forward, tanV)));
		planes[3] = normalize(add(mul(camera.up, -1), mul(camera.forward, tanV)));
		renderer.beginDrawList();
		foreach (c; net.world.table) {
			if (c is null || c.mesh is null) continue;
			int dx = c.cx - pcx, dz = c.cz - pcz;
			if (dx < -viewDistance - 1 || dx > viewDistance + 1 || dz < -viewDistance - 1 || dz > viewDistance + 1) continue;
			if (!renderer.pathTracing) {
				// bounding sphere of the chunk
				Vec3 center = Vec3(c.cx * chunkSize + chunkSize * 0.5f, chunkHeight * 0.5f, c.cz * chunkSize + chunkSize * 0.5f);
				bool visible = true;
				foreach (pl; planes) {
					if (dot(pl, sub(center, camera.pos)) < -36.0f) {
						visible = false;
						break;
					}
				}
				if (!visible) continue;
			}
			renderer.addToDrawList(cast(GpuMesh*) c.mesh);
		}
		playerBuilder.clear();
		foreach (ref p; net.players) {
			meshPlayer(playerBuilder, p.x, p.y, p.z, p.yaw, p.id);
		}
		renderer.setPlayers(playerBuilder.slice());

		Vec3 sun = sunDirection(net.time, dayLength);

		// the path tracer averages frames, keep the history short where lighting changes quickly
		if (net.worldChanged) changeTimer = 0.4f;
		net.worldChanged = false;
		changeTimer -= frameDelta;
		uint maxHistory = 64;
		if (net.players.length > 0) maxHistory = 16;
		if (changeTimer > 0) maxHistory = 6;
		bool reset = resetHistory;
		resetHistory = false;
		renderer.render(camera, sun, reset, maxHistory);
	}

	void updateTitle(float dt) {
		titleTimer += dt;
		if (titleTimer < 0.5f) return;
		float fps = frames / titleTimer;
		frames = 0;
		titleTimer = 0;
		char[256] title;
		snprintf(title.ptr, title.length, "minecraft | %s | %.0f fps | %d players | pos %.1f %.1f %.1f | block: %s%s",
			renderer.pathTracing ? "path tracing".ptr : "rasterizer".ptr, fps, cast(int) net.players.length + 1, pos.x, pos.y, pos.z,
			blockNames[hotbarBlocks[hotbarIndex]].ptr, flying ? " | flying".ptr : "".ptr);
		glfwSetWindowTitle(window.window, title.ptr);
	}
}

int main() {
	App app;
	if (!app.start()) return 1;
	app.run();
	return 0;
}
