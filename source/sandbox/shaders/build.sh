#!/bin/sh
# compiles the glsl shaders to spir-v (needs glslangValidator), the .spv files are checked in
cd "$(dirname "$0")"
set -e
for s in solid.vert solid.frag terrain.frag shadow.vert grass.vert grass.frag water.vert water.frag sprite.vert sprite.frag sky.vert sky.frag final.vert final.frag hud.vert hud.frag; do
	glslangValidator --target-env vulkan1.0 -V $s -o "$(echo $s | tr . _).spv"
done
