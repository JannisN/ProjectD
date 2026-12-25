# Sandbox

An island to dig in, flood, build on and blow up. Terrain, water, rigid bodies and structures all act on each other.
The graphics are a rasterizer with photographed materials, a path tracer can follow.

## Build and run

    ./build.sh          # needs ldc2, vulkan, ../extern/glfw/build and ../extern/build/stb.a
    bin/sandbox
    ./test.sh           # tests of the simulation, no graphics needed
    shaders/build.sh    # only after changing shaders, needs glslangValidator

`SANDBOX_SIZE=1920x1080` sets the window size, `SANDBOX_VALIDATION=1` turns on the validation layer.
`SANDBOX_SCALE=0.7` fixes the resolution of the picture (see Level of detail), otherwise it adapts to the graphics card.
`SANDBOX_NO_TESSELLATION=1` draws the ground near the camera more coarsely, for slow graphics cards.
`SANDBOX_NO_HUD=1` hides the text and the preview of what is built, for pictures.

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

Things to try: pour sand (tool 1, `E` until it adds sand), dig a wide hall under a meadow, dam the outflow of the lake and bomb the dam, dig away the ground under a house or a tree,
tunnel from the lake through a hill, build a loose raft and put it on the water.

## How it works

The simulation runs at a fixed 60 Hz (`simulation.d`) and knows nothing about the renderer.

- `terrain.d`: signed distances on a grid of 256x96x256 nodes, 0.5 m apart, so caves and overhangs work.
  The island is made from noise, then simulated rain cuts valleys into it.
- `landslide.d`: sand flows until it lies at its angle of repose, soil holds small steps but not high walls, and roofs
  that are too wide for their ground cave in. Rock holds. Only columns near a change are looked at.
- `water.d`: shallow water in columns. A column can hold up to 4 separate layers, so water also flows through
  tunnels and under bridges. Bodies displace it, and it carries and pushes them. Foam is made where water falls and
  drifts with the current, the open sea has swell, and the ground gets wet and dries. Calm water sleeps.
- `bodies.d`, `collision.d`, `solver.d`: rigid bodies made of convex parts, with 4 substeps of a soft contact solver.
  Hard impacts leave craters.
- `structures.d`: anchored parts need a connection to the ground. What loses its support, or is hit too hard,
  breaks off as a new body.
- `trees.d`: trees and bushes are structures too, so they fall and break like everything else.
- `player.d`, `game.d`, `hud.d`: walking and swimming, tools, text. `save.d`: saved games.

## Graphics

`renderer.d` gets the terrain chunks and a `Scene`: camera, sun, instances of a few unit shapes, patches of water, the
state of the water columns and the HUD. It draws, in this order:

1. shadow maps, three for different distances
2. the scene without water, and the occlusion of corners
3. the water, which bends, filters and mirrors the picture below it, then spray and smoke
4. shafts of sunlight in the haze and under water (`rays.frag`)
5. the new picture is joined with the ones before (`temporal.frag`). Every picture looks at slightly different places inside
   of the pixels, so together they have smooth edges and little noise. Water changes too fast for that and keeps less of the past
6. glow, exposure that adapts to the brightness (`display.vert`), tone mapping and sharpening (`final.frag`)

What is where in `shaders/`:

- `light.glsl`: sun and sky on rough and shiny materials, wetness, and shadows that get softer with the distance to what casts them.
  Clouds cast shadows, too.
- `sky.frag`: clouds with a volume, 900 to 1650 m above the ground. `common.glsl` has a simple version for reflections and shadows.
- `terrain.frag`: the kinds of ground. Steep sides of the relief get the photo from their real direction, otherwise it would be pulled apart.
- `surface.vert`, `water.frag`: a smooth surface through the columns of water, with waves of the wind that are only drawn.
- `solid.frag`: wood, logs, stone and metal, with worn edges, weathering and dirt near the ground.
- `wood.glsl`: makes trunks crooked and gives them roots. `leaves.glsl`: the twigs. `grass.vert`: grass, weeds, stalks and flowers.
  The branches are added in `game.d`. All of this is only drawn, bodies collide with straight trunks.

`display.d` is between the terrain of the simulation and its picture. It keeps a copy of the distances that follows the
simulated ones within a fraction of a second, so holes grow and slides glide. Surface nets make the mesh, in chunks that are
only rebuilt after a change, and its points lie on a smooth surface (a quadratic B-spline) through the distances. Up to 20 m from the
camera the graphics card divides the triangles, below 1 cm at the feet of the player: `terrain.tese` moves the new points onto the
same surface and adds the relief: broken stone and clods of soil (`roughShape` in `ground.glsl`), then the height maps of the materials.
`terrain.frag` adds what is finer, and follows the sun over the height map for the shadows of small bumps. Bodies do not feel
the relief: on rock the picture can differ by more than 10 cm from the ground that they touch, elsewhere by a few centimeters.

The materials are photo scans in `textures/`: color, normals, height, roughness and ambient occlusion. They become a part
of the program when it is built. `ground.glsl` decides which one lies where, `materials.glsl` projects them from three sides.
`textures/pack.py` made them from downloads (1k jpg), all of them are CC0 (public domain):

- [Poly Haven](https://polyhaven.com/textures): leafy_grass, brown_mud_dry, gravelly_sand, cliff_side, rock_face_03,
  ganges_river_pebbles, bark_brown_02, raw_plank_wall, castle_wall_slates, rusty_metal_04
- [ambientCG](https://ambientcg.com/view?id=LeafSet014): LeafSet014, the leaves of the twig

A path tracer can replace it without touching the simulation. The chunks and unit shapes fit bottom level acceleration
structures, the instances fit the top level.

## Level of detail

Near the player everything is fine, with the distance it gets cheaper:

- Water is drawn with cells of 12 cm, twice as large with twice the distance. The points move to the next larger grid
  before it takes over, so nothing jumps. Only water in caves and below bridges uses the 0.5 m columns directly.
- Trees have fewer and larger cards of leaves and lose their thin branches, grass gets thinner and ends at 46 m, the ground is not divided beyond 20 m and uses
  larger copies of the photos.
- The shadows far away are only drawn in every second or fourth frame.
- If the graphics card needs more than 14 ms, the picture is drawn smaller (down to half the size) and stretched. F3 shows it.
- Bodies far away are cut into fewer pieces for their buoyancy, and there is less spray.

The water has the same time step everywhere: with two of them, waves grow without end where they meet (test `calm`).

## Limits

- Water has one surface per layer: no breaking waves, and a waterfall is a steep piece of the surface with foam and spray, and at most 4 layers per column.
- Falling ground moves column by column, it does not hit things like a body does.
- Reflections only show what is on the screen, the sky with simple clouds takes the place of the rest.
- Some cliffs look like cobblestones from far away, the pattern of the broken stone shows there.
- Structures check their connection and reach, they do not compute real stresses.

## Without a screen

`SANDBOX_HEADLESS=1 SANDBOX_DEMO=dam SANDBOX_CAPTURE=picture.ppm bin/sandbox` plays a script from `demo.d`
(start, meadow, wood, fall, waterfall, brook, pour, shore, diving, beach, sand, sinkhole, island, tunnel, house, bomb, objects,
dam, flood, player) and saves a picture. `SANDBOX_DEMO=look SANDBOX_LOOK="64 19 60 58 17 62 480"` looks from one point to
another one after 480 steps.
