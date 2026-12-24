# Improving the path tracer: findings, proposal and results

**Status: implemented, except for ReSTIR GI (3.4) and FSR.** How it works now is described in [pathtracing.md](pathtracing.md). Section 0 has the measurements and what was done differently. The sections after it are the original
proposal; "today" in them means the path tracer before the change.

**Short version.** The largest problem is not the denoiser but the samples: lamps are only found by chance, and every pixel
traces up to 9 rays for one noisy value. The proposal, in this order:

1. **Measure**, and remove waste that has nothing to do with sampling (rasterized first hit, smaller buffers, moving things as separate structures).
2. **Sample lamps on purpose** from a light grid, with reservoirs that are reused over time and neighbours (ReSTIR DI).
3. **A radiance cache on the faces of the blocks**, so that paths end after one bounce and still contain all further ones.
4. **Reuse the remaining indirect ray** as well (ReSTIR GI).
5. **Repair the filters**: motion vectors, a history that reacts per pixel, blue noise.

Everything is plain Vulkan compute with ray queries. It runs on AMD, and none of it depends on a vendor's library.

> The numbers of rays and bytes below are counted from the code. The effects on quality and speed are **estimates or results from
> papers with other scenes and hardware**. What was measured afterwards is in section 0.

## 0. Results

> Measured with Mesa's **software driver on a processor (12 threads), not on a graphics card**. The errors do not depend on that, the times do: on a graphics card the gain can be larger, smaller or absent. Measure there with F3 or `/perf`.

### 0.1 Error

relMSE (section 3.0) against a reference with 8 bounces, 320 x 180 pixels, anti aliasing off. *Still*: after 100 frames. *Flight*: the last of 60 frames in which the camera moves and turns, starting without history.
In brackets the brightness, 1 is that of the reference.

| place | still, before | still, now | flight, before | flight, now |
|---|---|---|---|---|
| meadow, noon | 0.538 (0.97) | **0.0110** (0.98) | 0.590 (0.97) | **0.096** (0.99) |
| forest, sunset | 0.0156 (1.00) | **0.0022** (0.99) | 0.0126 (0.99) | **0.0018** (1.00) |
| dungeon with lamps | 0.762 (1.00) | **0.0032** (0.99) | 0.267 (0.91) | **0.0049** (0.99) |
| cave with a torch | 0.0178 (0.96) | **0.0009** (1.00) | 0.0049 (0.84) | **0.0009** (1.00) |
| room with an open door | 0.0102 (0.83) | **0.0010** (0.96) | 0.0076 (0.81) | **0.0026** (0.95) |

The meadow is a hard case at this resolution: its steps throw shadows that are one or two pixels thin. The old filter blurred them away even at rest. Its picture also lacks a piece of terrain at the edge of the
world, which adds a part of its error.

### 0.2 What each part contributes

Error with one part switched off (`/tracing <part>`), divided by the error with everything on. Above 1: the part helps.

| part | meadow | forest | dungeon | cave | room |
|---|---|---|---|---|---|
| `cache`, still | 2.5 | 4.8 | 12 | 1.1 | 8.8 |
| `lamps`, still | | | 3.6 | 2.3 | 0.9 |
| `lamps`, flight | | | 4.7 | 2.2 | 1.0 |
| `variance`, still | 1.5 | 1.0 | 1.0 | 1.0 | 0.9 |
| `variance`, flight | 1.7 | 1.2 | 0.9 | 1.0 | 1.4 |
| `bluenoise`, still | 1.0 | 1.1 | 1.0 | 1.0 | 1.0 |
| `bluenoise`, flight | 1.0 | 1.0 | 1.3 | 1.0 | 1.0 |
| `changes`, still | | 0.8 | 1.0 | 1.0 | 1.0 |
| reuse of the lamp choice (`temporal` + `spatial`) on, still | 1.0 | 0.9 | 1.2 | 1.1 | 1.0 |
| the same, flight | 1.0 | 1.0 | 0.9 | 1.1 | 1.0 |

(In the last two rows the number is the error *with* reuse divided by the error without: below 1 it helps.) Empty: not measured. `changes` cannot help in a world that does not change, it is there for section 0.3.

Without the cache the room only has 62 % of its brightness and the dungeon 90 %: it brings the light of the later bounces.

### 0.3 Speed

| | before | now |
|---|---|---|
| rays per pixel (meadow, forest, room, dungeon, cave) | up to 9 | 1.5, 1.3, 2.3, 3.2, 3.5 |
| frame time at 640 x 360, meadow | 163 ms | 156 ms |
| the same, dungeon | 224 ms | 197 ms |
| the same, room | 233 ms | 179 ms |
| images of the filters, per pixel | 144 bytes | 120 bytes |

**A torch is removed** in the cave: of the light on the floor 4 % is left in the first picture that was saved afterwards, 1.8 % after 5 more frames. Before it was 23 % and 8.5 %. (Up to a few frames can lie between the change and the first picture, in both cases.)

### 0.4 Done differently

- **ReSTIR GI was left out.** The proposal made it depend on the measurement, and with the cache there is little noise left in the indirect light that it could remove.
- **Reuse of the lamp choice exists but is off**, see 0.2. It uses the balance heuristic instead of dividing by the sum of all $M$, so it is not biased.
- **Memory** went down much less than proposed (120 instead of 68 bytes): direct and indirect light need a history, moments and filter images each.
- **Direct light averages only 4 frames in motion** and is not fed back into its history. Otherwise thin shadows vanish. This was not in the proposal and mattered more than the blue noise.
- The cache has $2^{18}$ entries (8 MiB) instead of $2^{20}$, averages 128 samples instead of 32 frames (later changed to 32 frames, but at least 128 samples, because cells near the camera flickered), and limits entries near changes to 6 samples.
- Lamps are boxes with up to 6 visible sides instead of single faces, which also describes torches.

### 0.5 Afterwards: less noise from lamps

The noise of lamps was still too strong before many frames were averaged. Now the lamp is chosen among 16 instead of 8 candidates and with blue noise, and the filter works harder while the average is short (sections 5.2, 8.2 and 8.3 of
[pathtracing.md](pathtracing.md)). *Noise* is half the relMSE between two pictures of the same view with different random numbers, *error* that against the reference, both times 1000. The hall is a new place with 4 torches, 2 lamps and pillars.

| | noise, before | noise, now | error, before | error, now |
|---|---|---|---|---|
| dungeon, 1 frame | 8.8 | **0.66** | 16.5 | **7.0** |
| dungeon, 4 frames | 2.6 | **0.56** | 5.6 | **4.1** |
| dungeon, flight of 40 frames | 2.2 | **0.22** | 4.8 | **3.4** |
| dungeon, 32 frames | 0.28 | **0.17** | 3.1 | **2.9** |
| hall, 1 frame | 2.8 | **0.24** | **5.6** | 6.1 |
| hall, 4 frames | 0.89 | **0.28** | **2.8** | 3.6 |
| hall, flight of 40 frames | 0.41 | **0.08** | **2.3** | 2.6 |
| hall, 32 frames | 0.21 | **0.12** | 1.9 | **1.8** |

In the hall the error of the first frames is higher although there is less noise: the light is softer than it should be until about 16 frames are averaged. Frames took 4 to 7 % longer (software driver). The numbers in 0.1 to 0.3 are from before this change; those of the cave
in 0.1 and 0.2 contain the noise of their own reference, so the real error there is smaller. In flights over the meadow and through the room the error is 7 and 25 % higher than before.

### 0.6 Still open

- Times on a real graphics card, and whether half resolution for the indirect light pays there.
- Corners of closed rooms are a bit too bright, while such rooms as a whole are about 5 % too dark.
- Thin shadows in motion are the largest error that is left (meadow, flight).

## 1. What is wrong today

### 1.1 Noise from lamps

A lamp face with area $A$ at distance $d$ is hit by a cosine distributed ray with the probability

$$
p = \frac{A\cos\theta\cos\theta'}{\pi d^2}
$$

For one block face, 6 blocks away and both facing each other, $p=1/113$. A single sample is 0 in 112 of 113 cases. Its relative standard deviation is

$$
\frac{\sigma}{\mu}=\sqrt{\frac{1-p}{p}}\approx 10.6
$$

Even the longest history (64 frames, exponential) only reduces this by $\sqrt{127}\approx11$, so about **94 %** noise is left for the spatial filter. With an entity nearby the history is
16 frames long, and it is 190 %. That is the crawling noise in caves, at night and around torches, which are much smaller than a block face still. A sample that is aimed at the lamp has none of this
variance: only the angle and the distance change a little across the face.

### 1.2 Rays per pixel

| ray | today, at most |
|---|---|
| first hit | 1 |
| shadow ray for the normal map | 1 |
| shadow rays to the sun, one per hit | 4 |
| bounces | 3 |
| **sum** | **9** (12 at water) |

Shadow rays and bounces all have the length limit 1000, although the world ends after the render distance.

### 1.3 Other costs

- **Memory.** Nine images are `rgba32f`: $9\cdot16+4+8+4=160$ bytes per pixel, 332 MB at 1080p. In each filter iteration a pixel reads about 60 texels of 16 bytes; in 4 iterations
  that is around 8 GB of reads per frame at 1080p before caches.
- **Entities.** All players, entities and particles are one mesh that is rebuilt every frame. (It used to be rebuilt *at full capacity*, padded with empty triangles. This has been fixed.)
- **Waiting.** The render thread waits for the end of each frame (`fence.wait`) before it records the next one. Both take turns instead of overlapping. (The game itself runs in another thread by now and goes on.)
- **Textures.** They used to be calculated at every hit, five times each. By now they are images, so this is fixed.

### 1.4 The filters

- Entities have no motion vectors. Their old position is wrong, and as a remedy `maxHistory` falls to 16 **for the whole screen** as soon as *any* entity is within the render distance, so practically always.
- A changed block shortens the history everywhere to 6 frames, for 0.4 s.
- `variance` is that of a single sample, not of the average. The filter blurs as if nothing had been accumulated.
- White noise is the hardest kind for a filter of small size.
- Anti aliasing averages after tone mapping and loses bright details; reading the history bilinearly blurs in motion.

## 2. The state of the art

| method | idea | for this project |
|---|---|---|
| [ReSTIR DI](https://benedikt-bitterli.me/restir/) (2020) | choose a good light out of many by resampling, reuse the choice of neighbours and past frames | **yes**: many small lamps are what it was made for |
| [ReSTIR GI](https://diglib.eg.org/handle/10.1111/cgf14378) (2021) | the same for the first bounce. The paper reports an MSE 9.3 to 166 times lower than path tracing at 1 sample per pixel | **yes**: all surfaces are matt, the simplest case |
| [ReSTIR PT Enhanced](https://research.nvidia.com/labs/rtr/publication/lin2026restirptenhanced/) (2026) | reuse whole paths; 2 to 3 times faster than earlier ReSTIR PT according to the authors | later at most: its strength is glossy and complex paths, there are none here |
| [SHaRC](https://github.com/NVIDIA-RTX/SHARC/blob/main/docs/Integration.md) | store radiance in a hash table in world space, end paths there | **the idea yes, the library no**: block faces are better cells than its grid (section 3.3) |
| [Neural radiance cache](https://github.com/NVIDIA-RTX/RTXGI) | a small network as the cache | no: training every frame, tuned for the hardware of one vendor |
| [GI-1.0](https://arxiv.org/pdf/2310.19855) (AMD) | screen space probes and a two level radiance cache, made for few rays per pixel | alternative if one ray per pixel is still too slow |
| [A-SVGF](https://cg.ivd.kit.edu/publications/2018/adaptive_temporal_filtering/adaptive_temporal_filtering.pdf) (2018) | measures per pixel how fast the light changes and drops history only there. Used in [Quake 2 RTX](https://github.com/NVIDIA/Q2RTX/blob/master/src/refresh/vkpt/shader/asvgf.glsl) | **yes**: an extension of the filter that exists |
| [NRD](https://github.com/NVIDIA-RTX/NRD) (ReBLUR, ReLAX) | finished denoisers, for Vulkan too. 2.55 and 3.25 ms at 1440p on an RTX 4080 according to its readme | alternative to our own filter: better tested, but a C++ library with HLSL shaders next to a runtime of our own |
| [Spatiotemporal blue noise](https://diglib.eg.org/handle/10.2312/sr20221161) (2022) | noise whose error is spread evenly over neighbours and frames | **yes**: cheap |
| [FSR 3.1](https://gpuopen.com/manuals/fidelityfx_sdk/fidelityfx_sdk-page_techniques_super-resolution-upscaler/) | temporal upscaler, MIT license | optional at the end, needs the motion vectors of step 1. The official library is built for Windows, on Linux one has to build it |
| DLSS, ray reconstruction | upscaling and denoising by a network | no: NVIDIA only |

Two projects show that this fits block worlds: [cosmos](https://github.com/lexoliu/cosmos/pull/59) lists the exposed glowing faces and runs ReSTIR DI over them, with 16 candidates and
a history limited to 20 frames. [Voxel](https://github.com/Tuxinet/Voxel/pull/3) finds the lights of a place with a sparse grid.

AMD's advice on ray tracing ([1](https://gpuopen.com/learn/improving-rt-perf-with-rra/), [2](https://gpuopen.com/learn/rdna-performance-guide/)): opaque as a flag of the *ray* (we do this), no face culling (we do this), split the world into compact
structures that do not overlap (we do this with chunks), trace in compute shaders with one ray query alive at a time (we have several places that the compiler inlines), end shadow rays at the first hit (we do this).

## 3. The proposal

```
rasterize the first hit  ->  G-buffer (normal, depth, albedo, motion)
update the cache (4 % of the pixels, whole paths)  ->  resolve the cache
direct light: sun + ReSTIR DI (lamps)              2 shadow rays
indirect light: 1 ray, its end is read from the cache, ReSTIR GI
denoise (motion vectors, history per pixel)  ->  composite  ->  anti aliasing
```

| ray per pixel | today | proposed |
|---|---|---|
| first hit | 1 | 0 (rasterized) |
| sun at the first hit | 2 | 1 |
| lamp | 0 | 1 |
| bounces | 3 | 1 |
| shadow rays of the bounces | 3 | 0, or 1 where the cache is empty |
| cache update | 0 | about 0.3 (4 % of the pixels with 8 rays) |
| **sum** | **9** | **3.3 to 4.3** |

### 3.0 Measure first

- **Time**: exists by now, F3 and `/perf` show the time of each pass, see [performance.md](performance.md).
- **Quality**: a reference mode, camera still and `maxHistory` unlimited without filters, saved as an image after 4096 frames. The error of a normal frame against it:

$$
\text{relMSE}=\frac1n\sum_p\frac{(I_p-R_p)^2}{R_p^2+0.01}
$$

- **Five places** to compare: meadow at noon, forest at sunset, dungeon with lamps, torch in a dark cave, room with an open door. Each still and with a fixed flight of the camera, for ghosting.

Without this one cannot tell whether a change is an improvement. *Files: `renderer.d`, a flag in `frame.glsl`.*

### 3.1 Less waste

1. **Rasterize the first hit.** The rasterizer exists already. A second fragment shader writes the G-buffer instead of lit colors. This replaces a ray per pixel, gives real texture derivatives, and it is the natural place for
   **motion vectors**: `raster.vert` transforms each vertex with the current and the previous matrix,

   $$ m = \frac{(M_{t-1}X_{t-1})_{xy}}{(M_{t-1}X_{t-1})_w} - \frac{(M_tX_t)_{xy}}{(M_tX_t)_w} $$

   For blocks $X_{t-1}=X_t$. Entities are built on the CPU: `meshEntity` runs a second time with the position and animation of the last frame, into a second buffer in the same order.
   The jitter of the projection must be left out of $m$.
2. **Smaller buffers**:

   | image | today | proposed |
   |---|---|---|
   | normal + distance, twice | `rgba32f` | octahedral normal `rg16_snorm` + `r32f` |
   | noisy, history (2), filtered (2) | `rgba32f` | `rgba16f` |
   | moments, twice | `rgba32f` | `rg16f` |
   | motion | | `rg16f` |

   This is $16+40+8+4=68$ instead of 144 bytes per pixel for these, half the traffic or less.
3. **Entities**: each kind that keeps its shape (minecart, dropped item) gets one structure and many instances. For the rest, the build range gets the number of triangles that are used instead of the capacity.
4. **Two frames in flight**: command buffer, uniform buffer, fence and dynamic vertex buffers twice. Processor and graphics card then work at the same time.
5. **Shorter rays**: `tmax` = render distance + 32. Color without normal for hits that are not seen directly.

*Files: `renderer.d`, new `gbuffer.frag`, `raster.vert`, `mesh.d`, `client.d`, all denoiser shaders.*

### 3.2 Lamps: light grid and ReSTIR DI

**The list of lights.** `meshChunk` already visits all glowing faces that are not covered. It also writes them into a list per chunk:

```glsl
struct Light {          // 32 bytes
	vec3 position;      // middle of the face
	uint axes;          // direction (3 bits), half sizes of the face (2 x 8 bits)
	vec3 radiance;      // 9 * color
	float power;        // luminance(radiance) * area
};
```

Small models (torch, furnace) become one light each. Lights only change when a chunk is meshed again, so an update costs nothing extra.

**The grid.** Cells of $8^3$ blocks around the camera, $32\times8\times32$ of them, each with up to 32 lights from its surroundings (radius 24) with the greatest $\text{power}/d^2$. The CPU rebuilds cells near changed chunks.
$32\cdot8\cdot32\cdot32\cdot4$ bytes $=1$ MiB of indices.

**Resampling.** For a point $x$ the contribution of a light sample $y$ without visibility is the *target function*

$$
\hat p(y)=\operatorname{lum}\big(L_e(y)\big)\,\frac{\cos\theta\,\cos\theta'}{\pi\,\lVert x-y\rVert^2}
$$

Draw $M=8$ candidates $y_i$ from the cell: a light with probability $1/n$ and a uniform point on its face, so the density is $p(y_i)=\frac{1}{nA}$. Keep one of them with a probability proportional to its weight
(*weighted reservoir sampling*, needs no array):

$$
w_i=\frac{1}{M}\,\frac{\hat p(y_i)}{p(y_i)},\qquad W=\frac{1}{\hat p(y)}\sum_i w_i,\qquad
E_\text{lamp}=\underbrace{L_e(y)\frac{\cos\theta\cos\theta'}{\pi\lVert x-y\rVert^2}}_{\text{contribution}}\,W\;V(x,y)
$$

This needs *one* shadow ray, however many candidates and lights there are. $V$ is only checked for the chosen one.

```glsl
struct Reservoir {      // 16 bytes in two rgba16f / rg32ui texels
	uint light;         // index, 0xffffffff: none
	uint point;         // position on the face, 2 x unorm16
	float W;
	float M;            // how many samples it stands for
};
```

**Reuse.** The reservoir of the last frame (found with the motion vector) and of 3 random neighbours within 20 pixels are put into the same reservoir as further candidates, with the weight $w_r=\hat p_x(y_r)\,W_r\,M_r$, divided by the
sum of all $M$. Limits: $M\le20\times$ the $M$ of the current frame, neighbours only with $n\cdot n'>0.9$ and a plane distance below 10 %. Within a few frames each pixel has seen some hundred candidates.

Dividing by the sum of all $M$ is slightly wrong at the edges of shadows and objects, it makes them a bit darker (*biased*). It is the version to begin with; if it is visible, the balance heuristic over the domains
of the neighbours removes it, for the price of 3 more shadow rays.

**Do not count twice.** Bounced rays that hit a lamp which is in the grid must no longer add its light. The camera ray still sees it.

*Sun*: stays a separate shadow ray. It is one light with a known direction, resampling gains nothing there.

*Files: `mesh.d` (list), new `lights.d` (grid), new `restir_di.comp`, `restir.glsl`.*

### 3.3 Radiance cache on block faces

The most valuable idea for this kind of world, and simpler here than in general. SHaRC divides space into a grid and has to guard against light that leaks through thin walls. Here the surfaces *are* a grid: a block
face is flat, has one normal and one material. If its key contains the block **and the side**, light cannot leak through a wall, not even one that is one block thick.

**Key** (50 bits, hashed to a table index and a 32 bit check value):

| | bits |
|---|---|
| x, z in half blocks | $2\times19$ |
| y in half blocks | 7 |
| side of the block | 3 |
| level (cell size $\frac12\cdot2^\text{level}$ blocks) | 2 |

The level follows from the distance to the camera, 0 up to 16 blocks, then one more for each doubling. The coordinate along the normal always stays in half blocks. From level 2 on (cells of 2 blocks, more than 32 blocks away)
a cell of the floor can reach under a thin wall to its other side; that far away it should not be noticeable, otherwise the level has to end at 1. Entities only read the cache: they move, and are not aligned to it.

**Entry** (32 bytes, $2^{20}$ entries $=32$ MiB):

```glsl
struct CacheEntry {
	uvec4 sum;          // this frame: light * 4096 per color and number of samples, with atomicAdd
	uvec2 resolved;     // rgba16f: averaged light, number of frames
	uint check;         // 0: free. Claimed with atomicCompSwap, tries 4 places in a row
	uint frame;         // last use (this order needs no padding in std430)
};
```

Integers, because adding floats atomically is an extension. No 64 bit atomics are needed either.

**Update.** One pixel in $5\times5$ (another one each frame) follows a path with up to 4 hits, starting from the G-buffer. At each hit $k$ it calculates the direct light (sun, and one lamp from the grid), and adds to the entry of that face everything that arrives
from there on. At the end of the path it reads the cache instead of stopping with black:

$$
C(x)=\mathbb E\Big[\,E_\text{sun}(x)+E_\text{lamp}(x)+\rho(y)\,C(y)\Big]
$$

$C$ is on both sides: every frame carries the light on by one more bounce, over time that becomes *all* bounces. Because $\rho<1$ the sum converges. Clamping $\rho\le0.9$ keeps errors small.

**Resolve.** A compute shader over all entries: $C\leftarrow(1-\frac1N)C+\frac1N\frac{\text{sum}}{\text{count}}$ with $N\le32$, sets the sum to 0, frees entries that were not used for 120 frames.

**Reading** (only for bounced rays): the light that leaves the hit $y$ is $\rho(y)\,C(y)$ and the path ends. To hide the cells, the position is moved within the surface at random by up to half a cell before the lookup. If there is no entry or it has fewer than 4 samples: calculate the direct light with a shadow ray as today.
Bounces shorter than a cell continue instead of reading, otherwise the corners of rooms get blotchy.

**Changes.** The client knows which chunks changed (`worldChanged`). The entries in and around them get $N\leftarrow\min(N,4)$, so they adapt in a few frames and the rest of the world keeps its light.

*Files: new `cache.glsl`, `cache_update.comp`, `cache_resolve.comp`; `pathtrace.comp` becomes the indirect pass.*

### 3.4 Reuse of the indirect ray: ReSTIR GI

After 3.3 the indirect light of a pixel is one ray $x\to y$ with the radiance $L(y)=\rho(y)C(y)$. A reservoir keeps $y$, its normal $n_y$ and $L$ (32 bytes). Target function $\hat p=\operatorname{lum}(L)\cos\theta/\pi$; the ray is drawn with $p=\cos\theta/\pi$, so $w=\operatorname{lum}(L)$.

A neighbour $r$ can use the point $y$ that $q$ found. It sees it under another angle, which the Jacobian corrects:

$$
\lvert J_{q\to r}\rvert=\frac{\cos\phi_r}{\cos\phi_q}\cdot\frac{\lVert x_q-y\rVert^2}{\lVert x_r-y\rVert^2}
$$

($\phi$: angle at $y$ between $n_y$ and the direction to $x$). $\lvert J\rvert$ says how much solid angle at $r$ belongs to one unit at $q$. $W$ is the inverse of a density per solid angle, so it becomes $W_r=W_q\,\lvert J_{q\to r}\rvert$. Papers define the direction of $J$ differently, so it is easy to get this wrong: test it with a room in which everything has the same brightness, the result must not change with reuse. Limits: $\lvert J\rvert\in[\frac1{10},10]$, $M\le30$, no neighbours for distances
$\lVert x-y\rVert<0.5$ blocks. One shadow ray $x_r\to y$ for the final sample, this can be left out for temporal reuse on surfaces that do not move.

Do this **after** 3.3 and only if the measurement still shows noise from indirect light. The cache alone removes most of the variance of long paths, and the denoiser copes well with smooth indirect light. The correlation that reuse brings
can make its work harder.

*Files: new `restir_gi.comp`, `restir.glsl`.*

### 3.5 Filters

1. **Motion vectors** from the G-buffer replace the calculation in `temporal.comp` and `taa.comp`. Entities then keep their light, and `maxHistory` can always be 64.
2. **History per pixel** (after A-SVGF). For one pixel per $3\times3$ the random numbers of the last frame are used again at the same place in the world. Same numbers and same scene give the same result, so a difference can only come from a change of the light:

   $$ \lambda=\min\!\left(1,\frac{|l_t-l_{t-1}|}{\max(l_t,l_{t-1})+\epsilon}\right),\qquad \alpha'=(1-\lambda)\,\alpha+\lambda $$

   $\lambda$ is blurred with one or two à-trous steps. The global rules in `client.d` are then no longer needed. With reservoirs, compare the light of the *kept* reservoir sample before and after.
3. **Two signals**: sun and lamps in one, indirect light in the other. The first one has sharp edges and little noise and gets 2 iterations, the second one is smooth and gets 5, at half the resolution if necessary.
4. **Variance of the average**: $\sigma^2_{\bar E}\approx\sigma^2\,\frac{\alpha}{2-\alpha}$ in `w_l`. Test it carefully, the factor 4 was tuned to the old value.
5. **Blue noise**: a $128\times128$ texture with two values, moved each frame by the golden ratio, $\xi_t=\operatorname{fract}(\xi_0+0.61803\,t)$. For the light choice and the direction of the bounce. Precomputed spatiotemporal masks are a drop-in improvement. White noise stays for the reservoirs' decisions.
6. **Anti aliasing** on linear colors with $c'=c/(1+\operatorname{lum}(c))$ as weight, tone mapping afterwards; the history with a Catmull-Rom filter (5 bilinear reads) instead of a bilinear one.

*Files: `temporal.comp`, `atrous.comp`, `taa.comp`, `composite.comp`, `client.d`.*

## 4. Order, and when to stop

(What became of it: section 0.)

| step | what should be better | done when |
|---|---|---|
| 3.0 measure | nothing yet | times and error of the five places are written down |
| 3.1 waste | frame time | same picture (error within 2 %), faster |
| 3.5.1 motion vectors | trails, noise near animals | history of 64 with entities, no trail in the flight |
| 3.2 lamps, *first without reuse* | caves, night | error in the cave clearly lower; expected value equal to the reference |
| 3.2 reuse | flickering of torches | |
| 3.3 cache | frame time, brightness of rooms | at most 4.3 rays per pixel, brightness of the closed room at least that of the reference with 3 bounces |
| 3.5.2 to 3.5.6 | reaction to changes, sharpness | a switched lamp is right after about 5 frames |
| 3.4 ReSTIR GI | the rest of the noise | only if it is worth its time |
| FSR 3.1 | speed | optional |

Every step is useful by itself and can stay behind a switch, so that old and new can be compared.

**The smallest useful part** is 3.0, motion vectors, and 3.2 without reuse (candidates and one shadow ray). It removes the noise factor of about 10 from section 1.1 and needs no new data structure on the graphics card but the list and the grid.

## 5. Risks

- **ReSTIR is easy to get subtly wrong.** Mistakes do not look like noise but like slightly wrong brightness. Always compare with the reference, and switch reuse on step by step.
- **Boiling**: lights that flicker in groups when neighbours copy the same bad sample. Limits for $M$ and for the brightness help.
- **The cache reacts slowly** to a lamp that is switched on, and does not contain moving shadows. The direct light of what one sees is not affected by this.
- **Memory traffic** of reservoirs and cache can use up what fewer rays save. Hence the timestamps for each pass.
- **AMD**: long shaders with several ray queries keep many registers alive. Keep the passes separate and look at them with the Radeon Raytracing Analyzer.

## Sources

Read or searched in December 2026. Of the papers mostly the abstracts and summaries were used; before implementing 3.2 and 3.4 read the originals, the details of the weights matter.

- Bitterli et al., [Spatiotemporal reservoir resampling for real-time ray tracing with dynamic direct lighting](https://cs.dartmouth.edu/~wjarosz/publications/bitterli20spatiotemporal.html), 2020
- Ouyang et al., [ReSTIR GI: Path Resampling for Real-Time Path Tracing](https://diglib.eg.org/handle/10.1111/cgf14378), 2021
- Lin, Kettunen, Wyman, [ReSTIR PT Enhanced](https://research.nvidia.com/labs/rtr/publication/lin2026restirptenhanced/), 2026
- Schied, Peters, Dachsbacher, [Gradient Estimation for Real-Time Adaptive Temporal Filtering](https://cg.ivd.kit.edu/publications/2018/adaptive_temporal_filtering/adaptive_temporal_filtering.pdf), 2018
- Wolfe et al., [Spatiotemporal Blue Noise Masks](https://diglib.eg.org/handle/10.2312/sr20221161), 2022
- Boissé et al., [GI-1.0: A Fast Scalable Two-Level Radiance Caching Scheme](https://arxiv.org/pdf/2310.19855), 2023
- [SHaRC integration guide](https://github.com/NVIDIA-RTX/SHARC/blob/main/docs/Integration.md), [NRD](https://github.com/NVIDIA-RTX/NRD), [RTXPT](https://github.com/NVIDIA-RTX/RTXPT), [Real-Time-PathTracing](https://github.com/Kliaxe/Real-Time-PathTracing) (ReSTIR PT in Vulkan)
- AMD: [Improving raytracing performance with RRA](https://gpuopen.com/learn/improving-rt-perf-with-rra/), [RDNA performance guide](https://gpuopen.com/learn/rdna-performance-guide/), [FSR 3.1 upscaler](https://gpuopen.com/manuals/fidelityfx_sdk/fidelityfx_sdk-page_techniques_super-resolution-upscaler/)
- Block worlds: [cosmos](https://github.com/lexoliu/cosmos/pull/59), [Voxel](https://github.com/Tuxinet/Voxel/pull/3)
