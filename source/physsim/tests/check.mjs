// small helpers of the tests
import { start } from "./host.mjs";
export const host = await start();
export const x = host.exports;
export const length = a => Math.hypot(...a);
export const sub = (a, b) => a.map((v, i) => v - b[i]);
let failed = 0;
export function check(name, value, low, high) {
	const ok = value >= low && value <= high;
	if (!ok) failed++;
	console.log((ok ? "ok      " : "FAILED  ") + name.padEnd(58) + String(+value.toPrecision(4)).padStart(10) + "   expected " + low + " .. " + high);
}
export const Shape = { ball: 0, box: 1, cylinder: 2, octahedron: 3, icosahedron: 4 };
export const seconds = s => x.testSteps(Math.round(s * 60));
export function add(kind, size, density, p, { v, w, friction, restitution } = {}) {
	const i = x.testAddBody(kind, ...size, density, ...p);
	if (v) x.testSetBody(i, 0, ...v);
	if (w) x.testSetBody(i, 1, ...w);
	if (friction !== undefined || restitution !== undefined) x.testSetBody(i, 2, friction ?? 0.5, restitution ?? 0, 0);
	return i;
}
export function done() { process.exit(failed ? 1 : 0); }
export function soft(i) {
	const f = new Float32Array(x.memory.buffer, x.testSoft(i), 12);
	return { p: [...f.slice(0, 3)], v: [...f.slice(3, 6)], volume: f[6], lowest: f[7], height: f[8], mass: f[9], width: f[10], rest: f[11] };
}
export function water() {
	const f = new Float32Array(x.memory.buffer, x.testWater(), 10);
	return { count: x.testCount(3), height: f[0], top: f[1], energy: f[2], fastest: f[3], x: f[4], residual: f[5], px: f[6], pz: f[7], bad: f[8] };
}
