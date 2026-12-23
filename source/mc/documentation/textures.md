# The textures

There are no image files. Every texel is computed by `shaders/detail.glsl` at the moment it is seen, by the rasterizer and the
path tracer with the same code. This costs computing time but no memory, no loading, and no repetition: every block looks different.

There are three sets. `/textures 8|16|128`, the key T or `MC_TEXTURES` choose one:

| set | texels per block | character |
|---|---|---|
| 0, `texturesCoarse` | $8\times8$ | plain grain, the same for every material |
| 1, `texturesPixel` (default) | $16\times16$ | pixel art with a pattern per material |
| 2, `texturesFine` | $128\times128$ | detailed: blades of grass, leaves, cracks, wood grain |

Every set also has a **normal map** with the *same* number of texels as its colors. Both follow from the same pattern, so bumps
and colors always fit together.

## 1. From a point to a texel

`surfaceDetail` gets the texture coordinates $P\in\mathbb R^3$ in blocks, the normal of the face, the color of the vertex, the material
and the size $s$ of a screen pixel on the surface. For blocks $P$ is the position in the world. For entities it is
the position within the model, otherwise the pattern would slide over an animal that walks.

**Two axes.** The largest component of the normal decides which plane the face lies in. This leaves two axes $u,v$ within the face,
with $v$ pointing up on the sides: $p=(P\cdot u,\;P\cdot v)$.

**Texel.** With $R$ texels per block, everything is evaluated in the middle of the texel, so it is constant across it:

$$
t = \frac{\lfloor R\,p\rfloor+\frac12}{R}
$$

**Seed.** The third coordinate $\delta$ (the depth of the plane) selects the pattern, so parallel faces differ:
$\text{seed} = \lfloor 8\delta - \tfrac14\operatorname{sign}(n)\rfloor \bmod 289 + c_\text{axis}$. The quarter moves the point safely into the
block. Exactly on the border, rounding would decide at random.

## 2. Building blocks

### Hash
A function that looks random but always gives the same value for the same input:

$$
q=\operatorname{fract}\big(0.1031\,(x,y,\text{seed})\big),\qquad q\leftarrow q+q\cdot(q_{zyx}+31.32),\qquad
H=\operatorname{fract}\big((q_x+q_y)\,q_z\big)\in[0,1)
$$

(the middle step adds a dot product to all three components)

### Value noise
Random values at the integer points, smoothly interpolated in between. With $i=\lfloor p\rfloor$, $f=p-i$ and the weight $g=f^2(3-2f)$

$$
N(p) = \operatorname{mix}\Big(\operatorname{mix}\big(H_{00},H_{10},g_x\big),\ \operatorname{mix}\big(H_{01},H_{11},g_x\big),\ g_y\Big)
$$

$g$ has the slope 0 at both ends, so no edges are visible at the integer points. A linear weight would show a grid.

### Several octaves
Natural surfaces have structure at every size. `texFbm` adds noise of rising frequency and falling strength:

$$
B(p)=\tfrac12+\sum_{i=0}^{n-1} \tfrac12\,0.55^{\,i}\;\kappa_i\,\Big(N\big(2.03^{\,i} f_0\,p + o_i\big)-\tfrac12\Big),
\qquad \kappa_i = 1-\operatorname{smoothstep}\big(0.3,\,0.8,\ s\,f_0\,2.03^{\,i}\big)
$$

2.03 instead of 2 and the offsets $o_i$ keep the grids of the octaves from lining up. $\kappa_i$ leaves out what is finer than a pixel
of the screen: it could not be seen, it would only flicker, and it saves time.

### Cells
One random point $c_j$ in every grid cell. With the distances $d_1\le d_2$ to the nearest two points,

$$
W(p)=\big(d_2-d_1,\ H(\text{nearest point})\big)
$$

The first value is 0 on the border between two cells and grows towards the inside, so it draws joints or domes. The second one gives
each cell its own shade. (After S. Worley, 1996.)

### Cracks
A level line of noise, $|N(p')-\tfrac12| < \varepsilon$, is a thin winding curve. $p'$ is $p$ moved by more noise, so that it becomes
jagged, and a third noise hides parts of it so that cracks end.

### Leaves and blades
`texLeaf` puts a leaf with a random position, angle and rank into every cell. In the coordinates $(x,y)$ of the leaf it covers
$0.36\,(1-x^2/0.62)-|y|>0$, two arcs that meet in points. The leaf with the highest rank lies on top. `texBlades` is noise that
is stretched by $6:38$ along a direction. The maximum of three directions gives blades that cross.

## 3. The materials

$h$ is the height in blocks. All formulas are in `pixelHeight`/`pixelColor` and `finePattern`/`fineColor`, here is the idea:

| material | pattern |
|---|---|
| stone | several octaves of noise, cracks are deeper and darker |
| ores | stone with lumps: cells whose random number is above 0.62 stick out and get the color of the ore |
| cobblestone | cells as domes, $h\propto m(2-m)$ with $m=\operatorname{smoothstep}(0,0.45,d_2-d_1)$, dark joints, a shade per stone |
| planks | four boards per block with gaps. The grain is $\sin(150\,p_y+\ldots)$, bent by noise and around knots |
| bark | cells stretched along the trunk, deep furrows between plates |
| cut wood | rings: $\sin(110\,r)$ with the distance $r$ to the middle, slightly bent |
| leaves | leaves of `texLeaf` on top of each other, dark gaps |
| grass | from above blades, with lighter and drier patches. On the sides earth, over whose edge blades hang |
| earth | noise with single pebbles |
| sand | ripples: $\sin$ with a phase that is bent by noise, plus grains |
| snow | soft noise, rare glittering texels |
| cloth | threads that alternate over and under each other like a chessboard, plus folds |
| wool | cells with rings as curls |
| hair, metal, skin | noise stretched along the strands or scratches; very fine pores |

The set with $16\times16$ texels uses simpler versions of the same ideas, with details at least a texel wide. The one with $8\times8$
is a single hash per texel: $\text{color}=\text{base}\cdot(0.86+0.24\,H)$, $h=0.045\,H$. The grass block has no dirt sides there, as it was originally.

## 4. The normal map

The height $h(u,v)$ of a surface has the slope $\nabla h$. It is taken as the difference between the two neighbouring texels, $e=1/R$ apart from the middle:

$$
\frac{\partial h}{\partial u}\approx\frac{h(t+e\,\hat u)-h(t-e\,\hat u)}{2e},\qquad
\frac{\partial h}{\partial v}\approx\frac{h(t+e\,\hat v)-h(t-e\,\hat v)}{2e}
$$

Because $t$ is the middle of the texel, this too is constant across the texel: that is what gives the normal map the same size as the
colors. The slope is limited to $|\nabla h|\le1.2$ (about $50^\circ$).

A surface that is raised by $h$ along its normal has the new normal $n' \propto n-\nabla h$. The slope is known in
texture coordinates, but needed in the world, and models can be turned in any way. Two directions in the surface are known in both: $\Delta P_1,\Delta P_2$ in
the world and $\Delta T_1,\Delta T_2$ in texture coordinates. (The edges of the triangle in the path tracer, the derivatives `dFdx`, `dFdy`
in the rasterizer.) The height changes along them by $\Delta h_i=\nabla h\cdot\Delta T_i$. The gradient that has these changes and lies in the surface is

$$
r_1=\Delta P_2\times n,\quad r_2=n\times\Delta P_1,\quad \det=\Delta P_1\cdot r_1,\qquad
n' = \operatorname{normalize}\!\left(n-\frac{r_1\,\Delta h_1+r_2\,\Delta h_2}{\det}\right)
$$

(after M. Mikkelsen, *Bump Mapping Unparametrized Surfaces on the GPU*, 2010). It needs no stored tangents. How the
light uses $n'$ is described in [pathtracing.md](pathtracing.md), section 6.

## 5. Far away

If a pixel of the screen covers several texels, they flicker as soon as the camera moves. Image textures solve this with smaller copies
(mipmaps), which do not exist here. Instead everything fades out with the size $s$ of a pixel on the surface:

- path tracer: $s = 2\,t\tan(\varphi/2)/h$ at the distance $t$, screen height $h$. Rasterizer: $0.7\,|\text{fwidth}(P)|$
- normals: factor $1-\operatorname{smoothstep}(0.4,1.8,\,sR)$; with 128 texels $1-\operatorname{smoothstep}(0.02,0.1,\,s)$, since its larger forms are visible for longer
- colors: mixed with the plain color of the block by $\operatorname{smoothstep}(0.08,0.3,\,s)$; for 8 texels by $\operatorname{smoothstep}(0.16,0.6,\,s)$
- single octaves: $\kappa_i$ in section 2

## 6. Costs

The colors need the pattern once, the normal four more times. The high resolution set is the most expensive one.
Therefore the path tracer uses it only for surfaces that the camera sees directly or through water, light paths and reflections use
the set with 16 texels at most.

## 7. Adding a material

1. Add it at the end of `Material` in `mesh.d` and with the same number in `detail.glsl`.
2. Return it for the block in `materialOf`.
3. Add a height and a color to the functions of section 3; without them the material gets a plain rough surface.
4. Run `shaders/build.sh`, then `build.sh`.

The pictures of the items in the inventory come from `itemPixel` in `items.d` ($16\times16$ pixels), those of the blocks from `hud.d`.
