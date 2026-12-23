#!/bin/sh
# Builds the minecraft server, the headless test bot and the graphical client into mc/bin.
# The custom runtime (object.d) is used instead of druntime, see the comment at the top of object.d.
# Needs ldc2; the client additionally needs glfw (../extern/glfw/build), stb (../extern/build/stb.a) and vulkan.
#   ./build.sh            server, bot and client
#   ./build.sh server     only the server and the bot (no graphics libraries needed)
set -e
cd "$(dirname "$0")/.."
mkdir -p mc/bin
FLAGS="-defaultlib= -debuglib= -preview=in -O -I."
ldc2 $FLAGS -Jmc/structures -i mc/server.d object.d -of=mc/bin/server
ldc2 $FLAGS -i mc/bot.d object.d -of=mc/bin/bot
if [ "$1" != "server" ]; then
	# linux. On windows link glfw3.lib, vulkan-1.lib and stb; on macos use the glfw/stb archives and the vulkan loader (moltenvk)
	ldc2 $FLAGS -J../views -Jmc/shaders -Jmc/textures -i mc/client.d object.d -of=mc/bin/client \
		-L../extern/glfw/build/src/libglfw3.a -L/usr/lib/libvulkan.so -L../extern/build/stb.a -L-lGL -L-lX11
fi
rm -f mc/bin/*.o
echo "built into mc/bin"
