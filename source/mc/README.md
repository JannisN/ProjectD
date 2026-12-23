# Minecraft clone

Multiplayer block game written for the project's own D runtime (`object.d`, no GC/druntime).

| file | purpose |
|---|---|
| `world.d` | blocks, chunks, terrain generation, voxel raycast, player collision (shared by server and client) |
| `protocol.d`, `net.d` | binary protocol and non-blocking TCP (posix / winsock) |
| `server.d` | dedicated authoritative server (20 Hz tick, chunk streaming, block validation/broadcast) |
| `client_net.d` | client side of the protocol, world mirror, remote players |
| `bot.d` | headless test client |
| `redstone.d` | redstone simulation (server side) |
| `mesh.d`, `vmath.d` | chunk mesher (also feeds the ray tracing acceleration structures), camera/matrix math |
| `renderer.d` | Vulkan renderer: rasterizer and hardware path tracer (ray queries) with a denoiser (temporal reprojection + a-trous filter, see `shaders/common.glsl`) |
| `client.d` | GLFW client: input, physics, block editing |
| `shaders/` | GLSL sources and the compiled `.spv` files (`shaders/build.sh` recompiles them) |

## Build and run

    ./build.sh            # server, bot, client into bin/   (./build.sh server skips the client)
    MC_PORT=25565 MC_SEED=1337 bin/server
    MC_HOST=localhost MC_NAME=alice bin/client
    MC_RENDERER=pathtrace bin/client       # start with the path tracer

The custom runtime does not pass command line arguments, so everything is configured with environment variables:
`MC_HOST`, `MC_PORT`, `MC_NAME`, `MC_SEED`, `MC_WORLD` (server; save file, default `world.mcw`, `none` disables saving), `MC_RENDERER=raster|pathtrace`, `MC_SCALE` (render resolution in percent, default 100), `MC_NO_RT=1`, `MC_VALIDATION=1`.

Controls: WASD, mouse, space (jump / fly up), shift (fly down), ctrl (sprint), F fly, left/right click break/place, 1-9 / Q / E choose a block, T anti aliasing on/off, G render scale 100/75/50 %, R switch renderer, Esc release mouse (twice: quit).

Headless multiplayer test: start `bin/server`, then two `MC_NAME=a MC_SECONDS=4 bin/bot` (one with `MC_PLACE=1`).

## Features
- Day/night cycle (300 s per day, synchronized by the server): moving sun, moon light, sky colors in both renderers.
- Emissive lamp blocks (light up the surroundings in the path tracer).
- The server saves every block edit to the world file and replays it on start (the seed is stored in the file).
- Path tracer denoising: the lighting is separated from the albedo, accumulated over frames with reprojection (history is shortened when blocks change or players are around) and filtered with an edge-stopping a-trous filter.
- Temporal anti aliasing and upscaling (`shaders/taa.comp`) for both renderers: jittered projection in the rasterizer, reprojection with the depth of the scene, variance clipping against ghosting. With a render scale below 100 % it is also the upscaler, which makes the path tracer a lot faster.
- Baked ambient occlusion and a procedural 8x8 texture per block face. The path tracer computes occlusion itself.
- Performance: view frustum culling (rasterizer), acceleration structures are built lazily and in one batch per frame instead of one blocking submit per chunk.
- Redstone: redstone block, lever (right click toggles), redstone wire (strength 15, -1 per block), redstone lamp and inverter. The simulation runs on the server at 10 Hz. An inverter is on while the block *below* it is not powered, and it powers every other side. A wire loop from its side down to the block below it is a clock. Lit parts glow in the path tracer.
