#!/bin/sh
# Builds the game into sandbox/bin. Needs ldc2, glfw (../extern/glfw/build), stb (../extern/build/stb.a) and vulkan.
# The compiled shaders are checked in, shaders/build.sh makes them.
# The custom runtime (object.d) is used instead of druntime, see the comment at the top of object.d.
#   ./build.sh         the game
#   ./build.sh tests   the tests of the simulation (no graphics libraries needed), ./test.sh builds and runs them
set -e
cd "$(dirname "$0")/.."
mkdir -p sandbox/bin
FLAGS="-defaultlib= -debuglib= -preview=in -d -O3 -I."
if [ "$1" = "tests" ]; then
	ldc2 $FLAGS -i sandbox/tests.d object.d -of=sandbox/bin/tests -L-lm
else
	ldc2 $FLAGS -J../views -Jsandbox/shaders -Jsandbox/textures -i sandbox/main.d object.d -of=sandbox/bin/sandbox \
		-L../extern/glfw/build/src/libglfw3.a -L/usr/lib/libvulkan.so -L../extern/build/stb.a -L-lGL -L-lX11 -L-lm
fi
rm -f sandbox/bin/*.o
echo "built into sandbox/bin"
