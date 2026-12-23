#!/bin/sh
# Draws the textures again (texture_generator.d) and saves them here. Only needed after changing the generator, the
# images are checked in. Afterwards run shaders/build.sh and build.sh. Needs ldc2 and a c compiler for stb_image_write
set -e
cd "$(dirname "$0")/../.."
mkdir -p mc/bin
printf '#define STB_IMAGE_WRITE_IMPLEMENTATION\n#include "stb_image_write.h"\n' > mc/bin/png_writer.c
cc -O2 -I../extern/stb -c mc/bin/png_writer.c -o mc/bin/png_writer.o
ldc2 -defaultlib= -debuglib= -preview=in -O -I. -i mc/texture_generator.d object.d mc/bin/png_writer.o -of=mc/bin/texture_generator -L-lm -L../extern/build/stb.a
ldc2 -defaultlib= -debuglib= -preview=in -O -I. -i mc/blue_noise.d object.d -of=mc/bin/blue_noise -L-lm
rm -f mc/bin/blue_noise.o mc/bin/png_writer.c mc/bin/png_writer.o mc/bin/texture_generator.o
cd mc
./bin/texture_generator
./bin/blue_noise
rm -f bin/texture_generator bin/blue_noise
