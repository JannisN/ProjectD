# Minecraft clone

Multiplayer block game written for the project's own D runtime (`object.d`, no GC/druntime). It has a creative and a survival mode.

Documentation of the algorithms:
[path tracer and post-processing](documentation/pathtracing.md),
[how the path tracer was improved, with measurements](documentation/pathtracing-improvements.md),
[textures](documentation/textures.md),
[network protocol](documentation/protocol.md),
[measuring the performance](documentation/performance.md).

| file | purpose |
|---|---|
| `world.d` | blocks, chunks, voxel raycast, player collision (shared by server and client) |
| `protocol.d`, `net.d` | binary protocol and non-blocking TCP (posix / winsock) |
| `server.d` | dedicated authoritative server (20 Hz tick, chunk streaming, block validation/broadcast) |
| `client_net.d` | client side of the protocol, world mirror, remote players |
| `bot.d` | headless test client |
| `redstone.d` | redstone simulation (server side) |
| `mechanics.d` | what pistons, doors, beds and tnt change in the world (server side) |
| `growth.d` | wheat and saplings that grow (server side) |
| `items.d` | items, tools, drops, recipes, the inventory (shared by server and client) |
| `survival.d`, `server_survival.d` | the rules of the survival mode for one player, and how the server applies them |
| `server_state.d` | saves minecarts and the players of the survival mode |
| `rails.d` | shapes of rails and the movement of minecarts on them (server side) |
| `guns.d`, `gun_models.d`, `gunplay.d` | numbers of the guns, their models, and what the client does with them (recoil, aiming, traces). Hits are decided in `server_survival.d` |
| `selection.d` | the outline of the block that is aimed at, with cracks while it breaks |
| `particles.d` | debris of broken blocks and explosions (client side) |
| `entity.d`, `entities.d` | the kinds of entities, and how the server spawns and moves them |
| `models.d` | box models of the blocks that are not full cubes (redstone parts, pistons, doors, stairs, plants, beds ...) |
| `mesh.d`, `vmath.d` | chunk mesher (also feeds the ray tracing acceleration structures), camera/matrix math |
| `renderer.d`, `gpu_data.d` | Vulkan renderer: rasterizer and hardware path tracer (ray queries, light grid, radiance cache, denoiser, see `shaders/common.glsl`); what it shares with the shaders |
| `debug_view.d` | the list of debug views of the path tracer (F4, `/debug`), `shaders/debug.comp` draws them |
| `lights.d` | list and grid of everything that glows, for the path tracer |
| `blue_noise.d` | makes `textures/blue_noise.bin` (`textures/build.sh`) |
| `capture.d`, `compare_images.d` | saving pictures with their full brightness, and a program that measures the error between two of them |
| `render_thread.d`, `threads.d` | runs the renderer in its own thread and hands frames and meshes over to it; threads for posix and windows |
| `perf.d` | measures the parts of a frame |
| `textures/`, `textures.d`, `texture_images.d`, `texture_generator.d` | the texture images, how they are arranged, how they are loaded, and the program that has drawn them (`textures/build.sh`) |
| `terrain.d` | world generation: oceans, mountains, rivers, biomes, caves, ravines, lava, ores, trees |
| `structures.d`, `structure_file.d` | structures that are placed randomly; they are files in `structures/`, see [structures/README.md](structures/README.md) |
| `chat.d`, `commands.d`, `server_commands.d` | chat lines and input, command parsing, the commands of the server |
| `light.d` | sky and block light for the rasterizer |
| `client.d` | GLFW client (the game thread): input, physics, block editing, what is visible |
| `hud.d` | heads up display: crosshair, hotbar, inventory, block icons, text (laid out with `../font.d`, glyphs from `views/free_pixel_regular_16test`) |
| `shaders/` | GLSL sources and the compiled `.spv` files (`shaders/build.sh` recompiles them) |

## Build and run

    ./build.sh            # server, bot, client into bin/   (./build.sh server skips the client)
    MC_PORT=25565 MC_SEED=1337 bin/server
    MC_HOST=localhost MC_NAME=alice bin/client
    MC_RENDERER=pathtrace bin/client       # start with the path tracer

The custom runtime does not pass command line arguments, so everything is configured with environment variables:
`MC_HOST`, `MC_PORT`, `MC_NAME`, `MC_SEED`, `MC_WORLD` (server; save file, default `world.mcw`, `none` disables saving; minecarts and survival players are in a second file with `.state` at the end), `MC_GAMEMODE=creative|survival` (server; mode of new players, default creative), `MC_TEXTURES=8|16|128` (client; default 16), `MC_RENDERER=raster|pathtrace`, `MC_SCALE` (render resolution in percent, default 100), `MC_NO_RT=1`, `MC_VALIDATION=1`, `MC_TIME=<seconds>` (stops the sun at this time), `MC_PERF=<file.csv>` (writes the times of every frame).

Controls: WASD, mouse, space (jump / fly up), shift (fly down), ctrl (sprint), F fly, left/right click break/place (left click on a creature hits it, right click also uses levers, doors, beds, treasure chests and minecarts, eats, shoots with the bow, puts on armor, and uses buckets, hoe, seeds and bones; with shift it places against levers and doors), shift gets out of a minecart, Q drop (survival mode, with ctrl the whole stack), middle click pick block, 1-9 / mouse wheel choose in the hotbar, E inventory, enter to chat, / to type a command, T textures, V anti aliasing on/off, G render scale 100/75/50 %, R switch renderer (reloads while a gun is in the hand in the survival mode, then use `/renderer`), F3 performance, F4 what the passes of the path tracer write (shift + F4 backwards),
with a gun left click shoots and right click aims, Esc release mouse (twice: quit).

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
| `/locate <watchtower\|cabin\|village\|dungeon\|town\|castle\|mansion\|pyramid\|mageTower\|mineshaft\|ship\|igloo\|ruins\|lighthouse\|windmill\|witchHut\|stoneCircle\|well\|crypt>` | where the nearest one is |
| `/gamemode <creative\|survival> [player]` | change the mode |
| `/give <item> [count]` | survival mode, names like `planks`, `ironPickaxe`, `minecart`, `rifle`, `bullets`, `bed`, `ironArmor` |
| `/summon <human\|sheep\|pig\|chicken\|cow\|zombie\|skeleton\|spider\|creeper\|minecart>` | in front of you |
| `/textures <8\|16\|128>` | texels per block |
| `/perf [file]` | writes the times of every frame into a table (default `perf.csv`), again to stop |
| `/tracing [part]` | turns parts of the path tracer on and off to compare: `lamps`, `temporal`, `spatial`, `cache`, `changes`, `bluenoise`, `variance` |
| `/debug all\|off\|<view> [brightness]` | shows what a pass of the path tracer writes, `/debug` lists the views ([what they mean](documentation/pathtracing.md#16-looking-at-the-images)) |
| `/reference <paths per pixel> [bounces] [file.pfm]` | the exact picture, averaged while the camera stands still. `/reference` alone goes back |
| `/capture <file.pfm>` | saves the picture with its full brightness |
| `/fly`, `/aa`, `/scale <25-100>`, `/renderer raster\|pathtrace`, `/clear` | settings of your client |

There are no permissions: every connected player can use every command. Start the server with `MC_COMMANDS=0` to turn off the ones that change the world or move players.

## Features
- Sky: gradient that turns orange and purple at dusk, sun, moon and stars (`shaders/sky.glsl`). Both renderers use it, and both light in HDR with the same tone mapping, so they have similar brightness.
- World: continents and oceans, rivers, hills, mountain ranges and beaches. Biomes: plains, meadow, forest, birch forest, taiga, swamp, desert and snow, each with its own trees and plants. Underground: caves, large caverns, ravines, lava at the bottom, glowstone, gravel and clay, and coal, iron, redstone, gold and diamond ore.
- World files remember which version of the generator made them. Files from before the biomes and structures above were added (`MCW1`) keep their old landscape, so that nothing that was built is torn apart. Start with another `MC_WORLD` to see the new one.
- Water is see through, you can swim in it (space swims up) and place it. It does not flow, but holes dug next to it fill up.
- Structures: a watchtower with a spiral staircase and a lamp, a cabin with a lever that switches its redstone lamp, and villages that are stitched together at random from a well plaza, roads, crossings, houses, farms, lamp posts and tnt sheds, and dungeons deep underground, entered through a spiral stairwell: rooms, corridors, stairs, prison cells, cisterns, treasure and tnt vaults. Larger ones are towns with a market, castles with a keep and towers, mansions, desert pyramids with a hidden chamber, mineshafts and crypts. Mage towers, ships on the sea, igloos, ruins, lighthouses on the coast, windmills, witch huts in the swamp, stone circles and wells are smaller. Many hide a treasure chest: right click opens it and gives what is inside. To add one, write a `.mcs` file ([format](structures/README.md)).
- Rasterizer lighting: shadow map of the sun / moon (2048x2048, 64 blocks around the camera), sky light that fades into caves, under trees and with water depth, light from lamps, smooth per vertex, and ambient occlusion.
- HUD: the block you look at (with its position) in the top left, the crosshair and a hotbar of 9 slots with 3D icons of the blocks, the name of the selected one above it. E opens the inventory with all blocks: click one to put it into the selected slot, or point at it and press 1-9. It is drawn at window resolution after anti aliasing, so the text stays sharp at every render scale (`shaders/hud.vert`, `hud.frag`).
- Day/night cycle (20 minutes per day, synchronized by the server): moving sun, moon light, sky colors in both renderers.
- Emissive lamp blocks (light up the surroundings in the path tracer).
- The server saves every block edit to the world file and replays it on start (the seed is stored in the file).
- Path tracer: about four rays per pixel. The first hit is rasterized, one ray each goes to the sun and to a lamp that is chosen among all lamps nearby, and one collects the light that has bounced, which it reads from a cache on the faces of the blocks that contains all further bounces.
- Path tracer denoising: direct and indirect light are separated from the albedo, accumulated over frames with motion vectors (also for animals and other moving things; the history is shortened only where the light really changes) and filtered with an edge-stopping a-trous filter.
- Temporal anti aliasing and upscaling (`shaders/taa.comp`) for both renderers: jittered projection, reprojection with motion vectors (path tracer) or the depth of the scene (rasterizer), variance clipping against ghosting. With a render scale below 100 % it is also the upscaler, which makes the path tracer a lot faster.
- Baked ambient occlusion in the rasterizer. The path tracer computes occlusion itself.
- Performance: view frustum culling, chunks are drawn from near to far, the next frame is prepared while the gpu still draws the last one, acceleration structures are built lazily and in one batch per frame instead of one blocking submit per chunk.
- Custom block models (`models.d`): every redstone part has its own shape. Wires connect to their neighbours, the lever handle tilts, the inverter is a torch on a plate. You aim at the shape, not the whole voxel, and can walk through wires, levers and inverters.
- Textures and normal maps: images in `textures/`, used by both renderers. There are three sets: 8 x 8 texels per block (plain grain), 16 x 16 (pixel art, default) and 128 x 128 (detailed). The normal map always has the same size as the colors. T, `/textures` and `MC_TEXTURES` choose one. See [documentation/textures.md](documentation/textures.md).
- Entities: humans, sheep, pigs, cows and chickens appear around the players and walk about. Animals mostly live on grass and snow. They jump up steps, avoid water and drops, flee when you hit them, and explosions throw them around. The server simulates them and the clients animate them. `/summon` creates one in front of you; start the server with `MC_ENTITIES=<n>` to change how many there can be (default 48, 0 turns them off). Creatures are not saved. In creative mode a hit takes 5 health, so a chicken (4) dies at once.
- Torches stand on the ground and light their surroundings; they break when the ground below goes.
- Building blocks: slabs and stairs of planks, cobblestone, stone bricks and sandstone, three kinds of wood, wool in six colors, glass, bricks, bookshelves, fences, lanterns and more. Stairs turn towards you when they are placed. Ladders hang on walls and can be climbed.
- Lava glows, hurts and slows down. Next to water it becomes obsidian, which explosions do not destroy. A bucket takes water or lava and pours it somewhere else.
- Plants need the right ground (a cactus sand, wheat farmland, a lily pad water) and break when it goes.
- Sand and gravel fall when there is nothing below it (sand that the terrain generator left in the air stays until something next to it changes).
- The block you aim at has a thin dark outline with smooth edges. Breaking blocks or explosions throw particles.
- Redstone: redstone block, lever (right click toggles), redstone wire (strength 15, -1 per block), redstone lamp and inverter. The simulation runs on the server at 10 Hz. An inverter is on while the block *below* it is not powered, and it powers every other side. A wire loop from its side down to the block below it is a clock. Lit parts glow in the path tracer.
- Pistons face the player when placed (also up and down). A powered piston pushes up to 12 blocks, wires, levers and inverters in the way are broken, doors cannot be moved. Sticky pistons (green face) pull the block in front of them back when they retract.
- Doors are two blocks high. Right click or redstone power opens and closes them.
- TNT: redstone power lights it, it blinks and explodes after 2.5 seconds, destroys the blocks around it, lights other tnt and throws players back. Water survives.
- Rails connect to their neighbours on their own: straight, curves, and slopes of one block. They need ground. A powered rail speeds a minecart up when it has redstone power (it passes the power on to 8 more rails) and is a brake without it. At a wall it starts a minecart that stands still.
- Minecarts: place one on a rail with right click, right click again to get in, shift to get out. W / S push a little. They roll down slopes, push each other and people push them by walking into them; at the end of the track they roll on over the ground. Left click takes them away. They are saved.

- The renderer runs in its own thread: input, network and physics go on while a frame is drawn.
- Guns: a pistol, an automatic rifle and a shotgun. Left click shoots, right click looks through the sights (more precise, a bit of zoom). They hurt less at a distance, hits on the head count twice, and bullets light tnt. Players in the creative mode cannot be hurt and have unlimited bullets.

| | damage | shots per second | magazine | reload |
|---|---|---|---|---|
| pistol | 5 | 4.5 | 12 | 1.2 s |
| rifle | 6 | 9 | 30 | 2 s |
| shotgun | 8 x 3 | 1.2 | 6 | 2.4 s |

## Survival mode
Start the server with `MC_GAMEMODE=survival`, or type `/gamemode survival`. Every player has their own mode.

- Blocks take time to break (hold the left button, cracks show the progress) and drop items. The right tool is faster; stone and ores give nothing without a pickaxe, iron and redstone ore need one of stone. Tools wear out.
- E opens the inventory (36 slots) and the recipes. Bright recipes are possible, yellow ones need a crafting table or furnace close by, point at one to see what it needs, click to make it. Left click takes a stack and puts it down, right click a single piece; clicking above the window throws it away.
- A start: wood, planks, crafting table, wooden pickaxe, cobblestone, furnace and stone pickaxe, then coal and iron from caves.
- 20 health and 20 food. Walking, breaking blocks and healing make hungry. With 16 food or more one heals, with 0 one starves (down to 1 health). Animals drop meat, leaves sometimes apples. The furnace cooks meat.
- Guns are made of iron at the crafting table and are empty at first. 16 bullets take an iron ingot and coal. R reloads, the numbers next to the hotbar are the magazine and the bullets in the inventory. Players can shoot each other, except in the first 1.5 seconds after a new start.
- Falling more than 3 blocks, explosions, zombies and staying under water for more than 10 seconds hurt.
- Monsters appear at night and in dark places without lamps nearby, only for players in this mode. Zombies hit, skeletons shoot arrows, spiders jump, and creepers explode when they are close (run, and they calm down). The sun burns zombies and skeletons.
- Gold and diamonds lie deep and need an iron pickaxe. Tools of diamond are the fastest.
- Armor: right click puts it on, or move it into the slot next to the inventory. It takes a part of the damage by monsters, arrows, shots and explosions, and wears out.

| | leather | gold | iron | diamond |
|---|---|---|---|---|
| less damage | 25 % | 40 % | 50 % | 70 % |

- Bow: right click shoots an arrow. Spiders drop string for it, chickens feathers and skeletons arrows. Arrows that miss can be collected.
- Farming: a hoe turns grass into farmland, seeds (from tall grass) are sown on it. Wheat grows three times as fast with water within 4 blocks and becomes bread, pies and hay. Leaves drop saplings, which become trees. The bones of skeletons make plants grow at once. Plants need light and only grow near players.
- Beds: wool and planks. Right click makes it the place where you start again. At night it also becomes morning if half of the players sleep and no monster is near.
- Campfires and cacti hurt whoever touches them, cobwebs hold you and stop a fall.
- Who dies leaves everything where it happened (for 5 minutes) and starts again at their bed, or at the spawn point without one.
- Players are remembered by their name, without a password: play on servers of people you trust.
