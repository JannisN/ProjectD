# How the sounds of Flummiball are made

Flummiball has 18 sound effects and a rolling noise, but not a single audio file. Every sound is calculated by the browser at the moment it is needed. This text explains how, starting from zero. You need a little JavaScript, but no knowledge of audio.

Prefer to see and hear it? Open [sound.html](sound.html) in a browser, it shows the same ideas with plots you can play with.
The exact formula of every sound is in [formulas.md](formulas.md).

All the code is in the sound section of [index.html](../index.html). The game itself decides *when* something is heard, in [game.d](../game.d).

## Try it while you read

1. Open `index.html`, start a level and press Esc. (Browsers only allow sound after a click, so you have to start a level first.)
2. Open the developer console (F12).
3. Type this:

```js
tone("sine", 440, 440, 0.5, 1)
```

You should hear a plain tone for one second. The arguments are: wave shape, start frequency, end frequency, volume, duration in seconds. All the examples below work the same way.

## 1. What a sound is

Sound is air pressure that goes up and down. Three properties are enough to get started:

| What you hear | What it is |
|---|---|
| pitch | how often the pressure repeats per second (frequency, in hertz) |
| loudness | how far it swings (amplitude) |
| timbre, the "color" | the shape of the swing |

Doubling the frequency raises the pitch by one octave. The countdown uses this: "Ready" and "Set" are 330 Hz, "Go!" is 660 Hz. It is the same note, only higher, so it sounds related but more urgent.

Compare the wave shapes:

```js
tone("sine", 330, 330, 0.4, 0.6)      // soft, round
tone("triangle", 330, 330, 0.4, 0.6)  // a bit brighter
tone("square", 330, 330, 0.15, 0.6)   // hollow, like an old game console
tone("sawtooth", 330, 330, 0.15, 0.6) // sharp, buzzing
```

The last three contain additional higher frequencies, called overtones. That is why they seem louder, and why they get a smaller volume here.

## 2. Connecting boxes: the Web Audio API

The browser offers small building blocks that are connected like the devices of a music studio. One tone in Flummiball takes this path:

```
oscillator ──> gain (envelope) ──> output (sound on / off) ──> compressor ──> speakers
 makes the      shapes the          volume of                  tames peaks if
 wave           volume over time    everything                 many sounds overlap
```

The compressor matters when a mine explodes while you hit a bumper. Without it, the added waves could exceed the maximum and crackle.

## 3. The envelope: why a sound needs a shape

A tone that is simply switched on and off sounds like a test signal and often clicks, because the wave is cut off in the middle. Real objects behave differently: when something is hit, it is loud at once and then fades. This course of the volume is called the *envelope*:

```
volume
  │ /\
  │/  \__
  │      \____
  │           \________
  └────────────────────── time
   5 ms     fading out
```

In code:

```js
gain.gain.setValueAtTime(0, start);
gain.gain.linearRampToValueAtTime(volume, start + attack);              // up, 5 ms
gain.gain.exponentialRampToValueAtTime(0.0008, start + duration);       // down
```

Two details:

- **The way down is exponential**, which means it loses the same *fraction* in every time span. Vibrating objects roughly do that, and our hearing also works with ratios.
- **It ends at 0.0008 and not at 0**, because an exponential curve never reaches zero. The API refuses 0. The rest is too quiet to notice.

## 4. Gliding pitch: movement you can hear

This is the most useful trick for games. A rising pitch suggests "up" or "good", a falling one "down" or "bad":

```js
tone("sine", 190, 420, 0.6, 0.14)     // jump: up
tone("triangle", 520, 90, 0.5, 0.9)   // out of bounds: falls down
```

The two sounds use the same function, only the numbers differ. The direction alone tells the story.

## 5. Noise: everything that has no pitch

Wind, explosions and friction have no clear pitch. Their raw material is *noise*, which is just random numbers:

```js
for (let i = 0; i < data.length; i++) data[i] = Math.random() * 2 - 1;
```

Raw noise sounds like a badly tuned radio. A *band-pass filter* turns it into something useful: it lets the frequencies around a chosen value through and weakens the others. If that value moves, the noise seems to move as well. The function `hiss` does this. Its arguments are start frequency, end frequency, volume and duration:

```js
hiss(300, 5000, 1, 0.7)    // whoosh, part of Super Speed
hiss(700, 60, 2.5, 0.9)    // rumble, part of the explosion
```

## 6. Layering: building real effects

Most effects combine two or three simple parts, and each part has a job. The bounce of the ball:

```js
tone("sine", 210, 70, 0.9, 0.16);   // body: the dull "bomp" of a round object
hiss(900, 300, 0.5, 0.06);          // contact: the very short slap on the floor
```

Listen to the lines separately, then paste both at once. Neither is convincing alone. Together your brain hears one event.

The explosion works the same way: noise is the blast, a sine falling from 120 to 35 Hz is the pressure below it.

### A bell for the gems

```js
tone("sine", 880, 880, 0.3, 0.7);
tone("sine", 880 * 2.76, 880 * 2.76, 0.1, 0.3);
```

The strange number is the secret. The overtones of a string are whole multiples of its base frequency (2, 3, 4 ...). A metal bar vibrates differently, its second tone is at about 2.76 times the first. This "wrong" ratio is what makes us think of metal or glass. The higher part also fades faster, as it does in real metal. Replace 2.76 by 2 and the bell loses its sparkle.

## 7. A little music theory

Some sounds are short melodies. They call `tone` or `bell` several times with a growing delay.

| Sound | Notes | Effect |
|---|---|---|
| all gems | E, A, C♯, E, A, rising | A major chord, bright, "complete" |
| finish | C, E, G, C, G, C, E | C major chord as a small fanfare, the last note is held |
| "you need all the gems" | A, then the lower E | two low, falling square tones: "no" |

Notes of a major chord always fit together, so it is hard to go wrong with them. They are a good start if you want to invent a jingle.

## 8. Letting the game play the instrument

A file sounds the same every time. A calculated sound can react to the game, and this is the greatest advantage of the method. The game sends a volume `v` and a pitch `p` with every sound:

- **Bounce:** the harder the impact, the louder. The pitch varies randomly by up to 10 %, so that repeated bounces do not sound like a machine.
- **Gems:** every gem raises the pitch by another 6 % of the base value, at first about one semitone. You *hear* that you are getting closer to the goal.

```js
for (let i = 1; i <= 6; i++) setTimeout(() => sounds[4](0.8, 1 + i * 0.06), i * 300)
```

### Rolling: a sound that never stops

Rolling is not an event but a state. The noise therefore plays all the time in a loop, and the game only turns two knobs in every frame:

```js
volume    = Math.min(speed / 15, 1.4) * 0.28   // faster = louder, up to a limit
frequency = 90 + speed * 38                    // faster = brighter
```

If the ball stands still or flies, the speed sent is 0 and the noise is silent. The values are not set abruptly but glide there within some hundredths of a second (`setTargetAtTime`). Jumps in the volume would be audible as crackling.

The speed is the one of the *rotation*. A ball that spins on ice without moving forward therefore makes noise, and that is a useful hint for the player.

## 9. Practical problems

- **Too many sounds at once.** The physics runs 240 times per second and can report several impacts within one frame. The same sound is therefore only played again after 40 ms.
- **No sound before a click.** Browsers forbid it. That is why the audio system is created when you press "Play" and not when the page loads.

## A recipe for your own effects

1. **Describe the event.** Is it hit, does it move, or is it a message to the player?
2. **Choose the material.** Noise for air and friction, sine for round and heavy, square for signals, bell for metal and glass.
3. **Choose a direction.** Up for good or upwards, down for bad or downwards.
4. **Choose the length.** Things that happen often should be short, 0.05 to 0.2 s. Rare rewards may take a second.
5. **Add a second layer** if something is missing, usually a short noise at the start or a low tone below it.
6. **Listen and change one number at a time.** Synthesis is mostly patient trying.

The numbers in Flummiball were chosen with these rules and have not been fine-tuned by ear. If something sounds wrong to you, trust your ears and change it.

## Exercises

1. Make the bounce sound like a heavy bowling ball. *Hint: which part is the body, and what does "heavy" mean for its frequency?*
2. Turn the explosion into a distant explosion. *Hint: air swallows high frequencies first.*
3. Build a laser with a single call of `tone`.
4. Add a sound of your own to the game:
   - add a name at the end of `enum Sound` in [platform.d](../platform.d)
   - add a function at the end of the list `sounds` in [index.html](../index.html), the order has to be the same
   - call `playSound(Sound.yourName, 1, 1)` in [game.d](../game.d) and run `compile.sh`

<details>
<summary>Possible solutions</summary>

1. `tone("sine", 110, 40, 1, 0.3); hiss(400, 150, 0.5, 0.08)` — lower and longer.
2. `hiss(200, 50, 1, 1.6); tone("sine", 70, 30, 0.5, 1.2)` — no high parts, quieter, longer.
3. `tone("sawtooth", 1800, 200, 0.2, 0.2)` — falls quickly from very high.

</details>
