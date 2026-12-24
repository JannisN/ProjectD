// Rigid bodies compared with formulas, stacks that have to stand still.   usage: node tests/rigid.mjs
import { host, x, check, add, seconds, length, sub, Shape, done } from "./check.mjs";

const g = 9.81, cube = [0.3, 0.3, 0.3];
x.testEmpty();
let i = add(Shape.box, cube, 500, [0, 5, 0]);
seconds(0.8);
check("free fall for 0.8 s, distance (m)", 5 - host.body(i).p[1], 0.5 * g * 0.64 * 0.99, 0.5 * g * 0.64 * 1.03);
check("mass of a cube (kg)", host.body(i).mass, 107.9, 108.1);

x.testEmpty();
i = add(Shape.box, cube, 500, [-4, 0.299, 0], { v: [5, 0, 0], friction: 0.5 });
seconds(3);
const mu = Math.sqrt(0.5 * 0.7);
check("sliding box, distance (m)", host.body(i).p[0] + 4, 25 / (2 * mu * g) * 0.95, 25 / (2 * mu * g) * 1.05);
check("sliding box, remaining speed (m/s)", length(host.body(i).v), 0, 0.001);

x.testEmpty();
i = add(Shape.ball, cube, 500, [0, 2.3, 0], { restitution: 0.7 });
let top = 0;
seconds(0.75);
for (let k = 0; k < 60; k++) { x.testSteps(1); top = Math.max(top, host.body(i).p[1] - 0.3); }
check("ball dropped from 2 m with e = 0.7, next height (m)", top, 2 * 0.49 * 0.85, 2 * 0.49 * 1.1);

x.testEmpty();
x.setParameter(0, 0);
let a = add(Shape.ball, cube, 1000, [-1, 3, 0], { v: [4, 0, 0], restitution: 1 }), b = add(Shape.ball, cube, 3000, [1, 3, 0.1], { restitution: 1 });
const energy = (...list) => list.reduce((s, k) => s + 0.5 * host.body(k).mass * length(host.body(k).v) ** 2, 0);
const before = energy(a, b), p0 = host.body(a).mass * 4;
seconds(0.8);
const p1 = [0, 1, 2].map(k => host.body(a).mass * host.body(a).v[k] + host.body(b).mass * host.body(b).v[k]);
check("elastic hit of two balls, momentum after / before", p1[0] / p0, 0.98, 1.02);
check("elastic hit of two balls, energy after / before", energy(a, b) / before, 0.93, 1.02);

// Euler's equations: a spinning plate keeps its angular momentum
x.testEmpty();
i = add(Shape.box, [0.5, 0.08, 0.25], 500, [0, 3, 0], { w: [0.05, 0.1, 6] });
const momentum = () => {
	const c = host.body(i), [qx, qy, qz, qw] = c.q, s = [0.5, 0.08, 0.25], I = [s[1] ** 2 + s[2] ** 2, s[0] ** 2 + s[2] ** 2, s[0] ** 2 + s[1] ** 2].map(v => v * c.mass / 3);
	const rotate = (v, w) => { const q = [w * qx, w * qy, w * qz]; const cross = (m, n) => [m[1] * n[2] - m[2] * n[1], m[2] * n[0] - m[0] * n[2], m[0] * n[1] - m[1] * n[0]];
		const t = cross(q, v).map(k => 2 * k), u = cross(q, t); return v.map((k, j) => k + qw * t[j] + u[j]); };
	return rotate(rotate(c.w, -1).map((v, j) => v * I[j]), 1);
};
const l0 = momentum();
seconds(1);
const l1 = momentum(), damping = 0.997 ** 60;
check("turning plate, change of direction of L (degrees)", Math.acos(Math.min(1, l0.reduce((s, v, k) => s + v * l1[k], 0) / length(l0) / length(l1))) * 57.3, 0, 1.5);
check("turning plate, |L| / expected with damping", length(l1) / length(l0) / damping, 0.97, 1.03);
x.setParameter(0, g);

x.testEmpty();
a = add(Shape.box, cube, 100, [0, 0.3, 0]);
b = add(Shape.box, cube, 10000, [0, 0.9, 0]);
seconds(5);
check("100 times the mass on top, height of the upper box (m)", host.body(b).p[1], 0.88, 0.901);

x.testEmpty();
a = add(Shape.box, [0.1, 0.1, 0.1], 0, [0, 5, 0]);
let previous = a;
for (let k = 0; k < 10; k++) {
	const link = add(Shape.box, [0.05, 0.15, 0.05], 1000, [0, 4.85 - k * 0.3, 0]);
	x.testJoint(previous, link, 0, 5 - k * 0.3, 0);
	previous = link;
}
i = add(Shape.ball, [0.35, 0, 0], 1000, [0, 1.65, 0], { v: [3, 0, 0] });
x.testJoint(previous, i, 0, 2, 0);
let gap = 0;
for (let k = 0; k < 40; k++) { x.testSteps(6); gap = Math.max(gap, x.testJointError()); }
check("chain with 60 times heavier ball, worst gap (m)", gap, 0, 0.02);

for (const [scene, name, limit] of [[0, "pyramid", 0.05], [1, "tower", 0.05]]) {
	x.loadScene(scene);
	const start = [];
	for (let k = 5; k < host.bodies; k++) start[k] = host.body(k).p;
	seconds(10);
	let drift = 0, speed = 0;
	for (let k = 5; k < host.bodies; k++) { drift = Math.max(drift, length(sub(host.body(k).p, start[k]))); speed = Math.max(speed, length(host.body(k).v)); }
	check(name + " after 10 s, largest movement (m)", drift, 0, limit);
	check(name + " after 10 s, largest speed (m/s)", speed, 0, 0.01);
	check(name + " after 10 s, deepest penetration (m)", x.testPenetration(), 0, 0.01);
}
x.loadScene(4);
seconds(14);
let sum = 0, low = 9;
for (let k = 5; k < host.bodies; k++) { sum += length(host.body(k).v); low = Math.min(low, host.body(k).p[1]); }
check("shape rain after 14 s, average speed (m/s)", sum / (host.bodies - 5), 0, 0.05);
check("shape rain after 14 s, deepest penetration (m)", x.testPenetration(), 0, 0.05);
check("shape rain, lowest center (m)", low, 0.05, 1);
done();
