// Water: does it stay calm, keep its volume, and carry things like Archimedes says?   usage: node tests/water.mjs [calm|dam|light|heavy|mix|hose]
import { host, x, check, add, soft, water, seconds, length, Shape, done } from "./check.mjs";

// every part can run alone, tests/all.sh starts them at the same time
const part = process.argv[2], wanted = name => !part || part == name;
const level = 8 / 7; // five cells
let w;
if (wanted("calm")) {
x.testEmpty();
x.testFill(-4.8, 0, -3.2, 4.8, level, 3.2);
w = water();
check("particles for 9.6 x 1.143 x 6.4 m", w.count, 47040, 47040);
seconds(4);
w = water();
check("resting water, mean height (m)", w.height, 0.95 * level / 2, 1.05 * level / 2);
check("resting water, energy (J/kg)", w.energy, 0, 0.002);
check("resting water, bad particles", w.bad, 0, 0);
check("resting water, fastest particle (m/s)", w.fastest, 0, 0.6);
}

if (wanted("dam")) {
x.testEmpty();
x.testFill(-4.8, 0, -3.2, -1.6, 3, 3.2);
const height0 = water().height, rest = height0 / 3; // a third of the floor
let fastest = 0;
for (let k = 0; k < 18; k++) { seconds(0.1); fastest = Math.max(fastest, water().fastest); }
check("dam break, front speed below 2 sqrt(g H) + falling (m/s)", fastest, 5, 14.1);
seconds(10);
w = water();
check("dam break after 12 s, mean height / full volume", w.height / rest, 0.92, 1.12);
check("dam break after 12 s, energy lost", 1 - w.energy / (9.81 * (height0 - rest)), 0.9, 1);
}

// Archimedes: the part under water is the density
for (const [density, low, high] of [[300, 0.2, 0.4], [600, 0.5, 0.7]]) {
	if (!wanted(density == 300 ? "light" : "heavy")) continue;
	x.testEmpty();
	const i = add(Shape.box, [0.5, 0.3, 0.5], density, [0, 1.6, 0]);
	x.testFill(-4.8, 0, -3.2, 4.8, level, 3.2);
	seconds(8);
	let under = 0, speed = 0;
	for (let k = 0; k < 40; k++) {
		seconds(0.05);
		const b = host.body(i);
		under += (water().height * 2 - (b.p[1] - 0.3)) / 0.6 / 40;
		speed += length(b.v) / 40;
	}
	check("floating box of density " + density + ", part under water, average", under, low, high);
	check("floating box of density " + density + ", average speed (m/s)", speed, 0, 0.12);
}

if (wanted("mix")) {
x.testEmpty();
const stone = add(Shape.box, [0.3, 0.3, 0.3], 2400, [-1.5, 1.6, 0]), cork = add(Shape.ball, [0.3, 0, 0], 150, [1.5, 0.4, 0]);
const ring = x.testAddSoft(2, 0.6, 300, 5e4, 0.4, 0, 1.6, 1.5), brick = x.testAddSoft(1, 0.4, 1600, 5e4, 0.4, 0, 1.7, -1.5);
x.testFill(-4.8, 0, -3.2, 4.8, level, 3.2);
seconds(5);
check("stone sinks to the floor (m)", host.body(stone).p[1], 0.28, 0.32);
check("ball of cork rises to the surface (m)", host.body(cork).p[1], 1.2, 1.4); // 0.14 m of it under water
check("soft ring with 300 kg/m3 floats (m)", soft(ring).p[1], 0.95, 1.4);
check("soft brick with 1600 kg/m3 sinks (m)", soft(brick).p[1], 0.3, 0.45);
}

// the hose fills the tank to the limit of 56000 drops and turns the wheel
if (wanted("hose")) {
x.loadScene(11);
host.frame();
x.setTool(4, 0);
x.pointerMove(0.17, 0.17);
x.pointerDown(0);
seconds(12);
let axle = 0;
for (let i = 0; i < x.testCount(0); i++) if (host.body(i).kind == Shape.cylinder) axle = i;
check("water wheel, turning speed (rad/s)", Math.abs(host.body(axle).w[2]), 3, 12);
x.testFill(-4.8, 1.5, -3.2, 4.8, 5, 3.2);
seconds(1);
w = water();
check("hose at the limit, particles", w.count, 56000, 56000);
check("hose at the limit, bad particles", w.bad, 0, 0);
x.pointerUp(0);
}
done();
