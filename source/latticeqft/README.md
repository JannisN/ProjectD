# Lattice QFT

Monte Carlo simulation of SU(3) gauge theory in four dimensions: the theory of the strong force (QCD) without quarks. It runs
in Vulkan compute shaders, driven by a D program with the project's own runtime (`object.d`, no GC/druntime). The result is one
html file without dependencies: energy density, renormalization, running coupling, the force between quarks, the
phase transition to the gluon plasma, and a comparison with published numbers.

```sh
./build.sh                       # needs ldc2 and libvulkan
bin/latticeqft                   # writes results.html
LQFT_PRESET=quick bin/latticeqft # less statistics
LQFT_TEST=1 bin/latticeqft       # only checks the shaders
```

| variable | meaning |
|---|---|
| `LQFT_PRESET` | `quick`, `default` or `long`, see [Statistics](#statistics-and-run-time) |
| `LQFT_OUT` | name of the report, `results.html` if not set |
| `LQFT_SEED` | seed of the random numbers, 1 if not set |
| `LQFT_DEVICE` | index of the Vulkan device. If not set: the first one that is not a cpu |
| `LQFT_VALIDATION` | 1: Vulkan validation layer |
| `LQFT_TEST` | 1: run the tests and stop |

| file | purpose |
|---|---|
| `main.d` | reads the settings |
| `gpu.d` | Vulkan: device, buffers, pipelines, recording and submitting |
| `lattice.d` | the operations on one lattice: updates, gradient flow, measurements |
| `simulation.d` | the plan: which couplings, how many updates, what is measured when |
| `statistics.d` | autocorrelation, jackknife, fit of the potential |
| `physics.d` | formulas and published numbers to compare with |
| `report.d`, `template.html` | analysis, and the page that draws it |
| `tests.d` | tests of the shaders |
| `shaders/` | the compute shaders. `shaders/build.sh` compiles them (glslangValidator), the `.spv` files are checked in |

After changing a shader run `shaders/build.sh` and then `build.sh`, the program contains the compiled shaders and the template.

## 1. How a lattice simulation works

This chapter assumes no knowledge of quantum field theory. Vectors, matrices, complex numbers and some probability are enough.

### What is simulated

Protons and neutrons are made of quarks, and quarks are held together by the **strong force**. The field of this force is the **gluon field**, in the same way
as the electromagnetic field belongs to electricity. The theory of quarks and gluons is called quantum chromodynamics (QCD).
This program simulates the gluon field alone, without quarks. That is much cheaper, and most of the interesting effects are already there, because
gluons, unlike light, attract each other.

A *field* has a value at every point of space. In a *quantum* field theory the field has no definite value. Even in empty space
it fluctuates, and only averages over all possible fields can be predicted. Calculating such an average is the entire job of the simulation.

### Why a lattice

Feynman's path integral says how to average: take every possible history of the field, give each one a weight, and add them up. There are infinitely many histories, since
space and time are continuous. A computer needs a finite number of variables, so space and time are replaced by a **grid of points**, the lattice.
It has four dimensions: x, y, z and time t.

Some words that are used everywhere below:

```
        x+ν ──────────── x+μ+ν
         │                 │
         │                 │          •  site:       a point x of the lattice
  U_ν(x) │    plaquette    │ U_ν(x+μ)    link:       the line between two neighbouring sites
         │                 │             plaquette:  the smallest square, made of four links
         │                 │          a  spacing:    the length of a link
         x ─────────────── x+μ
               U_μ(x)
```

- A **site** is a point of the lattice. It is called $x$ and stands for all four coordinates.
- $\mu$ and $\nu$ are **directions**: 0, 1, 2 for space and 3 for time. $x+\mu$ is the neighbour of $x$ in the direction $\mu$.
- A **link** is the connection between two neighbouring sites. Every site has 8 neighbours, but a link is shared by two sites, so there are
  4 links per site. The gluon field lives on the links.
- A **plaquette** is the smallest closed loop, a square of four links.
- The **lattice spacing** $a$ is the length of a link. Here it is between 0.05 and 0.2 fm. One femtometre (fm) is $10^{-15}$ m, a proton has a radius of about 0.84 fm.

The lattice is periodic: whoever leaves it on the right enters it again on the left. So there are no edges that would disturb the result.

### What a link stores

A quark carries one of three "colours", which has nothing to do with real colours. Its state is a vector of three complex numbers. Every site may choose its own axes for
these three numbers, there is no preferred choice. To compare the colour at two sites, one has to know how the axes of one site are rotated with respect to those of the other.
That is what the gluon field says. The number on a link is a **complex 3×3 matrix**

$$U_\mu(x) \in SU(3), \qquad U^\dagger U = 1, \qquad \det U = 1$$

that turns a colour vector at $x+\mu$ into the axes at $x$. *SU(3)* is the name for all matrices with these two properties: they are rotations of three complex numbers.
$U^\dagger$ is the matrix that is transposed and complex conjugated. It is the inverse, which means walking along the link backwards.

One **configuration** is one complete set of matrices, a snapshot of the field in the whole box. For $16^4$ sites these are 262 144 matrices.

### Field strength and action

Since the axes at each site are arbitrary, a single link has no physical meaning. Something that does not depend on the axes appears when one walks around a closed loop
and comes back to the starting point. The smallest one is the plaquette:

$$U_{\mu\nu}(x) = U_\mu(x)\ U_\nu(x+\mu)\ U_\mu(x+\nu)^\dagger\ U_\nu(x)^\dagger$$

If there is no field, the colour vector returns unchanged and the product is the unit matrix. The further it is from the unit matrix, the stronger is the field
at this place. The **action** adds this up over all plaquettes $p$ (Wilson 1974):

$$S[U] = \beta \sum_p \left(1 - \frac{1}{3}\ \mathrm{Re}\ \mathrm{tr}\ U_p\right), \qquad \beta = \frac{6}{g^2}$$

$\mathrm{tr}$ is the trace, the sum of the diagonal. $g$ is the **coupling**, the strength of the force. $\beta$ is only another way to write it: a large $\beta$ is a weak coupling. It is the only number of the
theory that has to be chosen.

### From the action to a prediction

The average of any quantity $O$ (an *observable*) is

$$\langle O \rangle = \frac{1}{Z} \int \mathcal{D}U\ O[U]\ e^{-S[U]}, \qquad Z = \int \mathcal{D}U\ e^{-S[U]}$$

$\int \mathcal{D}U$ means: over all matrices on all links. $e^{-S}$ is the weight of a configuration, smooth fields count more than wild ones.
$Z$ makes the sum of the weights 1.

The weight is a real, positive number because time is treated as a fourth direction of space ("imaginary time"). In real time the weight would be an oscillating complex number, and the
following trick would not work. The price is that one cannot watch something move. Energies, forces and temperatures can still be calculated.

This has the same form as the average in a gas or a magnet at some temperature. The methods are the same too.

### Monte Carlo

The integral has 8 variables per link, more than 2 million in total. Dividing each into only two steps would already give $2^{2\,000\,000}$ points. Instead one takes
**random samples**: configurations are generated at random, such that a configuration appears with a probability proportional to its weight $e^{-S}$.
Then the average is simply

$$\langle O \rangle \approx \frac{1}{N} \sum_{i=1}^{N} O[U_i]$$

It works like an opinion poll: a few hundred good samples are enough, no matter how many people there are. The statistical error falls like $1/\sqrt{N}$.

Such samples cannot be produced from nothing, but it is easy to get a new one from an old one by changing one link after the other at random with the right
probabilities. This is a **Markov chain**. A simulation therefore always looks like this:

1. **Start** with any configuration, here with unit matrices everywhere.
2. **Thermalize**: update all links many times, until the start is forgotten. Nothing is measured yet.
3. **Update** all links a few times to get the next configuration.
4. **Measure** observables on it and write them down.
5. Repeat 3 and 4 several hundred times.
6. **Analyse**: averages and errors. Neighbouring configurations are similar, which has to be taken into account (*autocorrelation*).

### Back to the real world

The lattice is only a tool, and its spacing has to disappear in the end. Two questions remain.

**How large is $a$?** The program never knows. It only knows $\beta$, and all results are pure numbers in units of $a$. So one measures
a length that is known from nature or from other calculations. If it is 5 links long and should be 0.5 fm, then $a$ = 0.1 fm. This is called *setting the scale*. A larger
$\beta$ turns out to give a smaller $a$.

**What happens for $a \to 0$?** This is the **continuum limit**. The coupling $g$ has to be changed together with $a$ such that physical results stay the same. This is the
core of **renormalization**: the coupling in the action is no constant of nature, but depends on the resolution with which one looks. Quantities that approach a fixed value for
$a \to 0$ are physical. Others grow without bound, like the plain energy density of the vacuum, because every finer lattice adds new fluctuations.
Chapter 3 shows both.

A good simulation has to satisfy two conditions at once: $a$ much smaller than the size of a proton, and the box much larger. That is why real calculations fill supercomputers.

### The size of these lattices

| lattice | purpose | memory of the links |
|---|---|---|
| $16^4$ | temperature zero, normal vacuum | 12.6 MB |
| $16^3 \times 4$ | hot gluon gas | 3.1 MB |

Including the copy and the auxiliary field of the gradient flow, the program needs about 40 MB on the gpu. With $a$ = 0.1 fm the box is 1.6 fm wide. That
is about the size of one proton and enough for a laptop. The size is the constant `L` in `simulation.d`. It has to be a multiple of 4. A value of 24 needs 5 times as much time and memory.

## 2. Algorithms

This chapter describes how the steps from above run on a gpu.

### Updates (`update.comp`)

A **sweep** changes every link once. One **update** is one heatbath sweep followed by four overrelaxation sweeps.

- **Heatbath**: the link gets a new random value with the correct probability, as if it were in contact with a heat bath. In detail (Cabibbo-Marinari): a link is multiplied with random matrices from three SU(2) subgroups. Each is drawn directly from its
  distribution, given its neighbours, with the method of Kennedy and Pendleton.
- **Overrelaxation**: each SU(2) part is reflected to the opposite side of the minimum of its action. The action stays the same, but the
  configuration moves far, which shortens the autocorrelation.

Only the plaquettes that contain a link matter for its new value. There are six, and the three other links of each form a *staple*. With the sum $A$ of the six staples, the
probability of the link is

$$P(U) \propto \exp\left(\frac{\beta}{3}\ \mathrm{Re}\ \mathrm{tr}\ (U A)\right)$$

A link interacts only with the links that share a plaquette with it. All links with the same direction on sites of the same parity
($x+y+z+t$ even or odd, like the colours of a checkerboard) are therefore independent. A sweep is 8 dispatches: 4 directions × 2 parities, with a barrier after each.

**Random numbers** come from Philox 4x32-10. It is a function of a counter: (link, sweep, subgroup, attempt) and the seed. There is no state
in memory, and the numbers do not depend on how the gpu schedules the work.

The Kennedy-Pendleton method rejects some proposals. After 16 rejections the link keeps its value. This is still exact: the acceptance
probability depends only on the surrounding links, which do not change in this step.

### Storage

Only two columns of each matrix are stored (12 floats, `3 × vec4`), the third one is the complex conjugate of their cross product. This saves a third of the
memory bandwidth. Writing a link normalizes the columns, so rounding errors do not accumulate. All calculations on the gpu are in single
precision, no optional Vulkan features are needed.

### Reductions

Averages have to be precise to 5 digits. Every workgroup adds up its 64 sites in single precision, and the cpu adds the 1024 partial sums in
double precision.

### Gradient flow (`flow_force.comp`, `flow_step.comp`)

A raw configuration is mostly noise from one link to the next. The gradient flow smooths a copy of it: every link moves in the direction in which the action falls fastest, like heat
that spreads and evens out differences.

$$\frac{dV_\mu(x,t)}{dt} = -g^2\ \left(\partial_{x,\mu} S[V]\right) V_\mu(x,t), \qquad V_\mu(x,0) = U_\mu(x)$$

The *flow time* $t$ is not a real time, it measures how much was smoothed and has the unit of an area. The field is averaged over a radius of $\sqrt{8t}$. The integrator is the third order Runge-Kutta scheme of Lüscher with a step of at most $0.1\,a^2$. The tests
compare it with a step of 0.02: the energy at $t = a^2$ agrees to 2 parts in $10^4$ or better.

### Measurements

| shader | observable |
|---|---|
| `plaquette.comp` | average plaquette, separately for planes with and without the time direction |
| `measure.comp` | energy density $E = \frac{1}{4} G^a_{\mu\nu} G^a_{\mu\nu}$ and topological charge density with the clover field strength (average of the four plaquettes around a site) |
| `polyakov.comp` | Polyakov loop, the product of all links in time direction |
| `wilson.comp` | Wilson loops up to $8 \times 6$ |

### Errors

Successive configurations are correlated. For simple averages the integrated autocorrelation time $\tau$ is summed up to a window of $6\tau$. The error is $\sigma\sqrt{2\tau/N}$, so $\tau$ says how many measurements are worth as much as one independent one ($2\tau$).
Everything that is derived ($t_0$, $r_0$, the potential) uses the *jackknife*: the analysis is repeated 20 times, each time without another twentieth of the data, and the scatter of the results gives the error. Errors are statistical only.

## 3. What the report shows

### Renormalization of the energy density

Without smoothing, $\langle E \rangle$ is dominated by fluctuations as small as the lattice spacing. It grows like $a^{-4}$ and has no
continuum limit. At any flow time $t > 0$ it is finite without further corrections (Lüscher 2010). $t^2 \langle E \rangle$ is a pure number and
defines a length:

$$t^2 \langle E(t) \rangle = 0.3 \quad \text{at} \quad t = t_0$$

Measured in units of $t_0$ the curves of all lattices agree. The remaining differences at small $t/t_0$ are discretization errors: there the smoothing radius is
only one or two lattice spacings.

### Running coupling

The strength of the force depends on the distance. At short distances (high energy) it is weak, which is called *asymptotic freedom* (Nobel prize 2004). The energy density
defines a coupling at the energy scale $\mu$:

$$\alpha(\mu) = \frac{4\pi}{3}\ t^2 \langle E(t) \rangle, \qquad \mu = \frac{1}{\sqrt{8t}}$$

For a weak coupling it can also be calculated on paper, as a series in the coupling of the usual $\overline{\mathrm{MS}}$ scheme:

$$\alpha = \alpha_{\overline{\mathrm{MS}}} \left(1 + 1.0978\ \alpha_{\overline{\mathrm{MS}}} - 0.982\ \alpha_{\overline{\mathrm{MS}}}^2 + \dots\right)$$

The dashed curve uses this with the four loop running and $\sqrt{8t_0}\ \Lambda = 0.6227$ from Dalla Brida and Ramos. A $16^4$ lattice only
reaches $\mu\sqrt{8t_0} \approx 2$ to $3$, where the coupling is still strong. The simulation shows the direction and rough size of the running; it is no precise test of perturbation theory.

### Lattice spacing

$a$ is determined in two independent ways: from the potential ($r_0$, see below) and from the flow ($t_0$, converted with $\sqrt{8t_0} = 0.943\ r_0$, which follows from
Lüscher's data). Perturbation theory predicts how $a$ depends on $\beta$, but the two loop formula is only correct for $\beta \to \infty$. Its slope in this range is visibly
wrong, a well known property of the Wilson action.

### Potential between static quarks

How much energy does it cost to hold a quark and an antiquark at the distance $R$? The answer is in the **Wilson loop** $W(R,T)$, the product of all links around a rectangle
with the sides $R$ in space and $T$ in time. It describes a pair that is created, stays for the time $T$ and is annihilated. For large $T$

$$\langle W(R,T) \rangle \propto e^{-V(R)\,T} \quad \Rightarrow \quad V(R) = \ln \frac{\langle W(R,T) \rangle}{\langle W(R,T+1) \rangle}$$

At short distances the potential looks like that of electric charges. At large ones it rises along a line, so separating the quarks would cost infinite energy. This is
**confinement**, the reason why nobody has ever seen a single quark. The fit and the length $r_0$ that is defined by the force are

$$V(R) = c - \frac{e}{R} + \sigma R, \qquad r_0^2\ V'(r_0) = 1.65$$

$r_0 \approx 0.5$ fm is used to convert into fm. The spatial links are smoothed first (gradient flow in the three spatial directions only). This makes the
state more similar to the true ground state, so that a smaller $T$ is enough. The amount matters: with a smoothing time of $0.06\ r_0^2$ the result
for $r_0/a$ at $\beta = 5.8$ was 4 % too small. With $0.15\ r_0^2$, which is used now, it no longer changes within the errors for a larger $T$ or twice the smoothing. $T$ is about $r_0/2$. The fit leaves out $R = 1$ (lattice artefacts) and $R = 8$ (half the box).

### Thermodynamics

In imaginary time a temperature is simple: a box that is short and periodic in time describes a system with the temperature

$$T = \frac{1}{N_t\,a}, \qquad N_t = 4 \text{ time slices}$$

$T$ is changed through $\beta$, which changes $a$. At $T_c \approx 270$ MeV, about $3 \cdot 10^{12}$ kelvin, confinement ends and the gluons form a gas. This is a phase transition, like
boiling water. Its indicator is the **Polyakov loop**, the product of all links along the whole time direction. Its average is related to the free energy $F$ of a single quark,
$\langle |L| \rangle \sim e^{-F/T}$. It is almost zero while quarks are confined ($F = \infty$).

The pressure $p$ follows from the average plaquette $P$ ($\frac{1}{3} \mathrm{Re}\,\mathrm{tr}\,U_p$) of the hot lattice and $P_0$ of the cold lattice at the same $\beta$. The second line is the trace anomaly:

$$\frac{p}{T^4} = 6 N_t^4 \int_{\beta_0}^{\beta} d\beta'\ (P - P_0)$$

$$\frac{\varepsilon - 3p}{T^4} = -6 N_t^4\ \frac{d\beta}{d \ln a}\ (P - P_0)$$

Subtracting $P_0$ removes the divergent vacuum energy, which is renormalization again. The energy density $\varepsilon$ is the second line plus three times the first. The integral uses
the trapezoid rule and starts at $\beta_0 = 5.65$, where the pressure is set to zero. $T/T_c$ and $d\beta / d\ln a$ come from the
parametrization of $a(\beta)$ by Necco and Sommer with $\beta_c = 5.6925$. The points at $\beta$ = 5.65 to 5.69 are slightly outside of its range ($\beta \ge 5.7$).

The thin lines in the chart are the same formulas applied to the plaquettes of Boyd et al. They test the simulation, not the analysis.

### Topological charge

A field can be twisted, like a belt that is closed after some full turns. The number of turns cannot be changed by smooth deformations:

$$Q = \frac{1}{32\pi^2} \int d^4x\ \varepsilon_{\mu\nu\rho\sigma}\ \mathrm{tr}\ G_{\mu\nu} G_{\rho\sigma}$$

On a smooth field $Q$ is close to a whole number. The lumps in the pictures of the smoothed field are often places where it is twisted.

## 4. Limits

- **Four time slices are far from the continuum.** For a free gluon gas the discretization alone raises $\varepsilon/T^4$ by about 40 % (Boyd et al., equation 4.1).
  This is why the curve can pass the continuum value of an ideal gas, $8\pi^2/15 = 5.26$. The physical curve stays below it.
- **The finest lattices are small.** At $\beta = 6.17$ the box is 1.1 fm wide. Lüscher's value for $t_0$ comes from a box twice as wide, so
  a deviation there would include a finite volume effect.
- **Topology freezes.** The finer the lattice, the more rarely $Q$ changes. For $\beta \ge 6$ the error of $\langle Q^2 \rangle$ is underestimated.
- **Near $T_c$** the system jumps between the phases only rarely. The points at $\beta$ = 5.68 to 5.70 have larger errors than the others, and the error estimate is less reliable.
- **No quarks.** Simulating them needs the inversion of large matrices and more than a laptop for useful results.

## Statistics and run time

| preset | updates per $\beta$, $16^4$ | updates per $\beta$, $16^3 \times 4$ | configurations for flow and potential |
|---|---|---|---|
| `quick` | 100 | 300 | 12 |
| `default` | 600 | 2000 | 40 |
| `long` | 4000 | 16000 | 200 |

There are 16 values of $\beta$ on the cold lattice and 13 on the hot one. Before the measurements of every $\beta$ come 50, 150 or 400 updates for thermalization, four times as many on the hot lattice.

The included `results.html` was made with `quick` in 16 minutes on llvmpipe, a Vulkan driver that calculates on the cpu (Ryzen 5 PRO 6650U, 6 cores). One sweep of
$16^4$ took 16 to 25 ms and one flow step 50 to 70 ms. The run time on a gpu has not been measured, `LQFT_TEST=1` prints both numbers at the end. 46 of its 47 comparisons
with published values agree within 3 standard errors. The exception is the plaquette at $\beta = 5.69$ with 3.5. With only 100 updates per $\beta$ the
autocorrelation time, and with it the error, is itself only a rough estimate.

## Sources

- K. G. Wilson, *Confinement of quarks*, Phys. Rev. D 10 (1974) 2445
- N. Cabibbo, E. Marinari, Phys. Lett. B 119 (1982) 387; A. Kennedy, B. Pendleton, Phys. Lett. B 156 (1985) 393
- G. Boyd et al., *Thermodynamics of SU(3) lattice gauge theory*, [hep-lat/9602007](https://arxiv.org/abs/hep-lat/9602007): plaquettes (Table 4), $\beta_c$
- S. Necco, R. Sommer, *The $N_f = 0$ heavy quark potential from short to intermediate distances*, [hep-lat/0108008](https://arxiv.org/abs/hep-lat/0108008): $r_0/a$
- M. Lüscher, *Properties and uses of the Wilson flow in lattice QCD*, [arXiv:1006.4518](https://arxiv.org/abs/1006.4518): flow, integrator, $t_0/a^2$
- R. Harlander, T. Neumann, *The perturbative QCD gradient flow to three loops*, [arXiv:1606.03756](https://arxiv.org/abs/1606.03756): coefficient $-0.982$
- M. Dalla Brida, A. Ramos, *The gradient flow coupling at high-energy and the scale of SU(3) Yang-Mills theory*, [arXiv:1905.05147](https://arxiv.org/abs/1905.05147): $\Lambda$
- J. Salmon et al., *Parallel random numbers: as easy as 1, 2, 3*, SC11: Philox
