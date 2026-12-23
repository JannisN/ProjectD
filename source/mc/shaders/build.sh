#!/bin/sh
# compiles the glsl shaders to spir-v (needs glslangValidator), the .spv files are checked in
cd "$(dirname "$0")"
set -e
glslangValidator --target-env vulkan1.0 -V raster.vert -o raster_vert.spv
glslangValidator --target-env vulkan1.0 -V raster.frag -o raster_frag.spv
glslangValidator --target-env vulkan1.0 -V sky.vert -o sky_vert.spv
glslangValidator --target-env vulkan1.0 -V sky.frag -o sky_frag.spv
glslangValidator --target-env vulkan1.0 -V water.frag -o water_frag.spv
glslangValidator --target-env vulkan1.0 -V water_absorb.frag -o water_absorb_frag.spv
glslangValidator --target-env vulkan1.0 -V shadow.vert -o shadow_vert.spv
glslangValidator --target-env vulkan1.0 -V hud.vert -o hud_vert.spv
glslangValidator --target-env vulkan1.0 -V hud.frag -o hud_frag.spv
for s in pathtrace temporal atrous composite taa; do
	glslangValidator --target-env vulkan1.2 -V $s.comp -o ${s}_comp.spv
done
