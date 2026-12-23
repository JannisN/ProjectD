#!/bin/sh
# compiles the glsl shaders to spir-v (needs glslangValidator), the .spv files are checked in
cd "$(dirname "$0")"
set -e
glslangValidator --target-env vulkan1.0 -V raster.vert -o raster_vert.spv
glslangValidator --target-env vulkan1.0 -V raster.frag -o raster_frag.spv
for s in pathtrace temporal atrous composite taa; do
	glslangValidator --target-env vulkan1.2 -V $s.comp -o ${s}_comp.spv
done
