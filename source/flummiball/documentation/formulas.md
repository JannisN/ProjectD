# The formulas behind the sounds

This is the mathematical side of [sound.md](sound.md): what exactly the browser calculates for each of the 18 effects. The last chapter explains the pictures "frequencies over time" in [sound.html](sound.html).

$t$ is the time in seconds since the start of the effect, frequencies are in hertz. $v$ (volume) and $p$ (pitch) are the numbers the game sends along.

## Building blocks

### Envelope

Up in a straight line within $a$ seconds, then down exponentially until $d$. $V$ is the highest volume. If nothing else is given, $a = 0.005$.

$$E(t;\,V,d)=\begin{cases}V\,\dfrac{t}{a} & 0\le t<a\\[2ex] V\left(\dfrac{0.0008}{V}\right)^{\frac{t-a}{d-a}} & a\le t\le d\\[2ex] 0 & \text{otherwise}\end{cases}$$

(The code stops the source 0.02 s after $d$. Until then the volume stays at an inaudible 0.0008.)

### Gliding frequency

From $f_0$ to $f_1$, with the same *ratio* in every time span, so that it sounds like an even glide:

$$f(t)=f_0\left(\frac{f_1}{f_0}\right)^{t/d}$$

An oscillator needs the angle it has turned so far. That is not $2\pi f(t)\,t$, but the integral of the frequency:

$$\varphi(t)=2\pi\int_0^t f(\tau)\,d\tau=\frac{2\pi f_0\,d}{\ln(f_1/f_0)}\left[\left(\frac{f_1}{f_0}\right)^{t/d}-1\right],\qquad \varphi(t)=2\pi f_0 t\ \text{ if } f_0=f_1$$

### Wave shapes

All of them are sums of sines:

$$\begin{aligned}
\sin&: && \sin\varphi\\
\mathrm{tri}(\varphi)&=\frac{8}{\pi^2}\sum_{k=0}^{\infty}\frac{(-1)^k}{(2k+1)^2}\sin\big((2k+1)\varphi\big)\\
\mathrm{sq}(\varphi)&=\frac{4}{\pi}\sum_{k=0}^{\infty}\frac{1}{2k+1}\sin\big((2k+1)\varphi\big)\\
\mathrm{saw}(\varphi)&=\frac{2}{\pi}\sum_{n=1}^{\infty}\frac{(-1)^{n+1}}{n}\sin(n\varphi)
\end{aligned}$$

The browser ends the sums before half the sample rate, because higher frequencies cannot be represented, and scales the result to a maximum of 1.

### Tone $T$

$$T_w(t;\ f_0\to f_1,\ V,\ d)=E(t;V,d)\cdot w\big(\varphi(t)\big),\qquad w\in\{\sin,\mathrm{tri},\mathrm{sq},\mathrm{saw}\}$$

With only one frequency the tone does not glide.

### Bell $B$

Two sines, the upper one shorter and quieter:

$$B_f^V(t)=T_{\sin}(t;\ f,\ V,\ 0.7)+T_{\sin}(t;\ 2.76f,\ 0.35V,\ 0.3)$$

### Filtered noise $N$

The raw material $r[n]$ is a list of random numbers, evenly distributed in $[-1,1]$, one per sample ($f_s$ samples per second). The band-pass filter calculates every new value from the last ones:

$$y[n]=\frac{\alpha\,\big(r[n]-r[n-2]\big)+2\cos(\omega)\,y[n-1]-(1-\alpha)\,y[n-2]}{1+\alpha},\qquad \omega=\frac{2\pi f_c}{f_s},\quad \alpha=\frac{\sin\omega}{2Q}$$

The center $f_c$ glides like the frequency above, $f_c(t)=f_0(f_1/f_0)^{t/d}$. For a fixed center the filter lets a frequency $f$ through with approximately this strength:

$$|H(f)|\approx\frac{1}{\sqrt{1+Q^2\left(\dfrac{f}{f_c}-\dfrac{f_c}{f}\right)^2}}$$

The effect uses $Q=1$:

$$N(t;\ f_0\to f_1,\ V,\ d)=E(t;V,d)\cdot y(t)$$

Noise has no exact formula for its values, they are different every time. Only its statistics are fixed.

### What reaches the speakers

$$\text{output}(t)=C\Big(0.5\sum_{\text{active sounds}}x(t)\Big)$$

$C$ is the compressor. It weakens loud passages, depending on what was heard shortly before. The formulas below are the $x(t)$ in front of it.

## The 18 effects

### 1. Countdown

$$x(t)=T_{\mathrm{sq}}(t;\ 330p,\ 0.16v,\ 0.22)$$

The game sends $v=1$; $p=1$ for “Ready” and “Set”, $p=2$ for “Go!”.

### 2. Jump

$$x(t)=T_{\sin}(t;\ 190p\to 420p,\ 0.6v,\ 0.14)$$

The game sends $v=0.5$, $p$ random in $[0.95, 1.05]$.

### 3. Bounce

$$\begin{aligned}x(t)={}&T_{\sin}(t;\ 210p\to 70p,\ 0.9v,\ 0.16)\\+\ &N(t;\ 900\to 300,\ 0.5v,\ 0.06)\end{aligned}$$

The game sends $v=\mathrm{clamp}(u/14,\,0.05,\,1)$ for an impact with speed $u$, $p$ random in $[0.9, 1.1]$.

### 4. Rubber

$$\begin{aligned}x(t)={}&T_{\mathrm{tri}}(t;\ 120p\to 520p,\ 0.8,\ 0.3)\\+\ &T_{\sin}(t-0.04;\ 240p\to 900p,\ 0.3,\ 0.25)\end{aligned}$$

$v$ is not used, the game sends $p$ random in $[0.9, 1.1]$.

### 5. Gem

$$\begin{aligned}x(t)={}&B_{880p}^{0.3v}(t)\\+\ &B_{1320p}^{0.2v}(t-0.07)\end{aligned}$$

The game sends $v=0.8$, $p=1+0.06\,n$ for the $n$-th gem.

### 6. All gems

$$x(t)=\sum_{i=0}^{4} B_{f_i}^{0.25v}(t-0.08\,i),\qquad f=(660,\,880,\,1109,\,1320,\,1760)$$

The game sends $v=1$.

### 7. Pick up item

$$\begin{aligned}x(t)={}&T_{\mathrm{tri}}(t;\ 440\to 660,\ 0.4v,\ 0.12)\\+\ &T_{\mathrm{tri}}(t-0.09;\ 660\to 990,\ 0.4v,\ 0.2)\end{aligned}$$

The game sends $v=0.8$.

### 8. Super Jump

$$\begin{aligned}x(t)={}&T_{\mathrm{saw}}(t;\ 160\to 1100,\ 0.2v,\ 0.45)\\+\ &N(t;\ 500\to 4000,\ 0.6v,\ 0.5)\end{aligned}$$

The game sends $v=1$.

### 9. Super Speed

$$\begin{aligned}x(t)={}&N(t;\ 300\to 5000,\ v,\ 0.7)\\+\ &T_{\mathrm{saw}}(t;\ 90\to 380,\ 0.25v,\ 0.6)\end{aligned}$$

The game sends $v=1$.

### 10. Switch on

$$\begin{aligned}x(t)={}&T_{\mathrm{tri}}(t;\ 330\to 660,\ 0.4v,\ 0.3)\\+\ &T_{\mathrm{tri}}(t-0.08;\ 495\to 990,\ 0.3v,\ 0.3)\end{aligned}$$

The game sends $v=1$.

### 11. Time Travel

$$x(t)=\sum_{i=0}^{5} T_{\mathrm{sq}}(t-0.09\,i;\ f_i,\ 0.08v,\ 0.05)+B_{1500}^{0.2v}(t-0.55),\qquad f_i=\begin{cases}900 & i\text{ even}\\1200 & i\text{ odd}\end{cases}$$

The game sends $v=1$.

### 12. Gravity arrow

$$\begin{aligned}x(t)={}&T_{\sin}(t;\ 700\to 120,\ 0.5v,\ 0.6,\,a{=}0.05)\\+\ &T_{\sin}(t-0.1;\ 120\to 700,\ 0.3v,\ 0.6,\,a{=}0.05)\end{aligned}$$

The game sends $v=1$.

### 13. Bumper

$$\begin{aligned}x(t)={}&T_{\mathrm{sq}}(t;\ 520p\to 260p,\ 0.25v,\ 0.12)\\+\ &B_{1040p}^{0.25v}(t)\end{aligned}$$

The game sends $v=0.8$, $p$ random in $[0.95, 1.1]$.

### 14. Explosion

$$\begin{aligned}x(t)={}&N(t;\ 700\to 60,\ 2.5v,\ 0.9)\\+\ &T_{\sin}(t;\ 120\to 35,\ v,\ 0.6)\end{aligned}$$

The game sends $v=1$.

### 15. Trapdoor

$$\begin{aligned}x(t)={}&T_{\mathrm{sq}}(t;\ 95\to 70,\ 0.3v,\ 0.1)\\+\ &T_{\mathrm{sq}}(t-0.12;\ 85\to 60,\ 0.3v,\ 0.1)\end{aligned}$$

The game sends $v=0.6$.

### 16. Gems missing

$$\begin{aligned}x(t)={}&T_{\mathrm{sq}}(t;\ 220,\ 0.18v,\ 0.12)\\+\ &T_{\mathrm{sq}}(t-0.14;\ 165,\ 0.18v,\ 0.25)\end{aligned}$$

The game sends $v=0.8$.

### 17. Finish

$$x(t)=\sum_{i=0}^{6} T_{\mathrm{tri}}(t-0.11\,i;\ f_i,\ 0.35v,\ d_i),\qquad f=(523,\,659,\,784,\,1047,\,784,\,1047,\,1319),\quad d_i=\begin{cases}0.2 & i<6\\0.9 & i=6\end{cases}$$

The game sends $v=1$.

### 18. Out of bounds

$$\begin{aligned}x(t)={}&T_{\mathrm{tri}}(t;\ 520\to 90,\ 0.5v,\ 0.9)\\+\ &T_{\mathrm{tri}}(t-0.08;\ 390\to 65,\ 0.4v,\ 0.9)\end{aligned}$$

The game sends $v=0.9$.

## Rolling

Noise that never ends, controlled by the rotation speed $s$ of the ball (angular velocity times radius):

$$x(t)=g(t)\cdot y(t),\qquad Q=1.2$$

The volume $g$ and the filter center $f_c$ have goals that depend on the speed:

$$g^*(s)=0.28\,\min\!\left(\frac{s}{15},\,1.4\right),\qquad f_c^*(s)=90+38\,s$$

They approach these goals with a time constant of $\tau=0.04$ s, which avoids crackling:

$$\frac{dg}{dt}=\frac{g^*-g}{\tau},\qquad \frac{df_c}{dt}=\frac{f_c^*-f_c}{\tau}$$

## How can there be "frequencies over time"?

The Fourier transform of a whole sound is

$$X(f)=\int_{-\infty}^{\infty}x(t)\,e^{-2\pi i f t}\,dt$$

The time $t$ is integrated away. Every frequency gets one complex number, valid for the entire sound. So a plot of its amplitudes over time would only contain horizontal lines. The pictures must show something else.

### Where the time is hidden

Nothing is lost: the inverse transform restores $x(t)$ exactly. The information about *when* is in the phases of $X(f)$. Take the jump, which glides up, and play it backwards. For a real sound, reversing gives

$$\mathcal{F}\{x(-t)\}(f)=X(-f)=\overline{X(f)}\quad\Rightarrow\quad\text{exactly the same } |X(f)|$$

One glides up, the other down, but their amplitudes are identical. Only the phases differ. They let the constant sines add up at some moments and cancel out at others.

### Looking through a window

The pictures use the **short-time Fourier transform**. Before transforming, the sound is multiplied by a window $w$ that is zero except around the moment $t$:

$$S(t,f)=\int_{-\infty}^{\infty}x(\tau)\,w(\tau-t)\,e^{-2\pi i f\tau}\,d\tau$$

Then the window moves on and the calculation starts again. This is a *different* Fourier transform for every $t$. Within each one the amplitudes are constant, as they should be, but they may change from one window to the next. The picture (a *spectrogram*) shows $|S(t,f)|$: a column is one transform, the color its amplitudes.

So a point of the picture does not mean "frequency $f$ has this amplitude at the instant $t$". It means:

> This is how strongly the piece of the sound around $t$ resembles an oscillation with the frequency $f$.

Mathematically it is the inner product of the sound with a short wave packet $w(\tau-t)\,e^{2\pi i f\tau}$, which is located in time *and* frequency.

### The way back: the inverse

For a fixed $t$, $S(t,f)$ is an ordinary Fourier transform, the one of the piece $x(\tau)\,w(\tau-t)$. The ordinary inverse returns this piece:

$$\int_{-\infty}^{\infty}S(t,f)\,e^{2\pi i f\tau}\,df=x(\tau)\,w(\tau-t)$$

Now the window has to be removed. Multiply by $w(\tau-t)$ once more and add up the pieces of all moments $t$. The sound $x(\tau)$ does not depend on $t$ and can be moved in front of the integral:

$$\int_{-\infty}^{\infty}x(\tau)\,w(\tau-t)^2\,dt=x(\tau)\int_{-\infty}^{\infty}w(u)^2\,du=x(\tau)\,\lVert w\rVert^2$$

Together this is the **inverse short-time Fourier transform**, for a real window that is not zero everywhere:

$$\boxed{\,x(\tau)=\frac{1}{\lVert w\rVert^2}\int_{-\infty}^{\infty}\int_{-\infty}^{\infty}S(t,f)\,w(\tau-t)\,e^{2\pi i f\tau}\,df\,dt\,},\qquad \lVert w\rVert^2=\int_{-\infty}^{\infty}w(u)^2\,du$$

In words: the sound is a sum of the wave packets $w(\tau-t)\,e^{2\pi i f\tau}$, and $S(t,f)$ says how much of each is needed. These are the same packets the sound was compared with before.

A computer has samples $x[n]$ and moves the window in steps of $H$ samples. With $N$ frequencies and a window of at most $N$ samples:

$$S[m,k]=\sum_{n}x[n]\,w[n-mH]\,e^{-2\pi i kn/N}$$

$$x[n]=\frac{\displaystyle\sum_{m}w[n-mH]\;\frac1N\sum_{k=0}^{N-1}S[m,k]\,e^{2\pi i kn/N}}{\displaystyle\sum_{m}w[n-mH]^2}$$

This is called *overlap-add*. It is exact as long as the denominator is never zero, so every sample has to be inside of at least one window.

**The picture alone is not enough.** The inverse needs the complex numbers $S(t,f)$, but the spectrogram only shows $\lvert S(t,f)\rvert$. The phases are missing again. With windows that overlap a lot they can be estimated, for example with the algorithm of Griffin and Lim, but that is a search and not a formula.

### The price: both cannot be sharp

A frequency is a repetition, and a repetition needs time. With $\sigma_t$ and $\sigma_f$ as the widths (standard deviations) of the energy of the wave packet:

$$\sigma_t\,\sigma_f\ge\frac{1}{4\pi}$$

A short window tells you when, but not exactly which frequency. A long window does the opposite. This is the same mathematics as Heisenberg's uncertainty principle.

In sound.html the window has 2048 samples at 44,100 Hz:

| | |
|---|---|
| shape | Hann: $w(\tau)=\tfrac12+\tfrac12\cos(2\pi\tau/D)$ for $\lvert\tau\rvert\le D/2$ |
| length $D$ | 2048 / 44,100 ≈ 46 ms |
| distance of the calculated frequencies | 44,100 / 2048 ≈ 21.5 Hz |
| width of the line of a pure tone | 4 / $D$ ≈ 86 Hz (between the first zeros) |
| windows per picture | 300, they overlap |
| color | logarithmic, from the strongest value down to 55 dB below it |

You can see the consequences: a pure tone is a band and not a thin line, and the band looks wider for low tones, because the frequency axis is logarithmic. The bounce is blurred in time, since its noise lasts 60 ms, hardly longer than the window.

### A second meaning: instantaneous frequency

For the tones in this game we do not even need a transform, because we know their formula. The derivative of the angle is the frequency at an instant:

$$f(t)=\frac{1}{2\pi}\frac{d\varphi}{dt}$$

For a glide this is precisely $f_0(f_1/f_0)^{t/d}$. The bright line in the picture follows this curve. It works for one oscillation with a known angle. For a mixture or for noise there is no single such frequency, and the spectrogram is the useful tool.
