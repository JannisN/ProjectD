#!/bin/sh
# usage: ./compile.sh
# output: main.wasm and main.wasm.js (the wasm as base64 for index.html), open index.html in a browser
# uses the webgl wrapper of ../wasm, the shaders (shaders/) are embedded into the wasm
cd "$(dirname "$0")" || exit 1
exports=""
for name in frame mouseMove useItem startLevel previewLevel restartLevel setPaused testState; do
	exports="$exports -L--export=$name"
done
ldc2 -O2 -i=. -i=-std -i=-core -i=-ldc -I. -I.. -Jshaders -L-allow-undefined $exports -mtriple=wasm32-unknown-unknown-wasm main.d ../wasm/gl.d ../object.d ../webassembly.d ../functions.d ../utils.d -of=main.wasm || exit 1
rm -f main.o
echo "const wasmBase64 = '$(base64 -w0 main.wasm)';" > main.wasm.js
