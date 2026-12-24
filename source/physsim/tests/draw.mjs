// Draws a scene without a browser and writes a png.
// usage: node --experimental-ffi tests/draw.mjs out.png scene seconds [width height] [javascript with h = host, x = exports, game time runs with h.frame()]
import { writeFileSync } from "node:fs";
import { deflateSync, crc32 } from "node:zlib";
import { start } from "./host.mjs";
import { createContext } from "./gles.mjs";

const [out, scene, seconds, w = 1280, height_ = 720, script] = process.argv.slice(2);
const width = Number(w), height = Number(height_);
const gl = createContext(width, height);
const h = await start({ gl, width, height }), x = h.exports;
x.loadScene(Number(scene));
if (script) await new (Object.getPrototypeOf(async () => {}).constructor)("h", "x", script)(h, x);
x.testSteps(Math.round(Number(seconds) * 60));
const before = performance.now();
h.frame();
h.frame();
const pixels = gl.pixels(), error = gl.error();
console.log(out, "2 frames", (performance.now() - before).toFixed(0), "ms, gl error", error, h.elements.error?.textContent ?? "");

const rows = Buffer.alloc((width * 3 + 1) * height);
for (let y = 0; y < height; y++) {
	for (let i = 0; i < width; i++) pixels.copy(rows, y * (width * 3 + 1) + 1 + i * 3, (height - 1 - y) * width * 4 + i * 4, (height - 1 - y) * width * 4 + i * 4 + 3);
}
const chunk = (type, data) => {
	const body = Buffer.concat([Buffer.from(type), data]), head = Buffer.alloc(4), tail = Buffer.alloc(4);
	head.writeUInt32BE(data.length);
	tail.writeUInt32BE(crc32(body));
	return Buffer.concat([head, body, tail]);
};
const info = Buffer.alloc(13);
info.writeUInt32BE(width, 0);
info.writeUInt32BE(height, 4);
info.set([8, 2, 0, 0, 0], 8);
writeFileSync(out, Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk("IHDR", info), chunk("IDAT", deflateSync(rows)), chunk("IEND", Buffer.alloc(0))]));
process.exit(error ? 1 : 0);
