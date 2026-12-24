#!/bin/sh
# usage: ./compile.sh
# output: main.wasm and main.wasm.js (the wasm as base64 for index.html), open index.html in a browser
# uses the webgl wrapper of ../wasm, the shaders (*.vert, *.frag) are embedded into the wasm
cd "$(dirname "$0")" || exit 1
exports="-L--export=frame -L--export=setParameter -L--export=mouseDrag -L--export=mouseWheel"
ldc2 -O2 -i=. -i=std -I. -I.. -J. -L-allow-undefined $exports -mtriple=wasm32-unknown-unknown-wasm main.d ../wasm/gl.d ../object.d ../webassembly.d ../functions.d ../utils.d -of=main.wasm || exit 1
echo "const wasmBase64 = '$(base64 -w0 main.wasm)';" > main.wasm.js
