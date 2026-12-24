module blackhole.main;

// Raytracer for a Schwarzschild black hole with an accretion disk (WebAssembly + WebGL2).
// The rays are traced in scene.frag, D does the camera, the parameters, the lookup tables and the render passes.
// Units: schwarzschild radius = 1, c = 1. The disk is in the plane y = 0.
//
// Passes per frame:
//   scene.frag   raytracing into a float image, blended with the image of the last frame (anti aliasing)
//   blur.frag    bloom, down and up a chain of smaller images
//   output.frag  tone mapping to the canvas

import webassembly;
import object;

import functions;
import utils;
import wasm.gl;
import tables;

extern(C) void startLoop();
extern(C) void registerKey(int id, string code);
extern(C) int keyDown(int id);
extern(C) double sin(double);
extern(C) double cos(double);
extern(C) double asin(double);
extern(C) double fabs(double);

// slider in the html page, changes arrive in setParameter
extern(C) void addParameter(int id, string name, float min, float max, float step, float value);
// moves the slider if the value was changed here
extern(C) void showParameter(int id, float value);
extern(C) void showStatus(float distance, float shadowAngle, float timeDilation);

// additions to wasm.gl for rendering into textures
extern(C) int glCreateFramebuffer(int texture);
extern(C) void glBindFramebuffer(int framebuffer); // 0 = canvas
extern(C) void glTextureAllocHalfFloat(int texture, int width, int height); // with linear filtering

enum BlendMode { off, alpha, add }

enum double pi = 3.14159265358979;

enum Key {
	left, right, up, down,
	w, a, s, d,
	count // number of keys, keep last
}
immutable string[Key.count] keyCodes = [
	"ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown",
	"KeyW", "KeyA", "KeyS", "KeyD",
];

enum Parameter {
	distance, inclination, fov,
	diskRadius, temperature, opacity, redshift, speed,
	grid, exposure, bloom, scale,
	count // number of parameters, keep last
}
struct ParameterInfo {
	string name;
	float min, max, step, value;
}
immutable ParameterInfo[Parameter.count] parameterInfos = [
	ParameterInfo("distance", 1.05, 60, 0.01, 18),
	ParameterInfo("inclination", -89, 89, 0.1, 8),
	ParameterInfo("fov", 10, 120, 1, 60),
	ParameterInfo("disk radius", 3, 40, 0.1, 13),
	ParameterInfo("temperature", 1000, 20_000, 50, 4500),
	ParameterInfo("disk opacity", 0, 10, 0.1, 3),
	ParameterInfo("doppler + redshift", 0, 1, 0.01, 1),
	ParameterInfo("speed", 0, 20, 0.1, 4),
	ParameterInfo("grid", 0, 1, 1, 0),
	ParameterInfo("exposure", 0.1, 10, 0.1, 1.5),
	ParameterInfo("bloom", 0, 0.5, 0.01, 0.08),
	ParameterInfo("render scale", 0.25, 2, 0.05, 1),
];

// texture that can be rendered to
struct RenderTarget {
	Texture texture;
	int framebuffer;
	int width, height;

	void resize(int newWidth, int newHeight) {
		if (newWidth < 1) newWidth = 1;
		if (newHeight < 1) newHeight = 1;
		if (texture.handle == 0) texture = Texture.create();
		glTextureAllocHalfFloat(texture.handle, newWidth, newHeight);
		if (framebuffer == 0) framebuffer = glCreateFramebuffer(texture.handle);
		width = newWidth;
		height = newHeight;
	}
	void begin() {
		glBindFramebuffer(framebuffer);
		glViewport(0, 0, width, height);
	}
}

// radical inverse, evenly distributed subpixel positions for the anti aliasing
float halton(int index, int base) {
	float result = 0;
	float f = 1;
	while (index > 0) {
		f /= base;
		result += f * (index % base);
		index /= base;
	}
	return result;
}

struct BlackHoleApp {
	enum int bloomLevels = 6;
	enum int maxSamples = 64; // for a still image
	enum float movingDiskHistory = 0.85; // weight of the last frames while only the disk moves
	enum double patternLifetime = 80; // of the gas pattern, see scene.frag

	float[Parameter.count] values;
	float azimuth = 0.6;
	// view direction relative to the direction to the black hole
	float lookX = 0, lookY = 0;

	double lastFrame = 0;
	double diskTime = 0;

	ShaderProgram sceneProgram, blurProgram, outputProgram;
	Texture table;
	RenderTarget[2] scenes; // the current and the last image
	int current = 0;
	RenderTarget[bloomLevels] blooms;
	int canvasWidth, canvasHeight;
	float allocatedScale = 0;
	int samples = 0; // accumulated images since the last change

	void initialize() {
		for (int i = 0; i < Key.count; i++) {
			registerKey(i, keyCodes[i]);
		}
		// the values have to be complete first, addParameter can already call setParameter
		for (int i = 0; i < Parameter.count; i++) {
			values[i] = parameterInfos[i].value;
		}
		for (int i = 0; i < Parameter.count; i++) {
			immutable(ParameterInfo)* p = &parameterInfos[i];
			addParameter(i, p.name, p.min, p.max, p.step, p.value);
		}
		glInit(0, 0); // the canvas always has the size of the window
		glDepthMode(DepthMode.off);
		sceneProgram = ShaderProgram(import("fullscreen.vert"), import("scene.frag"));
		blurProgram = ShaderProgram(import("fullscreen.vert"), import("blur.frag"));
		outputProgram = ShaderProgram(import("fullscreen.vert"), import("output.frag"));
		table = Texture.create();
		table.allocFloat(tableSize, 2);
		table.updateFloat(0, 0, tableSize, 2, buildTables());
		lastFrame = getSeconds();
	}

	// changes a parameter from here (keyboard, mouse)
	void change(Parameter parameter, float value) {
		set(parameter, value);
		showParameter(parameter, values[parameter]);
	}
	void set(Parameter parameter, float value) {
		immutable(ParameterInfo)* p = &parameterInfos[parameter];
		if (!(value >= p.min)) value = p.min; // also for nan
		if (value > p.max) value = p.max;
		values[parameter] = value;
		// these do not change the raytraced image
		if (parameter != Parameter.exposure && parameter != Parameter.bloom && parameter != Parameter.speed) {
			samples = 0;
		}
	}
	// the steps get smaller close to the horizon
	void zoom(float amount) {
		float height = values[Parameter.distance] - 1;
		change(Parameter.distance, 1 + height * cast(float)exp(amount));
	}
	void orbit(float x, float y) {
		azimuth += x;
		change(Parameter.inclination, values[Parameter.inclination] + y);
	}
	void drag(float x, float y, bool look) {
		if (look) {
			float pixel = values[Parameter.fov] / 180 * cast(float)pi / canvasHeight;
			lookX += x * pixel;
			lookY += y * pixel;
			enum float limit = 1.5;
			if (lookY > limit) lookY = limit;
			if (lookY < -limit) lookY = -limit;
			samples = 0;
		} else {
			orbit(-x * 0.005f, y * 0.25f);
		}
	}

	void updateKeys(float dt) {
		float x = 0, y = 0, z = 0;
		if (keyDown(Key.left) || keyDown(Key.a)) x -= 1;
		if (keyDown(Key.right) || keyDown(Key.d)) x += 1;
		if (keyDown(Key.up)) y += 1;
		if (keyDown(Key.down)) y -= 1;
		if (keyDown(Key.w)) z -= 1;
		if (keyDown(Key.s)) z += 1;
		if (x != 0 || y != 0) orbit(x * dt * 0.8f, y * dt * 40);
		if (z != 0) zoom(z * dt);
	}
	void updateSize() {
		int width = glGetWidth();
		int height = glGetHeight();
		float scale = values[Parameter.scale];
		if (width == canvasWidth && height == canvasHeight && scale == allocatedScale) return;
		canvasWidth = width;
		canvasHeight = height;
		allocatedScale = scale;
		int w = cast(int)(width * scale);
		int h = cast(int)(height * scale);
		scenes[0].resize(w, h);
		scenes[1].resize(w, h);
		// independent of the render scale, so that the bloom has the same size
		w = width;
		h = height;
		foreach (ref bloom; blooms) {
			w /= 2;
			h /= 2;
			bloom.resize(w, h);
		}
		samples = 0;
	}

	void update() {
		double now = getSeconds();
		double dt = now - lastFrame;
		if (dt < 0 || dt > 0.1) dt = 0.1; // tab was in the background
		lastFrame = now;

		updateKeys(cast(float)dt);
		updateSize();
		double diskStep = dt * values[Parameter.speed];
		diskTime += diskStep;

		// nothing changes anymore when the still image is finished
		if (diskStep != 0 || samples < maxSamples) renderScene(diskStep != 0);
		renderBloom();
		renderOutput();

		float r = values[Parameter.distance];
		double dilation = sqrt(1 - 1 / r);
		double sinShadow = 1.5 * sqrt(3.0) * dilation / r;
		double shadow = asin(sinShadow > 1 ? 1 : sinShadow);
		if (r < 1.5) shadow = pi - shadow; // inside of the photon sphere it covers more than half of the sky
		showStatus(r, cast(float)(shadow * 180 / pi), cast(float)dilation);
	}

	void renderScene(bool diskMoves) {
		float weight = cast(float)samples / (samples + 1);
		if (diskMoves && weight > movingDiskHistory) weight = movingDiskHistory;
		int jitterIndex = samples % maxSamples + 1;
		// samples can grow while the disk moves, so that the jitter positions continue
		samples++;
		if (diskMoves && samples >= maxSamples) samples = maxSamples / 2;

		RenderTarget* target = &scenes[1 - current];
		target.begin();
		glBlend(BlendMode.off);
		sceneProgram.use();
		scenes[current].texture.bind(0);
		glUniform1i(sceneProgram.uniform("history"), 0);
		table.bind(1);
		glUniform1i(sceneProgram.uniform("tables"), 1);
		glUniform1f(sceneProgram.uniform("historyWeight"), weight);
		glUniform2f(sceneProgram.uniform("resolution"), target.width, target.height);
		glUniform2f(sceneProgram.uniform("jitter"), halton(jitterIndex, 2) - 0.5f, halton(jitterIndex, 3) - 0.5f);
		setCamera();
		glUniform1f(sceneProgram.uniform("diskOuter"), values[Parameter.diskRadius]);
		glUniform1f(sceneProgram.uniform("diskTemperature"), values[Parameter.temperature]);
		glUniform1f(sceneProgram.uniform("diskOpacity"), values[Parameter.opacity]);
		glUniform1f(sceneProgram.uniform("redshiftAmount"), values[Parameter.redshift]);
		glUniform1i(sceneProgram.uniform("skyMode"), values[Parameter.grid] > 0.5f ? 1 : 0);
		setPatternPhase("diskPhase0", 0);
		setPatternPhase("diskPhase1", 0.5);
		glDrawTriangles(0, 3);
		current = 1 - current;
	}
	void setPatternPhase(string name, double offset) {
		double cycles = diskTime / patternLifetime + offset;
		int cycle = cast(int)cycles;
		double age = cycles - cycle; // 0 .. 1
		double weight = 1 - fabs(2 * age - 1);
		// different pattern for every life
		int seed = (cycle * 2 + (offset != 0)) % 1000;
		glUniform3f(sceneProgram.uniform(name), cast(float)((age - 0.5) * patternLifetime), cast(float)weight, seed);
	}
	void setCamera() {
		float r = values[Parameter.distance];
		double elevation = values[Parameter.inclination] * pi / 180;
		float ce = cast(float)cos(elevation), se = cast(float)sin(elevation);
		float ca = cast(float)cos(azimuth), sa = cast(float)sin(azimuth);
		// orthonormal frame, forward points to the black hole
		float[3] forward = [-ce * sa, -se, -ce * ca];
		float[3] right = [ca, 0, -sa];
		float[3] up = [-se * sa, ce, -se * ca];
		glUniform3f(sceneProgram.uniform("cameraPos"), -forward[0] * r, -forward[1] * r, -forward[2] * r);
		rotate(forward, right, -lookX);
		rotate(forward, up, lookY);
		glUniform3f(sceneProgram.uniform("cameraForward"), forward[0], forward[1], forward[2]);
		glUniform3f(sceneProgram.uniform("cameraRight"), right[0], right[1], right[2]);
		glUniform3f(sceneProgram.uniform("cameraUp"), up[0], up[1], up[2]);
		double half = values[Parameter.fov] * pi / 360;
		glUniform1f(sceneProgram.uniform("tanHalfFov"), cast(float)(sin(half) / cos(half)));
	}
	// rotates a towards b, both stay orthonormal
	static void rotate(ref float[3] a, ref float[3] b, float angle) {
		float c = cast(float)cos(angle), s = cast(float)sin(angle);
		for (int i = 0; i < 3; i++) {
			float old = a[i];
			a[i] = c * old + s * b[i];
			b[i] = c * b[i] - s * old;
		}
	}

	void blur(RenderTarget* from, RenderTarget* to, float strength) {
		to.begin();
		from.texture.bind(0);
		glUniform2f(blurProgram.uniform("offset"), 1.0f / from.width, 1.0f / from.height);
		glUniform1f(blurProgram.uniform("strength"), strength);
		glDrawTriangles(0, 3);
	}
	void renderBloom() {
		blurProgram.use();
		glUniform1i(blurProgram.uniform("image"), 0);
		glBlend(BlendMode.off);
		blur(&scenes[current], &blooms[0], 1);
		for (int i = 1; i < bloomLevels; i++) {
			blur(&blooms[i - 1], &blooms[i], 1);
		}
		glBlend(BlendMode.add);
		for (int i = bloomLevels - 1; i > 0; i--) {
			blur(&blooms[i], &blooms[i - 1], 1);
		}
		glBlend(BlendMode.off);
	}
	void renderOutput() {
		glBindFramebuffer(0);
		glViewport(0, 0, canvasWidth, canvasHeight);
		outputProgram.use();
		scenes[current].texture.bind(0);
		blooms[0].texture.bind(1);
		glUniform1i(outputProgram.uniform("scene"), 0);
		glUniform1i(outputProgram.uniform("bloom"), 1);
		// the bloom image is the sum of all levels
		glUniform1f(outputProgram.uniform("bloomAmount"), values[Parameter.bloom]);
		glUniform1f(outputProgram.uniform("bloomScale"), 1.0f / bloomLevels);
		glUniform1f(outputProgram.uniform("exposure"), values[Parameter.exposure]);
		glDrawTriangles(0, 3);
	}
}

BlackHoleApp app;

// Called by the browser once per display refresh (requestAnimationFrame).
export extern(C) void frame() {
	app.update();
}
export extern(C) void setParameter(int id, float value) {
	if (id >= 0 && id < Parameter.count) app.set(cast(Parameter)id, value);
}
// in pixels, look: turn the camera instead of moving it around the black hole
export extern(C) void mouseDrag(float x, float y, int look) {
	app.drag(x, y, look != 0);
}
export extern(C) void mouseWheel(float amount) {
	app.zoom(amount * 0.001f);
}

void main() {
	app.initialize();
	startLoop();
}
