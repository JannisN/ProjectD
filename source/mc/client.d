module mc.client;

// Graphical client. Configure with environment variables:
//   MC_HOST (default localhost), MC_PORT (default 25565), MC_NAME (default player),
//   MC_RENDERER = raster | pathtrace (default raster), MC_NO_RT=1 (never use ray tracing), MC_VALIDATION=1,
//   MC_DISTANCE (render distance in chunks, 2 to 16, default 6, /distance changes it while playing),
//   MC_TIME (seconds, stops the sun there),
//   MC_TEXTURES = 8 | 16 | 128 (texels per block, default 16, /textures and T change it while playing)
// Controls: WASD move, mouse look, space jump (fly up), shift fly down, F toggle flying, left click break,
//   right click place (or use a lever or door, with shift place against it), middle click pick block,
//   1-9 / mouse wheel select in the hotbar, E inventory, enter chat, / command, V toggle anti aliasing,
//   T textures, Q drop (survival mode), shift get out of a minecart, G render scale, R switch rasterizer / path tracer
//   (survival mode with a gun: reload), F3 performance,
//   F4 what the passes of the path tracer write (shift: backwards), escape release mouse (twice: quit).
//   With a gun: left click shoots, right click aims. MC_PERF=file.csv writes the times of every frame
//
// Build (from source/, see mc/build.sh):
//   ldc2 -defaultlib= -debuglib= -preview=in -J../views -Jmc/shaders -Jmc/textures -I. -i mc/client.d object.d ... (libs)

import glfw3;
import glfw_vulkan_window;
import functions;
import utils;
import mc.world;
import mc.models : hasCollision;
import mc.items;
import mc.selection;
import mc.protocol;
import mc.net;
import mc.client_net;
import mc.entity;
import mc.particles;
import mc.guns;
import mc.gunplay;
import mc.mesh;
import mc.vmath;
import mc.render_thread;
import mc.lights : Light;
import mc.perf;
import mc.hud;
import mc.debug_view;
import mc.light;
import mc.chat;
import mc.commands;
import font;
import mc.config;
import core.stdc.stdlib : atof;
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
	RenderThread render; // has to be destroyed before the window
	RenderSettings settings;
	bool rtSupported;
	Perf perf;
	float[gameParts] spent = 0; // milliseconds for the frame that is being made
	float sinceFrame = 0;

	Vec3 pos; // feet
	float velocityY = 0;
	float yaw = 0, pitch = 0;
	bool onGround, flying, spawned;
	float stepUp = 0; // how far the camera is still below the eyes after a step
	ubyte[hotbarSlots] hotbar = [ // of the creative mode, items
		Block.grass, Block.stone, Block.planks, Block.torch, Block.wireOff, Block.leverOff,
		Block.railNorthSouth, Block.poweredRailNorthSouth, Item.minecart];
	int hotbarIndex = 2;
	int sentSlot = -1; // what the server knows
	ubyte sentItem;
	int carried = -1; // slot of the inventory whose contents hang on the cursor
	bool carryOne;
	// survival mode: the block that is being broken
	bool breaking;
	int breakX, breakY, breakZ;
	ubyte breakItem;
	float breakProgress = 0;
	Selection selection;
	bool inventoryOpen;
	bool mouseWasDown, rightWasDown; // in the inventory, to react to clicks only once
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
	char[200] captureFile = 0; // where the next picture is saved
	float stoppedTime = -1; // MC_TIME
	float titleTimer = 0;
	uint frames;
	VertexBuilder meshBuilder;
	VertexBuilder waterBuilder;
	LightEngine lightEngine;
	VertexBuilder playerBuilder;
	List!Light lamps; // of the chunk that is meshed
	MeshHandle[256] itemModels;
	MeshHandle cartModel;
	VertexBuilder heldBuilder;
	Particles particles;
	GunPlay guns;
	AsciiBitfont hudFont;
	Hud hud;
	ChatInput chatInput;

	@disable this(ref return scope App rhs);

	bool survival() const {
		return net.mode == GameMode.survival;
	}
	bool dead() const {
		return survival && net.health <= 0;
	}

	ubyte heldItem() const {
		return survival ? net.inventory.slots[hotbarIndex].item : hotbar[hotbarIndex];
	}

	void setTextures(uint which) {
		static immutable string[3] names = ["textures: 8 x 8", "textures: 16 x 16", "textures: 128 x 128"];
		settings.textures = which;
		resetHistory = true;
		note(names[which]);
	}

	float viewAngle() const {
		return fieldOfView / guns.zoom;
	}
	Camera eyeCamera() const {
		return makeCamera(Vec3(pos.x, pos.y + playerEye - stepUp, pos.z), yaw, pitch, viewAngle);
	}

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
		int texels = envInt("MC_TEXTURES", 16);
		settings.textures = texels <= 8 ? 0 : texels <= 16 ? 1 : 2;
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
		float scale = envInt("MC_SCALE", 100) / 100.0f;
		settings.scale = scale < 0.25f ? 0.25f : scale > 1 ? 1 : scale;
		settings.pathTracing = envString("MC_RENDERER", "raster") == "pathtrace";
		if (!render.renderer.initialize(window)) return false;
		rtSupported = render.renderer.rtSupported;
		if (settings.pathTracing && !rtSupported) {
			writeln("ray tracing is not supported by this device, using the rasterizer");
			settings.pathTracing = false;
		}
		writeln(settings.pathTracing ? "renderer: path tracing" : "renderer: rasterizer", rtSupported ? " (ray tracing available, press R to switch)" : "");
		auto clock = envString("MC_TIME", "");
		if (clock.length > 0) stoppedTime = cast(float) atof(clock.ptr);
		auto measurements = envString("MC_PERF", "");
		if (measurements.length > 0) recordPerf(measurements);
		glfwSetCharCallback(window.window, &charCallback);
		glfwSetKeyCallback(window.window, &keyCallback);
		glfwSetScrollCallback(window.window, &scrollCallback);
		grabMouse(true);
		// from here on only the render thread uses the renderer
		return render.start();
	}

	// writes the times of all frames into a file, null: stop
	void recordPerf(const(char)[] path) {
		char[300] text = 0;
		if (path.length == 0) {
			perf.stopRecording();
			int n = snprintf(text.ptr, text.length, "%u frames written", perf.recorded);
			note(text[0 .. n]);
			return;
		}
		char[200] name = 0;
		if (path.length >= name.length) return;
		name[0 .. path.length] = path;
		bool ok = perf.record(name.ptr);
		int n = snprintf(text.ptr, text.length, ok ? "measuring every frame into %s, /perf again to stop".ptr : "cannot write %s".ptr, name.ptr);
		note(text[0 .. n]);
		if (!ok) writeln(text[0 .. n]);
	}

	void grabMouse(bool grab) {
		mouseGrabbed = grab;
		haveMouse = false;
		glfwSetInputMode(window.window, GLFW_CURSOR, grab ? GLFW_CURSOR_DISABLED : GLFW_CURSOR_NORMAL);
	}

	void run() {
		Timer timer;
		Stopwatch watch;
		timer.update();
		watch.start();
		while (!events.closed && !window.shouldClose()) {
			// Sleeps until the render thread has taken the last frame. It goes on without that after a moment, so
			// that the game stays responsive while the gpu needs long for a frame
			render.sleep(0.005);
			watch.lap();
			window.update();
			float dt = cast(float) timer.update();
			if (dt > 0.1f) dt = 0.1f;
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
				particles.explosion(net.explosionX, net.explosionY, net.explosionZ);
				knockBack(net.explosionX, net.explosionY, net.explosionZ);
			}
			net.animateEntities(dt);
			spent[CpuPart.network] += watch.lap();
			foreach (ref b; net.breaks[0 .. net.breakCount]) particles.burst(b.x, b.y, b.z, b.block);
			net.breakCount = 0;
			foreach (ref d; net.deaths[0 .. net.deathCount]) particles.puff(d.x, d.y, d.z);
			net.deathCount = 0;
			knockX += net.knockX;
			knockZ += net.knockZ;
			if (net.knockY != 0 && !flying) velocityY = net.knockY;
			net.knockX = net.knockY = net.knockZ = 0;
			if (survival) flying = false;
			particles.update(net.world, dt);
			guns.update(net, dead ? 0 : heldItem(), hotbarIndex, dt, pitch);
			Camera eyes = eyeCamera();
			guns.show(net, particles, eyes);
			handleInput(dt);
			if (spawned) {
				updatePhysics(dt);
				sendTimer += dt;
				if (sendTimer >= 0.05f) {
					sendTimer = 0;
					net.sendPosition(pos.x, pos.y, pos.z, yaw, pitch);
				}
			}
			spent[CpuPart.game] += watch.lap();
			updateMeshes();
			spent[CpuPart.meshing] += watch.lap();
			sinceFrame += dt;
			// a frame that still waits is replaced when it is old
			if (render.wantsFrame() || sinceFrame > 0.008f) draw(watch);
			frames += render.fetch(perf);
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
			if (cmd.name == "textures") {
				if (cmd.count == 1 && cmd.args[0] == "8") setTextures(0);
				else if (cmd.count == 1 && cmd.args[0] == "16") setTextures(1);
				else if (cmd.count == 1 && (cmd.args[0] == "128" || cmd.args[0] == "high")) setTextures(2);
				else note("usage: /textures <8|16|128>, texels per block");
				return;
			}
			if (cmd.name == "fly") {
				if (survival) {
					note("no flying in the survival mode");
					return;
				}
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
					settings.scale = percent / 100;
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
				else if (pathTracing && !rtSupported) note("this device cannot ray trace");
				else {
					settings.pathTracing = pathTracing;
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
			if (cmd.name == "perf") {
				if (perf.recording) recordPerf(null);
				else recordPerf(cmd.count > 0 ? cmd.args[0] : "perf.csv");
				return;
			}
			if (cmd.name == "capture") {
				if (cmd.count != 1 || cmd.args[0].length >= captureFile.length) {
					note("usage: /capture <file.pfm>, saves the scene with its full brightness");
					return;
				}
				captureFile = 0;
				captureFile[0 .. cmd.args[0].length] = cmd.args[0];
				return;
			}
			if (cmd.name == "reference") {
				setReference(cmd);
				return;
			}
			if (cmd.name == "tracing") {
				switchFeature(cmd.count > 0 ? cmd.args[0] : null);
				return;
			}
			if (cmd.name == "debug") {
				setDebugView(cmd);
				return;
			}
			if (cmd.name == "clear") {
				net.chat.clear();
				return;
			}
			if (cmd.name == "help") note("/fly  /aa  /scale <25-100>  /distance <2-16>  /textures <8|16|128>  /renderer raster|pathtrace  /perf [file]  /tracing  /debug  /reference  /capture  /clear");
		}
		net.sendChat(line);
	}

	// /reference <samples> [bounces] [file.pfm] [chance]: averages that many paths per pixel, without a cache or filters
	void setReference(ref const Command cmd) {
		Reference r;
		float samples = 0, bounces = r.bounces;
		bool ok = cmd.count == 0 || (parseNumber(cmd.args[0], samples) && samples >= 0 && samples < 1e7f);
		if (cmd.count > 1 && !(parseNumber(cmd.args[1], bounces) && bounces >= 0 && bounces <= 32)) ok = false;
		if (cmd.count > 2 && cmd.args[2].length >= r.file.length) ok = false;
		if (!ok) {
			note("usage: /reference <paths per pixel> [bounces] [file.pfm] [chance], /reference: back to normal");
			return;
		}
		r.samples = cast(uint) samples;
		r.bounces = cast(uint) bounces;
		if (cmd.count > 2) r.file[0 .. cmd.args[2].length] = cmd.args[2];
		r.byChance = cmd.count > 3 && cmd.args[3] == "chance";
		settings.reference = r;
		if (r.samples > 0 && !settings.pathTracing) note("only for the path tracer");
		resetHistory = true;
	}

	// /tracing <name>: turns a part of the path tracer on or off
	void switchFeature(const(char)[] name) {
		static immutable string[7] names = ["lamps", "temporal", "spatial", "cache", "changes", "bluenoise", "variance"];
		char[200] text = 0;
		int n = snprintf(text.ptr, text.length, "/tracing <part>:");
		foreach (i, known; names) {
			if (name == known) {
				settings.features ^= 1 << i;
				resetHistory = true;
			}
			n += snprintf(text.ptr + n, text.length - n, " %s %s ", known.ptr, (settings.features >> i & 1) ? "on".ptr : "off".ptr);
		}
		note(text[0 .. n]);
	}

	// /debug <view>: shows what a pass of the path tracer writes
	void setDebugView(ref const Command cmd) {
		float brightness = 1;
		uint view = debugOff;
		bool ok = cmd.count > 0;
		if (ok && cmd.args[0] == "all") {
			view = debugOverview;
		} else if (ok && cmd.args[0] != "off") {
			int i = findDebugView(cmd.args[0]);
			if (i < 0) ok = false;
			else view = firstDebugView + i;
		}
		if (cmd.count > 1 && !(parseNumber(cmd.args[1], brightness) && brightness > 0)) ok = false;
		if (!ok) {
			note("usage: /debug all | off | <view> [brightness], or F4 and shift + F4. The views:");
			char[200] line = 0;
			int n = 0;
			foreach (i; 0 .. debugViews.length) {
				if (n + debugViews[i].name.length + 2 > 120) {
					note(line[0 .. n]);
					n = 0;
				}
				n += snprintf(line.ptr + n, line.length - n, "%s  ", debugViews[i].name.ptr);
			}
			note(line[0 .. n]);
			return;
		}
		settings.debugView = view;
		settings.debugBrightness = brightness;
		if (view != debugOff) checkDebugView();
	}

	void checkDebugView() {
		if (!settings.pathTracing) note("the debug views are only for the path tracer");
		else if (settings.reference.samples > 0) note("/reference is shown until it is turned off");
	}

	// the view that is on the screen
	uint shownDebugView() const {
		return settings.pathTracing && settings.reference.samples == 0 ? settings.debugView : debugOff;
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
		settings.antiAliasing = !settings.antiAliasing;
		note(settings.antiAliasing ? "anti aliasing on" : "anti aliasing off");
	}

	// opens and closes the block selection
	void showInventory(bool show) {
		inventoryOpen = show;
		grabMouse(!show);
		if (show) {
			int w, h;
			glfwGetWindowSize(window.window, &w, &h);
			glfwSetCursorPos(window.window, w / 2, h / 2);
			mouseWasDown = rightWasDown = true;
			carried = -1;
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
		UiLayout ui = UiLayout(fw, fh, survival);
		if (survival) {
			handleSurvivalInventory(ui);
			return;
		}
		int item = ui.itemAt(cursorX, cursorY);
		foreach (i; 0 .. hotbarSlots) {
			if (!pressed(GLFW_KEY_1 + i)) continue;
			hotbarIndex = i;
			if (item >= 0) hotbar[i] = creativeItems[item];
		}
		bool down = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS;
		if (down && !mouseWasDown) {
			int slot = ui.hotbarSlotAt(cursorX, cursorY);
			if (slot >= 0) hotbarIndex = slot;
			if (item >= 0) hotbar[hotbarIndex] = creativeItems[item];
		}
		mouseWasDown = down;
	}

	// Left click takes a stack and puts it somewhere else, right click does the same with one piece. The server
	// is told when it is put down
	void handleSurvivalInventory(ref const UiLayout ui) {
		int slot = ui.slotAt(cursorX, cursorY), recipe = ui.recipeAt(cursorX, cursorY);
		if (carried >= 0 && net.inventory.slots[carried].item == 0) carried = -1;
		foreach (i; 0 .. hotbarSlots) {
			if (pressed(GLFW_KEY_1 + i) && slot >= 0 && carried < 0) net.sendMoveSlot(slot, i, false);
		}
		if (pressed(GLFW_KEY_Q) && slot >= 0) net.sendDropItem(slot, window.getKey(GLFW_KEY_LEFT_CONTROL));
		bool left = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS;
		bool right = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_RIGHT) == GLFW_PRESS;
		bool leftClick = left && !mouseWasDown, rightClick = right && !rightWasDown;
		mouseWasDown = left;
		rightWasDown = right;
		if (!leftClick && !rightClick) return;
		if (carried >= 0) {
			if (slot < 0) {
				// outside: throw it away, unless it is a click onto a recipe
				if (recipe < 0 && cursorY < ui.gridTop - ui.slot) net.sendDropItem(carried, !carryOne && leftClick);
				carried = -1;
				return;
			}
			if (slot != carried) net.sendMoveSlot(carried, slot, carryOne || rightClick);
			// one by one with the right button, as long as there is something left
			if (!rightClick || slot == carried || net.inventory.slots[carried].item == 0) carried = -1;
		} else if (recipe >= 0) {
			net.sendCraft(recipe);
		} else if (slot >= 0 && net.inventory.slots[slot].item != 0) {
			carried = slot;
			carryOne = rightClick;
		}
	}

	// takes the block that is looked at into the hand
	void pickBlock(ubyte block) {
		if (survival) {
			ubyte wanted = itemOfBlock(block);
			foreach (i; 0 .. hotbarSlots) {
				if (wanted != 0 && net.inventory.slots[i].item == wanted) hotbarIndex = i;
			}
			return;
		}
		if (!isFluid(block)) block = itemOfBlock(block);
		foreach (i; 0 .. hotbarSlots) {
			if (hotbar[i] == block) {
				hotbarIndex = i;
				return;
			}
		}
		foreach (item; creativeItems) {
			if (item == block) hotbar[hotbarIndex] = block;
		}
	}

	// at the wall in front of the player, or at any other. False if there is none
	bool hangLadder(int x, int y, int z, ref ubyte block) {
		int first = sideOf(block);
		foreach (i; 0 .. 4) {
			block = withSide(block, (first + i) & 3);
			if (ladderFits(net.world, x, y, z, block)) return true;
		}
		return false;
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
		if (isRail(block)) return cast(ubyte) (block + (ax > az ? 1 : 0)); // straight, the server connects it to others
		int direction = az >= ax ? (look.z < 0 ? 0 : 2) : (look.x > 0 ? 1 : 3);
		if (isLadder(block) || isStairs(block) || isBed(block)) return withSide(block, direction); // stairs and beds lead away from the player
		if (block == Block.doorSouth) {
			return makeDoor((direction + 2) & 3, false, false);
		}
		return block;
	}

	void placeSelected(int x, int y, int z, Vec3 look) {
		if (y < 0 || y >= chunkHeight || !isReplaceable(net.world.getBlock(x, y, z))) return; // only into air, water or grass
		ubyte block = oriented(heldItem(), look);
		if (isLadder(block) && !hangLadder(x, y, z, block)) return;
		if (hasCollision(block) && (blockIntersectsPlayer(x, y, z) || blockIntersectsEntity(x, y, z))) return;
		if (needsGround(block) && !carries(net.world.getBlock(x, y - 1, z), block)) return; // stands on something
		if (isDoor(block)) {
			// needs room for the upper half
			if (y + 1 >= chunkHeight) return;
			ubyte above = net.world.getBlock(x, y + 1, z);
			if (!isReplaceable(above) || blockIntersectsPlayer(x, y + 1, z)) return;
		}
		if (isBed(block)) {
			// needs room for the head
			const int[2] step = sideSteps[bedPartner(block)];
			if (!isReplaceable(net.world.getBlock(x + step[0], y, z + step[1])) || !hasCollision(net.world.getBlock(x + step[0], y - 1, z + step[1]))
					|| blockIntersectsPlayer(x + step[0], y, z + step[1])) return;
		}
		net.sendSetBlock(x, y, z, block);
		if (survival) net.inventory.take(hotbarIndex, 1); // the server will say the same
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
		if (chatInput.open || inventoryOpen || !mouseGrabbed || dead) guns.aimTowards(false, dt);
		if (handleChat()) return;
		if (dead) {
			if (inventoryOpen) showInventory(false);
			breakProgress = 0;
			breaking = false;
			bool click = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS;
			bool clicked = click && !mouseWasDown;
			mouseWasDown = click;
			if (pressed(GLFW_KEY_SPACE) || (clicked && mouseGrabbed && !waitForRelease)) {
				net.sendRespawn();
				waitForRelease = true;
			}
		} else if (inventoryOpen) {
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
			float turn = mouseSensitivity / guns.zoom;
			yaw -= cast(float) (mx - lastMouseX) * turn;
			pitch -= cast(float) (my - lastMouseY) * turn;
			if (pitch > 1.55f) pitch = 1.55f;
			if (pitch < -1.55f) pitch = -1.55f;
		}
		lastMouseX = mx;
		lastMouseY = my;
		haveMouse = true;

		if (pressed(GLFW_KEY_F3)) perf.visible = !perf.visible;
		if (pressed(GLFW_KEY_F4)) {
			bool back = window.getKey(GLFW_KEY_LEFT_SHIFT);
			settings.debugView = (settings.debugView + (back ? debugViewCount - 1 : 1)) % debugViewCount;
			if (settings.debugView != debugOff) checkDebugView();
		}
		if (dead) return;
		if (pressed(GLFW_KEY_F)) {
			if (survival) note("no flying in the survival mode");
			else flying = !flying;
		}
		if (pressed(GLFW_KEY_T)) setTextures((settings.textures + 1) % 3);
		if (pressed(GLFW_KEY_Q) && survival) net.sendDropItem(hotbarIndex, window.getKey(GLFW_KEY_LEFT_CONTROL));
		if (net.riding != 0 && pressed(GLFW_KEY_LEFT_SHIFT)) net.sendInteractEntity(0);
		bool r = pressed(GLFW_KEY_R);
		if (r && survival && isGun(heldItem())) {
			guns.reload(net, hotbarIndex);
		} else if (r && rtSupported) {
			settings.pathTracing = !settings.pathTracing;
			resetHistory = true;
			writeln(settings.pathTracing ? "renderer: path tracing" : "renderer: rasterizer");
		}
		foreach (i; 0 .. hotbarSlots) {
			if (pressed(GLFW_KEY_1 + i)) hotbarIndex = i;
		}
		// wheel down selects the next slot to the right
		if (wheel != 0) hotbarIndex = (hotbarIndex + (wheel > 0 ? hotbarSlots - 1 : 1)) % hotbarSlots;
		tellSlot();
		if (pressed(GLFW_KEY_E)) {
			showInventory(true);
			return;
		}
		if (pressed(GLFW_KEY_V)) toggleAntiAliasing();
		if (pressed(GLFW_KEY_G)) {
			// resolution of the scene: 100%, 75%, 50%
			float s = settings.scale;
			settings.scale = s > 0.9f ? 0.75f : (s > 0.6f ? 0.5f : 1.0f);
			resetHistory = true;
			writeln("render scale: ", cast(int) (settings.scale * 100), "%");
		}

		actionCooldown -= dt;
		bool left = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS;
		bool right = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_RIGHT) == GLFW_PRESS;
		bool middle = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_MIDDLE) == GLFW_PRESS;
		if (waitForRelease) {
			if (left || right) {
				guns.aimTowards(false, dt);
				return;
			}
			waitForRelease = false;
		}
		if (spawned && middle) {
			Vec3 look = forwardVector(yaw, pitch);
			RayHit hit = raycast(net.world, pos.x, pos.y + playerEye, pos.z, look.x, look.y, look.z, reach);
			if (hit.hit) pickBlock(net.world.getBlock(hit.x, hit.y, hit.z));
		}
		if (isGun(heldItem())) {
			if (spawned) handleGun(left, right, dt);
			return;
		}
		guns.aimTowards(false, dt);
		if (!left) breaking = false;
		if (!breaking) breakProgress = 0;
		if (!spawned || !(left || right)) return;
		Vec3 eye = Vec3(pos.x, pos.y + playerEye, pos.z);
		Vec3 dir = forwardVector(yaw, pitch);
		RayHit hit = raycast(net.world, eye.x, eye.y, eye.z, dir.x, dir.y, dir.z, reach);
		// an entity in front of the block
		uint id;
		bool entity = entityHit(eye, dir, hit.hit ? hit.distance : reach, id);
		if (left) {
			if (entity) {
				breaking = false;
				if (actionCooldown <= 0) {
					net.sendHitEntity(id);
					actionCooldown = 0.35f;
				}
			} else if (!hit.hit) {
				breaking = false;
			} else if (survival) {
				breakBlock(hit, dt);
			} else if (actionCooldown <= 0) {
				if (hit.y > 0) net.sendSetBlock(hit.x, hit.y, hit.z, Block.air);
				actionCooldown = 0.2f;
			}
		} else if (actionCooldown <= 0) {
			use(hit, entity, id, dir);
		}
	}

	void tellSlot() {
		// in the creative mode only the client knows what is in the hotbar
		ubyte item = survival ? 0 : heldItem();
		if (hotbarIndex == sentSlot && item == sentItem) return;
		sentSlot = hotbarIndex;
		sentItem = item;
		net.sendSelectSlot(hotbarIndex, item);
	}

	// with a gun in the hand: left shoots, right aims, unless there is something to use in front of the player
	void handleGun(bool left, bool right, float dt) {
		Camera eyes = eyeCamera();
		breaking = false;
		breakProgress = 0;
		if (right && guns.aim == 0 && actionCooldown <= 0) {
			RayHit hit = raycast(net.world, eyes.pos.x, eyes.pos.y, eyes.pos.z, eyes.forward.x, eyes.forward.y, eyes.forward.z, reach);
			uint id;
			bool entity = entityHit(eyes.pos, eyes.forward, hit.hit ? hit.distance : reach, id);
			RemoteEntity* e = entity ? net.findEntity(id) : null;
			ubyte block = hit.hit && !entity ? net.world.getBlock(hit.x, hit.y, hit.z) : 0;
			bool usable = (e !is null && e.kind == EntityKind.minecart && net.riding == 0) || isLever(block) || isDoor(block) || isBed(block)
				|| (survival && (block == Block.craftingTable || block == Block.furnace || block == Block.treasureChest));
			if (usable) {
				use(hit, entity, id, eyes.forward);
				waitForRelease = true; // it does not aim afterwards
				return;
			}
		}
		guns.aimTowards(right && !waitForRelease, dt);
		// the server has to know where the shot starts
		if (left) net.sendPosition(pos.x, pos.y, pos.z, yaw, pitch);
		guns.trigger(net, left && !waitForRelease, survival, hotbarIndex, eyes.forward, dt);
	}

	// survival mode: it takes some time, the server checks that
	void breakBlock(ref const RayHit hit, float dt) {
		if (actionCooldown > 0 || hit.y <= 0) return;
		if (!breaking || hit.x != breakX || hit.y != breakY || hit.z != breakZ || heldItem() != breakItem) {
			breaking = true;
			breakX = hit.x;
			breakY = hit.y;
			breakZ = hit.z;
			breakItem = heldItem();
			breakProgress = 0;
			net.sendStartBreak(hit.x, hit.y, hit.z);
		}
		float needed = breakTime(net.world.getBlock(hit.x, hit.y, hit.z), breakItem);
		breakProgress += needed <= 0 ? 1 : dt / needed;
		if (breakProgress < 1) return;
		net.sendSetBlock(hit.x, hit.y, hit.z, Block.air);
		breaking = false;
		breakProgress = 0;
		actionCooldown = needed <= 0 ? 0.2f : 0.1f;
	}

	// right click
	void use(ref const RayHit hit, bool entity, uint id, Vec3 dir) {
		ubyte held = heldItem();
		if (entity && net.riding == 0) {
			RemoteEntity* e = net.findEntity(id);
			if (e !is null && e.kind == EntityKind.minecart) {
				net.sendInteractEntity(id);
				actionCooldown = 0.4f;
				return;
			}
		}
		if (survival && foodValue(held) > 0 && (net.food < 20 || (healingOf(held) > 0 && net.health < 20))) {
			net.sendUseItem(held, 0, 0, 0);
			actionCooldown = 0.8f;
			return;
		}
		if (held == Item.bucket) {
			// the ray to blocks goes through water
			Vec3 eye = Vec3(pos.x, pos.y + playerEye, pos.z);
			RayHit fluid = raycast(net.world, eye.x, eye.y, eye.z, dir.x, dir.y, dir.z, reach, true);
			if (fluid.hit && isFluid(net.world.getBlock(fluid.x, fluid.y, fluid.z))) {
				net.sendUseItem(held, fluid.x, fluid.y, fluid.z);
				actionCooldown = 0.4f;
				return;
			}
		}
		if (held == Block.lilyPad) {
			// goes onto the water, which the other ray does not meet
			Vec3 eye = Vec3(pos.x, pos.y + playerEye, pos.z);
			RayHit fluid = raycast(net.world, eye.x, eye.y, eye.z, dir.x, dir.y, dir.z, reach, true);
			if (fluid.hit && net.world.getBlock(fluid.x, fluid.y, fluid.z) == Block.water) placeSelected(fluid.x, fluid.y + 1, fluid.z, dir);
			return;
		}
		// (a door or bed in front of the player is used first)
		ubyte front = hit.hit ? net.world.getBlock(hit.x, hit.y, hit.z) : 0;
		bool usable = isLever(front) || isDoor(front) || isBed(front) || (survival && (front == Block.treasureChest || front == Block.craftingTable || front == Block.furnace));
		if ((held == Item.bow || isArmor(held)) && !usable) {
			// the server shoots into the direction that it knows
			if (held == Item.bow) net.sendPosition(pos.x, pos.y, pos.z, yaw, pitch);
			if (held == Item.bow || survival) net.sendUseItem(held, 0, 0, 0);
			actionCooldown = held == Item.bow ? bowInterval : 0.4f;
			return;
		}
		if (!hit.hit) return;
		ubyte block = net.world.getBlock(hit.x, hit.y, hit.z);
		bool shift = window.getKey(GLFW_KEY_LEFT_SHIFT);
		if ((isLever(block) || isDoor(block) || isBed(block) || (survival && block == Block.treasureChest)) && !shift) {
			net.sendInteract(hit.x, hit.y, hit.z);
			actionCooldown = 0.25f;
		} else if (survival && (block == Block.craftingTable || block == Block.furnace) && !shift) {
			showInventory(true);
		} else if (held == Item.minecart) {
			if (isRail(block)) net.sendUseItem(held, hit.x, hit.y, hit.z);
			actionCooldown = 0.4f;
		} else if (held == Item.hoe || held == Item.seeds || held == Item.bone) {
			net.sendUseItem(held, hit.x, hit.y, hit.z);
			actionCooldown = 0.25f;
		} else if (held == Item.waterBucket || held == Item.lavaBucket) {
			if (isReplaceable(block)) net.sendUseItem(held, hit.x, hit.y, hit.z);
			else net.sendUseItem(held, hit.px, hit.py, hit.pz);
			actionCooldown = 0.4f;
		} else if (isItem(held) && isBlockItem(held)) {
			// tall grass makes room
			if (isReplaceable(block)) placeSelected(hit.x, hit.y, hit.z, dir);
			else placeSelected(hit.px, hit.py, hit.pz, dir);
		}
	}

	// the nearest entity that the ray meets before maxDistance
	bool entityHit(Vec3 o, Vec3 d, float maxDistance, ref uint id) {
		float best = maxDistance;
		bool found;
		foreach (i; 0 .. net.entityCount) {
			RemoteEntity* e = &net.entities[i];
			if (e.kind == EntityKind.item || e.kind == EntityKind.arrow || e.id == net.riding) continue;
			const EntityType* type = &entityTypes[e.kind];
			float[3] origin = [o.x, o.y, o.z], direction = [d.x, d.y, d.z];
			float[3] lo = [e.x - type.radius, e.y, e.z - type.radius], hi = [e.x + type.radius, e.y + type.height, e.z + type.radius];
			float near = 0, far = best;
			foreach (k; 0 .. 3) {
				float inverse = 1 / (fabsf(direction[k]) < 1e-6f ? 1e-6f : direction[k]);
				float a = (lo[k] - origin[k]) * inverse, b = (hi[k] - origin[k]) * inverse;
				if (a > b) {
					float swap = a;
					a = b;
					b = swap;
				}
				if (a > near) near = a;
				if (b < far) far = b;
			}
			if (near > far) continue;
			best = near;
			id = e.id;
			found = true;
		}
		return found;
	}

	bool blockIntersectsEntity(int bx, int by, int bz) {
		foreach (i; 0 .. net.entityCount) {
			RemoteEntity* e = &net.entities[i];
			if (e.kind == EntityKind.item || e.kind == EntityKind.arrow) continue;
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

	float sentSteer = 0;

	// in a minecart: the server moves it, the camera follows
	void ride(bool controls) {
		float steer = 0;
		if (controls && window.getKey(GLFW_KEY_W)) steer += 1;
		if (controls && window.getKey(GLFW_KEY_S)) steer -= 1;
		if (steer != sentSteer) net.sendSteer(steer);
		sentSteer = steer;
		RemoteEntity* cart = net.findEntity(net.riding);
		if (cart !is null) pos = Vec3(cart.x, cart.y + riderOffset, cart.z);
		velocityY = knockX = knockZ = 0;
		flying = false;
		onGround = true;
	}

	void updatePhysics(float dt) {
		// wait until the ground below the player has arrived
		if (net.world.find(floorDiv(cast(int) floorf(pos.x), chunkSize), floorDiv(cast(int) floorf(pos.z), chunkSize)) is null) return;
		float forward = 0, side = 0;
		bool controls = mouseGrabbed && !chatInput.open && !dead;
		if (net.riding != 0) {
			ride(controls);
			return;
		}
		sentSteer = 0;
		if (controls) {
			if (window.getKey(GLFW_KEY_W)) forward += 1;
			if (window.getKey(GLFW_KEY_S)) forward -= 1;
			if (window.getKey(GLFW_KEY_D)) side += 1;
			if (window.getKey(GLFW_KEY_A)) side -= 1;
		}
		float speed = flying ? flySpeed : walkSpeed;
		if (controls && window.getKey(GLFW_KEY_LEFT_CONTROL) && !(survival && net.food <= 6)) speed *= 1.6f; // sprint
		bool swimming = !flying && isFluid(blockAt(pos.x, pos.y + 0.4f, pos.z));
		if (swimming) speed *= blockAt(pos.x, pos.y + 0.4f, pos.z) == Block.lava ? 0.35f : 0.6f;
		if (!flying && (blockAt(pos.x, pos.y + 0.1f, pos.z) == Block.cobweb || blockAt(pos.x, pos.y + 1.2f, pos.z) == Block.cobweb)) {
			speed *= 0.2f;
			if (velocityY < -1.5f) velocityY = -1.5f;
		}
		bool climbing = !flying && !swimming && (isLadder(blockAt(pos.x, pos.y, pos.z)) || isLadder(blockAt(pos.x, pos.y + 0.5f, pos.z)));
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
		} else if (climbing) {
			// up with space or by walking against the wall, shift holds on
			bool up = controls && (window.getKey(GLFW_KEY_SPACE) || (forward > 0 && playerCollides(net.world, pos.x + fx * 0.15f, pos.y, pos.z + fz * 0.15f)));
			if (up) velocityY = 3.2f;
			else if (controls && window.getKey(GLFW_KEY_LEFT_SHIFT)) velocityY = 0;
			else velocityY = velocityY < -2.5f || velocityY > 0 ? -2.5f : velocityY - gravity * 0.5f * dt;
			dy = velocityY * dt;
		} else {
			if (onGround && controls && window.getKey(GLFW_KEY_SPACE)) velocityY = jumpSpeed;
			velocityY -= gravity * dt;
			if (velocityY < -50) velocityY = -50;
			dy = velocityY * dt;
		}
		bool ground;
		float before = pos.y;
		moveWithCollision(net.world, pos.x, pos.y, pos.z, dx, dy, dz, ground);
		// the camera follows smoothly onto a step
		if (!flying && pos.y - before > (dy > 0 ? dy : 0) + 0.3f) stepUp += pos.y - before;
		stepUp *= expf(-14 * dt);
		if (!flying) {
			onGround = ground;
			if (ground || (dy > 0 && playerCollides(net.world, pos.x, pos.y + dy, pos.z))) velocityY = 0;
		}
		if (pos.y < -30 && !survival) { // (there it is deadly)
			pos = Vec3(net.spawnX, net.spawnY, net.spawnZ);
			velocityY = 0;
		}
	}

	ubyte blockAt(float x, float y, float z) {
		return net.world.getBlock(cast(int) floorf(x), cast(int) floorf(y), cast(int) floorf(z));
	}

	// chunks remember the numbers of their meshes
	static MeshHandle handleOf(const(void)* mesh) {
		return cast(MeshHandle) cast(size_t) mesh;
	}

	void dropMeshes(Chunk* c) {
		render.destroyMesh(handleOf(c.mesh));
		render.destroyMesh(handleOf(c.waterMesh));
		c.mesh = null;
		c.waterMesh = null;
	}

	// rebuilds the meshes of changed chunks and drops the ones that are far away
	void updateMeshes() {
		int pcx = floorDiv(cast(int) floorf(pos.x), chunkSize);
		int pcz = floorDiv(cast(int) floorf(pos.z), chunkSize);
		int budget = render.backlog() > 24 ? 0 : 3; // (the render thread first has to upload the others)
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
				meshChunk(net.world, c, lightEngine, meshBuilder, waterBuilder, lamps);
				dropMeshes(c);
				c.mesh = cast(void*) cast(size_t) render.createChunk(meshBuilder.slice(), lamps.slice(), c.cx, c.cz, c.blocksChanged);
				c.blocksChanged = false;
				c.waterMesh = cast(void*) cast(size_t) render.createMesh(waterBuilder.slice());
				c.meshDirty = false;
			}
		}
	}

	// Makes the mesh when it is needed for the first time, null: does not exist
	MeshHandle modelOf(ubyte kind, uint look) {
		MeshHandle* m = kind == EntityKind.minecart ? &cartModel : &itemModels[look & 255];
		if (*m == 0) {
			meshBuilder.clear();
			meshEntity(meshBuilder, kind, look, 0, 0, 0, 0, 0, 0, 0, 15, 0);
			*m = render.createMesh(meshBuilder.slice());
		}
		return *m;
	}

	// the same as meshEntity, but the vertices stay on the gpu
	void addModel(ref Frame frame, ref const RemoteEntity e, float y, float yaw, float pitch, int sky, int glow) {
		Model m;
		m.mesh = modelOf(e.kind, e.look);
		if (m.mesh == 0) return;
		m.id = movingId(MovingKind.entity, e.id);
		float s = sinf(yaw), c = cosf(yaw), sp = sinf(pitch), cp = cosf(pitch);
		m.place[0] = [c, s * sp, s * cp, e.x];
		m.place[1] = [0, cp, -sp, y];
		m.place[2] = [-s, c * sp, c * cp, e.z];
		m.light = (sky * 65535 / 15) | (glow * 65535 / 15) << 16;
		m.hurt = e.hurt > 0;
		frame.models.add(m);
	}

	// describes what is visible and gives it to the render thread
	void draw(ref Stopwatch watch) {
		int pcx = floorDiv(cast(int) floorf(pos.x), chunkSize);
		int pcz = floorDiv(cast(int) floorf(pos.z), chunkSize);
		int w, h;
		glfwGetFramebufferSize(window.window, &w, &h);
		if (w <= 0 || h <= 0) {
			sinceFrame = 0;
			return; // minimized
		}
		Frame* frame = render.frame();
		frame.width = w;
		frame.height = h;
		frame.settings = settings;
		Camera camera = eyeCamera();
		// view frustum
		float aspect = cast(float) w / cast(float) h;
		float tanV = tanf(camera.fov * 0.5f), tanH = tanV * aspect;
		Vec3[4] planes;
		planes[0] = normalize(add(camera.right, mul(camera.forward, tanH)));
		planes[1] = normalize(add(mul(camera.right, -1), mul(camera.forward, tanH)));
		planes[2] = normalize(add(camera.up, mul(camera.forward, tanV)));
		planes[3] = normalize(add(mul(camera.up, -1), mul(camera.forward, tanV)));
		frame.opaque.clear();
		frame.water.clear();
		frame.around.clear();
		frame.ranges.clear();
		frame.models.clear();
		frame.fogEnd = renderDistance * chunkSize + 4.0f; // hides where the world ends
		// from near to far, so that most of what is hidden does not have to be shaded
		int size = renderDistance + 1;
		foreach (ring; 0 .. size + 1) {
			foreach (dz; -ring .. ring + 1) {
				bool side = dz == -ring || dz == ring;
				for (int dx = -ring; dx <= ring; dx += side || ring == 0 ? 1 : 2 * ring) {
					Chunk* c = net.world.find(pcx + dx, pcz + dz);
					if (c is null || (c.mesh is null && c.waterMesh is null)) continue;
					if (c.mesh !is null) frame.around.add(handleOf(c.mesh));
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
					if (c.mesh !is null) frame.opaque.add(handleOf(c.mesh));
					if (c.waterMesh !is null) frame.water.add(handleOf(c.waterMesh));
				}
			}
		}
		playerBuilder.clear();
		foreach (ref p; net.players) {
			int sky, glow;
			lightAt(p.x, p.y + 1, p.z, sky, glow);
			size_t first = playerBuilder.length;
			meshPlayer(playerBuilder, p.x, p.y, p.z, p.yaw, p.id, sky, glow, sitsInCart(p), p.item, p.pitch, guns.flashes(p.id));
			frame.ranges.add(MovingRange(movingId(MovingKind.player, p.id), cast(uint) first, cast(uint) (playerBuilder.length - first)));
		}
		// entities within the render distance
		float range = renderDistance * chunkSize;
		foreach (i; 0 .. net.entityCount) {
			RemoteEntity* e = &net.entities[i];
			float ex = e.x - pos.x, ez = e.z - pos.z;
			if (ex * ex + ez * ez > range * range) continue;
			int sky, glow;
			lightAt(e.x, e.y + (e.kind == EntityKind.arrow ? 0 : 1), e.z, sky, glow);
			if (e.kind == EntityKind.item) {
				// floats and turns, only close by
				if (ex * ex + ez * ez > 32 * 32) continue;
				addModel(*frame, *e, e.y + 0.08f + 0.05f * sinf(e.age * 2.5f), e.age * 1.5f, 0, sky, glow);
			} else if (e.kind == EntityKind.minecart) {
				addModel(*frame, *e, e.y, e.yaw, e.pitch, sky, glow);
			} else {
				size_t first = playerBuilder.length;
				meshEntity(playerBuilder, e.kind, e.look, e.x, e.y, e.z, e.yaw, e.pitch, e.phase, e.swing, sky, glow, e.hurt > 0);
				frame.ranges.add(MovingRange(movingId(MovingKind.entity, e.id), cast(uint) first, cast(uint) (playerBuilder.length - first)));
			}
		}
		particles.build(playerBuilder, frame.ranges, (float x, float y, float z, ref int sky, ref int glow) => lightAt(x, y, z, sky, glow));
		guns.buildTracers(playerBuilder);
		int heldSky, heldGlow;
		lightAt(camera.pos.x, camera.pos.y, camera.pos.z, heldSky, heldGlow);
		guns.buildHeld(heldBuilder, camera, heldSky, heldGlow);
		frame.held.set(heldBuilder.slice());
		frame.creatures.set(playerBuilder.slice());
		frame.camera = camera;
		float time = stoppedTime >= 0 ? stoppedTime : net.time;
		frame.sun = sunDirection(time, dayLength);
		frame.time = time;
		frame.capture = captureFile;
		captureFile = 0;
		frame.resetHistory = resetHistory;
		resetHistory = false;
		updateHud(w, h, camera);
		frame.hud.set(hud.slice());
		spent[CpuPart.scene] += watch.lap();
		frame.cpu = 0;
		frame.cpu[0 .. gameParts] = spent;
		spent = 0;
		sinceFrame = 0;
		render.publish();
	}

	// other players are only known by their position
	bool sitsInCart(ref const RemotePlayer p) {
		foreach (i; 0 .. net.entityCount) {
			RemoteEntity* e = &net.entities[i];
			if (e.kind != EntityKind.minecart) continue;
			float dx = p.x - e.targetX, dy = p.y - riderOffset - e.targetY, dz = p.z - e.targetZ;
			if (dx * dx + dz * dz < 0.4f && fabsf(dy) < 0.15f) return true;
		}
		return false;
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
		Stack[hotbarSlots] items;
		foreach (i; 0 .. hotbarSlots) items[i] = survival ? net.inventory.slots[i] : Stack(hotbar[i], 1);
		state.hotbar = items[];
		state.survival = survival;
		state.inventory = &net.inventory;
		state.carried = inventoryOpen && survival ? carried : -1;
		state.carryOne = carryOne;
		state.health = net.health;
		state.food = net.food;
		state.air = net.air;
		float sinceHurt = cast(float) (net.uptime - net.hurtTime);
		state.hurt = sinceHurt < 0.4f ? 1 - sinceHurt / 0.4f : 0;
		if (inventoryOpen && survival) {
			bool[Station.max + 1] near;
			foreach (i; 0 .. near.length) near[i] = stationNear(net.world, cast(Station) i, pos.x, pos.y, pos.z);
			foreach (i, ref r; recipes) state.recipeState[i] = !net.inventory.canCraft(r) ? 0 : near[r.station] ? 2 : 1;
		}
		state.hotbarIndex = hotbarIndex;
		state.guns = &guns;
		state.inventoryOpen = inventoryOpen;
		state.mouseX = cursorX;
		state.mouseY = cursorY;
		state.flying = flying;
		state.chat = &net.chat;
		state.input = &chatInput;
		state.time = net.uptime;
		state.paused = !mouseGrabbed && !inventoryOpen;
		state.underwater = blockAt(camera.pos.x, camera.pos.y, camera.pos.z) == Block.water;
		state.inLava = blockAt(camera.pos.x, camera.pos.y, camera.pos.z) == Block.lava;
		if (spawned) {
			// the same ray that breaking and placing uses
			RayHit hit = raycast(net.world, camera.pos.x, camera.pos.y, camera.pos.z, camera.forward.x, camera.forward.y, camera.forward.z, reach);
			if (hit.hit) {
				state.targetHit = true;
				state.target = net.world.getBlock(hit.x, hit.y, hit.z);
				state.targetX = hit.x;
				state.targetY = hit.y;
				state.targetZ = hit.z;
				if (!isGun(heldItem())) selection.build(net.world, camera, width, height, hit, breakProgress);
				if (!isGun(heldItem())) state.marker = selection.slice();
			}
		}
		state.perf = perf.visible ? &perf : null;
		state.debugView = shownDebugView();
		hud.build(hudFont, state);
	}

	void updateTitle(float dt) {
		titleTimer += dt;
		if (titleTimer < 0.5f) return;
		float fps = frames / titleTimer;
		frames = 0;
		titleTimer = 0;
		char[256] title;
		snprintf(title.ptr, title.length, "minecraft | %s | %.0f fps | %d players | pos %.1f %.1f %.1f | block: %s%s",
			settings.pathTracing ? "path tracing".ptr : "rasterizer".ptr, fps, cast(int) net.players.length + 1, pos.x, pos.y, pos.z,
			itemName(heldItem()).ptr, flying ? " | flying".ptr : "".ptr);
		glfwSetWindowTitle(window.window, title.ptr);
	}
}

int main() {
	App app;
	if (!app.start()) return 1;
	app.run();
	return 0;
}
