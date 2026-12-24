# The physics of the tank

This document describes how the simulation in this folder works: which methods it uses, their formulas, the numbers that were chosen, and where the code differs from the papers. Rigid bodies, soft bodies and water act on each other in both directions.

| Part | Method | File |
|---|---|---|
| Rigid bodies, joints, friction | Augmented Vertex Block Descent (AVBD), 2025 | [solver.d](../solver.d) |
| Collision detection | Sweep and prune, separating axis test, clipping | [collision.d](../collision.d), [shapes.d](../shapes.d) |
| Soft bodies | Vertex Block Descent (VBD), 2024, with a stable Neo-Hookean material, 2018 | [soft.d](../soft.d) |
| Water | Affine particle-in-cell (APIC), 2015, with a variational pressure solve, 2007, and implicit density projection, 2019 | [water.d](../water.d) |
| Drawing the water | Screen-space fluid, 2009, with a narrow-range filter, 2018 | [render.d](../render.d), [shaders/](../shaders) |

Units are meters, kilograms and seconds, $y$ points up. The time step is always $\Delta t = 1/60$ s. All numbers are 32-bit floats, everything runs in one thread.

## 1. One step

1. The mouse tools act (push, throw, spray).
2. **Water:** particles to grid, pressure together with the bodies, grid to particles. The bodies get the impulse of the pressure as a change of their velocity.
3. **Collision detection** at the current positions, with a margin for the movement of this step.
4. **Solver:** 10 iterations over all bodies and all vertices of soft bodies.
5. New velocities from the new positions, then bouncing.

The screen can be faster or slower than 60 Hz. Bodies are drawn between their last two positions, so the picture is one step late but even. If the computer needs more than a step's time for a step, the game runs in slow motion, at most two steps are made per picture.

## 2. Rigid bodies

### 2.1 The step as a minimization

Implicit Euler for positions $x$ is the same as finding the minimum of

$$E(x)=\frac{1}{2\Delta t^2}\,(x-y)^\top M\,(x-y)+\sum_k E_k(x),\qquad y = x^t+\Delta t\,v^t+\Delta t^2 g$$

$y$ is where everything would go without forces, $E_k$ are the energies of contacts, joints and elastic material. Implicit Euler stays stable for stiff forces and large steps, but takes a bit of energy out of the movement.

Vertex Block Descent does not solve for all unknowns at once. It goes from block to block and makes one Newton step for each, while all others stand still:

$$H_i\,\Delta x_i=f_i,\qquad f_i=-\frac{\partial E}{\partial x_i},\qquad H_i=\frac{\partial^2E}{\partial x_i^2}$$

A block is a rigid body (6 unknowns: movement and rotation) or a vertex of a soft body (3 unknowns). This is a Gauss-Seidel method: a changed block is used by the next one immediately. The direction alternates between the iterations, so that forces travel quickly up and down a stack.

For a rigid body with movement $m$ and rotation vector $\theta$ since the start of the step:

$$H=\frac{1}{\Delta t^2}\begin{pmatrix} m_b I & 0\\ 0 & I_b\end{pmatrix}+\sum_k k_k\,J_k^\top J_k,\qquad
J_k=\begin{pmatrix} n^\top & (r\times n)^\top\end{pmatrix}$$

$r$ is the arm from the center of mass to the contact, $n$ a direction, $I_b$ the inertia in world space. $H$ is symmetric and positive definite, it is solved with an $LDL^\top$ decomposition.

### 2.2 Hard constraints

A contact has the gap $C$ along its normal, negative if the bodies overlap. A spring alone would need infinite stiffness. The augmented Lagrangian uses a spring with a finite stiffness $k$ and a force $\lambda$ that remembers what the spring had to do:

$$f = \max(0,\ \lambda - k\,C)$$

After every iteration over all blocks, the dual update follows:

$$\lambda \leftarrow f,\qquad k\leftarrow \min(k+\beta\,|C|,\ k_{\max})$$

The gap is linear during the step:

$$C = C_0 + n\cdot\big[(m_a+\theta_a\times r_a)-(m_b+\theta_b\times r_b)\big]$$

An overlap from the past must not be corrected at once, that would shoot bodies apart. Therefore only a part of it counts, $\alpha$ is the part that is kept:

$$C_0=\begin{cases} g & g\ge0\\ (1-\alpha)\,g & g<0\end{cases}\qquad g=\text{measured gap}+1\ \text{mm}$$

The additional millimeter keeps resting contacts alive. At the start of the next step, force and stiffness are taken over ("warm start"): $\lambda\leftarrow\gamma\lambda$, $k\leftarrow\gamma k$. This works only if a contact is recognized again. Contacts are found through a hash table with the pair of bodies, then by the corner or edge that made them, then by distance.

### 2.3 Friction

The two tangent directions have springs and forces like the normal. Together they stay inside of Coulomb's cone:

$$f_t=\lambda_t-k_t\,C_t,\qquad \text{if }|f_t|>\mu f_n:\ \ f_t\leftarrow\mu f_n\,\frac{f_t}{|f_t|},\quad k_t\leftarrow k_t\frac{\mu f_n}{|f_t|}$$

As long as a contact sticks, the points where it touched first are remembered on both bodies, and $C_t$ is measured between them. So a slope with enough friction does not creep. The friction of a pair is $\mu=\sqrt{\mu_a\mu_b}$.

### 2.4 Bouncing

Implicit Euler stops at the surface. After the solver, a contact that was hit with more than 0.7 m/s gets an impulse along the normal, with restitution $e$ and the speed $v_n^-$ before the step:

$$j=\frac{-e\,v_n^--v_n}{\dfrac1{m_a}+\dfrac1{m_b}+(r_a\times n)^\top I_a^{-1}(r_a\times n)+(r_b\times n)^\top I_b^{-1}(r_b\times n)}$$

### 2.5 Rotation

Rotations are quaternions, $q^{t+1}=\exp(\theta)\,q^t$. A body without torque keeps its angular momentum $L=I\omega$, not its angular velocity. So the angular velocity is recalculated after the inertia has turned with the body:

$$L=I^t\,\omega,\qquad \omega^{t+1}=(I^{t+1})^{-1}L$$

### 2.6 Joints

A joint holds two points together, three rows without the limit at zero. Joints rotate far in one step, so the arms are really rotated, $C=\dots+(R(\theta)r-r)$, instead of linearized. The change of the arm also gives a second derivative. Only its diagonal is used, with absolute values, which keeps $H$ positive definite:

$$G=f\,r^\top-(r\cdot f)\,I,\qquad H_{\theta\theta}\mathrel{+}=\mathrm{diag}\big(|G_{*1}|,|G_{*2}|,|G_{*3}|\big)$$

The mouse is a spring between the grabbed point and the ray, with a limited force.

### 2.7 Differences from the paper

- **Stiffness in units of the mass.** All stiffnesses are multiples of $\hat k=\dfrac{1}{(1/m_a+1/m_b)\,\Delta t^2}$, so the same numbers fit a cork and a steel ball.
- **A low limit** $k_{\max}=10\,\hat k$. The paper lets it grow much further. In this code, stacks exploded above about $30\,\hat k$ with 10 iterations and 32-bit floats. The forces $\lambda$ do most of the work instead.
- **The spring stays for one more iteration.** If a contact pushes a body slightly too far, $f$ becomes 0 and the body would fall freely in the next iteration, be pushed out again and so on. While $\lambda>0$, the stiffness remains in $H$ even if $f=0$.

| Constant | Contacts | Joints |
|---|---|---|
| kept error $\alpha$ | 0.95 | 0.5 |
| warm start $\gamma$ | 0.9 | 0.99 |
| growth $\beta$ | $100\,\hat k$ per meter | $1000\,\hat k$ per meter |
| $k_{\min}$, $k_{\max}$ | $1\,\hat k$, $10\,\hat k$ | $1\,\hat k$, $100\,\hat k$ |

## 3. Collision detection

**Which pairs:** the bodies are sorted by the lower end of their bounding boxes in $x$. The order hardly changes between steps, so insertion sort is almost linear. Only pairs whose boxes overlap in all three directions go on. The boxes contain the movement of the step, so contacts exist before bodies touch ("speculative contacts") and fast bodies are stopped in time.

**Do they touch:** two convex shapes are apart if and only if there is a direction in which their projections do not overlap. It is enough to test the normals of the faces of both, and the cross products of their edges:

$$s(n)=\min_{p\in A}p\cdot n-\max_{q\in B}q\cdot n,\qquad n\in\{n_A\}\cup\{-n_B\}\cup\{\pm e_A\times e_B\}$$

The largest $s$ gives the normal and the distance. Faces are preferred if the values are almost equal, because they give more contact points.

**Where:** if a face wins, the polygon of the other body is clipped at the sides of this face (Sutherland-Hodgman), and the points below the face are the contacts. At most four remain, chosen so that they are far apart. If two edges win, the closest points of the two edges are the contact. Balls use the distance to the closest point of the other shape.

## 4. Soft bodies

A soft body consists of tetrahedra. Its vertices are blocks of the same solver, with the same contacts.

### 4.1 Material

$D_m$ has the edges of a tetrahedron at rest as columns, $D_s$ the current ones. The deformation is $F=D_sD_m^{-1}$, and $J=\det F$ is the volume relative to rest. The stable Neo-Hookean energy is

$$\Psi(F)=\frac{\mu}{2}\big(\lVert F\rVert_F^2-3\big)+\frac{\lambda}{2}(J-a)^2,\qquad a=1+\frac{\mu}{\lambda}$$

Unlike the classical material it contains no logarithm, so it is finite for flat and inverted tetrahedra, and they turn back by themselves. With $a$ the material is at rest exactly for $F=I$. The constants come from Young's modulus $Y$ and Poisson's ratio $\nu$:

$$\mu=\frac{Y}{2(1+\nu)},\qquad \lambda=\frac{Y\nu}{(1+\nu)(1-2\nu)}+\mu$$

The added $\mu$ makes the material match linear elasticity for small deformations. Without it, a hanging block stretched 18 % wrong.

### 4.2 Forces on one vertex

$F$ and $J$ are both linear in the position of a single vertex. With the shape function gradients $b_j=\nabla N_j$ and the volume $V$ at rest:

$$f_i=-V\mu\sum_{j=1}^{4}(b_i\cdot b_j)\,x_j-V\lambda\,(J-a)\,c_i,\qquad c_i=\frac{\partial J}{\partial x_i}$$

$$H_i=V\mu\,|b_i|^2\,I+V\lambda\,c_i\,c_i^\top$$

$c_i$ is the normal of the opposite side, scaled: $|c_i|=\dfrac{\text{area}}{3V}$. $H_i$ is the exact second derivative and always positive definite. There is no need for the projection of eigenvalues that other methods need. The products $V\mu\,(b_i\cdot b_j)$ are calculated once.

### 4.3 Damping

Rayleigh damping adds the elastic force of the movement during this step, with $\eta=0.1$ steps:

$$f_i\leftarrow f_i-\eta\,H^{\text{elastic}}(x-x^t),\qquad H_i\leftarrow(1+\eta)H_i$$

Afterwards 3 % of the velocity that deforms the body is removed. The velocities get closer to those of a rigid body with the same momentum and angular momentum, so falling and spinning are not braked (Müller 2007):

$$v_i\leftarrow v_i+0.03\,\big(\bar v+\omega\times r_i-v_i\big),\qquad \omega=I^{-1}\sum_i r_i\times m_iv_i$$

### 4.4 The body as a whole

A vertex cannot move away from its neighbors, so in a stiff body information travels only a few tetrahedra per iteration. With plain VBD and 10 iterations, stiff bodies fell and turned visibly too slowly. Therefore every iteration has an additional block for each soft body: the six unknowns of a rigid movement of all its vertices. The elastic energy does not depend on it, so only inertia and contacts are in this system. It is the same $6\times6$ system as for a rigid body.

### 4.5 Contacts

- Vertices of the surface against rigid bodies, with the signed distance of the shape.
- Vertices of the surface against the triangles of other soft bodies.
- Corners and middles of the edges of rigid bodies (32 directions for balls) against the triangles.

A point on a triangle with weights $w_k$ gives every vertex the part $w_k$ of the force and $w_k^2$ of the stiffness.

### 4.6 Drawing

Every triangle is drawn as four. The new points lie on a curve that follows the normals of the corners (PN triangles):

$$p=\frac{a+b}{2}-\frac18\Big[\big((b-a)\cdot n_a\big)n_a+\big((a-b)\cdot n_b\big)n_b\Big]$$

## 5. Water

Water is stored as particles, which never lose volume by themselves. The pressure is calculated on a grid, which is fast. The cells have $h=9.6/42\approx0.229$ m, the tank has $42\times26\times28$ of them. A full cell has 8 particles. The velocity components are on the faces of the cells ("MAC grid"), the pressure is in their centers.

The equations are those of an incompressible fluid without viscosity:

$$\frac{\partial u}{\partial t}+u\cdot\nabla u=-\frac1\rho\nabla p+g,\qquad\nabla\cdot u=0$$

### 5.1 Particles to grid

Each particle has a velocity $v_p$ and the gradients $c_{p,a}$ of the three components (APIC). A face $i$ in direction $a$ receives, with trilinear weights $w_{ip}$:

$$u_{i,a}=\frac{\sum_p w_{ip}\,\big(v_{p,a}+c_{p,a}\cdot(x_i-x_p)\big)}{\sum_p w_{ip}}$$

Without the gradients (PIC), rotation would be lost and the water would look like honey. The older remedy (FLIP) is noisy. APIC keeps the angular momentum and is calm.

Then gravity is added: $u_y\leftarrow u_y+g\,\Delta t$.

### 5.2 Bodies in the grid

For every face near a body, the solid part of its area is taken from the signed distance $d$ at its center:

$$s_f=\mathrm{clamp}\Big(\frac12-\frac dh,\ 0,\ 1\Big)$$

For soft bodies, four points on each face are tested against the tetrahedra. The rest of the area, $o_f=1-\sum s_f$, is open. So a body does not have to fit the grid, and its buoyancy changes smoothly while it moves.

### 5.3 Pressure, together with the bodies

Pressure must make the flow through all faces of a cell add up to zero. The unknown is $\hat p=\dfrac{\Delta t}{\rho h}\,p$, in m/s, so that differences are changes of the velocity:

$$u_f\leftarrow u_f-\theta_f^{-1}(\hat p_u-\hat p_l)$$

$l$ and $u$ are the cells below and above the face. The bodies move, too. The pressure on their faces is an impulse $\rho h^3s_f(\hat p_l-\hat p_u)$ along the axis $e_f$ of the face:

$$\Delta v=\frac{\rho h^3}{m}\sum_f s_f(\hat p_l-\hat p_u)\,e_f,\qquad
\Delta\omega=I^{-1}\rho h^3\sum_f s_f(\hat p_l-\hat p_u)\;r_f\times e_f$$

Water flows through the open part of a face, the body moves through the solid part. For every cell the sum has to vanish:

$$\sum_{f}\pm\Big[o_f\,u_f^{\text{new}}+s_f\,(v+\Delta v+(\omega+\Delta\omega)\times r_f)\cdot e_f\Big]=0$$

This gives one linear system for water and bodies at the same time (Batty et al. 2007):

$$\big(L+\rho h^3\,J^\top M^{-1}J\big)\,\hat p=-\mathrm{div}$$

$L$ is the usual seven-point matrix with open areas and $1/\theta_f$ as weights, each row of $J$ collects the pressure on one body. Nothing has to be added for buoyancy, waves of swimming bodies, or the resistance of water that has to be pushed away. They are all contained in $\hat p$. The system is stable for light and heavy bodies, which would not be the case if water and bodies took turns.

Details:

- **Surface.** The pressure is 0 where the water ends, not at the center of the next empty cell. $\varphi$ is how full a cell is, the surface is where it is one half (ghost fluid method):

  $$\theta_f=\mathrm{clamp}\Big(\frac{\varphi_{\text{water}}-\frac12}{\varphi_{\text{water}}-\varphi_{\text{air}}},\ 0.2,\ 1\Big)$$

- **What the body does without water.** A body on the floor does not fall, although gravity acts on it. The prediction for $v$ is therefore the velocity plus the change in the last step that did not come from the water, limited to $3g\Delta t+0.05$ m/s.
- **Soft bodies** count as rigid in the linear system. The resulting impulses are given to the vertices of the tetrahedron at each face, so the body is deformed by the water.
- **Friction** of the water is not in the equations. Per step, bodies take over 2 % of the velocity of the water and lose 3 % of their spin, times the part of their surface that is wet.

### 5.4 Solving the system

The matrix is symmetric and positive definite, so conjugate gradients work. The preconditioner is an incomplete Cholesky decomposition without additional entries, modified so that it keeps the sums of the rows (MIC(0), Bridson). With $A_{ij}=-o_f$ between neighbors:

$$e_i=A_{ii}-\sum_{a}\Big[(A_{i,i-a}\,q_{i-a})^2+0.97\,A_{i,i-a}\,(A_{i-a,\,i-a+b}+A_{i-a,\,i-a+c})\,q_{i-a}^2\Big],\qquad q_i=\frac{1}{\sqrt{e_i}}$$

$a$ goes over the three directions, $b$ and $c$ are the other two. The bodies are not part of the preconditioner. The start value is the pressure of the last step. It ends when the largest error is 0.2 % of the largest starting value, usually after 5 to 12 iterations. Light soft bodies in the water need more. The limit of 24 then leaves an error of a few percent, which the next step continues with.

### 5.5 Velocity outside of the water

Particles near the surface also read faces without water. The velocity is continued over three layers of cells, each the average of its known neighbors. This includes the places behind the glass.

### 5.6 Keeping the volume

Small errors let particles drift together, and the water seems to shrink. The second linear system repairs that (Kugelstadt et al. 2019). It has the same matrix without the bodies. On the right side is the error of the density instead of the divergence, and the result is a displacement $\delta$, not a velocity, so it adds no energy:

$$L\,\psi=\tfrac12\,\mathrm{clamp}(\varphi-1,\,-\tfrac12,\,\tfrac12),\qquad \delta_f=\theta_f^{-1}(\psi_l-\psi_u)$$

At the surface only too high densities count, otherwise the surface would contract. At most 12 iterations with an error of 5 % are enough.

### 5.7 Grid to particles

$$v_p=\sum_iw_{ip}\,u_i,\qquad c_{p,a}=\sum_i\nabla w_{ip}\,u_{i,a}$$

$$x_p\leftarrow x_p+\Delta t\Big(v_p+\frac{\Delta t}{2}\,c_p\,v_p\Big)+\delta(x_p)$$

The bracket is the velocity in the middle of the way. Particles inside of a body are put back to its surface and lose the part of their velocity that points into it. Speeds are limited to 14 m/s, about one cell per step.

At the start of each step, the particles are sorted by cell (counting sort). Neighbors in space are then neighbors in memory.

### 5.8 Drawing

1. Each particle is drawn as a ball. Only the distance to the camera is kept. Balls end at the glass.
2. The distances are smoothed, in $x$ and then in $y$, twice. With Gaussian weights $w$, a value that is much closer than the center is limited to a small step, and a value that is much further away is left out together with the one on the opposite side (narrow-range filter). So the balls melt into a surface, but the edges between near and far water stay sharp.
3. Normals come from the differences of the smoothed positions.
4. A second pass adds up the length $\ell$ of the way through all balls, scaled so that they have the volume of the water.
5. The colors are combined. What is behind the water is shifted by refraction (index 1.33) and loses red first (Beer-Lambert). Reflection grows at flat angles (Schlick, with exponent 4 instead of 5 for a clearer surface):

$$C=\underbrace{C_{\text{behind}}\;e^{-\sigma\ell}+C_{\text{deep}}\,(1-e^{-0.38\,\ell})}_{\text{refracted}}\cdot(1-R)+C_{\text{sky}}\,R$$

$$\sigma=(0.62,\,0.17,\,0.10)\ \text{m}^{-1},\qquad R=0.02+0.98\,(1-\cos\vartheta)^4$$

Two things are only for the look and not simulated: the small ripples on the surface, and the foam, which appears on particles where the velocity changes strongly in space.

**Particle view.** With "Show water particles" (key P), steps 1 to 5 are skipped and the particles themselves are drawn as balls with a radius of 4.5 cm. All of them have this size, it is not the volume they stand for. The color shows the speed: dark blue at rest, cyan at 2 m/s, white from 6 m/s. The simulation is the same in both views.

## 6. How well it matches reality

`tests/all.sh` compares the simulation with known results. A selection:

| Test | Expected | Simulated |
|---|---|---|
| Sliding box with friction, distance | 2.15 m | 2.06 m |
| Elastic hit of two balls, momentum and energy left | 100 % | 101 %, 96 % |
| Spinning plate, direction of the angular momentum | constant | turns by less than 0.001° |
| Pyramid after 10 s | does not move | 17 mm, then at rest |
| 60 times heavier ball on a chain, largest gap | 0 | 17 mm |
| Hanging soft block, stretch compared to theory | 1 | 0.99 and 1.03 |
| Plate on a soft block, compression compared to theory | 1 | 1.03 |
| Resting water, fastest particle | 0 | 0.01 m/s |
| Dam break after 12 s, volume | 100 % | 103 % |
| Floating box with density 0.6, part under water | 0.6 | 0.55 |
| Floating box with density 0.3, part under water | 0.3 | 0.28 |

### Speed

Time per step in Node.js on a Ryzen 5 PRO 6650U (laptop) while other programs were running. 95 % of the steps were faster than this. A step may take 16.7 ms.

| Scene | Contents | ms |
|---|---|---|
| Pyramid | 71 bodies | 1.4 |
| Shape rain | 185 bodies | 3.3 |
| Rings and blocks | 29 bodies, 882 soft vertices | 6.5 |
| Dam break | 45 bodies, 34 944 particles | 11.9 |
| Float or sink | 18 bodies, 37 632 particles | 10.9 |
| Jelly pool | 7 bodies, 479 soft vertices, 37 632 particles | 13.9 |

Preparing the picture takes up to about 1 ms more. The time of the graphics card was not measured. `node tests/time.mjs` repeats the measurement.

## 7. Limits

- With the hose, the tank can be filled up to 56 000 particles. Slower computers then switch to slow motion. At the limit, the hose takes particles from other places.
- The water cannot see details smaller than a cell (23 cm). Water flows around thin plates less exactly, and it can leak through them.
- Air is empty space. Bubbles have no pressure and collapse, and there is no surface tension.
- Soft bodies do not collide with themselves, and edges of soft bodies do not collide with edges.
- Very light bodies under very heavy ones, or long chains, need more iterations. The number can be changed in the settings.
- Implicit Euler brakes fast rotation and swinging a little.

## 8. Sources

- C. Giles, E. Diaz, C. Yuksel: *Augmented Vertex Block Descent.* ACM Transactions on Graphics (SIGGRAPH), 2025.
- A. H. Chen, Z. Liu, Y. Yang, C. Yuksel: *Vertex Block Descent.* ACM Transactions on Graphics (SIGGRAPH), 2024.
- B. Smith, F. de Goes, T. Kim: *Stable Neo-Hookean Flesh Simulation.* ACM Transactions on Graphics, 2018.
- M. Macklin, M. Müller: *A Constraint-based Formulation of Stable Neo-Hookean Materials.* Motion, Interaction and Games, 2021.
- M. Müller, B. Heidelberger, M. Hennix, J. Ratcliff: *Position Based Dynamics.* 2007. (inner friction)
- C. Jiang, C. Schroeder, A. Selle, J. Teran, A. Stomakhin: *The Affine Particle-In-Cell Method.* ACM Transactions on Graphics (SIGGRAPH), 2015.
- C. Batty, F. Bertails, R. Bridson: *A Fast Variational Framework for Accurate Solid-Fluid Coupling.* ACM Transactions on Graphics (SIGGRAPH), 2007.
- F. Gibou, R. Fedkiw, L.-T. Cheng, M. Kang: *A Second-Order-Accurate Symmetric Discretization of the Poisson Equation on Irregular Domains.* Journal of Computational Physics, 2002. (ghost fluid surface)
- T. Kugelstadt, A. Longva, N. Thuerey, J. Bender: *Implicit Density Projection for Volume Conserving Liquids.* IEEE Transactions on Visualization and Computer Graphics, 2019.
- R. Bridson: *Fluid Simulation for Computer Graphics.* 2nd edition, 2015. (grid, preconditioner)
- W. van der Laan, S. Green, M. Sainz: *Screen Space Fluid Rendering with Curvature Flow.* I3D, 2009.
- N. Truong, C. Yuksel: *A Narrow-Range Filter for Screen-Space Fluid Rendering.* I3D, 2018.
- A. Vlachos, J. Peters, C. Boyd, J. Mitchell: *Curved PN Triangles.* I3D, 2001.
- C. Ericson: *Real-Time Collision Detection.* 2005. (separating axes, closest points)
