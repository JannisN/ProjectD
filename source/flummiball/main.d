module flummiball.main;

// Flummiball: roll a bouncy ball to the finish (WebAssembly + WebGL2), inspired by Marble Blast Gold.
//
//   main.d       entry points for index.html, keyboard and mouse
//   game.d       rules, camera, items
//   marble.d     physics of the ball
//   level.d      world and the functions to build levels
//   levels.d     the levels
//   render.d     drawing, meshes.d, particles.d, shaders/
//   platform.d   what index.html offers: input, sound, texts on the screen
//   index.html   webgl, sound synthesis, menus, best times

import webassembly;
import object;

import functions;
import utils;
import wasm.gl;
import flummiball.math;
import flummiball.level;
import flummiball.levels;
import flummiball.marble;
import flummiball.game;
import flummiball.render;
import flummiball.platform;

enum Key {
	w, a, s, d,
	left, right, up, down,
	space, use,
	count // number of keys, keep last
}
immutable string[Key.count] keyCodes = [
	"KeyW", "KeyA", "KeyS", "KeyD",
	"ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown",
	"Space", "KeyE",
];

enum float mouseSensitivity = 0.0025; // radians per pixel
enum float keyTurnSpeed = 2.4; // radians per second

Game game;
Renderer renderer;
double lastFrame = 0;
bool paused = false;
bool useWasDown = false;

private float axis(Key negative, Key positive) {
	return (keyDown(positive) ? 1 : 0) - (keyDown(negative) ? 1 : 0);
}

// Called by the browser once per display refresh (requestAnimationFrame).
export extern(C) void frame() {
	double now = preciseTime();
	float dt = clamp(cast(float)(now - lastFrame), 0, 0.1); // tab was in the background
	lastFrame = now;
	if (game.levelIndex < 0) return;
	if (paused) dt = 0;

	game.input.right = axis(Key.a, Key.d);
	game.input.forward = axis(Key.s, Key.w);
	game.input.jump = keyDown(Key.space) != 0;
	bool useDown = keyDown(Key.use) != 0;
	if (useDown && !useWasDown && !paused) game.input.use = true;
	useWasDown = useDown;
	game.camera.turn(axis(Key.left, Key.right) * keyTurnSpeed * dt, axis(Key.up, Key.down) * keyTurnSpeed * 0.6f * dt);

	if (!paused) game.update(dt);
	renderer.draw(game, dt);

	uiHud(game.clock, game.frozen > 0, game.gems, level.gemCount, game.powerup, game.activePowerup, game.activeTime / powerupDuration);
	bool rolls = !paused && game.marble.grounded && (game.state == State.playing || game.state == State.finished);
	rollingSound(rolls ? game.marble.spin.length * radius : 0);
}

export extern(C) void mouseMove(float x, float y) {
	if (!paused && game.state != State.menu) game.camera.turn(x * mouseSensitivity, y * mouseSensitivity);
}
export extern(C) void useItem() {
	if (!paused) game.input.use = true;
}
export extern(C) void startLevel(int index) {
	if (index < 0 || index >= levels.length) return;
	game.load(index);
	renderer.uploadLevel();
	paused = false;
}
// shows the level behind the menu
export extern(C) void previewLevel(int index) {
	if (index < 0 || index >= levels.length) return;
	game.preview(index);
	renderer.uploadLevel();
	paused = false;
}
export extern(C) void restartLevel() {
	game.restart();
	paused = false;
}
export extern(C) void setPaused(int value) {
	paused = value != 0;
}

// For tests/play.mjs: position, velocity, up, State, gems, contact with the ground, yaw of the camera,
// directions of the yaws 0 and 90 degrees, clock, held power up
float[21] stateForTests;
export extern(C) float* testState() {
	Marble* m = &game.marble;
	Vec3 front = game.camera.frame.rotate(Vec3(0, 0, -1)), side = game.camera.frame.rotate(Vec3(1, 0, 0));
	float[21] values = [m.position.x, m.position.y, m.position.z, m.velocity.x, m.velocity.y, m.velocity.z,
		m.up.x, m.up.y, m.up.z, game.state, game.gems, m.grounded, game.camera.yaw,
		front.x, front.y, front.z, side.x, side.y, side.z, game.clock, game.powerup];
	stateForTests = values;
	return stateForTests.ptr;
}

void main() {
	foreach (int i, code; keyCodes) registerKey(i, code);
	glInit(0, 0); // the canvas always has the size of the window
	renderer.initialize();
	foreach (int i, ref info; levels) {
		uiAddLevel(i, info.name, info.description, info.theme, info.parTime, info.goldTime);
	}
	lastFrame = preciseTime();
	startLoop();
}
