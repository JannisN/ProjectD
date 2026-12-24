#!/bin/sh
# output: main.wasm and main.wasm.js (the wasm as base64 for index.html), open index.html in a browser
cd "$(dirname "$0")" || exit 1
ldc2 -i=. -i=std -I. -I.. -L-allow-undefined -L--export=frame -mtriple=wasm32-unknown-unknown-wasm main.d ../object.d ../webassembly.d ../functions.d ../utils.d -of=main.wasm || exit 1
echo "const wasmBase64 = '$(base64 -w0 main.wasm)';" > main.wasm.js
rm -f main.o
