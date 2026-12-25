#!/bin/sh
# compiles the glsl shaders to spir-v (needs glslangValidator), the .spv files are checked in
cd "$(dirname "$0")"
set -e
for s in solid.vert solid.frag terrain.vert terrain.tesc terrain.tese terrain.frag shadow.vert grass.vert grass.frag water.vert surface.vert water.frag sprite.vert sprite.frag sky.vert sky.frag final.vert display.vert temporal.frag final.frag leaves.vert leaves.frag leafShadow.vert occlusion.frag shade.frag rays.frag hud.vert hud.frag; do
	glslangValidator --target-env vulkan1.0 -V $s -o "$(echo $s | tr . _).spv" --quiet
done
