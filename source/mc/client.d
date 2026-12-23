module mc.client;

// Graphical client. Configure with environment variables:
//   MC_HOST (default localhost), MC_PORT (default 25565), MC_NAME (default player),
//   MC_RENDERER = raster | pathtrace (default raster), MC_NO_RT=1 (never use ray tracing), MC_VALIDATION=1,
//   MC_DISTANCE (render distance in chunks, 2 to 16, default 6, /distance changes it while playing)
// Controls: WASD move, mouse look, space jump (fly up), shift fly down, F toggle flying, left click break,
//   right click place (or use a lever or door, with shift place against it), middle click pick block,
//   1-9 / mouse wheel select in the hotbar, E inventory, enter chat, / command, V toggle anti aliasing,
//   G render scale, R switch rasterizer / path tracer, escape release mouse (twice: quit)
//
// Build (from source/, see mc/build.sh):
//   ldc2 -defaultlib= -debuglib= -preview=in -J../views -Jmc/shaders -I. -i mc/client.d object.d ... (libs)

import glfw3;
import glfw_vulkan_window;
import functions;
import utils;
import mc.world;
import mc.models : hasCollision;
import mc.protocol;
import mc.net;
import mc.client_net;
import mc.entity;
import mc.mesh;
import mc.vmath;
import mc.renderer;
import mc.hud;
import mc.light;
import mc.chat;
import mc.commands;
import font;
import mc.config;
import mc.redstone : isLever;
import core.stdc.math : sinf, cosf, floorf, fabsf, tanf, sqrtf, expf;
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

// keys of the chat, filled by the glfw callbacks during window.update()
enum ChatKey : int {
	character,
	submit,
	cancel,
	backspace,
	older,
	newer,
}

struct ChatEvent {
	ChatKey key;
	uint character;
}

__gshared ChatEvent[64] chatEvents;
__gshared int chatEventCount;

private void pushChatEvent(ChatKey key, uint character = 0) nothrow {
	if (chatEventCount < chatEvents.length) chatEvents[chatEventCount++] = ChatEvent(key, character);
}

__gshared double scrollSteps = 0; // of the mouse wheel, since the last frame

extern (C) void scrollCallback(GLFWwindow* window, double x, double y) nothrow {
	scrollSteps += y;
}

extern (C) void charCallback(GLFWwindow* window, uint codepoint) nothrow {
	pushChatEvent(ChatKey.character, codepoint);
}

extern (C) void keyCallback(GLFWwindow* window, int key, int scancode, int action, int mods) nothrow {
	if (action != GLFW_PRESS && action != GLFW_REPEAT) return;
	if (key == GLFW_KEY_ENTER || key == GLFW_KEY_KP_ENTER) pushChatEvent(ChatKey.submit);
	else if (key == GLFW_KEY_ESCAPE) pushChatEvent(ChatKey.cancel);
	else if (key == GLFW_KEY_BACKSPACE) pushChatEvent(ChatKey.backspace);
	else if (key == GLFW_KEY_UP) pushChatEvent(ChatKey.older);
	else if (key == GLFW_KEY_DOWN) pushChatEvent(ChatKey.newer);
}

struct App {
	Events events;
	GlfwVulkanWindow!Events window;
	GameClient net;
	Renderer renderer;

	Vec3 pos; // feet
	float velocityY = 0;
	float yaw = 0, pitch = 0;
	bool onGround, flying, spawned;
	ubyte[hotbarSlots] hotbar = [Block.grass, Block.stone, Block.planks, Block.lamp, Block.wireOff, Block.leverOff,
		Block.pistonUp, Block.doorSouth, Block.tnt];
	int hotbarIndex = 2;
	bool inventoryOpen;
	bool mouseWasDown; // in the inventory, to react to clicks only once
	bool waitForRelease; // a click that closed a menu does not break or place
	float cursorX = 0, cursorY = 0; // in framebuffer pixels
	float knockX = 0, knockZ = 0; // speed from explosions
	int renderDistance = defaultViewDistance; // in chunks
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
	VertexBuilder waterBuilder;
	LightEngine lightEngine;
	VertexBuilder playerBuilder;
	AsciiBitfont hudFont;
	Hud hud;
	ChatInput chatInput;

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
		renderDistance = clampViewDistance(envInt("MC_DISTANCE", defaultViewDistance));
		writeln("connecting to ", host, ":", port, " as ", name);
		if (!net.connect(host, port, name)) {
			writeln("could not connect to the server");
			return false;
		}
		enum string fontFile = import("free_pixel_regular_16test.xml");
		hudFont = AsciiBitfont(fontFile);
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
		glfwSetCharCallback(window.window, &charCallback);
		glfwSetKeyCallback(window.window, &keyCallback);
		glfwSetScrollCallback(window.window, &scrollCallback);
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
			net.uptime += dt;
			net.update();
			net.time += dt; // the server corrects this every few seconds
			if (!net.connected) {
				writeln("disconnected from the server");
				if (net.disconnectReason.length > 0) writeln("reason: ", net.disconnectReason[]);
				break;
			}
			if (net.welcomed && !spawned) {
				spawned = true;
				net.sendViewDistance(renderDistance);
				pos = Vec3(net.spawnX, net.spawnY, net.spawnZ);
				writeln("joined as player ", net.playerId);
			}
			if (net.teleported) {
				net.teleported = false;
				pos = Vec3(net.teleportX, net.teleportY, net.teleportZ);
				velocityY = 0;
				resetHistory = true;
			}
			if (net.exploded) {
				net.exploded = false;
				knockBack(net.explosionX, net.explosionY, net.explosionZ);
			}
			net.animateEntities(dt);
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

	// typing into the chat. Returns true while the keyboard belongs to the chat
	bool handleChat() {
		bool wasOpen = chatInput.open;
		foreach (i; 0 .. chatEventCount) {
			ChatEvent e = chatEvents[i];
			if (chatInput.open) {
				switch (e.key) {
					case ChatKey.character: chatInput.type(e.character); break;
					case ChatKey.submit: send(chatInput.submit()); break;
					case ChatKey.cancel: chatInput.cancel(); break;
					case ChatKey.backspace: chatInput.backspace(); break;
					case ChatKey.older: chatInput.browse(1); break;
					case ChatKey.newer: chatInput.browse(-1); break;
					default: break;
				}
				wasOpen = true;
			} else if (mouseGrabbed) {
				// opened by the typed character, so that it works with every keyboard layout
				if (e.key == ChatKey.character && e.character == '/') chatInput.start("/");
				else if (e.key == ChatKey.submit) chatInput.start("");
				if (chatInput.open) wasOpen = true;
			}
		}
		chatEventCount = 0;
		if (!wasOpen) return false;
		// keys that are still held must not count as new presses afterwards
		foreach (key; GLFW_KEY_SPACE .. GLFW_KEY_LAST + 1) keyWasDown[key] = window.getKey(key);
		haveMouse = false;
		return true;
	}

	// a finished chat line: some commands are handled here, everything else goes to the server
	void send(const(char)[] line) {
		if (line.length == 0) return;
		if (line[0] == '/') {
			Command cmd = parseCommand(line);
			if (cmd.name == "fly") {
				flying = !flying;
				note(flying ? "flying on" : "flying off");
				return;
			}
			if (cmd.name == "aa") {
				toggleAntiAliasing();
				return;
			}
			if (cmd.name == "scale") {
				float percent;
				if (cmd.count == 1 && parseNumber(cmd.args[0], percent) && percent >= 25 && percent <= 100) {
					renderer.setScale(percent / 100);
					resetHistory = true;
					note("render scale changed");
				} else {
					note("usage: /scale <25-100>");
				}
				return;
			}
			if (cmd.name == "renderer") {
				bool pathTracing = cmd.count == 1 && cmd.args[0] == "pathtrace";
				if (cmd.count != 1 || (!pathTracing && cmd.args[0] != "raster")) note("usage: /renderer raster|pathtrace");
				else if (pathTracing && !renderer.rtSupported) note("this device cannot ray trace");
				else {
					renderer.pathTracing = pathTracing;
					resetHistory = true;
				}
				return;
			}
			if (cmd.name == "distance") {
				float chunks;
				if (cmd.count == 0) {
					char[64] text;
					int n = snprintf(text.ptr, text.length, "render distance: %d chunks", renderDistance);
					note(text[0 .. n]);
				} else if (cmd.count == 1 && parseNumber(cmd.args[0], chunks) && chunks >= minViewDistance && chunks <= maxViewDistance) {
					setRenderDistance(cast(int) chunks);
				} else {
					note("usage: /distance <2-16>");
				}
				return;
			}
			if (cmd.name == "clear") {
				net.chat.clear();
				return;
			}
			if (cmd.name == "help") note("/fly  /aa  /scale <25-100>  /distance <2-16>  /renderer raster|pathtrace  /clear");
		}
		net.sendChat(line);
	}

	// the server sends what is missing, meshes that are too far are dropped in updateMeshes()
	void setRenderDistance(int chunks) {
		renderDistance = clampViewDistance(chunks);
		net.sendViewDistance(renderDistance);
		resetHistory = true;
		char[64] text;
		int n = snprintf(text.ptr, text.length, "render distance: %d chunks", renderDistance);
		note(text[0 .. n]);
	}

	void note(const(char)[] text) {
		net.chat.add(text, net.uptime);
	}

	void toggleAntiAliasing() {
		renderer.taaEnabled = !renderer.taaEnabled;
		note(renderer.taaEnabled ? "anti aliasing on" : "anti aliasing off");
	}

	// opens and closes the block selection
	void showInventory(bool show) {
		inventoryOpen = show;
		grabMouse(!show);
		if (show) {
			int w, h;
			glfwGetWindowSize(window.window, &w, &h);
			glfwSetCursorPos(window.window, w / 2, h / 2);
			mouseWasDown = true;
		} else {
			waitForRelease = true;
		}
	}

	void handleInventory() {
		bool close = pressed(GLFW_KEY_E);
		if (pressed(GLFW_KEY_ESCAPE)) close = true;
		if (close) {
			showInventory(false);
			return;
		}
		// the cursor is in window coordinates, the hud in framebuffer pixels
		double mx, my;
		glfwGetCursorPos(window.window, &mx, &my);
		int ww, wh, fw, fh;
		glfwGetWindowSize(window.window, &ww, &wh);
		glfwGetFramebufferSize(window.window, &fw, &fh);
		if (ww <= 0 || wh <= 0 || fw <= 0 || fh <= 0) return;
		cursorX = cast(float) (mx * fw / ww);
		cursorY = cast(float) (my * fh / wh);
		UiLayout ui = UiLayout(fw, fh);
		int item = ui.itemAt(cursorX, cursorY);
		foreach (i; 0 .. hotbarSlots) {
			if (!pressed(GLFW_KEY_1 + i)) continue;
			hotbarIndex = i;
			if (item >= 0) hotbar[i] = itemBlocks[item];
		}
		bool down = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS;
		if (down && !mouseWasDown) {
			int slot = ui.hotbarSlotAt(cursorX, cursorY);
			if (slot >= 0) hotbarIndex = slot;
			if (item >= 0) hotbar[hotbarIndex] = itemBlocks[item];
		}
		mouseWasDown = down;
	}

	// takes the block that is looked at into the hand
	void pickBlock(ubyte block) {
		if (isPistonBlock(block)) block = isStickyPiston(block) ? Block.stickyPistonUp : Block.pistonUp;
		else if (isDoor(block)) block = Block.doorSouth;
		else if (isTnt(block)) block = Block.tnt;
		else if (block == Block.leverOn) block = Block.leverOff;
		else if (block == Block.wireOn) block = Block.wireOff;
		else if (block == Block.redstoneLampOn) block = Block.redstoneLampOff;
		else if (block == Block.inverterOn) block = Block.inverterOff;
		foreach (i; 0 .. hotbarSlots) {
			if (hotbar[i] == block) {
				hotbarIndex = i;
				return;
			}
		}
		foreach (item; itemBlocks) {
			if (item == block) hotbar[hotbarIndex] = block;
		}
	}

	// pistons face the player, doors are on the near side of their block
	ubyte oriented(ubyte block, Vec3 look) {
		float ax = fabsf(look.x), ay = fabsf(look.y), az = fabsf(look.z);
		if (block == Block.pistonUp || block == Block.stickyPistonUp) {
			int facing; // index into directions
			if (ay >= ax && ay >= az) facing = look.y < 0 ? 1 : 0;
			else if (az >= ax) facing = look.z < 0 ? 3 : 2;
			else facing = look.x < 0 ? 5 : 4;
			return pistonBlock(PistonPart.base, facing, block == Block.stickyPistonUp);
		}
		if (block == Block.doorSouth) {
			int direction = az >= ax ? (look.z < 0 ? 0 : 2) : (look.x > 0 ? 1 : 3);
			return makeDoor((direction + 2) & 3, false, false);
		}
		return block;
	}

	void placeSelected(int x, int y, int z, Vec3 look) {
		if (y < 0 || y >= chunkHeight || isSolid(net.world.getBlock(x, y, z))) return; // only into air or water
		ubyte block = oriented(hotbar[hotbarIndex], look);
		if (hasCollision(block) && (blockIntersectsPlayer(x, y, z) || blockIntersectsEntity(x, y, z))) return;
		if (isDoor(block)) {
			// needs room for the upper half
			if (y + 1 >= chunkHeight) return;
			ubyte above = net.world.getBlock(x, y + 1, z);
			if ((above != Block.air && above != Block.water) || blockIntersectsPlayer(x, y + 1, z)) return;
		}
		net.sendSetBlock(x, y, z, block);
		actionCooldown = 0.2f;
	}

	void knockBack(float x, float y, float z) {
		float dx = pos.x - x, dy = pos.y + playerHeight * 0.5f - y, dz = pos.z - z;
		float distance = sqrtf(dx * dx + dy * dy + dz * dz);
		enum float range = 8;
		if (distance >= range) return;
		float strength = (1 - distance / range) * 18 / (distance > 0.5f ? distance : 0.5f);
		knockX += dx * strength;
		knockZ += dz * strength;
		if (!flying) velocityY += (dy + 1) * strength * 0.5f;
		if (velocityY > 14) velocityY = 14;
	}

	// a piston or a closing door can move a block into the player
	void unstick() {
		if (!playerCollides(net.world, pos.x, pos.y, pos.z)) return;
		static immutable float[2][4] sides = [[1, 0], [-1, 0], [0, 1], [0, -1]];
		foreach (step; 1 .. 7) {
			float d = step * 0.1f;
			foreach (ref side; sides) {
				if (!playerCollides(net.world, pos.x + side[0] * d, pos.y, pos.z + side[1] * d)) {
					pos.x += side[0] * d;
					pos.z += side[1] * d;
					return;
				}
			}
		}
		foreach (step; 1 .. 21) {
			if (!playerCollides(net.world, pos.x, pos.y + step * 0.1f, pos.z)) {
				pos.y += step * 0.1f;
				return;
			}
		}
	}

	void handleInput(float dt) {
		double wheel = scrollSteps;
		scrollSteps = 0;
		if (handleChat()) return;
		if (inventoryOpen) {
			handleInventory();
			return;
		}
		if (pressed(GLFW_KEY_ESCAPE)) {
			if (mouseGrabbed) {
				grabMouse(false);
			} else {
				glfwSetWindowShouldClose(window.window, 1);
			}
		}
		if (!mouseGrabbed) {
			if (glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS) {
				grabMouse(true);
				waitForRelease = true;
			}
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
		foreach (i; 0 .. hotbarSlots) {
			if (pressed(GLFW_KEY_1 + i)) hotbarIndex = i;
		}
		// wheel down selects the next slot to the right
		if (wheel != 0) hotbarIndex = (hotbarIndex + (wheel > 0 ? hotbarSlots - 1 : 1)) % hotbarSlots;
		if (pressed(GLFW_KEY_E)) {
			showInventory(true);
			return;
		}
		if (pressed(GLFW_KEY_V)) toggleAntiAliasing();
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
		bool middle = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_MIDDLE) == GLFW_PRESS;
		if (waitForRelease) {
			if (left || right) return;
			waitForRelease = false;
		}
		if (spawned && middle) {
			Vec3 look = forwardVector(yaw, pitch);
			RayHit hit = raycast(net.world, pos.x, pos.y + playerEye, pos.z, look.x, look.y, look.z, reach);
			if (hit.hit) pickBlock(net.world.getBlock(hit.x, hit.y, hit.z));
		}
		if (spawned && actionCooldown <= 0 && (left || right)) {
			Vec3 eye = Vec3(pos.x, pos.y + playerEye, pos.z);
			Vec3 dir = forwardVector(yaw, pitch);
			RayHit hit = raycast(net.world, eye.x, eye.y, eye.z, dir.x, dir.y, dir.z, reach);
			if (hit.hit) {
				if (left) {
					if (hit.y > 0) net.sendSetBlock(hit.x, hit.y, hit.z, Block.air);
					actionCooldown = 0.2f;
				} else if ((isLever(net.world.getBlock(hit.x, hit.y, hit.z)) || isDoor(net.world.getBlock(hit.x, hit.y, hit.z)))
						&& !window.getKey(GLFW_KEY_LEFT_SHIFT)) {
					net.sendInteract(hit.x, hit.y, hit.z);
					actionCooldown = 0.25f;
				} else {
					placeSelected(hit.px, hit.py, hit.pz, dir);
				}
			}
		}
	}

	bool blockIntersectsEntity(int bx, int by, int bz) {
		foreach (i; 0 .. net.entityCount) {
			RemoteEntity* e = &net.entities[i];
			const EntityType* type = &entityTypes[e.kind];
			if (bx + 1 > e.x - type.radius && bx < e.x + type.radius && by + 1 > e.y && by < e.y + type.height
					&& bz + 1 > e.z - type.radius && bz < e.z + type.radius) return true;
		}
		return false;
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
		bool controls = mouseGrabbed && !chatInput.open;
		if (controls) {
			if (window.getKey(GLFW_KEY_W)) forward += 1;
			if (window.getKey(GLFW_KEY_S)) forward -= 1;
			if (window.getKey(GLFW_KEY_D)) side += 1;
			if (window.getKey(GLFW_KEY_A)) side -= 1;
		}
		float speed = flying ? flySpeed : walkSpeed;
		if (controls && window.getKey(GLFW_KEY_LEFT_CONTROL)) speed *= 1.6f; // sprint
		bool swimming = !flying && isWater(pos.x, pos.y + 0.4f, pos.z);
		if (swimming) speed *= 0.6f;
		// movement on the ground plane
		float fx = -sinf(yaw), fz = -cosf(yaw);
		float rx = cosf(yaw), rz = -sinf(yaw);
		float dx = (fx * forward + rx * side) * speed * dt;
		float dz = (fz * forward + rz * side) * speed * dt;
		dx += knockX * dt;
		dz += knockZ * dt;
		float fade = expf(-5 * dt);
		knockX *= fade;
		knockZ *= fade;
		unstick();
		float dy;
		if (flying) {
			float up = 0;
			if (controls) {
				if (window.getKey(GLFW_KEY_SPACE)) up += 1;
				if (window.getKey(GLFW_KEY_LEFT_SHIFT)) up -= 1;
			}
			velocityY = 0;
			dy = up * speed * dt;
		} else if (swimming) {
			// sink slowly, space swims up, high enough to climb out at the shore
			velocityY -= gravity * 0.25f * dt;
			if (velocityY < -3) velocityY = -3;
			if (controls && window.getKey(GLFW_KEY_SPACE)) {
				velocityY = playerCollides(net.world, pos.x + dx * 4, pos.y, pos.z + dz * 4) ? jumpSpeed : 3.5f;
			}
			dy = velocityY * dt;
		} else {
			if (onGround && controls && window.getKey(GLFW_KEY_SPACE)) velocityY = jumpSpeed;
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

	bool isWater(float x, float y, float z) {
		return net.world.getBlock(cast(int) floorf(x), cast(int) floorf(y), cast(int) floorf(z)) == Block.water;
	}

	void dropMeshes(Chunk* c) {
		if (c.mesh !is null) renderer.destroyMesh(cast(GpuMesh*) c.mesh);
		if (c.waterMesh !is null) renderer.destroyMesh(cast(GpuMesh*) c.waterMesh);
		c.mesh = null;
		c.waterMesh = null;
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
			if (dist > renderDistance + 2) {
				if (c.mesh !is null || c.waterMesh !is null) {
					dropMeshes(c);
					c.meshDirty = true;
				}
				continue;
			}
			if (c.meshDirty && budget > 0) {
				budget--;
				meshChunk(net.world, c, lightEngine, meshBuilder, waterBuilder);
				dropMeshes(c);
				c.mesh = renderer.createMesh(meshBuilder.slice());
				c.waterMesh = renderer.createMesh(waterBuilder.slice());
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
		renderer.fogEnd = renderDistance * chunkSize + 4.0f; // hides where the world ends
		foreach (c; net.world.table) {
			if (c is null || (c.mesh is null && c.waterMesh is null)) continue;
			int dx = c.cx - pcx, dz = c.cz - pcz;
			if (dx < -renderDistance - 1 || dx > renderDistance + 1 || dz < -renderDistance - 1 || dz > renderDistance + 1) continue;
			if (!renderer.pathTracing) {
				renderer.shadowList.add(cast(GpuMesh*) c.mesh);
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
			renderer.opaqueList.add(cast(GpuMesh*) c.mesh);
			renderer.waterList.add(cast(GpuMesh*) c.waterMesh);
		}
		playerBuilder.clear();
		foreach (ref p; net.players) {
			int sky, glow;
			lightAt(p.x, p.y + 1, p.z, sky, glow);
			meshPlayer(playerBuilder, p.x, p.y, p.z, p.yaw, p.id, sky, glow);
		}
		// entities within the render distance
		float range = renderDistance * chunkSize;
		bool moving;
		foreach (i; 0 .. net.entityCount) {
			RemoteEntity* e = &net.entities[i];
			float ex = e.x - pos.x, ez = e.z - pos.z;
			if (ex * ex + ez * ez > range * range) continue;
			int sky, glow;
			lightAt(e.x, e.y + 1, e.z, sky, glow);
			meshEntity(playerBuilder, e.kind, e.look, e.x, e.y, e.z, e.yaw, e.phase, e.swing, sky, glow);
			moving = true;
		}
		renderer.setPlayers(playerBuilder.slice());

		Vec3 sun = sunDirection(net.time, dayLength);

		// the path tracer averages frames, keep the history short where lighting changes quickly
		if (net.worldChanged) changeTimer = 0.4f;
		net.worldChanged = false;
		changeTimer -= frameDelta;
		uint maxHistory = 64;
		if (net.players.length > 0 || moving) maxHistory = 16;
		if (changeTimer > 0) maxHistory = 6;
		bool reset = resetHistory;
		resetHistory = false;
		updateHud(w, h, camera);
		renderer.render(camera, sun, reset, maxHistory, net.time);
	}

	// the light of the voxel at a position (0..15)
	void lightAt(float x, float y, float z, ref int sky, ref int glow) {
		int px = cast(int) floorf(x), py = cast(int) floorf(y), pz = cast(int) floorf(z);
		sky = 15;
		glow = 0;
		Chunk* c = net.world.find(floorDiv(px, chunkSize), floorDiv(pz, chunkSize));
		if (c !is null && py >= 0 && py < chunkHeight) {
			ubyte l = c.light[blockIndex(floorMod(px, chunkSize), py, floorMod(pz, chunkSize))];
			sky = l >> 4;
			glow = l & 15;
		}
	}

	void updateHud(int width, int height, ref Camera camera) {
		HudState state;
		state.width = width;
		state.height = height;
		state.hotbar = hotbar[];
		state.hotbarIndex = hotbarIndex;
		state.inventory = inventoryOpen;
		state.mouseX = cursorX;
		state.mouseY = cursorY;
		state.flying = flying;
		state.chat = &net.chat;
		state.input = &chatInput;
		state.time = net.uptime;
		state.paused = !mouseGrabbed && !inventoryOpen;
		state.underwater = isWater(camera.pos.x, camera.pos.y, camera.pos.z);
		if (spawned) {
			// the same ray that breaking and placing uses
			RayHit hit = raycast(net.world, camera.pos.x, camera.pos.y, camera.pos.z, camera.forward.x, camera.forward.y, camera.forward.z, reach);
			if (hit.hit) {
				state.targetHit = true;
				state.target = net.world.getBlock(hit.x, hit.y, hit.z);
				state.targetX = hit.x;
				state.targetY = hit.y;
				state.targetZ = hit.z;
			}
		}
		hud.build(hudFont, state);
		renderer.setHud(hud.slice());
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
			blockNames[hotbar[hotbarIndex]].ptr, flying ? " | flying".ptr : "".ptr);
		glfwSetWindowTitle(window.window, title.ptr);
	}
}

int main() {
	App app;
	if (!app.start()) return 1;
	app.run();
	return 0;
}
