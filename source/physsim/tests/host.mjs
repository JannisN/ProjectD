// Runs the script of index.html in node, with a minimal page around it. Without a graphics context all
// functions of webgl do nothing, tests/draw.mjs passes a real one.
import { readFileSync } from "node:fs";
import vm from "node:vm";

const folder = new URL("..", import.meta.url);

export async function start({ gl = null, width = 1280, height = 720, realTime = false } = {}) {
	const fake = tag => {
		const e = {
			tagName: (tag || "div").toUpperCase(), style: {}, children: [], listeners: {}, textContent: "", hidden: true, value: 0,
			classList: { add() {}, remove() {}, toggle() {} }, setAttribute() {}, append(...c) { e.children.push(...c); }, prepend() {}, blur() {},
			addEventListener(name, f) { e.listeners[name] = f; }, setPointerCapture() {},
			getContext: () => gl ?? emptyContext,
		};
		return e;
	};
	const emptyContext = new Proxy({}, { get: (_, name) => name == "getShaderParameter" || name == "getProgramParameter" ? () => true
		: name == "checkFramebufferStatus" ? () => 1 : name == "FRAMEBUFFER_COMPLETE" ? 1 : /^[A-Z]/.test(String(name)) ? 0 : () => ({}) });
	const elements = {};
	let tick = null, now = 0;
	const page = {
		console, WebAssembly, TextDecoder, Uint8Array, Uint32Array, Float32Array, Number, Math, Map, Object, Error, Date, atob,
		performance: { now: () => realTime ? performance.now() : now }, setTimeout: () => 0, clearTimeout() {},
		innerWidth: width, innerHeight: height, devicePixelRatio: 1, addEventListener() {},
		requestAnimationFrame: f => { tick = f; },
		document: { createElement: fake, getElementById: id => elements[id] ??= fake(), body: fake(), activeElement: null },
	};
	page.window = page;
	vm.createContext(page);
	const html = readFileSync(new URL("index.html", folder), "utf8");
	vm.runInContext(readFileSync(new URL("main.wasm.js", folder), "utf8").replace(/^const /, "var "), page);
	vm.runInContext(html.match(/<script>([\s\S]*)<\/script>/)[1], page);
	while (!tick) await new Promise(r => setTimeout(r, 5));
	const x = page.exports;
	return {
		exports: x, page, elements,
		frame(dt = 1 / 60) { now += dt * 1000; tick(); },
		body(i) {
			const f = new Float32Array(x.memory.buffer, x.testBody(i), 16);
			return { p: [...f.slice(0, 3)], v: [...f.slice(3, 6)], w: [...f.slice(6, 9)], mass: f[9], q: [...f.slice(10, 14)], kind: f[14], size: f[15] };
		},
		get bodies() { return x.testCount(0); },
	};
}
