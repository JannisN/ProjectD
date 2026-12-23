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

`/tracing <part>` turns the parts that are marked with *switch* on and off, `/reference` shows the exact picture (section 11).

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

The triangles that the camera sees are rasterized, not traced. A pixel stores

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

## 3. Random numbers

Two kinds are used:

- **White noise** for decisions within a pixel: a PCG generator, seeded with position, frame number and pass. One step is
  $s_{i+1} = 747796405\, s_i + 2891336453 \pmod{2^{32}}$, followed by a permutation of the bits. The same pixel and frame always
  give the same numbers, section 7 depends on that.
- **Blue noise** (*switch* `bluenoise`) for the direction of the bounce, the place on the sun and the choice of the lamp. `textures/blue_noise.bin` holds $128\times128$ pairs of numbers in which
  neighbours differ as much as possible. The error then is different from pixel to pixel and cancels out when neighbours are averaged. `blue_noise.d` makes them with the void and cluster
  method. In every frame the pattern is moved by the golden ratio, $\xi_t = \operatorname{fract}(\xi_0 + 0.618\,t)$ (and $0.7549$ for the second number), which
  fills the largest gap that is left each time.

## 4. Rays

The triangles of every chunk are in a bottom level acceleration structure (BLAS), all chunks and moving things in one top level structure
(TLAS). `rayQueryEXT` walks through both. A hit gives the index of the mesh and of the triangle, the three vertices are
read from the vertex buffer (12 floats each), and with the barycentric coordinates $(\beta_1,\beta_2)$ an attribute $A$ is

$$
A = A_0 + \beta_1 (A_1-A_0) + \beta_2 (A_2-A_0), \qquad n = \operatorname{normalize}\big((P_1-P_0)\times(P_2-P_0)\big)
$$

The normal is turned towards the ray. A negative color in the vertices means that the surface glows. Water and the gun in the hand
of the player are not in the structure: they are only seen by the camera, cast no shadow, and light reaches the ground below the water. Rays end 32 blocks behind the render
distance, and new ones start $0.003$ blocks above the surface, otherwise rounding errors would make them hit the surface that they come from.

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
camera into $32\times8\times32$ cells of $8^3$ blocks, each with up to 32 lamps from within 24 blocks that have the largest $\text{power}/d^2$. Only cells near a change are made again.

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
The decisions which candidate to keep all come from one number of the blue noise (what is left of it after a decision is evenly distributed again), so neighbors choose different lamps and their errors cancel in the filter.

Random rays that hit a lamp from the list of the cell they started in add nothing, it would count twice. Lamps beyond the 32, or those that are turned (levers), are still found by chance.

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

### 6.2 The cache (*switch* `cache`)

The surfaces of this world are a grid already. An entry belongs to a square of half a block on **one side** of a block (1, 2 and 4 blocks beyond 16, 32 and 64 blocks from the camera), so light cannot leak
through a wall. Position, side and size are hashed to a place in a table with $2^{18}$ entries of 32 bytes and to a check value. If the place is taken the next three are tried.

**Update.** One pixel in $5\times5$, another one each frame, follows a path with up to 4 hits. At every hit it calculates the direct light with one ray, to the sun or a lamp, chosen in proportion to their brightness.
Then the light is added up from the end of the path to its beginning, and every hit adds what arrives there to the entry of its face. The end of the path is read from the cache itself:

$$
C(x)=\mathbb E\Big[\,E_\text{sun}(x)+E_\text{lamp}(x)+\rho(y)\,C(y)\Big]
$$

$C$ is on both sides: every frame carries the light on by a few more bounces, over time that becomes *all* of them. Because $\rho\le0.9$ the sum converges. The sums are integers (light times 4096), as many threads add to them at the same time.

**Resolve.** The samples of the frame are added to the average, which counts as at most 128 samples. Entries that nobody has used for 120 frames are given back.

**Reading.** The place is moved at random by up to half a cell, which hides the borders between them. If an entry is missing or made of fewer than 4 samples the direct light is calculated instead. Rays that are shorter than a cell go on for one more
bounce, otherwise the cells would be visible in corners.

**Changes.** When a chunk is meshed again, the averages in it and in its neighbours count as 6 samples from then on (two chunks around it if lamps have changed), so the new light soon replaces them.

## 7. What changed (*switch* `changes`)

An average over many frames is slow to notice that a lamp was switched off. So for one pixel of $3\times3$ the samples of the *last* frame are calculated again: same place, same random numbers, but in the world of now. If nothing changed
the result is the same, however noisy it is. A difference can only come from the light:

$$
\lambda=\operatorname{clamp}\!\left(1.2\left(\frac{|\sum(l-l')|}{\sum\max(l,l')+\epsilon}-0.03\right),\,0,\,1\right)
$$

The sums run over the neighbours, two blurs with the steps 1 and 2 pixels do that. The part $\lambda$ of the average is replaced by the new sample. This is the idea of A-SVGF.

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

A single sample is limited to the brightness 20, otherwise a rare bright one leaves a spot for many frames. This loses a little energy.

### 8.2 Averaging over time

The motion vector says where the surface was in the last frame. That place lies between four pixels, which are weighted bilinearly. Each of them only counts if it shows the same surface:

$$
\big|t'_q - t'\big| \le 0.05\,t' + 0.05 \quad\text{and}\quad n'_q\cdot n \ge 0.85
$$

The first condition compares the distance stored back then with the one that is expected, the second one rejects other sides of an edge.
Without them, light from the foreground would be smeared over the background (*ghosting*).

Old average $\bar E$ and new sample are mixed, with the number of frames $N$ as the fourth channel, separately for direct and indirect light:

$$
N \leftarrow \min(N'+1, 64),\qquad \alpha=\tfrac1N+\big(1-\tfrac1N\big)\lambda,\qquad \bar E \leftarrow (1-\alpha)\bar E' + \alpha E,\qquad N\leftarrow\tfrac1\alpha
$$

The limit is 4 instead of 64 for the *direct* light of points that move over the screen **where the sun shines or right next to it**. Reading between the pixels blurs a little in every frame, and in an average over 64 frames the thin shadows of steps
were gone. The sun has little noise and gets along with 4 frames plus the filter. Lamps are noisier and keep the 64.

While $N<64$ and nothing changes this is exactly the mean of all frames so far. After that it is an exponential average in which old
frames fade away.

The next pass has to know how noisy a pixel is. Along with the light, the first two moments of the brightness $l=\operatorname{lum}(E)$ are averaged in the same way:

$$
\mu_1 = \overline{l},\qquad \mu_2=\overline{l^2},\qquad \sigma^2 = \max(\mu_2-\mu_1^2,\,0)\cdot\frac{\alpha}{2-\alpha}
$$

The last factor turns the variance of a sample into that of the average (*switch* `variance`). During the first 3 frames this says little, so the variance of the
$7\times7$ pixels around it on the same surface is used if it is larger ($3\times3$ near the light of the sun).

The noise of lamps in a short average has large spots, and to the filter those look like something real. So it is told that there is more noise than was measured, $\sigma^2\leftarrow\sigma^2\,(1+4/N)$. Direct light near the sun is left as it is.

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

so later iterations, which reach further, are more careful. The *indirect* light after the first iteration goes back into
the history of pass 6. Later frames then start from something smoother, without the strong blur of the later iterations adding up. Direct light does not go back: its shadows would become softer in every frame.

This scheme is known as SVGF (*spatiotemporal variance-guided filtering*, Schied et al. 2017).

## 9. Water

The nearest water surface in front of a pixel (from the g-buffer) splits the light into a reflected and a transmitted part. Which share is
reflected follows from Schlick's approximation of the Fresnel equations with $F_0 = 0.02$ (water against air):

$$
F(\theta) = F_0 + (1-F_0)(1-\cos\theta)^5
$$

Looking straight down one sees the ground, at a flat angle a mirror. One ray follows the mirrored direction; what it hits is lit in a
light from the radiance cache. The other part continues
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
3. The old color $h$ is read with a Catmull-Rom filter (5 bilinear reads). Reading between pixels with a bilinear one would blur the picture a little more in every frame.
4. $h$ is limited to what is plausible now. From the mean $\mu$ and standard deviation $\sigma$ of the $3\times3$
   pixels in the new picture, per color channel: $h \leftarrow \operatorname{clamp}(h,\ \mu-1.25\sigma,\ \mu+1.25\sigma)$. Something that is no
   longer there does not lie in this range and disappears (*variance clipping*).
5. $c_\text{out} = (1-\alpha)\,h + \alpha\,c'$ with $\alpha = 0.1$ at rest up to $0.25$ if the point moves by 6 pixels or more.
6. The result is turned back into a linear color and mapped to what a screen can show:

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

With `chance` it does not aim at lamps, which must give the same after a very long time. `/capture <file.pfm>` saves any picture with its full brightness, `compare_images.d` calculates the error between two of them, and
the environment variable `MC_TIME` stops the sun. The numbers are in section 0 of [the improvements](pathtracing-improvements.md).

## 12. The sky

`skyColor` is what lights the world: a mixture of two colors by the height of the direction, separately for day and
night, blended by $\operatorname{day} = \operatorname{smoothstep}(-0.12, 0.2, s_y)$, plus an orange glow
$\propto\max(\omega\cdot s,0)^6$ around a low sun. `skyView` is what one sees, with stars, moon and sun disk.
The sun moves on a circle: $\alpha = 0.5+2\pi\,t/1200\,\text{s}$, $s=\operatorname{normalize}(\cos\alpha,\sin\alpha,0.35)$.

## 13. Frames in flight

While the graphics card works on one frame the processor records the next one. Everything that the processor writes exists twice for this (`FrameSlot` in `renderer.d`), images and buffers that only the graphics card uses do not: a barrier
at the beginning of a frame waits for the one before. A mesh that is removed is kept until no frame uses it any more.

## 14. Where this is not exact

| simplification | what one sees |
|---|---|
| limited brightness of samples | very slightly too dark next to small bright lamps |
| the cache averages over half a block and over time | light that has bounced reacts later than direct light, small details are missing in it |
| things that move only read the cache | their own bounced light is a bit less exact |
| light of the normal map as a ratio | the bumps have no influence on the light that they pass on |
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
| candidates for a lamp | 16, 8 for further hits | `paths.glsl` |
| cells of the light grid, lamps in each | $32\times8\times32$, 32 | `lights.d`, `lights.glsl` |
| pixels that update the cache | 1 of 25, 4 hits | `cache_update.comp` |
| samples of a cache entry, after a change | 128, 6 | `cache_resolve.comp` |
| entries of the cache | $2^{18}$ | `gpu_data.d`, `cache.glsl` |
| tolerance for distance, normal | 5 % + 0.05, 0.85 | `common.glsl` |
| longest history | 64 | `renderer.d` |
| the same for direct light near the sun, in motion | 4 | `temporal.comp` |
| additional variance of short averages | $1+4/N$ | `temporal.comp` |
| reaction to changes | $1.2\,(\lambda-0.03)$ | `temporal.comp` |
| exponent of the normal weight | 64 | `atrous.comp` |
| tolerance of the plane weight | $0.03+0.01t$ | `atrous.comp` |
| brightness weight | $4\sigma+0.02$ | `atrous.comp` |
| iterations | 5 | `gpu_data.d` |
| wide iterations for direct light | up to $N=8$, fading until 16 | `atrous.comp` |
| variance clipping | $1.25\sigma$ | `taa.comp` |
| $\alpha$ of the anti aliasing | 0.1 to 0.25 | `taa.comp` |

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
