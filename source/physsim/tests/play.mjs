// Plays every scene with random tools, clicks, gravity and camera, nothing may break.   usage: node tests/play.mjs [first scene] [last scene]
import { host, x, check, soft, water, done } from "./check.mjs";
let seed = 7;
const random = (a, b) => { seed = (seed * 16807) % 2147483647; return a + (b - a) * seed / 2147483647; };
for (let scene = Number(process.argv[2] ?? 0); scene <= Number(process.argv[3] ?? 11); scene++) {
	x.loadScene(scene);
	x.setParameter(0, 9.81);
	for (let k = 0; k < 24; k++) {
		x.setTool(Math.floor(random(0, 6)), Math.floor(random(0, 5)));
		if (k % 8 == 5) x.setParameter(0, random(-3, 20));
		x.pointerMove(random(-0.6, 0.6), random(-0.6, 0.5));
		x.pointerDown(k % 6 == 0 ? 1 : 0);
		for (let i = 0; i < 10; i++) {
			x.pointerMove(random(-0.6, 0.6), random(-0.6, 0.5));
			for (let f = 0; f < 2; f++) host.frame();
		}
		x.pointerUp(0);
		x.pointerUp(1);
	}
	x.setParameter(0, 9.81);
	x.testSteps(120);
	let bad = 0, fastest = 0;
	for (let i = 0; i < x.testCount(0); i++) {
		const b = host.body(i), values = [...b.p, ...b.v, ...b.w, ...b.q];
		if (!values.every(Number.isFinite)) bad++; else fastest = Math.max(fastest, Math.hypot(...b.v));
	}
	for (let i = 0; i < x.testCount(5); i++) if (![...soft(i).p, ...soft(i).v, soft(i).volume].every(Number.isFinite)) bad++;
	bad += x.testCount(3) ? water().bad : 0;
	check("scene " + scene + " after playing, broken values", bad, 0, 0);
	check("scene " + scene + " after playing, fastest body (m/s)", fastest, 0, 40);
}
done();
