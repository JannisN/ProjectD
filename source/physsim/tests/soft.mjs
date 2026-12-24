// Soft bodies compared with the theory of elasticity, and touching everything.   usage: node tests/soft.mjs
import { host, x, check, add, soft, seconds, length, Shape, done } from "./check.mjs";
const g = 9.81, ball = 0, box = 1, ring = 2;

x.testEmpty();
let s = x.testAddSoft(ball, 0.5, 700, 3e4, 0.44, 0, 4, 0);
check("volume of the ball of 80 triangles (m3)", soft(s).rest, 0.42, 0.5236);
check("mass / (volume * density)", soft(s).mass / soft(s).rest / 700, 0.999, 1.001);
seconds(0.7);
check("free fall for 0.7 s, distance (m)", 4 - soft(s).p[1], 0.5 * g * 0.49 * 0.98, 0.5 * g * 0.49 * 1.04);
check("no deformation during the fall, volume", soft(s).volume, 0.9999, 1.0001);
let lowest = 1, squeezed = 9;
for (let k = 0; k < 60; k++) { x.testSteps(1); lowest = Math.min(lowest, soft(s).lowest); squeezed = Math.min(squeezed, soft(s).height); }
check("impact with 7 m/s: smallest height (m)", squeezed, 0.4, 0.92);
check("impact with 7 m/s: smallest J of a tetrahedron", lowest, 0.05, 1);
seconds(6);
check("at rest: speed (m/s)", length(soft(s).v), 0, 0.06);
check("at rest: volume", soft(s).volume, 0.96, 1.01);

// a column that hangs from its top gets longer by density g L^2 / (2 E)
for (const young of [1e5, 3e4]) {
	x.testEmpty();
	s = x.testAddSoft(box, 0.5, 700, young, 0.3, 0, 3, 0);
	x.testPin(s, 3.49);
	seconds(8);
	const theory = 700 * g / (2 * young);
	check("hanging block, E = " + young + ", extension / theory", (soft(s).height - 1) / theory, 0.8, 1.15);
}

// weight on top: strain = m g / (E A)
x.testEmpty();
s = x.testAddSoft(box, 0.5, 100, 1e5, 0.3, 0, 0.5, 0);
let heavy = add(Shape.box, [0.6, 0.1, 0.6], 1700, [0, 1.15, 0]);
seconds(6);
const strain = host.body(heavy).mass * g / 1e5;
check("plate on a soft block, compression / theory", (1.0 - soft(s).height) / strain, 0.75, 1.2);
check("plate on a soft block, it stays on top (m)", host.body(heavy).p[1] - 0.1 - soft(s).height, -0.03, 0.03);

// a small hard box on a big soft one: only its corners and edges hold it
x.testEmpty();
s = x.testAddSoft(box, 0.5, 700, 5e4, 0.4, 0, 0.5, 0);
let small = add(Shape.box, [0.12, 0.12, 0.12], 1000, [0.03, 1.4, 0.04]), marble = add(Shape.ball, [0.12, 0, 0], 1000, [-0.3, 1.5, -0.3], { friction: 1 });
seconds(5);
check("small box on a soft block, height (m)", host.body(small).p[1], 0.95, 1.13);

x.testEmpty();
const a = x.testAddSoft(box, 0.5, 700, 3e4, 0.44, 0, 0.52, 0), b = x.testAddSoft(box, 0.4, 700, 3e4, 0.44, 0.03, 1.5, 0.02);
seconds(6);
check("soft on soft, height of the upper one (m)", soft(b).p[1], 1.1, 1.35);
check("soft on soft, speed of the upper one (m/s)", length(soft(b).v), 0, 0.06);

for (const scene of [5, 6, 7]) {
	x.loadScene(scene);
	seconds(5);
	let worst = 9, speed = 0;
	const count = [6, 2, 7][scene - 5];
	for (let k = 0; k < count; k++) { worst = Math.min(worst, soft(k).lowest); speed = Math.max(speed, length(soft(k).v)); }
	check("scene " + scene + ", smallest J after 5 s", worst, 0.02, 2);
	check("scene " + scene + ", fastest soft body after 5 s (m/s)", speed, 0, 0.8);
}
done();
