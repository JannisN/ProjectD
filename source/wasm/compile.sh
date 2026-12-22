#!/bin/sh
# usage: ./compile.sh [module]
#   module = rttest (default, port of ../rttest.d) or main (small rotating cube demo)
# output: main.wasm and main.wasm.js (the wasm as base64 for index.html), open index.html in a browser
# everything except the files in this folder is shared with the native build
cd "$(dirname "$0")" || exit 1
module=${1:-rttest}
exports="-L--export=frame"
if [ "$module" = rttest ]; then
	exports="$exports -L--export=mouseButton"
fi
ldc2 -i=. -i=std -I. -I.. -J../../views -L-allow-undefined $exports -mtriple=wasm32-unknown-unknown-wasm $module.d ../object.d ../webassembly.d ../functions.d ../utils.d -of=main.wasm || exit 1
echo "const wasmBase64 = '$(base64 -w0 main.wasm)';" > main.wasm.js
