# The path tracer and its post-processing

This describes what the shaders compute, in the order in which they run, and why. How the methods were chosen and what
each of them gains is written in [pathtracing-improvements.md](pathtracing-improvements.md), the textures are described in [textures.md](textures.md).

| pass | shader | what it does |
|---|---|---|
| 1. g-buffer | `gbuffer.vert`, `gbuffer.frag`, `gbuffer_water.frag` | rasterizes what every pixel sees |
| 2. radiance cache | `cache_update.comp`, `cache_resolve.comp` | keeps the light on the faces of the blocks up to date |
| 3. direct light | `direct.comp` | sun and lamps; sky, water and everything else that is not filtered |
| 4. indirect light | `indirect.comp` | light from everywhere else |
| 5. changes | `gradient.comp`, `gradient_filter.comp` | how much did the light change since the last frame |
| 6. temporal accumulation | `temporal.comp` | averages the frames |
| 7. à-trous filter, 5 times | `atrous.comp` | averages neighbours |
| 8. composite | `composite.comp` | puts light and colors together |
| 9. anti aliasing, upscaling | `taa.comp` | what is on the screen |

Pass 1 uses the graphics pipeline, all others are compute shaders. Passes 1 to 8 run at the render resolution (`/scale`), pass 9
writes at the resolution of the window. The rasterizer replaces passes 1 to 8 and shares pass 9.

The basic idea: a graphics card can afford about four rays per pixel and frame, and that gives a noisy
picture. Three things make it usable: the rays are **aimed** at what matters (lamps, sun), what was calculated once is
**kept** (radiance cache, averages over time), and the rest of the noise is **filtered** without touching what must stay sharp
(textures, edges).

`/tracing <part>` turns the parts that are marked with *switch* on and off, `/reference` shows the exact picture (section 11), and F4 or `/debug` show what each pass writes (section 16).

Where to find what: the radiance cache in [6.2](#62-the-radiance-cache-in-short-switch-cache) to 6.9, all passes with their inputs and outputs in [13.1](#131-one-frame), all images and buffers in [13.2](#132-the-images) and 13.3, the number of rays and all optimizations in [13.5](#135-what-it-costs-and-what-makes-it-cheaper), all constants in [15](#15-all-constants), ideas for later in [17](#17-possible-future-updates).

## 1. What has to be computed

The light that leaves a surface point $x$ in direction $\omega_o$ is given by the rendering equation

$$
L_o(x,\omega_o) = L_e(x) + \int_{\Omega} f(x)\, L_i(x,\omega)\, \cos\theta \, d\omega
$$

- $L_e$: light that the surface emits (lamps, torches)
- $L_i(x,\omega)$: light that arrives from direction $\omega$, which is the $L_o$ of whatever is visible there
- $\theta$: angle between $\omega$ and the normal $n$, $\Omega$: the hemisphere around $n$
- $f$: how the surface reflects. Everything except water is perfectly matt (Lambertian), so $f = \rho/\pi$ with the
  color (albedo) $\rho$, independent of the directions

The equation contains itself: $L_i$ is again an $L_o$. A path tracer follows that recursion with random directions.

### Monte Carlo integration

An integral can be estimated with random samples $\omega_k$ drawn with the probability density $p$:

$$
\int_\Omega g(\omega)\,d\omega \;\approx\; \frac{1}{N}\sum_{k=1}^{N} \frac{g(\omega_k)}{p(\omega_k)}
$$

The expected value is exact for every $p$ that is nowhere zero where $g$ is not. The error falls with $1/\sqrt N$:
*half* the noise needs *four times* the samples. This is why filtering matters more than a few more rays.


## 2. The g-buffer

The triangles that the camera sees are rasterized, not traced: the result is the same as with a ray per pixel, but faster, and the textures get their usual filter. One render pass writes 6 images at once, with a depth buffer. Water is drawn last by a second pipeline that writes only its own image,
so what lies behind it stays; the depth test leaves the nearest surface. A pixel stores

| image | format | contents |
|---|---|---|
| normal, distance | `rg16f`, `r32f` | geometric normal $n$ (octahedral), distance $t$ from the camera, negative for things that glow and for the sky |
| albedo | `rgba8` | color $\rho$ with the texture, a flag for things that move |
| bumped | `rg16f` | normal $b$ bent by the normal map |
| motion | `rgba16f` | where the surface was on the screen in the last frame, and its distance back then |
| water | `r32f` | distance and direction of a water surface in front of it |

Normal and distance exist twice, so the last frame can be looked at. The position of a pixel follows from its distance: with
the forward, right and up vectors $F, R, U$ of the camera, aspect ratio $a$ and vertical field of view $\varphi$

$$
u = \frac{2p_x}{w}-1,\qquad v = \frac{2p_y}{h}-1,\qquad
d = \operatorname{normalize}\!\left(F + u\,a\tan\tfrac{\varphi}{2}\,R - v\tan\tfrac{\varphi}{2}\,U\right),\qquad X = C + t\,d
$$

A direction needs only two numbers when the octahedron $|x|+|y|+|z|=1$ is unfolded into a square: $n' = n/(|n_x|+|n_y|+|n_z|)$, and
where $n'_z<0$ the corners are folded over, $(x,y)\to\big((1-|y|)\operatorname{sgn}x,\,(1-|x|)\operatorname{sgn}y\big)$.

**Jitter.** The picture is moved by less than a pixel in every frame (Halton sequence with the bases 2 and 3, 16 positions). Pass 9
averages them, which is anti aliasing. $p$ above is the center of the pixel minus this offset.

**Motion.** The vertex shader transforms every vertex twice, with the matrix $M$ and place $X$ of now and those of the last frame:

$$
m = \tfrac12\left(\frac{(M'X')_{xy}}{(M'X')_w} - \frac{(MX)_{xy}}{(MX)_w}\right)
$$

Both matrices are without the jitter. Blocks have $X'=X$. Minecarts and dropped items are one mesh that is drawn many times with a matrix each, the
renderer keeps those of the last frame. Animals, players and particles are built anew for every frame; each has a
number by which its vertices of the last frame are found again (`MovingRange`). The arm that holds a gun is treated the same way.

**Details of `gbuffer.frag`**
- The normal is not a vertex attribute. It is the cross product of the screen derivatives of the position, $n=\operatorname{normalize}(\partial_xP\times\partial_yP)$, turned towards the camera. If one component is larger than 0.9995 it is rounded to the axis, which removes the small errors of the derivatives: the walls of blocks have exactly the same normal in every pixel, and the filters and the cache rely on that.
- A motion of less than 0.02 pixels is set to 0. A camera at rest then reads the history exactly at the pixel centers, without any blur, and `temporal.comp` recognizes "does not move" by comparing with 0.
- Textures: the texels stay sharp when they are large and are only mixed within one screen pixel around their borders, see [textures.md](textures.md), section 5. The sampler uses mipmaps and up to 8 times anisotropic filtering.
- The water image stores distance and axis in one float, $4\lfloor1024\,t\rfloor+\text{axis}+1$. All water surfaces are parallel to the axes, and the sign of the normal follows from the direction of the camera ray.
- Culling: the game thread draws only chunks whose bounding sphere (radius 36) touches the view, in square rings from near to far, so that most hidden surfaces fail the depth test before their textures are read. Near and far plane are at 0.05 and 400 blocks.

## 3. Random numbers

Two kinds are used:

- **White noise** for decisions within a pixel: a PCG generator, seeded with position, frame number and pass. One step is
  $s_{i+1} = 747796405\, s_i + 2891336453 \pmod{2^{32}}$, followed by a permutation of the bits (the variant RXS-M-XS with 32 bits). The upper 24 bits of the result become the number between 0 and 1. The same pixel and frame always
  give the same numbers, section 7 depends on that.
- **Blue noise** (*switch* `bluenoise`) for the direction of the bounce, the place on the sun and the choice of the lamp. `textures/blue_noise.bin` holds $128\times128$ pairs of numbers in which
  neighbours differ as much as possible. The error then is different from pixel to pixel and cancels out when neighbours are averaged. `blue_noise.d` makes them with the void and cluster
  method: the ranks 0 to 16383 are given out one after the other, each to the pixel that is furthest from all that have one already. "How crowded" a pixel is, is a sum of Gaussians with $\sigma=1.9$ pixels around the taken ones, continued across the edges of the pattern so that it can be repeated. The start is a random tenth of the pixels that is evened out first. In every frame the pattern is moved by the golden ratio, $\xi_t = \operatorname{fract}(\xi_0 + 0.618\,t)$ (and $0.7549$ for the second number), which
  fills the largest gap that is left each time.

Every use has its own numbers, otherwise for example the place on the sun and the direction of the bounce would depend on each other:

| white noise, `stream` | | blue noise, `which` | |
|---|---|---|---|
| 0 | direct light | 0 | place on the sun |
| 1 | indirect light | 1 | choice of the lamp |
| 2 | update of the cache | 2 | direction of the bounce |
| 7 | exact picture | | |
| 9 | debug view | | |

For each `which` the blue pattern is read 37 pixels further in $x$ and 71 in $y$. The cache and the exact picture use only white noise: their samples are averaged in the world or over a long time and not over neighbouring pixels.

## 4. Rays

The triangles of every chunk are in a bottom level acceleration structure (BLAS), all chunks and moving things in one top level structure
(TLAS). `rayQueryEXT` walks through both. There are no shader tables and no hit shaders, the compute shaders ask for the hit themselves (`trace.glsl`).

- A **BLAS** is built when the path tracer first needs a mesh, and stays until the chunk is meshed again. It reads the same vertex buffer as the rasterizer (48 bytes per vertex, no indices) and is built for fast rays. Animals, players and particles share one that is built again in every frame, for a fast build. All triangles are opaque, so no shader decides about hits.
- The **TLAS** is built anew in every frame, with at most 4096 instances: all chunks around the camera, also those behind it, the BLAS of the creatures, and one instance per minecart or dropped item with its matrix.
- The number of an instance (`instanceCustomIndex`) is its place in a table with the addresses of the vertex buffers. Its highest bit, `0x800000`, is set for things that move.

`trace` finds the nearest hit, `occluded` is for shadows and stops at the first one. A hit gives the index of the mesh and of the triangle, the three vertices are
read from the vertex buffer (12 floats each), and with the barycentric coordinates $(\beta_1,\beta_2)$ an attribute $A$ is

$$
A = A_0 + \beta_1 (A_1-A_0) + \beta_2 (A_2-A_0), \qquad n = \operatorname{normalize}\big((P_1-P_0)\times(P_2-P_0)\big)
$$

The normal is turned towards the ray. A negative color in the vertices means that the surface glows. Water and the gun in the hand
of the player are not in the structure: they are only seen by the camera, cast no shadow, and light reaches the ground below the water. Rays end 32 blocks behind the render
distance, and new ones start $0.003$ blocks above the surface, otherwise rounding errors would make them hit the surface that they come from.

The color of a hit is read from a smaller version of the texture: the level whose texels are as large as $\max(0.05\,t,\,\tfrac18)$ blocks for a ray of the length $t$. A bounced ray needs no details, small levels are faster to read, and fewer different colors mean less noise. There is no normal map for hits.

Both sides of a triangle can be hit (culling is off). The TLAS is built for fast rays, like the BLAS of the chunks. The memory that building a BLAS needs is freed as soon as the frame is finished.

## 5. Direct light

A small bright light would almost never be hit by random directions. So a ray is sent towards it on purpose (*next event estimation*).

### 5.1 The sun

It is so far away that the integral reduces to one direction $s$:

$$
E_\text{sun} = \max(n\cdot s, 0)\;V(x,s)\;c_s
$$

$V$ is 1 if nothing is in the way and 0 otherwise. $c_s$ is the color of the light with the factor $1/\pi$ of the
Lambertian surface already included, so $\pi$ never appears in the code. $s$ is a random point of a disk with the radius 0.011, about $1.3^\circ$ across, which gives
shadows soft edges that get wider with the distance to the object. At night the same is done with the moon, whose light is about 20 times weaker.

### 5.2 Lamps (*switch* `lamps`)

A lamp face with area $A$ at distance $d$ is found by a random ray with the probability $A\cos\theta\cos\theta'/(\pi d^2)$, that is one in 113 for a whole block face 6
blocks away. Aiming at it needs a list of lamps.

**The list.** `mesh.d` notes every glowing box of a chunk: middle, half sizes, brightness, and which faces are not covered. `lights.d` divides the world around the
camera into $32\times8\times32$ cells of $8^3$ blocks, each with up to 32 lamps from within 24 blocks that have the largest $\text{power}/d^2$ ($d$: distance to the cell, at least 4). Only cells near a change are made again.

In memory a lamp (`Light`, 32 bytes) is

| offset | field | contents |
|---|---|---|
| 0 | `vec3 center` | middle of the box |
| 12 | `uint shape` | bits 0-5: faces that are not covered ($+x,-x,+y,-y,+z,-z$), then $3\times6$ bits: half sizes in 1/64 blocks |
| 16 | `vec3 radiance` | $9\rho$ |
| 28 | `float power` | brightness times area, 0: this lamp is gone |

The buffer has room for $2^{14}$ lamps and is used as a hash table on the processor: a lamp that is meshed again because something next to it has changed gets its old number back, so the choices of the last frame stay valid (section 7). A cell of the grid is 17 `uint`: the number of lamps, then 32 numbers of lamps with 16 bits each, the most important one first.
The cell of a place is $\big(\lfloor y/8\rfloor\cdot32+(\lfloor z/8\rfloor\bmod32)\big)\cdot32+(\lfloor x/8\rfloor\bmod32)$. Because of the modulo the cells stay where they are when the camera moves; only those that come into the grid at one side take the place of those that leave it at the other. Both buffers are uploaded when something has changed.

**The choice.** With many lamps one ray must be enough. The *target function* is the brightness a sample $y$ would have without looking for shadows:

$$
\hat p(y)=\operatorname{lum}\big(L_e(y)\big)\,G(x,y),\qquad G(x,y)=\frac{\cos\theta\,\cos\theta'}{\pi\,\lVert x-y\rVert^2}
$$

$M=16$ candidates are drawn (8 for the hits of longer paths): a lamp of the cell ($n$ of them) and a point that is evenly distributed over the area $A$ of its faces that can be seen from $x$. Their
density is $\frac1{nA}$. One is kept with a probability proportional to its weight $w_i$ (*resampled importance sampling*), and the result is

$$
w_i=\frac{1}{M}\,\hat p(y_i)\,n A_i,\qquad W=\frac{1}{\hat p(y)}\sum_i w_i,\qquad
E_\text{lamp}=L_e(y)\,G(x,y)\,W\;V(x,y)
$$

$W$ takes the place of one over the density. Its expected value is exact, whatever $\hat p$ is, as long as it is not 0 where there is light. Only the chosen one needs a shadow ray.

The candidates are not drawn independently: candidate $i$ takes the lamp number $\lfloor\frac{i+\xi}{M}n\rfloor$ with one $\xi$ for all of them. They are evenly spread over the list, and with $n\le M$ lamps each one is a candidate at least once (*systematic sampling*). The points on the lamps are white noise.
The decisions which candidate to keep all come from one number of the blue noise (what is left of it after a decision is evenly distributed again), so neighbors choose different lamps and their errors cancel in the filter.

Random rays that hit a lamp from the list of the cell they started in add nothing, it would count twice. Lamps beyond the 32, or those that are turned (levers), are still found by chance.

**Details**
- *Which faces*: `samplePoint` only considers those that point towards $x$ and are not covered by a block, at most 3, and chooses among them by area. Faces that cannot be seen never waste a sample.
- *A sample* is two `uint`: the number of the lamp, and the point: 3 bits for the face and $2\times14$ bits for the place on it. The position is calculated again from that when it is needed, so a stored sample stays right if the picture around it changes.
- *Numerics*: $\lVert x-y\rVert^2$ is at least $10^{-3}$. The shadow ray starts 0.003 above the surface, aims at a point 0.003 in front of the lamp and ends 0.001 before it, so that it cannot hit either of the two.
- *Half sizes* are rounded up to 1/64 of a block: a point may lie slightly outside of the lamp, but never inside, where it would be in shadow. `isListed` allows 0.004 around the box.
- *Lava*: four blocks of a lake that lie in a square and show nothing but their top become one lamp, which saves places in the lists.
- *The light is limited*: above the brightness 20 a lamp sample is scaled down (section 8.1).

### 5.3 One ray for both

Pass 3 sends a ray to the sun *and* one to a lamp. The surfaces that longer paths hit get only one (`oneLight`, used by the cache and by bounces that find no entry). With the brightnesses $a$ of the sun and $b$ of the chosen lamp, both without shadows,

$$
E\approx\begin{cases}E_\text{sun}\cdot\frac{a+b}{a} & \text{with probability } \frac{a}{a+b}\\[4pt] E_\text{lamp}\cdot\frac{a+b}{b} & \text{otherwise}\end{cases}
$$

On average that is exactly $E_\text{sun}+E_\text{lamp}$, and its noise comes only from shadows and from the choice between the two, not from their brightness. If both are 0 there is no ray.

**Reuse** (*switches* `temporal` and `spatial`, both off). `direct.comp` can add the choice of the last frame, and those of 3 random pixels within 20 pixels, as further candidates (*ReSTIR DI*). A sample that several
pixels could have drawn is weighted by how likely it was in each of them, $m_i(y)=c_i\hat p_i(y)/\sum_j c_j\hat p_j(y)$ with $c$ the number of samples a choice stands for, so the result stays exact. It is off because it did not pay:
the error went up in some of the five test scenes and down in others. The candidates from a good list are enough for the few lamps of this world. With thousands of them in sight this may change. If it is switched on, section 7 compares
the light of the first choice with that of the reused one, so turn off `changes` too for an honest comparison.

## 6. Indirect light and the radiance cache

### 6.1 One ray

The direction is drawn with the density $p(\omega) = \cos\theta/\pi$: directions that contribute more are more
likely. From two random numbers $\xi_1, \xi_2$

$$
r = \sqrt{\xi_1},\quad \phi = 2\pi\xi_2,\qquad
\omega = r\cos\phi\; t + r\sin\phi\; b + \sqrt{1-\xi_1}\; n
$$

($t$, $b$: two vectors perpendicular to $n$ and to each other). These are points spread evenly over a disk and lifted up onto the hemisphere
(Malley's method). The point of this choice is that the cosine cancels, $\frac{\rho}{\pi}L_i\cos\theta/p=\rho L_i$: the light of the ray is simply taken as it is. It

- **leaves the world**: the light of the sky, `skyColor`, *without the sun* that would otherwise count twice
- **hits something that glows**: $9\rho$, unless it is in the list of section 5.2
- **hits a surface** $y$: $\rho(y)\,C(y)$, the light $C$ that arrives there is read from the cache and contains all further bounces

### 6.2 The radiance cache in short (*switch* `cache`)

The cache remembers how much light arrives at the surfaces of the blocks, so that a path can stop at the first surface it hits. The questions that come up first:

| question | answer |
|---|---|
| What is stored? | One RGB value per cell: the light that **arrives** there, from the sun, lamps, sky and all bounces. The color of the surface is not in it, it is multiplied when the value is read |
| One value per block face, or several? | Depends on the distance to the camera. Closer than 16 blocks $2\times2=4$ values per face, up to 32 blocks one, up to 64 blocks one for $2\times2$ faces, beyond that one for $4\times4$ faces |
| Is there a gradient, or a direction? | No. A cell is one constant color. That it looks smooth comes from reading at a random place nearby (section 6.7). A direction is not needed because all surfaces are matt |
| Is it the light at the center of the cell or at its corners? | Neither. It is the average over all the points of the cell that paths happened to hit, so roughly the mean over its area |
| Does every face of the world have an entry? | No. An entry is made when a path hits the cell, and freed 600 frames after the last hit (120 where the table is crowded). Faces that no path reaches cost nothing |
| Where is it? | In one buffer of 8 MiB on the graphics card, a hash table with $2^{18}=262144$ entries of 32 bytes. The processor never sees its contents |
| Do both sides of a wall share a value? | Not where the cells are small: the side of the block is a part of the key (exception in section 6.9) |

`/debug cache`, `cells`, `samples`, `age`, `cachesmooth` and `table` show all of this in the game (section 16).

```
 a block face near the camera          the same face 16 to 32 blocks away
 +-----------+-----------+             +-----------------------+
 |     .     |  .        |             |     .        .        |   . places that paths have hit
 |  C0    .  |     C1    |             |  .                    |
 |        .  |  .      . |             |         C       .     |   C  the only value of the cell: the
 +-----------+-----------+             |    .                  |      average over the light at its dots
 |  .     .  |           |             |              .        |
 |     C2    |  .  C3    |             |   .      .            |
 |        .  |        .  |             |                 .     |
 +-----------+-----------+             +-----------------------+
   4 cells of 0.5 x 0.5                  1 cell of 1 x 1
```

### 6.3 One entry in memory

`CacheEntry` in `cache.glsl`, layout std430, 32 bytes. The buffer is an array of $2^{18}$ of them (binding 23, only in the memory of the graphics card, filled with zeros at the start).

| offset | field | contents |
|---|---|---|
| 0 | `uint sum[0..2]` | samples of **this frame** added up: red, green, blue $\times 4096$, as integers |
| 12 | `uint sum[3]` | how many samples these are |
| 16 | `uint light.x` | the **average**: red in bits 0-15, green in bits 16-31, both 16 bit floats |
| 20 | `uint light.y` | blue in bits 0-15, in bits 16-31 the number of samples $N$ that the average stands for, also a 16 bit float |
| 24 | `uint check` | whose entry it is, 0: free. Bits 0-5: chunk $x \bmod 64$, bits 6-11: chunk $z \bmod 64$, bits 12-31: 20 bits of a second hash |
| 28 | `uint used` | number of the frame in which the last sample was added |

So there are two values per entry: `sum` collects while the paths run, `light` is what everybody reads. They are apart because thousands of threads write at the same time as others read. The sums are integers because every graphics card can add those atomically; with floats that is an extension.
A `sum` overflows at $2^{32}/4096\approx10^6$, which is 83000 samples (as many paths as there are at 1920 x 1080) with an average brightness of 12.6. Direct sunlight is 3.

What the number means: $C$ is the irradiance with the factor $1/\pi$ of the matt surface already included, the same convention as for $E$ in section 5. The light that leaves the surface towards the eye is simply $\rho\,C$.
That the color is left out has two reasons: a cell spans up to $4\times4$ blocks with different textures, and the same value fits every texel.

### 6.4 From a place to an entry

`cacheKey(x, n, size)`. The cell is found from the hit point $x$ and the normal $n$:

1. **Size** $s$ from the distance to the camera (`cellSizeAt`): 0.5, 1, 2, 4 blocks, with the limits 16, 32 and 64.
2. **Side**: the axis $a$ along which $|n|$ is largest, $\text{side}=2a+(n_a>0\;?\;0:1)$, a number from 0 to 5.
3. **Into the block**: the point moves 0.02 against the normal, $x_a\leftarrow x_a-0.02\operatorname{sgn}n_a$. A surface often lies exactly on the border between two cells or two chunks, and rounding errors would put its points sometimes into one and sometimes into the other. Everything that follows uses the moved point.
4. **Cell**: $c_i=\lfloor x_i/s\rfloor$ for the two axes in the plane. Along the normal it is $c_a=\lfloor2x_a\rfloor$ whatever $s$ is, that is the half block that lies directly *under* the surface. Because of the half blocks, the top of a slab and the top of a full block are different cells.
5. **Hash**: side and size, $c_x$, $c_y$, $c_z$ go one after the other through

$$
h\leftarrow (h\oplus v)\cdot\mathtt{0x9e3779b1},\qquad h\leftarrow h\oplus(h\gg15)
$$

   The lower 18 bits are the **slot**, the place in the table.
6. **Check**: the hash goes on with two more steps, its lower 20 bits and the chunk make up `check`. If the result happens to be 0 it becomes $2^{31}$, because 0 means free.

The coordinates themselves are **not** stored, only the 32 bits of `check`. Two cells are confused only if they lie in the same chunk (or a multiple of 64 chunks apart), their slots are at most 3 apart and the 20 bits agree.

*Example.* The camera is near, a ray hits the top of a block at $x=(10.3,\,40,\,-2.8)$. Then $s=0.5$, side 2 ($+y$), $c=(20,79,-6)$, slot 218293, that is byte 6985376 of the buffer, and `check` = `0x88320fc0` (its lower 12 bits are chunk 0 and chunk $-1\bmod64=63$).
Its neighbour on the same face at $x=(10.8,40,-2.8)$ has $c=(21,79,-6)$ and slot 101216. Neighbours in the world are not neighbours in memory, `/debug table` looks like noise for this reason.
From 20 blocks away $s=1$, and both points have $c=(10,79,-3)$ and slot 157051: one shared cell, and another one than from nearby.

**Collisions.** `findEntry` compares `check` in the slot and in the 3 that follow (linear probing). It always looks at all 4 and does not stop at a free one, so an entry in the middle can be freed without any repair.
If all 4 belong to others there is no entry: the samples of that cell are dropped and readers get along without it. In a simulation with random slots 0.3 % of the cells find no place when a quarter of the table is full, 3 % when half of it is.

### 6.5 Update: how the samples are made

`cache_update.comp`, after the g-buffer. One pixel in $5\times5$ starts a path, the pixel within the square changes in every frame ($7f \bmod 25$ in frame $f$), so after 25 frames all had their turn. At 1920 x 1080 these are 82944 paths. The paths start at what the camera sees, which is why the
cells in view have the most samples, and those around the corner some.

The path follows up to 4 surface points $x_0$ (that of the pixel) to $x_3$. At each of them:

1. **`claimEntry`** finds the entry or makes one: where `findEntry` has no result, an atomic compare-and-swap tries to replace the 0 in `check` by the own value, in the 4 slots one after the other. If two threads want the same cell at the same time one of them wins, the other sees its own value there and uses the entry as well. Things that move have no entries.
2. **`oneLight`** calculates the direct light $E_i$ with *one* shadow ray: to the sun, or to a lamp chosen from 8 candidates. Which of the two is chosen in proportion to their brightness without shadows, and the result is divided by the probability of the choice.
3. A ray in a random direction (section 6.1) finds $x_{i+1}$.

The path ends when it leaves the world (light of the sky), hits something that glows, or after the 4th point. In the last case the light of the surface that is hit next comes from the cache itself, with the averages of the last frame. Then it goes backwards, and *every* point on the way gives a sample to its entry:

$$
S_i = E_i + \min(\rho_{i+1},0.9)\,S_{i+1},\qquad S_\text{last}=E_\text{last}+L_\text{end}
$$

`add` limits $S_i$ to the brightness 20, adds $\lfloor4096\,S_i+0.5\rfloor$ per color and 1 to the number with `atomicAdd`, and writes the number of the frame into `used`. So the value of a cell is

$$
C(x)=\mathbb E\Big[E_\text{sun}(x)+E_\text{lamp}(x)+\rho(y)\,C(y)\Big]
$$

$C$ is on both sides: a path has 4 bounces, but its end is a cache value that already contains some. Every frame carries the light further, over time that becomes *all* bounces. Because $\rho\le0.9$ the sum converges.
A path costs at most 8 rays, two per point (and one more if there is no entry at its end), that is a third of a ray per pixel.

### 6.6 Resolve: from samples to the average

`cache_resolve.comp` goes over the **whole table** in every frame, one thread per entry, 4096 groups of 64. Only this thread writes to the entry (others at most look whether it is free), so no atomics are needed. For an entry that is not free, with $k$ samples in `sum`:

$$
N'=\min(N,\,N_\text{max}),\qquad C\leftarrow\frac{N'\,C+\sum S/4096}{N'+k},\qquad N\leftarrow\min(N'+k,\,32768)
$$

and `sum` goes back to 0. Until $N$ reaches the limit this is the exact mean of all samples so far, after that old ones fade away. **The limit decides how long the average is:**

$$
N_\text{max}=\begin{cases}6 & \text{near a change (section 6.8)}\\ \max(128,\;32\,k) & \text{otherwise}\end{cases}
$$

- *Cells with many samples* ($k\ge4$) are averaged over 32 **frames**: each frame replaces $\frac1{33}$ of the value, half of the past is forgotten after 23 frames.
- *Cells with few samples* are averaged over 128 **samples**, however long that takes.
- Without samples in a frame nothing changes.

Until this rule existed the limit was 128 samples for every cell. A cell 2 blocks away gets about 1700 samples per frame, so only 7 % of its old value survived each frame: it was practically calculated anew all the time and **flickered**. The filters cannot remove that, since a whole cell is wrong by the same amount. In a simulation of this formula with random light (a sample spreads by 1.7 times its mean) the value changed from one frame to the next by

| samples per frame | limit 128 samples | limit 32 frames |
|---|---|---|
| 1700 | 5.4 % | 0.2 % |
| 100 | 8.6 % | 0.6 % |
| 27 | 6.4 % | 1.3 % |

The price: a change that nobody reports (section 6.8), like the shadow of an animal, needs about 50 to 75 frames until 90 % of it have arrived in the bounced light.

**The sun** moves all the time. Every 1.8 degrees, about every 6 seconds, $N$ is halved in all entries (`frame.limits.z`), but not below the 4 samples that make an entry usable. For cells with many samples that means nothing. In those that are seldom hit it keeps the light from being that of an earlier hour: they follow about 6 to 11 seconds behind.

**Freeing.** An entry without a sample for more than 600 frames is freed, `check` and `light` become 0. If the table is crowded at this place, that is if the entry belongs to a row of at least 4 taken ones, where a new cell might find no room, 120 frames are enough. *Reading* does not count as use, only new samples do. This way the table gets rid of cells that have fallen out of reach, and of those with a size that does not fit any more: when the camera comes closer than 16 blocks to a face,
its 4 small cells are new entries that start from nothing, and the large one expires later. There is no transfer of light between the sizes. The long time is for cells that only a rare bounce hits: if they were freed in between, rays would find their light at one time and only the darker direct light at another, which flickers as well.

### 6.7 Reading

`readCache(x, n)` is used where rays end: in `indirect.comp`, in the repetition of the last frame (section 7), at the end of the update paths and for reflections in water.

Used directly, the cells would be visible as squares. Interpolating between 4 of them would cost 4 searches in the table. Instead the place is moved **at random** by up to half a cell in both directions of the plane, and *one* value is read there:

$$
C_\text{read}(x)=C\big(\operatorname{cell}(x+s\,(\xi_1-\tfrac12)\,t+s\,(\xi_2-\tfrac12)\,b)\big)
$$

The probability to land in a neighbour is the share of the shifted square that covers it. These are exactly the weights of a bilinear interpolation between the centers of the 4 nearest cells, so *on average* the result is the smooth one, and the noise of the choice goes away together with that of the rays. `/debug cachesmooth` shows the average of 32 such readings, `/debug cache` the plain cells.

- If the moved place has no entry (beyond the edge of a wall) or one with $N<4$, the cell of the place itself is taken.
- If that has $N<4$ as well, `readCache` fails and `oneLight` calculates only the direct light. The surface then is too dark for a moment, instead of having a random color.
- A ray that is **shorter than a cell** does not trust it, in a corner the squares would show. `indirect.comp` calculates the direct light there, and the path goes on for one more bounce.

### 6.8 When the world changes

When a block in a chunk has changed (`Chunk.blocksChanged`) the renderer notes the chunk as soon as it gets the new mesh. Chunks that are meshed for another reason do not count, because they were only just loaded or because a neighbour has changed. This matters: a single block can cause the meshes of 9 chunks to be made again, and as only 8 fit into the list, that would affect the whole table every time. Up to 8 chunks fit into the `changes` of the frame uniform, one `uint` each:

| bits | meaning |
|---|---|
| 0 | valid |
| 1 | the whole table |
| 2 | wide: reaches 2 chunks instead of 1, set when lamps were added or removed |
| 8-13, 16-21 | chunk $x$, $z$, both $\bmod\,64$ |

The resolve pass compares them with the chunk in `check` (this is what the 12 bits are for) and limits $N$ to 6 for all entries within reach. The old light is not deleted: it stays visible, but the next few samples outweigh it. Bit 1 is set if there are more than 8 changes, when the history is reset (teleport, settings), and when the sun jumps by more than 1.8 degrees within a frame, that is after `/time`.

### 6.9 Limits

- The value is an average over the area of a cell and over time: shadows that are smaller than half a block do not exist in bounced light, and it reacts more slowly than direct light.
- From 32 blocks on a cell is larger than a block. Then it can span surfaces on both sides of a thin wall that stands on them, for example the floor inside and outside of a house, and mix their light.
- `light` has 16 bit floats with 11 significant bits. If one frame replaces a share $a$ of the value, a difference below about $1/(2048\,a)$ to $1/(4096\,a)$ can get lost: 3 to 6 % for a single sample in 128, 1 to 2 % with the 32 frames.
- $2^{18}$ entries are 65536 faces at the finest size. How full the table is can be seen in `/debug table`.

## 7. What changed (*switch* `changes`)

An average over many frames is slow to notice that a lamp was switched off. So for one pixel of $3\times3$ the samples of the *last* frame are calculated again: same place, same random numbers, but in the world of now. If nothing changed
the result is the same, however noisy it is. A difference can only come from the light.

`gradient.comp` takes the pixel of the square that has its turn, follows its motion vector to the pixel $q$ of the last frame, and checks that it is the same surface. Then it takes the place and the normal *from the images of the last frame*, starts the random numbers with $q$ and the last frame number, and calls the same functions as passes 3 and 4 (`paths.glsl`).
The result is compared with `noisyDirect[1]` and `noisyIndirect[1]`. It stores four numbers: $l-l'$ and $\max(l,l')$ for the direct and for the indirect light. Differences below 1 % are set to 0, they come from the format of the images. The indirect light can also differ a little because the cache has changed in the meantime. For things that move nothing is calculated.

$$
\lambda=\operatorname{clamp}\!\left(1.2\left(\frac{|\sum(l-l')|}{\sum\max(l,l')+\epsilon}-0.03\right),\,0,\,1\right)
$$

The sums run over the neighbours, two blurs do that (`gradient_filter.comp`, $3\times3$ pixels with the weights $\frac14,\frac12,\frac14$ in each direction, first directly next to each other, then every second one). They reach 3 pixels of the small image, about 9 on the screen. Difference and larger value are blurred separately and divided only afterwards: the differences keep their sign, so noise cancels out,
and dark pixels do not count more than bright ones. Pixels without a comparison are 0 in both and so have no say. The part $\lambda$ of the average is replaced by the new sample. This is the idea of A-SVGF.
The 0.03 ignores what the slow changes of the cache and of the sun cause. All $3\times3$ pixels of a square share one $\lambda$, it is read without interpolation.

## 8. From samples to a picture

### 8.1 Light without color

The filters blur. To keep the textures sharp, the color of the surface is left out of the light and stored separately (*demodulation*),
$L = \rho \cdot (E_\text{direct}+E_\text{indirect}) + L_\text{added}$. $E$ changes slowly across a surface, even if its texture is full of detail. $L_\text{added}$ is what needs no filter: sky, lamps, reflections.

The normal map changes the light on the scale of single texels, which the filters would
destroy as well. So the light is calculated for the flat surface, and the effect of the bent normal $b$ is estimated by a ratio that goes into the color:

$$
\rho \leftarrow \rho\cdot\operatorname{clamp}\!\left(\frac{\big[1+0.4\,(b-n)\cdot k\big]\,\ell(b) + 0.02}{\ell(n) + 0.02},\;0.55,\;1.5\right),
\qquad \ell(m) = \operatorname{lum}\!\Big(V\max(m\cdot s,0)\,c_s + \tfrac12 L_\text{sky}(m)\Big)
$$

$\ell(m)$ is the brightness a surface with normal $m$ would have. The term with $k=(0.45,0.7,0.3)$ makes the relief visible in the shade too; it is a matter of taste and not physics.

$V$ in this ratio is the one shadow ray to the sun that the pixel has just sent. At the soft edge of a shadow it differs from frame to frame, and as the color is not filtered, only the anti aliasing smooths that.

A single sample is limited to the brightness 20, otherwise a rare bright one leaves a spot for many frames. This loses a little energy.

### 8.2 Averaging over time

The motion vector says where the surface was in the last frame. That place lies between four pixels, which are weighted bilinearly. Each of them only counts if it shows the same surface:

$$
\big|t'_q - t'\big| \le 0.05\,t' + 0.05 \quad\text{and}\quad n'_q\cdot n \ge 0.85
$$

The first condition compares the distance stored back then with the one that is expected, the second one rejects other sides of an edge.
Without them, light from the foreground would be smeared over the background (*ghosting*).
The weights of the pixels that are left are divided by their sum. If all together have less than 1 % the pixel starts from nothing. $t'$ comes from the motion image, so for things that move it is the distance that *this point* had back then.

Old average $\bar E$ and new sample are mixed, with the number of frames $N$ as the fourth channel, separately for direct and indirect light:

$$
N \leftarrow \min(N'+1, 64),\qquad \alpha=\tfrac1N+\big(1-\tfrac1N\big)\lambda,\qquad \bar E \leftarrow (1-\alpha)\bar E' + \alpha E,\qquad N\leftarrow\tfrac1\alpha
$$

The limit is 4 instead of 64 for the *direct* light of points that move over the screen **where the sun shines or right next to it**. Reading between the pixels blurs a little in every frame, and in an average over 64 frames the thin shadows of steps
were gone. The sun has little noise and gets along with 4 frames plus the filter. Lamps are noisier and keep the 64.
"Next to it" means one of the $3\times3$ pixels around, or of the $7\times7$ below while the average is shorter than 4 frames. "The sun shines" means a brightness above 0.3, which the moon never reaches. The result is passed on as the sign of $N$ in `historyDirect`, the filter needs it again.

While $N<64$ and nothing changes this is exactly the mean of all frames so far. After that it is an exponential average in which old
frames fade away.

The next pass has to know how noisy a pixel is. Along with the light, the first two moments of the brightness $l=\operatorname{lum}(E)$ are averaged in the same way:

$$
\mu_1 = \overline{l},\qquad \mu_2=\overline{l^2},\qquad \sigma^2 = \max(\mu_2-\mu_1^2,\,0)\cdot\frac{\alpha}{2-\alpha}
$$

The last factor turns the variance of a sample into that of the average (*switch* `variance`). During the first 3 frames this says little, so the variance of the
$7\times7$ pixels around it on the same surface is used if it is larger ($3\times3$ near the light of the sun).

The noise of lamps in a short average has large spots, and to the filter those look like something real. So it is told that there is more noise than was measured, $\sigma^2\leftarrow\sigma^2\,(1+4/N)$. Direct light near the sun is left as it is.

**When everything starts anew.** The history is discarded (`settings.x` of the frame uniform) when the player is teleported, when the renderer, the render distance, the size of the window, the render scale, the textures, the anti aliasing, the exact picture or a part of `/tracing` changes, and in the first frame after the rasterizer. The radiance cache is not emptied then, but limited as in section 6.8.

### 8.3 The à-trous filter

What is still noisy is averaged with the neighbours, but only with those that show a similar surface with similar
light. A blur over a large area normally needs a lot of samples; the à-trous ("with holes") wavelet filter
uses a $5\times5$ kernel whose samples move apart, $2^i$ pixels in iteration $i$. Indirect light is smooth and gets 5 iterations, which reach $\pm62$ pixels.
Direct light gets 2, plus the 3 wide ones where the light of lamps was averaged over a few frames only: they count fully up to $N=8$ and not at all from $N=16$ on, when they would only blur the shadows.

$$
E_{i+1}(p) = \frac{\sum_{q} h(q)\,w(p,q)\,E_i(p+2^i q)}{\sum_q h(q)\,w(p,q)},
\qquad h(q) = k_{|q_x|}k_{|q_y|},\quad k=\Big(\tfrac38,\tfrac14,\tfrac1{16}\Big)
$$

$h$ is a B3 spline, almost a Gaussian. The weight $w = w_n\,w_z\,w_l$ stops at edges:

- **normal**: $w_n = \max(n_p\cdot n_q, 0)^{64}$. At an angle of $10^\circ$ 38 % are left, perpendicular faces get 0
- **plane**: $w_z = \exp\!\left(-\dfrac{|n_p\cdot(X_q-X_p)|}{0.03+0.01\,t_p}\right)$. The distance of the neighbour to the
  plane through the surface. Unlike a difference of depths it is 0 on the same wall also when it is seen at a flat angle. The tolerance
  grows with the distance $t_p$, as pixels cover more there
- **brightness**: $w_l = \exp\!\left(-\dfrac{|l_p-l_q|}{4\sqrt{\tilde\sigma^2_p}+0.02}\right)$. A difference only counts as an edge if
  it is larger than what the noise explains. $\tilde\sigma^2$ is smoothed over $3\times3$ pixels because the variance is noisy as well

The variance is filtered along, since a weighted mean of independent values $\sum w_q E_q/\sum w_q$ has the variance

$$
\sigma^2_{i+1}(p) = \frac{\sum_q w_q^2\,\sigma_i^2(q)}{\big(\sum_q w_q\big)^2}
$$

so later iterations, which reach further, are more careful. (This treats the neighbours as independent. After the first iterations they are not, so the variance is estimated too low, which makes the filter stop earlier and keeps edges.) The *indirect* light after the first iteration goes back into
the history of pass 6. Later frames then start from something smoother, without the strong blur of the later iterations adding up. Direct light does not go back: its shadows would become softer in every frame.

**In numbers.** 5 iterations read $5\times25=125$ pixels and cover $125\times125$; the same kernel in one step would have to read 15625. Each iteration is one dispatch and handles direct and indirect light together, because distance, normal and position of the neighbours are needed for both. Within the loop the cheap tests come first:

1. outside of the image, or sky or glowing (distance $<0$): skip
2. normal and plane weight; if $h\,w_n\,w_z<10^{-4}$: skip, without reading the light
3. read the indirect light, weight $w_l$; the same for the direct light

The pixel in the middle always has the weight $h(0)=\frac{9}{64}$ and is never tested, so the sum cannot be 0. For $\tilde\sigma^2$ the $3\times3$ weights are $\frac1{16}\begin{pmatrix}1&2&1\\2&4&2\\1&2&1\end{pmatrix}$.
In the wide iterations the weight of all neighbours of the direct light is multiplied by $\operatorname{clamp}(2-N/8,0,1)$, and by 0 next to sunlight. With 0 the pixel keeps its value. The sky and glowing things are copied unchanged.

This scheme is known as SVGF (*spatiotemporal variance-guided filtering*, Schied et al. 2017).

## 9. Water

The nearest water surface in front of a pixel (from the g-buffer) splits the light into a reflected and a transmitted part. Which share is
reflected follows from Schlick's approximation of the Fresnel equations with $F_0 = 0.02$ (water against air):

$$
F(\theta) = F_0 + (1-F_0)(1-\cos\theta)^5
$$

Looking straight down one sees the ground, at a flat angle a mirror. One ray follows the mirrored direction; what it hits is lit in a
light from the radiance cache. If there is no entry, it gets the sun with one shadow ray plus half the light of the sky, which is enough for a mirror image. Reflections are not filtered (they go into $L_\text{added}$), only the anti aliasing averages them. The other part continues
straight on, without refraction, and loses light on the way through the water by the law of Beer and Lambert:

$$
\tau(d) = \begin{pmatrix}0.55\\0.75\\0.85\end{pmatrix} \cdot \exp\!\left(-d\begin{pmatrix}0.22\\0.09\\0.06\end{pmatrix}\right)
$$

Red light is absorbed fastest, so deep water turns blue. $d$ is the length of the way through the water, at most 40 blocks
if there is no ground. The result is $L = (1-F)\,\tau\,L_\text{below} + F\,L_\text{mirror}$.

## 10. Anti aliasing, upscaling and tone mapping

Pass 9 averages again over time, now the finished picture at the resolution of the window. It exists besides pass 6 because that
only treats the light; the edges of objects and the textures are still jagged.

1. The new color is read bilinearly from the picture at the render resolution, where the jitter has moved this place to. Colors are averaged as
   $c' = c/(1+\operatorname{lum}(c))$, so that a single very bright pixel does not decide alone.
2. The motion vector says where to look in the last picture. That of the closest pixel in the $3\times3$ around is taken, so the edge of a thing moves with it. (The rasterizer has no motion vectors, it uses the depth and both cameras.)
3. The old color $h$ is read with a Catmull-Rom filter (5 bilinear reads). It has $4\times4$ weights, $w_0..w_3$ in each direction. The two in the middle are positive, so one bilinear read between them does both, at the place $1+\frac{w_2}{w_1+w_2}$. The 4 corners have tiny weights and are left out, the sum is divided by the rest. Reading between pixels with a bilinear one would blur the picture a little more in every frame.
4. $h$ is limited to what is plausible now. From the mean $\mu$ and standard deviation $\sigma$ of the $3\times3$
   pixels in the new picture, per color channel: $h \leftarrow \operatorname{clamp}(h,\ \mu-1.25\sigma,\ \mu+1.25\sigma)$. Something that is no
   longer there does not lie in this range and disappears (*variance clipping*).
5. $c_\text{out} = (1-\alpha)\,h + \alpha\,c'$ with $\alpha = 0.1$ at rest up to $0.25$ if the point moves by 6 pixels or more.
   Without a history (nothing was there, outside of the picture, or it was discarded) it is $c'$ alone.
6. The result $c_\text{out}$ is kept for the next frame as it is. For the screen it is turned back into a linear color and mapped to what a screen can show:

$$
c = \operatorname{clamp}\!\left(\left(1.35\,\frac{L}{L+0.8}\right)^{1/2.2},\,0,\,1\right)
$$

The fraction is a variant of the curve of Reinhard: almost linear for small values, and very bright ones approach the maximum instead of
being cut off. $1/2.2$ encodes for the screen. The rasterizer uses the same function, so both have the same brightness.

With a render scale below 100 % the samples of several frames fall onto different places within the large
pixels. Their average has more detail than a single picture, that is the upscaling.

## 11. The exact picture

`/reference <paths per pixel> [bounces] [file.pfm] [chance]` follows whole paths without cache and filters and averages them as long as the camera stands still (`reference.comp`). At each hit $k$ with $T_k=\prod_{j=1}^{k}\rho_j$

$$
E = \sum_{k} T_k\big(E_\text{sun}(x_k)+E_\text{lamp}(x_k)\big) + T_\text{end}L_\text{end}
$$

Each frame adds up to 4 paths per pixel to the average, which is stored with 32 bit floats, and samples are not limited. The jitter is off. The picture starts anew when the camera moves, a chunk changes or a setting is changed, but not when the sun moves: use `MC_TIME` for a comparison.
What direct and indirect light do *not* contain stays the same as in the normal picture: normal maps, water and the sky come from `direct.comp`.

With `chance` it does not aim at lamps, which must give the same after a very long time. `/capture <file.pfm>` saves any picture with its full brightness, `compare_images.d` calculates the error between two of them, and
the environment variable `MC_TIME` stops the sun. The numbers are in section 0 of [the improvements](pathtracing-improvements.md).

## 12. The sky

`skyColor` is what lights the world: a mixture of two colors by the height of the direction, separately for day and
night, blended by $\operatorname{day} = \operatorname{smoothstep}(-0.12, 0.2, s_y)$, plus an orange glow
$\propto\max(\omega\cdot s,0)^6$ around a low sun. `skyView` is what one sees, with stars, moon and sun disk.
The sun moves on a circle: $\alpha = 0.5+2\pi\,t/1200\,\text{s}$, $s=\operatorname{normalize}(\cos\alpha,\sin\alpha,0.35)$.

## 13. How it is put together

### 13.1 One frame

`Renderer.recordPathTracing` in `renderer.d` records everything into one command buffer. All compute passes share one descriptor set and one pipeline layout (`shaders/common.glsl`), with 16 bytes of push constants (`pc.pass`) whose meaning depends on the pass. After every pass there is a memory barrier, so each one sees what the ones before it have written.

"Threads" is the number of times that `main` runs, $w\times h$ is the render resolution. Compute passes work in groups of $8\times8$. [0] is the image of this frame, [1] that of the last one.

| pass | threads | reads | writes |
|---|---|---|---|
| lamps, acceleration structures | | meshes, lists of the processor | `lights`, `cells`, TLAS, new BLAS |
| g-buffer | triangles | textures, vertices of now and before | normal[0], distance[0], albedo, bumped, motion, water |
| `cache_update` | $\frac w5\times\frac h5$ | normal[0], distance[0], albedo (flag), averages of the cache | sums of the cache |
| `cache_resolve` | 262144 | sums, `changes` | averages, frees entries |
| `direct` | $w\times h$ | g-buffer, `lights`, `cells`, cache (reflections) | noisyDirect[0], added, **albedo**, **motion** |
| `indirect` | $w\times h$ | normal[0], distance[0], cache, `lights`, `cells` | noisyIndirect[0] |
| `gradient` | $\frac w3\times\frac h3$ | normal and distance [0] and [1], noisyDirect[1], noisyIndirect[1], motion, world | gradient[0] |
| `gradient_filter`, twice | $\frac w3\times\frac h3$ | gradient[0], then [1] | gradient[1], then [0] |
| `temporal` | $w\times h$ | noisy images [0], gradient[0], motion, normal and distance [0] and [1], history and moments [1] | history[0], moments[0], filtered[0] |
| `atrous`, 5 times | $w\times h$ | filtered[$i\bmod2$], normal[0], distance[0], historyDirect[0] (number of frames) | filtered[$(i+1)\bmod2$]; for $i=0$ also historyIndirect[0] |
| `composite` | $w\times h$ | filtered[1], albedo, added | sceneColor |
| `taa` (own descriptor set) | window | sceneColor, distance[0], motion, its own last result | the swapchain image, its own result |

Some images change during the frame, which matters when one looks at them:
- `albedo` comes from the g-buffer as the plain color. `direct.comp` multiplies the effect of the normal map (section 8.1) and the absorption of water into it.
- `motion.w` is set to 1 by `direct.comp` where the sun shines, and for the sky the whole motion is calculated there.
- `filteredDirect` and `filteredIndirect` take turns as input and output, so after 5 iterations the result is in [1]. Here [0] and [1] do not mean this and the last frame.
- `historyIndirect[0]` is written by `temporal.comp` and overwritten by the first iteration of the filter.

### 13.2 The images

`Target` in `gpu_data.d`. The number behind a name says how many versions there are; for those with two, `frameNumber & 1` decides which one is [0], so nothing is copied.

| image | binding | format | contents |
|---|---|---|---|
| normal, 2 | 2 | `rg16f` | normal of the triangle, octahedral |
| distance, 2 | 3 | `r32f` | blocks from the camera along the ray. Negative: glows; $-10^6$: sky |
| albedo | 4 | `rgba8` | color; alpha: flags, bit 0 = moves |
| bumped | 5 | `rg16f` | normal with the normal map |
| motion | 6 | `rgba16f` | $xy$: way to the place in the last frame, as a part of the image; $z$: distance back then, negative: unknown; $w$: 1 = in the sun |
| water | 7 | `r32f` | 0: none, otherwise $4\lfloor1024\,t\rfloor+\text{axis}+1$ |
| added | 8 | `r32ui` | light that is not filtered |
| noisyDirect, 2 | 10 | `r32ui` | samples of the frame |
| noisyIndirect, 2 | 13 | `r32ui` | |
| historyDirect, 2 | 14 | `rgba16f` | average; alpha: number of frames $N$, negative next to sunlight |
| historyIndirect, 2 | 15 | `rgba16f` | average; alpha: $N$ |
| moments, 2 | 16 | `rgba16f` | $\overline{l},\overline{l^2}$ of the direct, then of the indirect light |
| filteredDirect, 2 | 17 | `rgba16f` | light; alpha: variance |
| filteredIndirect, 2 | 18 | `rgba16f` | |
| gradient, 2 | 19 | `rgba16f` | a third of the size. Difference and larger value for direct, then for indirect light |
| sceneColor | 20 | `rgba16f` | the picture, linear |
| reference | 25 | `rgba32f` | average of the exact picture. 1 x 1 pixel until `/reference` is used |
| taa, 2 | | `rgba16f` | last results of the anti aliasing, at the size of the window |

`r32ui` holds a color in 32 bits (`packColor` in `pack.glsl`): 9 bits for each of red, green and blue in the bits 0 to 26 and a common exponent $e$ in the upper 5, $c=m\cdot2^{e-24}$. It is half the size of `rgba16f`, and one does not need negative values.
All images together take about 166 bytes per pixel, 328 MiB at 1920 x 1080 (with `sceneDepth`, which only the rasterizer uses).

### 13.3 The buffers

| buffer | binding | size | contents |
|---|---|---|---|
| acceleration structure | 0 | depends on the world | TLAS, section 4 |
| `Meshes` | 1 | 32 KiB, per frame in flight | address of the vertices for each instance |
| `Frame` | 9 | 464 bytes, per frame in flight | cameras of this and the last frame, sun, sizes, switches, `changes`, 3 matrices (`frame.glsl`) |
| textures, normal maps | 11, 12 | | |
| `Lights`, `Cells` | 21, 22 | 512 KiB, 544 KiB | section 5.2 |
| `Cache` | 23 | 8 MiB | section 6.3 |
| `BlueNoise` | 24 | 64 KiB | pairs of 16 bit numbers |
| `ReservoirsNow`, `ReservoirsBefore` | 26, 27 | 16 bytes per pixel each | only while `temporal` or `spatial` is on |

### 13.4 Frames in flight

While the graphics card works on one frame the processor records the next one. Everything that the processor writes exists twice for this (`FrameSlot` in `renderer.d`), images and buffers that only the graphics card uses do not: a barrier
at the beginning of a frame waits for the one before. A mesh that is removed is kept until no frame uses it any more.

To keep the delay between input and screen short, the render thread first waits until the graphics card and the window are ready, and only then takes the newest description of the scene (`render_thread.d`). The work is in two command buffers: the first one has everything up to the composite pass and starts right away, only the second one (anti aliasing, HUD) has to wait for the image of the window.

### 13.5 What it costs and what makes it cheaper

Rays per pixel and frame (a pixel of the sky or of something that glows needs none):

| pass | rays |
|---|---|
| `direct` | 1 to the sun if the surface faces it, 1 to a lamp if one could shine there. In front of water 1 reflection, and 1 more if that finds nothing in the cache |
| `indirect` | 1. If the hit has no cache entry 1 shadow ray more. If the ray was shorter than a cell up to 4 altogether |
| `gradient` | the same as both together, for 1 pixel of 9 |
| `cache_update` | at most 9 per path, for 1 pixel of 25 |

That is about 2 to 4 in most places. The five scenes in [the measurements](pathtracing-improvements.md#03-speed) had between 1.3 and 3.5, before the improvements it was up to 9.

| optimization | what it saves | where |
|---|---|---|
| first hit is rasterized | one ray per pixel | section 2 |
| no ray to the sun or a lamp that lies behind the surface | shadow rays | 5 |
| shadow rays stop at the first hit | a part of each walk through the BVH | 4 |
| one ray for a lamp chosen among 16 candidates | 15 shadow rays | 5.2 |
| lamps in cells, sorted by importance, only changed cells are made again | time on the processor, bad candidates | 5.2 |
| faces of lamps that are covered or turned away are never chosen | rays that hit nothing | 5.2 |
| paths end in the cache | all bounces after the first one | 6 |
| the cache is updated by 1 pixel of 25 | rays | 6.5 |
| cells grow with the distance | entries of the table, samples per cell | 6.4 |
| reading at a random place instead of interpolating | 3 of 4 searches in the table | 6.7 |
| small textures for hits | texture cache, noise | 4 |
| static chunks keep their BLAS, all creatures share one, items and minecarts are instances | building | 4 |
| changes are tested for 1 pixel of 9 | rays | 7 |
| direct and indirect light are filtered in one pass, light is read last | reads of images | 8.3 |
| holes in the kernel | 125 reads instead of 15625 | 8.3 |
| colors in 32 bits, normals in two numbers | memory and bandwidth | 13.2 |
| [0] and [1] change roles every frame | copying images | 13.2 |
| the exact picture and the reservoirs get memory only when they are switched on | 16 and 32 bytes per pixel | 13.2 |
| pixels of the sky and of glowing things leave the passes for light at once | rays, filtering | 5 to 8 |

What could still be done is in [section 17](#17-possible-future-updates).

## 14. Where this is not exact

| simplification | what one sees |
|---|---|
| limited brightness of samples | very slightly too dark next to small bright lamps |
| the cache averages over half a block and over time | light that has bounced reacts later than direct light, small details are missing in it |
| things that move only read the cache | their own bounced light is a bit less exact |
| light of the normal map as a ratio | the bumps have no influence on the light that they pass on |
| the effect of the normal map uses one shadow ray | slight flicker of the relief at soft edges of shadows, which the anti aliasing removes |
| reflections in water are not filtered | they can be noisy where the cache has no entry |
| hits of rays have no normal map and small textures | not visible, but light that has bounced is slightly different from a look at that surface |
| no list of lamps above a height of 64 blocks | lamps light surfaces up there only by chance (the world ends there) |
| water without refraction | objects under water are not displaced |
| the filtered indirect light is fed back | the darkness in corners is slightly blurred, a corner of a closed room is a bit too bright |
| strong filter while the average is short | shadows and bright spots of lamps are soft for the first 16 frames |

## 15. All constants

| constant | value | file |
|---|---|---|
| emission of glowing surfaces | $9\rho$ | `lights.d`, `paths.glsl` |
| radius of the sun | 0.011 | `trace.glsl` |
| limit of a sample | 20 | `paths.glsl` |
| start of new rays above the surface | 0.003 | `trace.glsl` |
| length of rays | render distance + 32 | `renderer.d` |
| smallest squared distance to a lamp | $10^{-3}$ | `lights.glsl` |
| range of a lamp around a cell, capacity | 24 blocks, $2^{14}$ lamps | `lights.d` |
| texture level of a hit | texels of $\max(0.05t,\frac18)$ blocks | `trace.glsl` |
| motion that counts as none | 0.02 pixels | `gbuffer.frag`, `direct.comp` |
| candidates for a lamp | 16, 8 for further hits | `paths.glsl` |
| distance into the block for the key of the cache | 0.02 | `cache.glsl` |
| cells of the light grid, lamps in each | $32\times8\times32$, 32 | `lights.d`, `lights.glsl` |
| pixels that update the cache | 1 of 25, 4 hits | `cache_update.comp` |
| length of the average of a cache entry | 32 frames, but at least 128 samples | `cache_resolve.comp` |
| the same near a change | 6 samples | `cache_resolve.comp` |
| entries of the cache, places that are tried | $2^{18}$, 4 | `gpu_data.d`, `cache.glsl` |
| size of a cell | 0.5, 1, 2, 4 blocks, limits at 16, 32, 64 | `cache.glsl` |
| samples that an entry needs to be read | 4 | `cache.glsl` |
| frames until an unused entry is freed, where it is crowded | 600, 120 | `cache_resolve.comp` |
| angle of the sun after which the samples of the cache count half | $\cos=0.9995$ | `renderer.d` |
| tolerance for distance, normal | 5 % + 0.05, 0.85 | `common.glsl` |
| longest history | 64 | `renderer.d` |
| the same for direct light near the sun, in motion | 4 | `temporal.comp` |
| additional variance of short averages | $1+4/N$ | `temporal.comp` |
| reaction to changes | $1.2\,(\lambda-0.03)$ | `temporal.comp` |
| brightness that counts as "in the sun" | 0.3 | `direct.comp` |
| frames until the variance over time is trusted | 4 | `temporal.comp` |
| smallest difference that counts as a change | 1 % | `gradient.comp` |
| smallest weight of a neighbour before the light is read | $10^{-4}$ | `atrous.comp` |
| exponent of the normal weight | 64 | `atrous.comp` |
| tolerance of the plane weight | $0.03+0.01t$ | `atrous.comp` |
| brightness weight | $4\sigma+0.02$ | `atrous.comp` |
| iterations | 5 | `gpu_data.d` |
| wide iterations for direct light | up to $N=8$, fading until 16 | `atrous.comp` |
| variance clipping | $1.25\sigma$ | `taa.comp` |
| $\alpha$ of the anti aliasing | 0.1 to 0.25 | `taa.comp` |

## 16. Looking at the images

**F4** shows what the passes write instead of the picture: first an overview of 16 images, then each one alone, then the picture again. Shift + F4 goes backwards. `/debug <name> [brightness]` goes to one directly, `/debug all` to the overview, `/debug off` back, and `/debug` lists the names.
The brightness is a factor for everything that shows light, `/debug indirect 5` makes a cave visible.

| name | what it shows | after |
|---|---|---|
| `color`, `normal`, `bumped` | the g-buffer. Directions are $\frac12+\frac12n$ | g-buffer |
| `distance` | $\log_2(1+t)/8$, white at 255 blocks. Orange: glows, dark blue: sky | g-buffer |
| `water`, `moving` | distance of the water with the direction of its surface as the color; things without a place in the cache | g-buffer |
| `rays` | what the acceleration structure contains, seen from the camera: one color per mesh, glowing things are white. Water and the held gun are missing on purpose | g-buffer |
| `cache` | value of the cell under each pixel. Dark magenta: no entry | resolve |
| `cachesmooth` | mean of 32 readings with `readCache`, which is what the bounced rays see on average. Magenta: always fewer than 4 samples | resolve |
| `samples` | $N$ of the entry, blue: few, over green and yellow to red: 128 or more. More in 16.2 | resolve |
| `age` | frames since the last sample, red: 600. Entries at crowded places are freed from 120 on (blue-green) | resolve |
| `cells` | a random color per entry: the size and the borders of the cells | resolve |
| `table` | the buffer itself, $512\times512$ entries in the order in which they are in memory (stretched to the screen). Dark blue: free | resolve |
| `lamps` | how many lamps are in the list of the grid cell, red: 32 | direct |
| `direct`, `added` | samples of this frame, light that is not filtered | direct |
| `motion` | gray: does not move on the screen. Red and green: $x$ and $y$, 16 pixels are the maximum. Magenta: was not visible | direct |
| `shaded`, `sun` | color with normal map and water; pixels in the sun | direct |
| `reservoirs` | a color per chosen lamp, brighter if the choice stands for more samples. Needs `/tracing temporal` or `spatial` | direct |
| `indirect` | samples of this frame | indirect |
| `changesraw`, `changes` | $\lambda$ of section 7 before and after the blur, red: direct, green: indirect. More in 16.3 | changes |
| `averagedirect`, `averageindirect` | the history | temporal |
| `framesdirect`, `framesindirect` | $\log_2(N)/6$, white: 64 frames, black: only this one. Yellow: next to sunlight | temporal |
| `moments`, `noise` | $\sqrt{\mu_2-\mu_1^2}$ of the samples, and $\sigma$ that the filter starts with. Red: direct, green: indirect | temporal |
| `direct1` to `direct5`, `indirect1` to `indirect5` | after each iteration of the filter. More in 16.1 | à-trous |
| `light`, `result` | both together without the colors, and the picture before the anti aliasing | à-trous |

**How it works.** Many images are overwritten later in the same frame, so a view is not drawn at the end but directly after the pass it belongs to: `debug.comp` is one more compute pass with the same descriptor set. It writes finished colors into `sceneColor`, and the composite pass, which would overwrite them, is left out.
`taa.comp` then only scales the image to the window, without history and tone mapping. The jitter is off meanwhile, so at `/scale 100` a pixel on the screen is a pixel of the image. In the overview it is every fourth pixel in both directions, without averaging, so it looks noisier than the single views.
All passes go on as usual, a switch of `/tracing` can be tried while watching. Parts that are switched off are black.

`debug_view.d` has the list. A new view needs a line there, a number in `DebugImage`, and the same number with a few lines in `debug.comp`.

Not shown: the images of the last frame (they are those of this frame, one frame later), the history of the anti aliasing (it is the picture itself), the exact picture (`/reference` shows it and has priority), and the images of the rasterizer. `/capture` saves the view with the colors that are on the screen, not the values behind them.

### 16.1 From noise to a clean picture

`averagedirect` and `averageindirect` are still a bit noisy, `direct5` and `indirect5` are not. What lies between them is **one technique: the à-trous filter of section 8.3**, a blur over neighbouring pixels that stops at edges. It is the last step of a chain, and each step can be looked at:

| step | technique | direct | indirect | noise (standard deviation) that is left at best |
|---|---|---|---|---|
| 1 | one sample per pixel, aimed well (lamps chosen by brightness, cosine, cache at the end of the ray) | `direct` | `indirect` | 1 |
| 2 | average over the frames, up to 64 | `averagedirect` | `averageindirect` | 1/11 at rest, 1/2.6 next to sunlight in motion ($N=4$) |
| 3 | à-trous, step 1 pixel | `direct1` | `indirect1` | 1/3.7 of step 2 |
| 4 | step 2 pixels | `direct2` | `indirect2` | 1/8 |
| 5 | steps 4, 8, 16 pixels | `direct3` to `direct5` | `indirect3` to `indirect5` | 1/17, 1/33, 1/67 |

The numbers are upper limits for independent noise: 1/11 is $\sqrt{\alpha/(2-\alpha)}$ with $\alpha=\frac1{64}$, those of the filter are the root of the sum of the squared weights of the whole kernel on a large flat surface where nothing is rejected. In the picture it is less, near edges much less.

**Why the average alone is not enough.** The error falls with $1/\sqrt N$, and $N$ ends at 64, since otherwise the picture would react too slowly to changes. Where a surface has just come into view, where the light has changed, or in sunlight while the camera moves, $N$ is much smaller. `framesdirect` and `framesindirect` show it: dark there means noisy here.

**How the filter tells noise from detail.** A pixel is averaged with 24 others per step, and each of them counts less

- if its surface looks in another direction (`normal`),
- if it does not lie in the same plane (`distance`),
- if its brightness differs by more than the noise explains. The noise is known: `temporal.comp` measures how much the samples of a pixel spread (`moments`) and calculates from it the uncertainty of the average, $\sigma$ (`noise`). The scale for the difference is $4\sigma+0.02$

So a shadow with a clear edge stays, because its step in brightness is larger than $\sigma$ allows, while spots of the same size as the noise disappear. Where `noise` is black the filter only evens out differences of about 0.02 and leaves everything else alone.

**Direct and indirect light are treated differently:**

- *Indirect* light is smooth by nature and gets all 5 iterations everywhere, up to 62 pixels far. The result of the first one also goes back into the history, so `averageindirect` contains a little of the filter of the frames before.
- *Direct* light has shadows that must stay sharp. It gets the first 2 iterations. The wide ones only work while the average is short: fully up to $N=8$, not at all from $N=16$ on, and never next to sunlight. At rest `direct2` and `direct5` therefore look the same, right after a turn of the camera they do not. Nothing goes back into the history.
- While $N$ is small the filter is told that there is more noise than was measured (factor $1+4/N$ for the variance), because short averages have large spots that look like real light.

**What helps without being visible itself:** the colors are left out of the light (section 8.1), so the blur cannot smear textures. Blue noise makes the errors of neighbours different, so they cancel within a few pixels. A single sample is limited to the brightness 20, so no outlier has to be spread. And the anti aliasing (section 10) averages the finished picture once more, which the debug views leave out.

To see the parts one by one: `/tracing variance`, `bluenoise`, `cache` or `lamps` while one of these views is on, and `/debug direct 4` to make dark places brighter.

### 16.2 `samples`

The view shows, for the cell of the radiance cache under each pixel, **how many samples its average is made of**: the number $N$ from the upper half of `light.y` (section 6.3). It is not the light, and not the number of frames in the history of the pixel. That is what `framesdirect` and `framesindirect` show.

| color | samples | meaning |
|---|---|---|
| blue | 0 to about 20 | new cell, or its light has just changed. Below 4 it is not used at all, the ray calculates the direct light instead |
| green | about 43 | |
| yellow | about 86 | |
| red | 128 and more | enough. Cells with many samples per frame go on, up to 33 times that number |
| dark magenta | | no entry: nothing has hit the cell yet, the thing moves, or the table had no free place |
| black | | sky, or something that glows |

The more samples, the less noise is in the light that the cache gives to the rays that end there. What one sees:

- **Squares** are the cells, half a block close by and larger further away. At 16, 32 and 64 blocks the size changes, and the ring moves with the camera. A cell that gets another size starts from 0, so there is often a blue seam at these distances.
- **Red after a few frames** is the normal state of what is in view. At 1920 x 1080 a face seen straight on gets about 1700 paths per frame and cell from 2 blocks away, and still 27 just before each change of size, the reason for the growing cells. 128 samples are there after 1 to 6 frames. Surfaces seen at a flat angle cover fewer pixels and take longer.
- **Blue at the edge of the screen** while turning: these surfaces have just come into view. What lies behind the camera is only hit by bounces.
- **Blue around a block that was placed or broken**: the average counts as only 6 samples in the chunk and its neighbours, so that new light replaces the old quickly (section 6.8). A chunk that is only loaded does not cause this.
- **Everything turns blue for a moment** after a teleport, a change of the settings or `/time`. The normal movement of the sun only halves the numbers every 6 seconds, which is visible in cells that are seldom hit.

### 16.3 `changes` and `changesraw`

They show **where the light is different from that of the last frame**, that is how much of the history of a pixel is thrown away. **Red** is the direct light, **green** the indirect light, **yellow** both, and black means that nothing has changed, which is normal for a world at rest. The brightness is $\lambda$ from section 7:

| difference between then and now | $\lambda$ |
|---|---|
| up to 3 % | 0, black |
| 10 % | 0.08 |
| 25 % | 0.26 |
| 50 %, the light has doubled or halved | 0.56 |
| from 86 % on, a lamp has gone on or off | 1, full color |

It is not the difference between two pictures. For one pixel in $3\times3$ the *sample* of the last frame is calculated once more, at the same place and with the same random numbers, but in the world of now. Noise is the same both times and does not show up, and neither do movements of the camera. Only a real change of the light is left.

- `changesraw` is this comparison itself, as squares of $3\times3$ pixels. It has gaps: a sample that did not aim at the new lamp has not noticed it.
- `changes` is the same after two blurs over about 9 pixels in each direction, which close the gaps. This is what `temporal.comp` uses.

**What it does.** The share of the new sample grows to $\alpha=\frac1N+(1-\frac1N)\lambda$ and the number of frames becomes $1/\alpha$. For a pixel with 64 frames:

| $\lambda$ | share of the new sample | frames afterwards |
|---|---|---|
| 0 | 1.6 % | 64 |
| 0.1 | 11 % | 9 |
| 0.5 | 51 % | 2 |
| 1 | 100 % | 1, starts anew |

Without it a lamp that was switched off would stay visible for about a second as an afterglow. The price is noise: where the view lights up, `framesdirect` turns dark, `averagedirect` is noisy again, and the wide iterations of the filter take over until enough frames are there.

What one sees: a torch that is placed gives red where it shines directly and green around it, for a frame or a few. The shadow of an animal that walks by is a red outline at its edges. Weak green flicker can come from the cache, whose averages still change a little in every frame. Always black are the sky, things that glow, things that move, and surfaces that were not visible in the last frame, since there is nothing to compare with (these start without a history anyway). Everything is black with `/tracing changes` off.

It has nothing to do with the *radiance cache* and its own list of changed chunks (section 6.8): this one works per pixel and controls the history, that one works per chunk and controls the cache.

## 17. Possible future updates

Found while reading the code, **not implemented and not measured**. F3 and `/perf` show whether one of them pays off ([performance.md](performance.md)).

| idea | today | what would change | expected gain |
|---|---|---|---|
| Compact the BLAS of the chunks | each keeps the size that was estimated before it was built | build with `ALLOW_COMPACTION`, ask for the real size, copy into a smaller buffer some frames later and free the old one. Only for chunks, the BLAS of the creatures is built again in every frame anyway | less memory |
| Build the TLAS without `ALLOW_UPDATE` | `Tlas` in `vulkan_tools.d` always sets the flag, but this renderer builds the TLAS anew in every frame and never updates it | make the flag a choice when a `Tlas` is created (the same in the size query and in `build`). It cannot just be removed: `Tlas` can also update, which needs it, and other programs of this project use the file | a slightly smaller or faster TLAS, depending on the driver |
| Skip free entries of the cache in the resolve pass | `cache_resolve.comp` visits all 262144 entries in every frame | for example one counter per block of 64 entries, and an indirect dispatch for the blocks that are in use. The hash spreads the entries over the whole table, so this only helps while it is almost empty; a list of the entries in use would always help, but has to be kept up to date | time of the pass "radiance cache" |
| Skip the sky before the filter | the filter starts for every pixel, those of the sky copy their value and leave | sort the image into tiles of $8\times8$ pixels once per frame, and start `temporal` and `atrous` with an indirect dispatch only for tiles that contain a surface. Skipped tiles must be 0 in both filter images | time of the filter when much sky is visible, nothing underground |

## Sources
- C. Schied et al., [Spatiotemporal Variance-Guided Filtering](https://research.nvidia.com/publication/2017-07_spatiotemporal-variance-guided-filtering-real-time-reconstruction-path-traced), 2017
- C. Schied, C. Peters, C. Dachsbacher, [Gradient Estimation for Real-Time Adaptive Temporal Filtering](https://cg.ivd.kit.edu/publications/2018/adaptive_temporal_filtering/adaptive_temporal_filtering.pdf), 2018
- B. Bitterli et al., [Spatiotemporal reservoir resampling for real-time ray tracing with dynamic direct lighting](https://cs.dartmouth.edu/~wjarosz/publications/bitterli20spatiotemporal.html), 2020
- C. Wyman et al., [A Gentle Introduction to ReSTIR](https://intro-to-restir.cwyman.org/presentations/2023ReSTIR_Course_Notes.pdf), 2023 (weights of the reuse)
- NVIDIA, [SHaRC](https://github.com/NVIDIA-RTX/SHARC/blob/main/docs/Integration.md) (idea of the radiance cache)
- H. Dammertz et al., *Edge-Avoiding À-Trous Wavelet Transform for fast Global Illumination Filtering*, 2010
- R. Ulichney, *The void-and-cluster method for dither array generation*, 1993
- M. Salvi, *An Excursion in Temporal Supersampling*, GDC 2016 (variance clipping)
- M. Pharr, W. Jakob, G. Humphreys, [Physically Based Rendering](https://pbr-book.org) (Monte Carlo, sampling, Fresnel)
- M. O'Neill, [PCG](https://www.pcg-random.org), 2014
