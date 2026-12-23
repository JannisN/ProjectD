# Minecraft clone

Multiplayer block game written for the project's own D runtime (`object.d`, no GC/druntime).

| file | purpose |
|---|---|
| `world.d` | blocks, chunks, voxel raycast, player collision (shared by server and client) |
| `protocol.d`, `net.d` | binary protocol and non-blocking TCP (posix / winsock) |
| `server.d` | dedicated authoritative server (20 Hz tick, chunk streaming, block validation/broadcast) |
| `client_net.d` | client side of the protocol, world mirror, remote players |
| `bot.d` | headless test client |
| `redstone.d` | redstone simulation (server side) |
| `mechanics.d` | what pistons, doors and tnt change in the world (server side) |
| `entity.d`, `entities.d` | the kinds of entities, and how the server spawns and moves them |
| `models.d` | box models of the blocks that are not full cubes (redstone parts, pistons, doors, tnt) |
| `mesh.d`, `vmath.d` | chunk mesher (also feeds the ray tracing acceleration structures), camera/matrix math |
| `renderer.d` | Vulkan renderer: rasterizer and hardware path tracer (ray queries) with a denoiser (temporal reprojection + a-trous filter, see `shaders/common.glsl`) |
| `terrain.d` | world generation: oceans, mountains, biomes, caves, water, trees |
| `structures.d`, `structure_file.d` | structures that are placed randomly; they are files in `structures/`, see [structures/README.md](structures/README.md) |
| `chat.d`, `commands.d`, `server_commands.d` | chat lines and input, command parsing, the commands of the server |
| `light.d` | sky and block light for the rasterizer |
| `client.d` | GLFW client: input, physics, block editing |
| `hud.d` | heads up display: crosshair, hotbar, inventory, block icons, text (laid out with `../font.d`, glyphs from `views/free_pixel_regular_16test`) |
| `shaders/` | GLSL sources and the compiled `.spv` files (`shaders/build.sh` recompiles them) |

## Build and run

    ./build.sh            # server, bot, client into bin/   (./build.sh server skips the client)
    MC_PORT=25565 MC_SEED=1337 bin/server
    MC_HOST=localhost MC_NAME=alice bin/client
    MC_RENDERER=pathtrace bin/client       # start with the path tracer

The custom runtime does not pass command line arguments, so everything is configured with environment variables:
`MC_HOST`, `MC_PORT`, `MC_NAME`, `MC_SEED`, `MC_WORLD` (server; save file, default `world.mcw`, `none` disables saving), `MC_RENDERER=raster|pathtrace`, `MC_SCALE` (render resolution in percent, default 100), `MC_NO_RT=1`, `MC_VALIDATION=1`.

Controls: WASD, mouse, space (jump / fly up), shift (fly down), ctrl (sprint), F fly, left/right click break/place (right click also uses levers and doors, with shift it places against them), middle click pick block, 1-9 / mouse wheel choose in the hotbar, E inventory, enter to chat, / to type a command, V anti aliasing on/off, G render scale 100/75/50 %, R switch renderer, Esc release mouse (twice: quit).

Render distance: `/distance <2-16>` while playing, or `MC_DISTANCE=<chunks>` when starting the client. The default is 6 chunks. The fog of the rasterizer moves with it; larger distances need more memory and take longer to load.

Headless multiplayer test: start `bin/server`, then two `MC_NAME=a MC_SECONDS=4 bin/bot` (one with `MC_PLACE=1`).

## Chat and commands
Enter opens the chat, `/` starts a command. Up / down recall what you typed before.

| command | |
|---|---|
| `/help`, `/list`, `/seed` | information |
| `/time [day\|noon\|night\|midnight\|seconds]` | show or set the time of day |
| `/tp <player>`, `/tp <x> <z>`, `/tp <x> <y> <z>`, `/spawn` | teleport, `~` or `~5` are relative to you |
| `/setblock <x> <y> <z> <block>`, `/fill <x y z> <x y z> <block>` | change blocks (at most 4096 per fill) |
| `/locate <watchtower\|cabin\|village\|dungeon>` | where the nearest one is |
| `/fly`, `/aa`, `/scale <25-100>`, `/renderer raster\|pathtrace`, `/clear` | settings of your client |

There are no permissions: every connected player can use every command. Start the server with `MC_COMMANDS=0` to turn off the ones that change the world or move players.

## Features
- Sky: gradient that turns orange and purple at dusk, sun, moon and stars (`shaders/sky.glsl`). Both renderers use it, and both light in HDR with the same tone mapping, so they have similar brightness.
- World: continents and oceans, hills, mountain ranges, beaches, plains, forests, deserts, snow and caves. Water is see through, you can swim in it (space swims up) and place it. It does not flow, but holes dug next to it fill up.
- Structures: a watchtower with a spiral staircase and a lamp, a cabin with a lever that switches its redstone lamp, and villages that are stitched together at random from a well plaza, roads, crossings, houses, farms, lamp posts and tnt sheds, and dungeons deep underground, entered through a spiral stairwell: rooms, corridors, stairs, prison cells, cisterns, treasure and tnt vaults. To add one, write a `.mcs` file ([format](structures/README.md)).
- Rasterizer lighting: shadow map of the sun / moon (2048x2048, 64 blocks around the camera), sky light that fades into caves, under trees and with water depth, light from lamps, smooth per vertex, and ambient occlusion.
- HUD: the block you look at (with its position) in the top left, the crosshair and a hotbar of 9 slots with 3D icons of the blocks, the name of the selected one above it. E opens the inventory with all blocks: click one to put it into the selected slot, or point at it and press 1-9. It is drawn at window resolution after anti aliasing, so the text stays sharp at every render scale (`shaders/hud.vert`, `hud.frag`).
- Day/night cycle (20 minutes per day, synchronized by the server): moving sun, moon light, sky colors in both renderers.
- Emissive lamp blocks (light up the surroundings in the path tracer).
- The server saves every block edit to the world file and replays it on start (the seed is stored in the file).
- Path tracer denoising: the lighting is separated from the albedo, accumulated over frames with reprojection (history is shortened when blocks change or players are around) and filtered with an edge-stopping a-trous filter.
- Temporal anti aliasing and upscaling (`shaders/taa.comp`) for both renderers: jittered projection in the rasterizer, reprojection with the depth of the scene, variance clipping against ghosting. With a render scale below 100 % it is also the upscaler, which makes the path tracer a lot faster.
- Baked ambient occlusion and a procedural 8x8 texture per block face. The path tracer computes occlusion itself.
- Performance: view frustum culling (rasterizer), acceleration structures are built lazily and in one batch per frame instead of one blocking submit per chunk.
- Custom block models (`models.d`): every redstone part has its own shape. Wires connect to their neighbours, the lever handle tilts, the inverter is a torch on a plate. You aim at the shape, not the whole voxel, and can walk through wires, levers and inverters.
- Entities: humans with different skin, hair and clothes appear around the players and walk about. They jump up steps, avoid water and drops, and explosions throw them around. The server simulates them and the clients animate them. `/summon human` creates one in front of you; start the server with `MC_ENTITIES=<n>` to change how many there can be (default 48, 0 turns them off). They are not saved.
- Redstone: redstone block, lever (right click toggles), redstone wire (strength 15, -1 per block), redstone lamp and inverter. The simulation runs on the server at 10 Hz. An inverter is on while the block *below* it is not powered, and it powers every other side. A wire loop from its side down to the block below it is a clock. Lit parts glow in the path tracer.
- Pistons face the player when placed (also up and down). A powered piston pushes up to 12 blocks, wires, levers and inverters in the way are broken, doors cannot be moved. Sticky pistons (green face) pull the block in front of them back when they retract.
- Doors are two blocks high. Right click or redstone power opens and closes them.
- TNT: redstone power lights it, it blinks and explodes after 2.5 seconds, destroys the blocks around it, lights other tnt and throws players back. Water survives.
