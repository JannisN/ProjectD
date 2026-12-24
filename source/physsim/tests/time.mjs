// Time per step of all scenes. Nothing else should run at the same time.   usage: node tests/time.mjs [scenes]
import { x, check, done } from "./check.mjs";
const list = process.argv.length > 2 ? process.argv.slice(2).map(Number) : [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11];
for (const scene of list) {
	x.loadScene(scene);
	x.testSteps(30);
	const times = [];
	for (let k = 0; k < 90; k++) { const t = performance.now(); x.testSteps(1); times.push(performance.now() - t); }
	times.sort((a, b) => a - b);
	check("scene " + scene + ": " + x.testCount(0) + " bodies, " + x.testCount(2) + " vertices, " + x.testCount(3) + " drops, 95 % (ms)", times[85], 0, 14);
}
done();
