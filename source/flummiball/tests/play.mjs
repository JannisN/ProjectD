// Plays all levels without a browser to check that they can be finished, and measures the time.
// usage: node tests/play.mjs [-v] [level numbers]      (after ./compile.sh)
//
// The bot only has what a player has: keys and mouse. It drives along the points of a route:
//   [x, y, f, options], the coordinates are the ones of levels.d
//   speed   on the way to this point (default 9)
//   near    distance at which the point is reached (default 1)
//   jump    jump when it is reached
//   use     use the item when it is reached, looking at the next point
//   on      moving platform the point belongs to, given for its start
//   until   function(state): stay at the point until it returns true
import { readFileSync } from "node:fs";

// moving platform like in level.d, the part of the period is 0 at the start of the way and 0.5 at the end
const platform = (dx, dy, df, period, phase = 0) => {
	const part = time => (time / period + phase) % 1;
	return {
		offset: time => {
			const c = part(time) * 2;
			const t = Math.min(1, Math.max(0, ((c > 1 ? 2 - c : c) - 0.12) / 0.76));
			return [dx, dy, df].map(d => d * t * t * (3 - 2 * t));
		},
		atStart: s => part(s.time) < 0.03 || part(s.time) > 0.95,
		atEnd: s => part(s.time) > 0.45 && part(s.time) < 0.53,
	};
};
const shuttle = platform(0, 0, 8.6, 7), elevator = platform(0, 6, 0, 8), ferry = platform(-8.6, 0, 0, 7);
const swing1 = platform(3.8, 0, 0, 5), swing2 = platform(3.8, 0, 0, 5, 0.5), lift = platform(0, 2.5, 0, 6);
const last = platform(0, 0, -9.4, 7);
const routes = {
	1: [[0, 0, 13], [0, -3, 25, { speed: 11 }], [0.5, -3, 33], [3.2, -3, 37.8, { speed: 8 }], [9, -3, 40], [16, -3, 40], [28, -1.5, 40, { speed: 8 }]],
	2: [[0, 0, 8.4, { jump: 1 }], [0, 0, 14], [0, 0, 19.4, { jump: 1 }], [0, 0, 26, { speed: 7 }], [0, 0, 29, { jump: 1, speed: 6 }], [0, 1, 32, { speed: 6 }],
		[0, 1, 35.4, { jump: 1, speed: 8 }], [0, 1.6, 41, { speed: 8 }], [-0.5, 1.6, 42.5, { speed: 5 }], [2, 1.6, 42, { speed: 4 }], [-1.8, 1.6, 42, { jump: 1, speed: 7 }], [-7, 2.4, 41, { speed: 5 }],
		[-7, 2.4, 44, { jump: 1, speed: 9 }], [-7, 3, 50.5, { speed: 9 }], [-7, 3, 53.4, { jump: 1, speed: 8 }], [-7.2, 1, 64, { speed: 8 }]],
	3: [[-8, 0, -2, { speed: 7 }], [-8, 0, 6, { speed: 7 }], [-5.3, 0, 8.5, { speed: 4 }], [-9.4, 0, 8.5, { jump: 1, speed: 8 }], [-15.5, 0, 8.5, { speed: 7 }], [-16.3, 0, 7.4, { speed: 4, near: 0.6 }], [-16.3, 0, 10.4, { jump: 1, speed: 9 }],
		[-16.3, 1.1, 14, { speed: 9 }], [-16.3, 1.1, 15, { speed: 5 }], [-16, 1.1, 16.2, { speed: 3, near: 0.6 }], [-16, 1.1, 13.6, { speed: 8, jump: 1 }], [-17, 0, 8.5, { speed: 5 }], [-13.9, 0, 8.5, { jump: 1, speed: 9 }], [-9, 0, 8.7, { speed: 9 }], [-8.5, 0, 14, { speed: 6 }],
		[-5, 0, 8, { speed: 6, jump: 1 }], [-3.5, 1, 8, { speed: 3, near: 0.4, until: s => s.grounded && length(s.v) < 1 }], [-2.7, 1, 8, { speed: 5, near: 0.3, jump: 1 }], [0, 1.9, 8, { speed: 5, near: 0.5 }], [8.5, 0, 14, { speed: 8 }], [8, 0, 7, { speed: 8 }], [8, 0, -2, { speed: 8 }],
		[7, 0, 5.5, { speed: 7 }], [9.4, 0, 5.5, { jump: 1, speed: 7 }], [15.5, 0.4, 5.5, { speed: 7 }], [13.6, 0.4, 7, { speed: 6, jump: 1 }], [8, 0, 10, { speed: 7 }], [3, 0, 13.4, { speed: 7 }],
		[2, 0, 14.6, { jump: 1, speed: 8 }], [0, 0, 25, { speed: 9 }]],
	4: [[-3, 0, 1, { speed: 6 }], [0, 0, 5, { speed: 6 }], [-3, 0, 11, { speed: 6 }], [-3, 0, 12.2, { use: 1, speed: 5 }], [0, 6, 17.5, { speed: 5 }], [3, 6, 23.4, { speed: 7 }], [1, 6, 22, { speed: 4 }], [0, 6, 18, { speed: 5 }], [0, 6, 21, { use: 1 }], [0, 7.8, 33, { speed: 30, near: 1.5 }],
		[0, 3, 58, { speed: 30, near: 3 }], [0, 3, 70, { speed: 10 }], [0, 3, 83, { speed: 6 }]],
	5: [[-2, 0, 14, { speed: 5 }], [-0.5, 0, 17, { speed: 3.5 }], [1.6, 0, 21.4, { speed: 3 }], [0.8, 0, 25, { speed: 3 }], [-3, 0, 31.5, { speed: 4, near: 1.5 }], [-12, 0, 33, { speed: 5 }], [-24, -3, 33, { speed: 4 }], [-28, -3, 33, { speed: 4, near: 0.5 }], [-28, -3, 45, { speed: 7 }], [-28, -3, 56, { speed: 7 }],
		[-28, -3, 59.4, { jump: 1, speed: 8 }], [-28, -3, 70, { speed: 7 }], [-28, -3, 81, { speed: 7 }]],
	6: [[0, 0, 5, { near: 0.5, speed: 5, until: shuttle.atStart }], [0, 0, 8.2, { near: 0.6, speed: 5, on: shuttle, until: shuttle.atEnd }],
		[0, 0, 21, { speed: 6 }], [2, 0, 24, { near: 0.5, speed: 5, until: elevator.atStart }], [5.2, 0, 23.5, { near: 0.7, speed: 5, on: elevator, until: elevator.atEnd }],
		[5.2, 6, 28.5, { speed: 5 }], [2, 6, 31, { speed: 5 }], [-2, 6, 29.5, { near: 0.5, speed: 5, until: ferry.atStart }], [-5.2, 6, 29.5, { near: 0.6, speed: 5, on: ferry, until: ferry.atEnd }],
		[-20.5, 6, 27.8, { speed: 6 }], [-20.5, 6, 31.5, { speed: 5 }], [-21, 6, 32, { near: 0.5, speed: 3, until: swing1.atStart }],
		[-21, 6, 36, { near: 0.7, speed: 6, on: swing1, until: s => Math.abs(swing1.offset(s.time)[0] - swing2.offset(s.time)[0]) < 1 }], [-21, 6, 40, { near: 0.9, speed: 6, on: swing2, until: s => Math.abs(s.p[0] + 19) < 0.8 }],
		[-19, 7, 41.6, { near: 0.5, speed: 5, jump: 1 }], [-21, 6, 41, { near: 0.8, speed: 5, on: swing2, until: s => Math.abs(s.p[0] + 19) < 1 && lift.offset(s.time)[1] < 0.3 }],
		[-19, 6, 46.5, { near: 0.7, speed: 6, on: lift }], [-19, 6, 56, { speed: 6 }]],
	7: [[0, 0, 4], [-7.5, -2.8, 19, { speed: 8 }], [-4.6, -3.7, 22.5, { speed: 5 }], [0, -4.2, 26, { speed: 5 }], [2.3, -4.9, 29.5, { speed: 4 }], [7.5, -5.6, 33, { speed: 5 }], [2.3, -4.9, 29.5, { speed: 6 }], [0, -4.2, 26, { speed: 5 }], [7.5, -2.8, 19, { speed: 7 }], [2.3, -3.5, 22.5, { speed: 5 }], [0, -4.2, 26, { speed: 5 }], [-2.3, -4.9, 29.5, { speed: 4 }], [-7.5, -5.6, 33, { speed: 5 }],
		[-4.6, -6.7, 38, { speed: 5 }], [0, -8, 48, { speed: 6 }], [1.4, -8, 54.5, { speed: 5, near: 0.6 }], [-1.2, -8, 57.5, { speed: 5, near: 0.6 }], [0, -8, 64, { speed: 6 }]],
	8: [[0, 0, 7, { speed: 9 }]],
	9: [[0, 0, 10, { speed: 9 }], [0, 0, 17, { use: 1, speed: 13 }], { loop: [0, 24, 6.4] }, [6.4, 0, 34, { speed: 13 }], [6.4, 1.6, 43.6, { speed: 15, jump: 1 }], [6.4, 0, 62, { speed: 12 }], [6.4, 0, 73, { use: 1, speed: 13 }], { loop: [6.4, 80, 0] },
		[0, 0, 88, { speed: 13 }], [0, 0, 97, { speed: 7 }]],
	10: [[0, 0, 6, { speed: 11 }], [0, 0, 11.3, { use: 1, jump: 1, speed: 13 }], [0, 5, 26, { speed: 14, near: 1.3 }], [0, 0, 43, { speed: 11 }], [0, 0, 48.5, { speed: 4, near: 0.4, until: s => s.y > 5.6 }], [-1, 5, 54, { speed: 4 }], [-3, 5, 58, { speed: 5, until: s => s.gems >= 2 }], [0, 5, 55, { speed: 4, until: s => s.grounded && Math.abs(s.v[1]) < 0.2 }],
		[0, 5, 80, { speed: 11 }], [0, 5, 85.3, { use: 1, jump: 1, speed: 13 }], [0, 10.5, 108, { speed: 14, near: 1.3 }], [0, 4, 127, { speed: 12 }]],
	11: [[2, 0, 10], [0, 0, 18.8, { speed: 8 }], [-2, 9, 19.7, { speed: 8 }], [0, 20.2, 19.7, { speed: 6, near: 0.5 }], [2, 21.3, 6], [-2, 21.3, -8, { speed: 8 }], [0, 21.3, -22, { speed: 7 }]],
	12: [[0, 0, 6, { speed: 7 }], { spiral: [-10, 8, 10, 540, 7] }, [-20, -14, 0, { speed: 8 }], [-20, -14, -3.3, { jump: 1, speed: 8 }], [-20, -14, -11, { speed: 8 }], [-20, -14, -15.4, { jump: 1, speed: 8 }], [-20, -14, -23, { speed: 7 }],
		[-20, -18, -40, { speed: 6 }], [-20, -18, -43, { speed: 5 }], [-21.8, -18, -45, { speed: 4, near: 0.7 }], [-20, -18, -49, { speed: 5 }], [-20, -18, -53.3, { jump: 1, speed: 7 }], [-20, -17, -67, { speed: 7 }],
		[-20, -17, -71, { near: 0.5, speed: 4, until: last.atStart }], [-20, -17, -75, { near: 0.6, speed: 5, on: last, until: last.atEnd }], [-20, -17, -93, { speed: 7 }]],
};
// swings from wall to wall, the gems are at [angle, f]
for (const [angle, f] of [[35, 14], [-48, 21], [55, 29], [-60, 37], [60, 45], [-35, 52]]) {
	const a = angle * Math.PI / 180;
	routes[8].push([5.7 * Math.sin(a), 6 - 5.7 * Math.cos(a), f, { speed: 11, near: 0.75, solid: 1 }]);
}
routes[8].push([0, 0, 62, { speed: 7 }]);

const stateNames = ["menu", "ready", "playing", "outOfBounds", "finished"]; // State in game.d
const verbose = process.argv.includes("-v");
const wanted = process.argv.slice(2).filter(a => a != "-v").map(Number);

let memory, exports, now = 0, finishedTime = null;
const keyIds = new Map(), keys = new Uint8Array(256);
const levels = [];
const decode = (len, ptr) => new TextDecoder().decode(new Uint8Array(memory.buffer, ptr, len));
const env = {
	getMemorySize: () => memory.buffer.byteLength,
	growMemory: by => { memory.grow((by + 65536) / 65536); return memory.buffer.byteLength; },
	logString: (len, ptr) => console.log(decode(len, ptr)),
	abort: () => { throw new Error("aborted"); },
	acquire: (returnType, moduleLen, modulePtr, codeLen, codePtr, argsLen, argsPtr) => {
		const a = new Uint32Array(memory.buffer, argsPtr, argsLen * 3);
		console.log(decode(codeLen, codePtr), [0, 1, 2, 3].map(i => a[i * 3] == 1 ? decode(a[i * 3 + 2], a[i * 3 + 1]) : a[i * 3 + 1]));
		return 0;
	},
	__cpp_exception: new WebAssembly.Tag({ parameters: ["i32"] }),
	sin: Math.sin, cos: Math.cos,
	preciseTime: () => now,
	registerKey: (id, len, ptr) => { keyIds.set(decode(len, ptr), id); },
	keyDown: id => keys[id],
	uiAddLevel: (i, len, ptr, dLen, dPtr, theme, par, gold) => { levels[i + 1] = { name: decode(len, ptr), par, gold }; },
	uiMessage: (len, ptr) => { if (verbose && len) console.log("   ", now.toFixed(2), decode(len, ptr)); },
	uiResult: time => { finishedTime = time; },
	glGetWidth: () => 800, glGetHeight: () => 600,
};
const module = new WebAssembly.Module(readFileSync(new URL("../main.wasm", import.meta.url)));
for (const i of WebAssembly.Module.imports(module)) env[i.name] ??= () => 1; // webgl, sound
exports = new WebAssembly.Instance(module, { env }).exports;
memory = exports.memory;
exports._start();

const dot = (a, b) => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
const sub = (a, b) => a.map((v, i) => v - b[i]);
const length = a => Math.sqrt(dot(a, a));
function readState(start) {
	const s = new Float32Array(memory.buffer, exports.testState(), 21);
	return { p: [...s.slice(0, 3)], v: [...s.slice(3, 6)], up: [...s.slice(6, 9)], state: s[9], gems: s[10], grounded: s[11], yaw: s[12],
		front: [...s.slice(13, 16)], side: [...s.slice(16, 19)], clock: s[19], powerup: s[20], y: s[1], time: now - start };
}
const press = (code, down) => { keys[keyIds.get(code)] = down ? 1 : 0; };
function look(s, direction) {
	let turn = Math.atan2(dot(direction, s.side), dot(direction, s.front)) - s.yaw;
	turn = Math.atan2(Math.sin(turn), Math.cos(turn));
	exports.mouseMove(turn / 0.0025, 0);
}

function play(number) {
	const route = routes[number].flatMap(p => {
		if (!p.spiral) return [p];
		const [x, f, r, end, speed] = p.spiral, points = [];
		for (let a = 15; a <= end; a += 15) points.push([x + r * Math.cos(a * Math.PI / 180), 0, f + r * Math.sin(a * Math.PI / 180), { speed, near: 2 }]);
		return points;
	});
	keys.fill(0);
	finishedTime = null;
	exports.frame();
	exports.startLevel(number - 1);
	const start = now;
	let index = 0, jumpFrames = 0, lastLog = 0;
	for (let i = 0; i < 60 * 150; i++) {
		now += 1 / 60;
		const s = readState(start);
		if (stateNames[s.state] == "finished") { // hovers over the finish until the result is shown
			keys.fill(0);
			exports.frame();
			if (finishedTime !== null) return { time: finishedTime };
			continue;
		}
		const where = "point " + index + " at x " + s.p[0].toFixed(1) + " y " + s.p[1].toFixed(1) + " f " + (-s.p[2]).toFixed(1);
		if (stateNames[s.state] == "outOfBounds") return { error: "out of bounds, " + where + " gems " + s.gems };
		if (verbose && now - lastLog > 0.25) { lastLog = now; console.log("   ", s.time.toFixed(2), where, "speed", length(s.v).toFixed(1), "gems", s.gems, s.grounded ? "" : "air"); }

		let point = route[Math.min(index, route.length - 1)];
		press("KeyE", false);
		if (point.loop) {
			// push forward and steer to the exit
			const [x0, f0, x1] = point.loop;
			const wantedX = s.v[1] < -1 && -s.p[2] < f0 + 1 ? x1 : s.p[1] > 1.5 ? (x0 + x1) / 2 : x0;
			if (Math.abs(s.p[0] - x1) < 2.6 && s.p[1] < 1.2 && -s.p[2] > f0 + 0.5) { index++; }
			look(s, [Math.max(-0.5, Math.min(0.5, (wantedX - s.p[0]) * 0.25 - s.v[0] * 0.06)), 0, -1]);
			press("KeyW", true);
			exports.frame();
			continue;
		}
		const options = point[3] ?? {};
		const offset = options.on ? options.on.offset(s.time) : [0, 0, 0];
		const target = [point[0] + offset[0], point[1] + offset[1] + 0.3, -point[2] - offset[2]];
		let d = sub(target, s.p);
		const flat = sub(d, s.up.map(u => u * dot(d, s.up)));
		const distance = length(options.solid ? d : flat);
		if (distance < (options.near ?? 1) && (!options.until || options.until(s)) && index < route.length - 1) {
			index++;
			if (options.jump) jumpFrames = 6;
			if (options.use) {
				const next = route[index];
				const goal = next.loop ? [next.loop[0], 0, -next.loop[1]] : [next[0], next[1], -next[2]];
				look(s, sub(goal, s.p));
				press("KeyE", true);
				press("KeyW", true);
				press("Space", jumpFrames-- > 0);
				exports.frame();
				continue;
			}
		}
		press("Space", jumpFrames-- > 0);
		const l = length(flat);
		let speed = options.speed ?? 9;
		if (options.until || index == route.length - 1) speed = Math.min(speed, l * 2.5);
		const relative = sub(s.v, s.up.map(u => u * dot(s.v, s.up)));
		const change = flat.map((c, k) => (l > 0.01 ? c / l : 0) * speed - relative[k]);
		if (length(change) > 0.4) look(s, change);
		// brakes relative to the platform without a key
		press("KeyW", length(change) > 0.4 && !(options.on && l < 0.5));
		exports.frame();
	}
	return { error: "too slow, point " + index };
}
let failed = 0;
for (const number of wanted.length ? wanted : Object.keys(routes).map(Number)) {
	const result = play(number);
	if (result.error) failed++;
	const level = levels[number];
	console.log(String(number).padStart(2), level.name.padEnd(20), result.error ? "FAILED: " + result.error : result.time.toFixed(2) + " s  (par " + level.par + ", gold " + level.gold + ")");
}
process.exit(failed ? 1 : 0);
