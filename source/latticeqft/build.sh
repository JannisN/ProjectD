#!/bin/sh
# Builds bin/latticeqft. Needs ldc2 and vulkan, the compiled shaders are checked in (shaders/build.sh makes them).
# The custom runtime (object.d) is used instead of druntime, see the comment at the top of object.d.
set -e
cd "$(dirname "$0")/.."
mkdir -p latticeqft/bin
ldc2 -defaultlib= -debuglib= -preview=in -O -I. -Jlatticeqft/shaders -Jlatticeqft -i latticeqft/main.d object.d \
	-of=latticeqft/bin/latticeqft -L/usr/lib/libvulkan.so -L-lm
rm -f latticeqft/bin/*.o
echo "built latticeqft/bin/latticeqft"
