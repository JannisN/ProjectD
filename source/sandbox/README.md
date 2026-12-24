# Sandbox

An island to dig in, flood, build on and blow up. Terrain, water, rigid bodies and structures all act on each other.
The graphics are a rasterizer for now, a path tracer can follow.

## Build and run

    ./build.sh          # needs ldc2, vulkan, ../extern/glfw/build and ../extern/build/stb.a
    bin/sandbox
    ./test.sh           # tests of the simulation, no graphics needed
    shaders/build.sh    # only after changing shaders, needs glslangValidator

`SANDBOX_SIZE=1920x1080` sets the window size, `SANDBOX_VALIDATION=1` turns on the validation layer.

## Controls

| Key | |
|---|---|
| WASD, Space, Ctrl, Shift | move, jump / up, down, run |
| F | fly |
| 1-7, Tab | tool: dig, level, water, build, objects, grab, bomb |
| left / right mouse, wheel, Q / E | use the tool, its size, its variant (explained on the screen) |
| X, R, T, C | build: material, turn, tilt, anchored or loose. Shift: no grid |
| P, G | pause, let the water erode the ground |
| F1, F2, F3 | help, picture, statistics |
| F5, F9 | save, load (`sandbox.save`) |
| Backspace | new island |
| Esc | release the mouse, then quit |

Things to try: pour sand (tool 1, `E` until it adds sand), dig a wide hall under a meadow, dam the outflow of the lake and bomb the dam, dig away the ground under a house,
tunnel from the lake through a hill, build a loose raft and put it on the water.

## How it works

The simulation runs at a fixed 60 Hz (`simulation.d`) and knows nothing about the renderer.

- `terrain.d`: signed distances on a grid of 256x96x256 nodes, 0.5 m apart, so caves and overhangs work.
  The island is made from noise, then simulated rain cuts valleys into it. Surface nets make the mesh, in chunks that
  are only rebuilt after a change.
- `landslide.d`: sand flows until it lies at its angle of repose, soil holds small steps but not high walls, and roofs
  that are too wide for their ground cave in. Rock holds. Only columns near a change are looked at.
- `water.d`: shallow water in columns. A column can hold up to 4 separate layers, so water also flows through
  tunnels and under bridges. Bodies displace it, and it carries and pushes them. Foam is made where water falls and
  drifts with the current, the open sea has swell, and the ground gets wet and dries.
- `bodies.d`, `collision.d`, `solver.d`: rigid bodies made of convex parts, with 4 substeps of a soft contact solver.
  Hard impacts leave craters.
- `structures.d`: anchored parts need a connection to the ground. What loses its support, or is hit too hard,
  breaks off as a new body.
- `player.d`, `game.d`, `hud.d`: walking and swimming, tools, text. `save.d`: saved games.

## Graphics

`renderer.d` gets the terrain chunks and a `Scene`: camera, sun, instances of a few unit shapes, the water mesh, the
moisture of the ground and the HUD. It draws, in this order: shadow maps, the scene without water, the water (which bends,
filters and mirrors the picture below it), spray and smoke, tone mapping. All materials are computed in the shaders,
there are no textures. `terrain.frag` has the kinds of ground, `water.frag` the water, `light.glsl` shadows and wetness.

A path tracer can replace it without touching the simulation. The chunks and unit shapes fit bottom level acceleration
structures, the instances fit the top level.

## Limits

- Water has one surface per layer: no breaking waves, and a waterfall is a steep piece of the surface with foam and spray, and at most 4 layers per column.
- Falling ground moves column by column, it does not hit things like a body does.
- Reflections only show what is on the screen, the sky takes the place of the rest.
- Structures check their connection and reach, they do not compute real stresses.

## Without a screen

`SANDBOX_HEADLESS=1 SANDBOX_DEMO=dam SANDBOX_CAPTURE=picture.ppm bin/sandbox` plays a script from `demo.d`
(start, meadow, waterfall, diving, beach, sand, sinkhole, island, tunnel, house, bomb, objects, dam, flood, player) and saves a picture.
