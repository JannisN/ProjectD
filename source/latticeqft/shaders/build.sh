#!/bin/sh
# compiles the glsl shaders to spir-v (needs glslangValidator), the .spv files are checked in
cd "$(dirname "$0")"
set -e
for s in init flow_force flow_step plaquette measure polyakov wilson; do
	glslangValidator --target-env vulkan1.1 -V $s.comp -o $s.spv
done
glslangValidator --target-env vulkan1.1 -DHEATBATH -V update.comp -o heatbath.spv
glslangValidator --target-env vulkan1.1 -V update.comp -o overrelax.spv
