# The textures

The textures are images in `textures/`. The program `texture_generator.d` has drawn them once, the client contains the finished
files (they are compiled into it) and only looks them up. Before, every texel was calculated in the shader each time it was seen.

There are three sets. `/textures 8|16|128`, the key T or `MC_TEXTURES` choose one:

| set | texels per block | a tile covers | character | in memory of the gpu |
|---|---|---|---|---|
| 0 | $8\times8$ | $4\times4$ blocks | plain grain, the same for every material | 0.2 MB |
| 1 (default) | $16\times16$ | $4\times4$ blocks | pixel art with a pattern per material | 0.9 MB |
| 2 | $128\times128$ | $2\times2$ blocks | detailed: blades of grass, leaves, cracks, wood grain | 14 MB |

Every set has an image with colors and a **normal map** with the *same* number of texels. Both follow from the same pattern, so bumps
and colors always fit together. A set is loaded when it is used for the first time.

The price of images is repetition: the pattern returns after 4 blocks (2 for the finest set).

## 1. The files

`color_R.png` and `normal_R.png` for $R=8,16,128$. Each one is a grid of $8\times4$ tiles, one per material in the order of `Material` (`mesh.d`),
then the side of grass and the cut face of wood.

- **Colors** are stored as sRGB, the gpu converts them to linear values when it reads them. They have the usual color of the material. The
  shader multiplies with *color of the vertex / usual color* (`textureTint` in `shaders/texture_table.glsl`, which the generator writes),
  so one image serves for cloth in every color.
- **Normals** are $n=2\,\text{texel}-1$ with $x$ to the right, $y$ up and $z$ out of the surface.

The images may be edited with any program as long as their size stays the same; build the client again afterwards. To change
the patterns themselves edit `texture_generator.d` and run `textures/build.sh`, `shaders/build.sh` and `build.sh`. This
**overwrites** changes that were made by hand.

## 2. Tiles without seams

A tile covers $B$ blocks and has to continue at its opposite side. Every random number belongs to a point $(i,j)$ of a grid with $f$ points
per block. If the hash uses $(i \bmod Bf,\ j\bmod Bf)$, everything built from it repeats after exactly $B$ blocks, and no seam is
visible. This requires that $Bf$ is a whole number for every frequency.

## 3. Building blocks

**Value noise.** Random values $H$ at the grid points, smoothly interpolated in between. With $i=\lfloor p\rfloor$, $f=p-i$ and the weight $g=f^2(3-2f)$

$$
N(p) = \operatorname{mix}\Big(\operatorname{mix}\big(H_{00},H_{10},g_x\big),\ \operatorname{mix}\big(H_{01},H_{11},g_x\big),\ g_y\Big)
$$

$g$ has the slope 0 at both ends, so no edges are visible at the grid points.

**Several octaves** (`fbm`). Natural surfaces have structure at every size: noise of rising frequency and falling strength is added.
The frequency doubles exactly, otherwise the tile would not close.

**Cells** (`cells`). One random point in every grid cell. With the distances $d_1\le d_2$ to the nearest two points, $d_2-d_1$ is 0 on the
border between two cells and grows towards the inside, so it draws joints or domes. A random number per cell gives each its own shade.
(After S. Worley, 1996.)

**Cracks** (`crack`). A level line of noise, $|N(p')-\tfrac12| < \varepsilon$, is a thin winding curve. $p'$ is $p$ moved by more noise,
so that it becomes jagged, and a third noise hides parts of it so that cracks end.

**Leaves and blades** (`leafAt`, `blades`). A leaf with a random position, angle and rank in every cell, the one with the highest rank lies
on top. Blades are noise that is stretched along a line; the maximum of several directions gives blades that cross. Only slopes at which the
lines meet themselves again at the border of the tile are possible.

## 4. The materials

$h$ is the height in blocks.

| material | pattern |
|---|---|
| stone | several octaves of noise, cracks are deeper and darker |
| ores | stone with lumps: some of the cells stick out and get the color of the ore |
| cobblestone | cells as domes, dark joints, a shade per stone. With patches of green on the mossy one |
| stone bricks, bricks | rows that are moved by half a brick, deep joints, a shade per brick |
| sandstone | layers of slightly different shades |
| gravel | small cells in different greys |
| hay, bookshelf | bundles of stalks; rows of book spines between boards |
| ice | smooth, with a few light cracks |
| planks | four boards per block with gaps, grain bent by noise and around knots |
| bark | cells stretched along the trunk, deep furrows between plates |
| cut wood | rings around the middle, slightly bent |
| leaves | leaves on top of each other, dark gaps |
| grass | from above blades, with lighter and drier patches. On the sides earth, over whose edge blades hang |
| earth | noise with single pebbles |
| sand | ripples: $\sin$ with a phase that is bent by noise, plus grains |
| snow | soft noise, rare glittering texels |
| cloth | threads that alternate over and under each other like a chessboard, plus folds |
| wool | cells with rings as curls |
| hair, metal, skin | noise stretched along the strands or scratches; very fine pores |

The set with $16\times16$ texels uses simpler versions of the same ideas, with details at least a texel wide. The one with $8\times8$
is a single random number per texel.

**From height to normal.** The slope is the difference between the neighbouring texels, limited to a steepness of about $50^\circ$:

$$
\nabla h\approx\frac{1}{2e}\begin{pmatrix}h(t+e\,\hat u)-h(t-e\,\hat u)\\ h(t+e\,\hat v)-h(t-e\,\hat v)\end{pmatrix},\quad e=\frac1R,\qquad
n=\operatorname{normalize}\big(-\nabla h_u,\,-\nabla h_v,\,1\big)
$$

## 5. Looking up a texel

`surfaceDetail` in `shaders/detail.glsl`, the same for both renderers. The texture coordinates $P\in\mathbb R^3$ are the position in the world for blocks, and
the position within the model for entities, otherwise the pattern would slide over an animal that walks.

1. The largest component of the normal decides which plane the face lies in. This leaves the axes $u,v$ with $v$ pointing up on the sides,
   and the place $p=(P\cdot u,\;P\cdot v)$ in blocks.
2. The depth of the plane selects by which whole number of blocks the tile is moved, so parallel faces differ.
3. **Sharp texels.** With the place $t$ in texels, the nearest border $b=\lfloor t+\tfrac12\rfloor$ and the size $w\le1$ of a screen pixel in texels, the image is read at

$$
t' = b+\operatorname{clamp}\!\left(\frac{t-b}{w},\,-\tfrac12,\,\tfrac12\right)
$$

   Nearly everywhere this is the middle of a texel. Only within one pixel around a border two texels are mixed. So texels are squares with smooth edges, and
   if they are smaller than a pixel ($w=1$) nothing changes.

**The normal.** From the texel follows $\nabla h=-(u\,n_x+v\,n_y)/n_z$ in texture coordinates. Models can be turned in any way, but two
directions in the surface are known both in the world ($\Delta P_1,\Delta P_2$) and in texture coordinates ($\Delta T_1,\Delta T_2$): how both
change from one pixel to the next (the path tracer rasterizes what the camera sees, too). With $\Delta h_i=\nabla h\cdot\Delta T_i$

$$
r_1=\Delta P_2\times n,\quad r_2=n\times\Delta P_1,\quad \det=\Delta P_1\cdot r_1,\qquad
n' = \operatorname{normalize}\!\left(n-\frac{r_1\,\Delta h_1+r_2\,\Delta h_2}{\det}\right)
$$

(after M. Mikkelsen, *Bump Mapping Unparametrized Surfaces on the GPU*, 2010). It needs no stored tangents. How the
light uses $n'$ is described in [pathtracing.md](pathtracing.md), section 8.1.

## 6. Far away

If a pixel of the screen covers several texels, they flicker as soon as the camera moves. So `texture_images.d` makes smaller copies of every tile when it is
loaded (**mipmaps**), each with half the size of the one before. Colors are averaged as linear light. The gpu chooses the copy whose
texels are as large as a pixel. The shader tells it the size of the pixel on the surface, which it knows from the derivatives. Where a ray hits something there are none, the size follows from the length
of the ray. Light paths deliberately read small copies, nobody sees their details, and leave out the normal map.

Surfaces seen from the side are squeezed in one direction only; anisotropic filtering takes several samples along the longer one, if the device can.

Every material is its own layer of an array, so the smaller copies do not mix neighbouring tiles.

## 7. Adding a material

1. Add it at the end of `Material` in `mesh.d`. If the shader treats it specially, also with the same number in `detail.glsl`.
2. Return it for the block in `materialOf`.
3. Add a height, a color and a usual color in `texture_generator.d`, and enlarge `textureColumns` or `textureRows` in `textures.d` until the grid is exactly full.
4. Run `textures/build.sh`, `shaders/build.sh`, then `build.sh`.

The pictures of the items in the inventory come from `itemPixel` in `items.d` ($16\times16$ pixels), those of the blocks from `hud.d`.
