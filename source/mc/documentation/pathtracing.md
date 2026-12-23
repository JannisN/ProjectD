# The path tracer and its post-processing

This describes what the shaders compute, in the order in which they run, and why. What could be better is collected in
[pathtracing-improvements.md](pathtracing-improvements.md), the textures are described in [textures.md](textures.md).

| pass | shader | in | out |
|---|---|---|---|
| 1. path tracing | `pathtrace.comp` | world, camera | noisy light, albedo, normal + distance |
| 2. temporal accumulation | `temporal.comp` | noisy light, last frame | averaged light, variance |
| 3. à-trous filter, 4 times | `atrous.comp` | averaged light, variance | smooth light |
| 4. composite | `composite.comp` | smooth light, albedo | picture, depth |
| 5. anti aliasing, upscaling | `taa.comp` | picture, depth, last output | what is on the screen |

All passes are compute shaders with one thread per pixel. Passes 1 to 4 run at the render resolution (`/scale`), pass 5
writes at the resolution of the window. The rasterizer replaces passes 1 to 4 and shares pass 5.

The basic idea: one light path per pixel and frame is all that a graphics card can afford, and that gives a very noisy
picture. The noise is removed by averaging over *time* (pass 2) and over *neighbouring pixels* (pass 3), and the
features that must stay sharp (textures) are kept out of both.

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

## 2. Camera rays

For a pixel position $(p_x, p_y)$ in an image of $w \times h$ pixels, aspect ratio $a$ and vertical field of view $\varphi$:

$$
u = \frac{2p_x}{w}-1,\qquad v = \frac{2p_y}{h}-1,\qquad
d = \operatorname{normalize}\!\left(F + u\,a\tan\tfrac{\varphi}{2}\,R - v\tan\tfrac{\varphi}{2}\,U\right)
$$

with the forward, right and up vectors $F, R, U$ of the camera (`rayDirection` in `common.glsl`). The position within
the pixel is random in every frame. Averaged over time this covers the whole area of the pixel, which is anti aliasing.

## 3. Random numbers

Every pixel starts a PCG generator with a seed from its position and the frame number,
$s_0 = 1973\,p_x + 9277\,p_y + 26699\,\text{frame} + 1$. One step is

$$
s_{i+1} = 747796405\, s_i + 2891336453 \pmod{2^{32}}
$$

followed by a permutation of the bits (`nextUint`) that hides the regularity of the linear generator. The upper 24 bits
become a number in $[0,1)$; 24 because that is the precision of a `float`. The result is white noise: neighbouring pixels
and frames know nothing of each other.

## 4. Finding what a ray hits

The triangles of every chunk are in a bottom level acceleration structure (BLAS), all chunks in one top level structure
(TLAS). `rayQueryEXT` walks through both. A hit gives the index of the mesh and of the triangle, the three vertices are
read from the vertex buffer (12 floats each), and with the barycentric coordinates $(\beta_1,\beta_2)$ an attribute $A$ is

$$
A = A_0 + \beta_1 (A_1-A_0) + \beta_2 (A_2-A_0), \qquad n = \operatorname{normalize}\big((P_1-P_0)\times(P_2-P_0)\big)
$$

The normal is turned towards the ray. Two markers are hidden in the vertices: a negative color means that the
surface glows, a negative ambient occlusion value means water. Instance masks let water (2) and the gun in the hand of the player (4)
be seen by camera rays only (mask 7), all other rays use mask 1 and pass through them. That is why water casts no shadow and light reaches the ground
below it.

New rays start $0.003$ blocks above the surface, otherwise rounding errors would make them hit the surface that they come from.

## 5. One light path

A path has up to four hits: the one the camera sees and 3 bounces. The variable `throughput` $T$ holds the product of all
albedos so far. At the $k$-th hit with albedo $\rho_k$ two things happen.

### 5.1 Light straight from the sun

A small bright light would almost never be hit by random directions. So a ray is sent towards it on purpose (*next event
estimation*). The sun is so far away that the integral reduces to one direction $s$:

$$
L_\text{sun} = \rho\,\max(n\cdot s, 0)\;V(x,s)\;c_s
$$

$V$ is 1 if nothing is in the way and 0 otherwise. $c_s$ is the color of the light with the factor $1/\pi$ of the
Lambertian surface already included, so $\pi$ never appears in the code. The direction is moved randomly,

$$
s = \operatorname{normalize}\big(s_0 + 0.02\,(\xi - \tfrac12)\big),\qquad \xi \in [0,1)^3
$$

which gives the sun a size of about $1^\circ$ and shadows with soft edges that get wider with the distance to the object.
At night the same is done with the moon, whose light is about 20 times weaker.

### 5.2 Light from everywhere else

The next direction is drawn with the density $p(\omega) = \cos\theta/\pi$: directions that contribute more are more
likely. From two random numbers $\xi_1, \xi_2$

$$
r = \sqrt{\xi_1},\quad \phi = 2\pi\xi_2,\qquad
\omega = r\cos\phi\; t + r\sin\phi\; b + \sqrt{1-\xi_1}\; n
$$

($t$, $b$: two vectors perpendicular to $n$ and to each other). These are points spread evenly over a disk and lifted up onto the hemisphere
(Malley's method). The point of this choice is that everything but the albedo cancels:

$$
\frac{f\,L_i\cos\theta}{p} = \frac{\frac{\rho}{\pi}\,L_i\cos\theta}{\cos\theta/\pi} = \rho\,L_i
\qquad\Longrightarrow\qquad T \leftarrow T\cdot\rho
$$

The path ends when it
- **leaves the world**: adds $T\cdot L_\text{sky}(\omega)$. The camera sees `skyView` with sun and stars, bounced rays see
  the smooth `skyColor` *without the sun*. The sun would otherwise count twice, here and in 5.1.
- **hits something that glows**: adds $T\cdot 9\rho$. Lamps are only found by chance, there is no counterpart of 5.1 for
  them. How rarely that happens and what to do about it is the main topic of the improvements document.
- **has bounced 3 times**. Light of longer paths is missing, closed rooms are a bit too dark.

Altogether, with $T_k = \prod_{j<k}\rho_j$, one frame gives the estimate

$$
\hat L = \sum_{k=0}^{3} T_k\Big(\rho_k\, (n_k\cdot s)\,V_k\,c_s\Big) \;+\; T_\text{end}\,L_\text{end}
$$

### 5.3 Water

The first water surface that the camera ray meets splits the light into a reflected and a transmitted part. Which share is
reflected follows from Schlick's approximation of the Fresnel equations with $F_0 = 0.02$ (water against air):

$$
F(\theta) = F_0 + (1-F_0)(1-\cos\theta)^5
$$

Looking straight down one sees the ground, at a flat angle a mirror. One ray follows the mirrored direction; what it hits is lit in a
simplified way (sun with shadow, plus half of the sky color) without further bounces. The other part continues
straight on, without refraction, and loses light on the way through the water by the law of Beer and Lambert:

$$
\tau(d) = \begin{pmatrix}0.55\\0.75\\0.85\end{pmatrix} \cdot \exp\!\left(-d\begin{pmatrix}0.22\\0.09\\0.06\end{pmatrix}\right)
$$

Red light is absorbed fastest, so deep water turns blue. $d$ is the length of the way through the water, at most 40 blocks
if there is no ground. The result is $L = (1-F)\,\tau\,L_\text{below} + F\,L_\text{mirror}$.

## 6. What pass 1 writes: light without color

The filters blur. To keep the textures sharp, the albedo $\rho_0$ of the first hit is left out of the light and stored
separately (*demodulation*):

$$
L = \rho_0 \cdot E \qquad\text{with}\qquad E = \text{light arriving at the first hit (what gets filtered)}
$$

$E$ changes slowly across a surface, even if its texture is full of detail. For glowing surfaces and the sky, $\rho_0 = 1$.

### The normal map

The bent normal $b$ (from the texture) changes the light on the scale of single texels, which the filters would
destroy as well. So it is not used for the light paths at all. Instead its effect is estimated by a ratio that goes into the albedo:

$$
\rho_0 \leftarrow \rho_0\cdot\operatorname{clamp}\!\left(\frac{\big[1+0.4\,(b-n)\cdot k\big]\,\ell(b) + 0.02}{\ell(n) + 0.02},\;0.55,\;1.5\right),
\qquad \ell(m) = \operatorname{lum}\!\Big(V\max(m\cdot s,0)\,c_s + \tfrac12 L_\text{sky}(m)\Big)
$$

$\ell(m)$ is the brightness a surface with normal $m$ would have. $V$ costs one additional shadow ray without any
noise. The term with $k=(0.45,0.7,0.3)$ makes the relief visible in the shade too, where the light has no clear
direction; it is a matter of taste and not physics.

### Fireflies

A path that happens to find a lamp can be hundreds of times brighter than its neighbours and leaves a bright spot that takes many frames to disappear.
So the brightness of one sample is limited: $E \leftarrow E\cdot\min\!\big(1, 20/\operatorname{lum}(E)\big)$, with
$\operatorname{lum}(c) = 0.2126\,r+0.7152\,g+0.0722\,b$. This loses a little energy.

## 7. Temporal accumulation

If a point of the world was visible in the last frame, its light from back then can be used again. The current
frame knows the distance $t$ along the ray, so the point is $X = C + t\,d$. The last camera ($C', F', R', U'$) saw it at

$$
v = X-C',\quad z = v\cdot F',\qquad
u' = \frac{v\cdot R'}{z\,a\tan\frac\varphi2},\qquad v' = \frac{-\,v\cdot U'}{z\tan\frac\varphi2}
$$

That position lies between four pixels, which are weighted bilinearly. Each of them only counts if it shows the same surface:

$$
\big|t'_q - |v|\big| \le 0.05\,|v| + 0.05 \quad\text{and}\quad n'_q\cdot n \ge 0.85
$$

The first condition compares the distance stored back then with the one that is expected, the second one rejects other sides of an edge.
Without them, light from the foreground would be smeared over the background (*ghosting*).

The old average $\bar E$ and the new sample are mixed, with the number of frames $N$ as the fourth channel of the history:

$$
N \leftarrow \min(N'+1, N_{\max}),\qquad \bar E \leftarrow \Big(1-\tfrac1N\Big)\bar E' + \tfrac1N E
$$

While $N<N_{\max}$ this is exactly the mean of all frames so far. After that it is an exponential average in which old
frames fade away. $N_{\max}$ decides between less noise and faster reaction to changes; the client chooses

| situation | $N_{\max}$ |
|---|---|
| nothing moves | 64 |
| other players, entities or particles are around | 16 |
| 0.4 s after a block or chunk changed | 6 |

An exponential average with weight $\alpha=1/N_{\max}$ reduces the variance of independent samples to

$$
\operatorname{Var}[\bar E] = \frac{\alpha}{2-\alpha}\operatorname{Var}[E]\qquad (N_{\max}=64:\ \tfrac{1}{127},\ \text{about an eleventh of the noise})
$$

### How noisy is this pixel?

The next pass has to know. Along with the light, the first two moments of the brightness $l=\operatorname{lum}(E)$ are averaged in the same way:

$$
\mu_1 = \overline{l},\qquad \mu_2=\overline{l^2},\qquad \sigma^2 = \max(\mu_2-\mu_1^2,\,0)
$$

During the first 3 frames this says little, so the variance of the $3\times3$ pixels around it is used if it is larger.

## 8. The à-trous filter

What is still noisy is averaged with the neighbours, but only with those that show a similar surface with similar
light. A blur over a large area normally needs a lot of samples; the à-trous ("with holes") wavelet filter
gets by with $4\times25$: a $5\times5$ kernel whose samples move apart, $2^i$ pixels in iteration $i=0..3$. The last one
covers $\pm16$ pixels, together they reach $\pm30$.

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
  it is larger than what the noise explains. With a lot of noise the filter blurs more, and where the average has settled it leaves shadows
  alone. $\tilde\sigma^2$ is smoothed over $3\times3$ pixels because the variance is noisy as well

The variance is filtered along, since a weighted mean of independent values $\sum w_q E_q/\sum w_q$ has the variance

$$
\sigma^2_{i+1}(p) = \frac{\sum_q w_q^2\,\sigma_i^2(q)}{\big(\sum_q w_q\big)^2}
$$

so later iterations, which reach further, are more careful. The result of the first iteration goes back into
the history of pass 2. Later frames then start from something smoother, without the strong blur of the later iterations adding up.

This scheme is known as SVGF (*spatiotemporal variance-guided filtering*, Schied et al. 2017).

## 9. Composite and tone mapping

The colors come back, $L = \rho_0\cdot E$, and the unlimited brightness is mapped to what a screen can show:

$$
c = \operatorname{clamp}\!\left(\left(1.35\,\frac{L}{L+0.8}\right)^{1/2.2},\,0,\,1\right)
$$

The fraction is a variant of the curve of Reinhard: almost linear for small values, and very bright ones approach the maximum instead of
being cut off. $1/2.2$ encodes for the screen. The rasterizer uses the same function, so both have the same brightness.

This pass also writes the depth along the view direction, $z = t\,(d\cdot F)$, or $10^6$ for the sky.

## 10. Temporal anti aliasing and upscaling

Pass 5 averages again over time, now the finished picture at the resolution of the window. It exists besides pass 2 because pass
2 only treats the light; the edges of objects and the textures are still jagged and flicker with the random position in the pixel.

1. The new color $c$ is read bilinearly from the picture at the render resolution.
2. The pixel is moved to the last frame as in section 7, with the depth instead of the distance along the ray.
3. The old color $h$ is limited to what is plausible now. From the mean $\mu$ and standard deviation $\sigma$ of the $3\times3$
   pixels in the new picture, per color channel: $h \leftarrow \operatorname{clamp}(h,\ \mu-1.25\sigma,\ \mu+1.25\sigma)$. Something that is no
   longer there does not lie in this range and disappears (*variance clipping*). A smaller factor means less ghosting and more
   flickering. No comparison of surfaces is needed.
4. $c_\text{out} = (1-\alpha)\,h + \alpha\,c$ with $\alpha = 0.1$ at rest up to $0.4$ if the point moves by 6 pixels or more. Reading the
   history between its pixels blurs it a little each time, which is worst in motion, so less of it is used then.

With a render scale below 100 % the samples of several frames fall onto different places within the large
pixels. Their average has more detail than a single picture, that is the upscaling. The rasterizer does not use random
positions but the Halton sequence with the bases 2 and 3, repeating after 16 frames, which spreads evenly.

## 11. The sky

`skyColor` is what lights the world: a mixture of two colors by the height of the direction, separately for day and
night, blended by $\operatorname{day} = \operatorname{smoothstep}(-0.12, 0.2, s_y)$, plus an orange glow
$\propto\max(\omega\cdot s,0)^6$ around a low sun. `skyView` is what one sees, with stars, moon and sun disk.
The sun moves on a circle: $\alpha = 0.5+2\pi\,t/1200\,\text{s}$, $s=\operatorname{normalize}(\cos\alpha,\sin\alpha,0.35)$.

## 12. Where this is not exact

| simplification | what one sees |
|---|---|
| at most 3 bounces, limited brightness | slightly too dark, mostly indoors |
| lamps are only hit by chance | noise and slowly changing blotches in caves and at night |
| sun direction from a cube, not a disk | not visible |
| light of the normal map as a ratio | the bumps have no influence on the light that they pass on |
| no motion vectors for things that move | a trail of old light behind animals, and more noise everywhere as $N_{\max}$ drops |
| water without refraction and with a simple reflection | objects under water are not displaced, reflections have no indirect light |
| the filtered light is fed back | slightly blurred contact shadows |
| the averages of pass 5 are taken after tone mapping | thin, very bright details become darker |

## 13. All constants

| constant | value | file |
|---|---|---|
| bounces | 3 | `renderer.d` |
| emission of glowing surfaces | $9\rho$ | `pathtrace.comp` |
| size of the sun | 0.02 | `pathtrace.comp` |
| limit for fireflies | 20 | `pathtrace.comp` |
| start of new rays above the surface | 0.003 | `pathtrace.comp` |
| tolerance for distance, normal | 5 % + 0.05, 0.85 | `temporal.comp` |
| $N_{\max}$ | 64 / 16 / 6 | `client.d` |
| exponent of the normal weight | 64 | `atrous.comp` |
| tolerance of the plane weight | $0.03+0.01t$ | `atrous.comp` |
| brightness weight | $4\sigma+0.02$ | `atrous.comp` |
| iterations | 4 | `renderer.d` |
| variance clipping | $1.25\sigma$ | `taa.comp` |
| $\alpha$ of the anti aliasing | 0.1 to 0.4 | `taa.comp` |

## Sources
- C. Schied et al., [Spatiotemporal Variance-Guided Filtering](https://research.nvidia.com/publication/2017-07_spatiotemporal-variance-guided-filtering-real-time-reconstruction-path-traced), 2017
- H. Dammertz et al., *Edge-Avoiding À-Trous Wavelet Transform for fast Global Illumination Filtering*, 2010
- M. Salvi, *An Excursion in Temporal Supersampling*, GDC 2016 (variance clipping)
- M. Pharr, W. Jakob, G. Humphreys, [Physically Based Rendering](https://pbr-book.org) (Monte Carlo, sampling, Fresnel)
- M. O'Neill, [PCG](https://www.pcg-random.org), 2014
