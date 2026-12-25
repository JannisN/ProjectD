module sandbox.main;

// A sandbox: dig in the terrain, let water flow, build structures and destroy them. See README.md.
//
// Environment variables:
//   SANDBOX_VALIDATION=1        vulkan validation layer
//   SANDBOX_SIZE=1920x1080      size of the window
//   SANDBOX_NO_HUD=1            no text and tools on the screen, for pictures
//   SANDBOX_NO_TESSELLATION=1   coarser ground near the camera, for slow graphics cards
// For tests without a screen (a script instead of a player, see demo.d):
//   SANDBOX_HEADLESS=1 SANDBOX_DEMO=dam SANDBOX_CAPTURE=picture.ppm

import object;
import glfw3;
import glfw_vulkan_window;
import functions : writeln;
import font;
import sandbox.math;
import sandbox.terrain;
import sandbox.display;
import sandbox.water : meshWater, waterPatches;
import sandbox.simulation;
import sandbox.player : Controls;
import sandbox.game;
import sandbox.hud;
import sandbox.renderer;
import sandbox.save;
import sandbox.demo;
import core.stdc.stdlib : getenv;
import core.stdc.stdio : sscanf, snprintf;

struct Events {
	bool closed;
	void send(T)(T event) {
		static if (is(T == WindowCloseEvent)) closed = true;
	}
}

private __gshared double wheel = 0;
private extern(C) void scrollCallback(GLFWwindow* window, double x, double y) nothrow { wheel += y; }

private bool flag(const(char)* name) {
	const(char)* v = getenv(name);
	return v !is null && v[0] != 0 && v[0] != '0';
}

// a window that nobody sees, for tests on computers without a screen
struct HeadlessWindow {
	import vulkan : Instance, Surface;
	import vulkan_core;
	const(char)*[2] names = ["VK_KHR_surface", "VK_EXT_headless_surface"];
	const(char*)[] getRequiredExtensions() { return names[]; }
	Surface createVulkanSurface(ref Instance instance) {
		static struct Info { // VkHeadlessSurfaceCreateInfoEXT
			uint sType = 1_000_256_000;
			const(void)* next;
			uint flags;
		}
		alias Create = extern(C) VkResult function(VkInstance, const(Info)*, const(VkAllocationCallbacks)*, VkSurfaceKHR*);
		auto create = cast(Create)vkGetInstanceProcAddr(instance.instance, "vkCreateHeadlessSurfaceEXT");
		VkSurfaceKHR surface;
		Info info;
		if (create !is null) create(instance.instance, &info, null, &surface);
		return instance.createSurface(surface);
	}
}

struct App {
	Events events;
	GlfwVulkanWindow!Events window;
	HeadlessWindow headless;
	Renderer renderer; // is destroyed before the window
	Game game;
	Scene scene;
	Hud hud;
	Mesh mesh, water;
	Input input;
	bool grabbed;
	double mouseX = 0, mouseY = 0;
	bool haveMouse;
	bool[GLFW_KEY_LAST + 1] keys;
	bool leftDown, rightDown;
	int pictures;
	char[64] pictureName;

	bool start() {
		if (flag("SANDBOX_HEADLESS")) glfwInitHint(0x00050003, 0x00060005); // GLFW_PLATFORM, GLFW_PLATFORM_NULL (glfw 3.4)
		window.initialize(events);
		if (window.window is null) {
			writeln("cannot open a window");
			return false;
		}
		int width = 1280, height = 720;
		const(char)* size = getenv("SANDBOX_SIZE");
		if (size !is null) sscanf(size, "%dx%d", &width, &height);
		glfwSetWindowSize(window.window, width, height);
		glfwSetWindowTitle(window.window, "Sandbox");
		glfwSetScrollCallback(window.window, &scrollCallback);
		enum string fontFile = import("free_pixel_regular_16test.xml");
		hud.font = AsciiBitfont(fontFile);
		game.start();
		glfwGetFramebufferSize(window.window, &width, &height);
		const(char)* scale = getenv("SANDBOX_SCALE"); // of the size of the picture, does not change then
		if (scale !is null) sscanf(scale, "%f", &renderer.fixedScale);
		else if (flag("SANDBOX_HEADLESS")) {
			renderer.fixedScale = 1;
			renderer.wholeShadows = true;
		}
		if (flag("SANDBOX_HEADLESS")) return renderer.initialize(headless, width, height);
		return renderer.initialize(window, width, height);
	}

	bool pressed(int key) {
		bool down = window.getKey(key), edge = down && !keys[key];
		keys[key] = down;
		return edge;
	}

	void grabMouse(bool on) {
		grabbed = on;
		haveMouse = false;
		glfwSetInputMode(window.window, GLFW_CURSOR, on ? GLFW_CURSOR_DISABLED : GLFW_CURSOR_NORMAL);
	}

	void readInput() {
		bool left = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_LEFT) == GLFW_PRESS;
		bool right = glfwGetMouseButton(window.window, GLFW_MOUSE_BUTTON_RIGHT) == GLFW_PRESS;
		if (pressed(GLFW_KEY_ESCAPE)) {
			if (grabbed) grabMouse(false);
			else events.closed = true;
		}
		if (!grabbed) {
			if (left && !leftDown) grabMouse(true);
			leftDown = left;
			rightDown = right;
			input = Input.init;
			wheel = 0;
			return;
		}
		double x, y;
		glfwGetCursorPos(window.window, &x, &y);
		if (haveMouse) {
			enum float sensitivity = 0.0022f;
			game.player.yaw -= cast(float)(x - mouseX) * sensitivity;
			game.player.pitch = clamp(game.player.pitch - cast(float)(y - mouseY) * sensitivity, -1.55f, 1.55f);
		}
		haveMouse = true;
		mouseX = x;
		mouseY = y;
		// a press stays until a step of the simulation has seen it
		input.leftPressed |= left && !leftDown;
		input.rightPressed |= right && !rightDown;
		// (the click that grabbed the mouse does not count)
		input.left = left && (leftDown ? input.left : true);
		input.right = right && (rightDown ? input.right : true);
		leftDown = left;
		rightDown = right;
		input.wheel += cast(int)wheel;
		wheel -= cast(int)wheel;
		bool key(int k) { return window.getKey(k); }
		input.shift = key(GLFW_KEY_LEFT_SHIFT);
		Controls* m = &input.move;
		m.forward = key(GLFW_KEY_W) - key(GLFW_KEY_S);
		m.right = key(GLFW_KEY_D) - key(GLFW_KEY_A);
		m.jump = key(GLFW_KEY_SPACE);
		m.down = key(GLFW_KEY_LEFT_CONTROL);
		m.fast = input.shift;
		if (pressed(GLFW_KEY_E)) input.variant++;
		if (pressed(GLFW_KEY_Q)) input.variant--;
		input.turn |= pressed(GLFW_KEY_R);
		input.tilt |= pressed(GLFW_KEY_T);
		input.material |= pressed(GLFW_KEY_X);
		input.anchor |= pressed(GLFW_KEY_C);
		foreach (i; 0 .. toolCount) if (pressed(GLFW_KEY_1 + i)) input.tool = i;
		if (pressed(GLFW_KEY_TAB)) input.tool = (game.tool + 1) % toolCount;
		if (pressed(GLFW_KEY_F)) {
			game.player.flying = !game.player.flying;
			game.say(game.player.flying ? "Flying" : "Walking");
		}
		if (pressed(GLFW_KEY_P)) game.paused = !game.paused;
		if (pressed(GLFW_KEY_G)) {
			erosion = !erosion;
			game.say(erosion ? "Water carries the ground away" : "Water leaves the ground as it is");
		}
		if (pressed(GLFW_KEY_F1)) game.showHelp = !game.showHelp;
		if (pressed(GLFW_KEY_F2)) {
			snprintf(pictureName.ptr, pictureName.length, "sandbox-%03d.ppm", ++pictures);
			renderer.capture(pictureName.ptr);
			game.say("Picture saved");
		}
		if (pressed(GLFW_KEY_F3)) game.showStatistics = !game.showStatistics;
		if (pressed(GLFW_KEY_F5)) game.say(saveWorld(saveName, game.player) ? "Saved" : "Cannot write sandbox.save");
		if (pressed(GLFW_KEY_F9)) game.say(loadWorld(saveName, game.player) ? "Loaded" : "There is nothing to load");
		if (pressed(GLFW_KEY_BACKSPACE)) game.restart();
	}

	int firstChunk;
	// seconds: since the last one
	bool drawFrame(float t, float framesPerSecond, float seconds) {
		int w, h;
		glfwGetFramebufferSize(window.window, &w, &h);
		if (w <= 0 || h <= 0) return false; // minimized
		if (renderer.needsResize || w != renderer.extent.width || h != renderer.extent.height) renderer.resize(w, h);
		renderer.beginFrame();
		followTerrain(seconds);
		// a few chunks per frame, so that landslides do not make it stutter. The others are shown a bit later
		int dirty = 0, budget = 10;
		foreach (c; 0 .. chunkCount) dirty += meshDirty[c] > 0;
		if (dirty > 60 || seconds >= 1) budget = dirty; // a new world
		foreach (n; 0 .. chunkCount) {
			int c = (firstChunk + n) % chunkCount;
			if (!meshDirty[c]) continue;
			if (budget-- == 0) {
				firstChunk = c;
				break;
			}
			meshChunk(c, mesh, meshDirty[c] == 2);
			meshDirty[c] = 0;
			renderer.setChunk(c, mesh);
		}
		meshWater(water);
		scene.water = &water;
		hud.begin(w, h);
		game.describe(scene, hud, t, framesPerSecond, renderer.drawnTriangles, renderer.gpuMilliseconds, renderer.scale);
		if (flag("SANDBOX_NO_HUD")) {
			scene.hud = null;
			foreach (ref l; scene.ghosts) l.clear();
		}
		scene.moisture = followMoisture(seconds);
		scene.field = shown;
		scene.fieldChanges = &fieldChanges;
		View view = View(scene.camera, cast(float)w / h);
		waterPatches(scene.patches, scene.camera.position, (Vec3 center, float radius) => view.sees(center, radius));
		return renderer.draw(scene);
	}

	void run() {
		grabMouse(true);
		double last = glfwGetTime(), waiting = 0;
		float framesPerSecond = 60;
		while (!events.closed && !window.shouldClose()) {
			window.update();
			double now = glfwGetTime(), passed = now - last;
			last = now;
			framesPerSecond += (1 / max(cast(float)passed, 1e-4f) - framesPerSecond) * 0.05f;
			// slows down instead of getting stuck when the computer is too slow
			waiting = waiting + passed > 0.1 ? 0.1 : waiting + passed;
			readInput();
			while (waiting >= timeStep) {
				waiting -= timeStep;
				double before = glfwGetTime();
				game.update(input);
				input.used();
				game.simulationTime += (cast(float)(glfwGetTime() - before) * 1000 - game.simulationTime) * 0.05f;
			}
			if (!drawFrame(cast(float)(waiting / timeStep), framesPerSecond, min(cast(float)passed, 0.1f))) glfwWaitEventsTimeout(0.02);
		}
	}

	// plays a script and saves the last picture
	void runDemo(const(char)* name) {
		int steps = prepareDemo(name, game);
		if (steps < 0) {
			writeln("unknown demo");
			return;
		}
		const(char)* file = getenv("SANDBOX_CAPTURE");
		double start = glfwGetTime();
		foreach (i; 0 .. steps) {
			Input demoInput = demoStep(name, game, i);
			game.update(demoInput);
			if (i == 0 || i >= steps - 14) {
				window.update();
				if (i == steps - 3) renderer.capture(file !is null ? file : "sandbox.ppm".ptr);
				drawFrame(1, 60, i >= steps - 13 ? timeStep : 1);
			}
		}
		char[256] buffer;
		writeln(format(buffer, "%d steps, %.1f ms each with some pictures", steps, (glfwGetTime() - start) * 1000 / steps));
	}
}

extern(C) int _Dmain(string[] args) {
	App app;
	if (!app.start()) return 1;
	const(char)* demo = getenv("SANDBOX_DEMO");
	if (demo !is null) app.runDemo(demo);
	else app.run();
	return 0;
}
