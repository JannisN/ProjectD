# The network protocol

Version **13** (`protocolVersion` in `protocol.d`). Client and server must have the same version.

The server decides everything about the world. A client sends what the player *wants* to do, and draws what the server says. The only thing
that the server takes from the client almost unchecked is the position of its player.

## 1. Transport

One TCP connection per player, IPv4, port 25565 (`MC_PORT`). TCP delivers everything complete and in order, so the messages need no
numbers, confirmations or repetition. The algorithm of Nagle is turned off (`TCP_NODELAY`), it would hold back small messages.

The sockets do not block. Messages are collected in a buffer and sent together, by the server once per tick, by the client once per frame.
Nothing is encrypted and nobody has to prove who they are: **whoever uses a name gets the inventory that is stored for it**. The server should only be
reachable by people one trusts.

### Frames

TCP is a stream of bytes without borders, so every message starts with its length:

| bytes | type | content |
|---|---|---|
| 0 to 3 | u32 | $n$: length of what follows, including the type |
| 4 | u8 | type of the message |
| 5 to $3+n$ | | $n-1$ bytes of content |

$1\le n\le 2^{20}$. A connection with another length is closed, as well as one with more than 4 MiB of unread data. Unknown types are
ignored, messages that are too short too.

### Types

Everything is little endian: $x=\sum_{i=0}^{3} b_i\,2^{8i}$.

| name | |
|---|---|
| u8, u16, u32 | unsigned integers |
| i32 | signed, two's complement |
| f32 | IEEE 754, the bits sent as u32 |
| string | u8 length (at most 255), then the characters (ASCII) |

Example, "hit the entity 7": `05 00 00 00 | 07 | 07 00 00 00` (length 5, type 7, id 7).

## 2. A connection

```
client                                    server
  | hello (version, name)                   |
  |---------------------------------------->|  another version: disconnect (reason)
  |            welcome (id, seed, spawn...) |
  |<----------------------------------------|
  |   [teleport], gameMode, entitySpawn...  |  teleport: a survival player continues where they were
  |<----------------------------------------|
  |     playerJoin + playerPos of the rest  |
  |<----------------------------------------|
  | viewDistance                            |
  |---------------------------------------->|
  |                    chunk, chunk, ...    |  at most 4 per tick, nearest first
  |<----------------------------------------|
  | position (20 per second), actions       |  <->  updates
```

A connection that has not said hello after 10 seconds is closed. There are at most 16 players.

## 3. Messages from the client

| no. | name | content | meaning |
|---|---|---|---|
| 1 | hello | u32 version, string name | first message |
| 2 | position | f32 x, y, z, yaw, pitch | feet of the player and where they look |
| 3 | setBlock | i32 x, y, z, u8 block | place or (air) break |
| 4 | interact | i32 x, y, z | right click on a lever, door, bed or treasure chest |
| 5 | chat | string | with `/` in front a command |
| 6 | viewDistance | u8 | radius in chunks, 2 to 16 |
| 7 | hitEntity | u32 id | |
| 8 | interactEntity | u32 id | sit down in a minecart, 0: get out |
| 9 | steer | f32 forward | $-1..1$, the rider pushes |
| 10 | selectSlot | u8 slot, u8 item | which slot of the hotbar is in the hand, 0 to 8. The item only counts in the creative mode, where the server does not know the hotbar |
| 11 | useItem | u8 item, i32 x, y, z | right click with an item, see below |
| 12 | startBreak | i32 x, y, z | survival mode: begin to break this block |
| 13 | moveSlot | u8 from, u8 to, u8 one | 1: only a single piece |
| 14 | craft | u8 recipe | index into `recipes` in `items.d` |
| 15 | dropItem | u8 slot, u8 all | |
| 16 | respawn | | after dying |
| 17 | shoot | u8 item, u8 aimed, f32 x, y, z | one shot in this direction (length 1). aimed 1: through the sights, scatters less |
| 18 | reload | | the gun in the hand |

What `useItem` does depends on the item. In the survival mode it has to be the one in the hand.

| item | effect | position |
|---|---|---|
| food | is eaten | unused |
| minecart | is put onto the rail | the rail |
| bucket | takes the water or lava, or pours it out | that block |
| bow | shoots an arrow where the last `position` message looked, so the client sends one just before. At most one every 0.7 s | unused |
| armor | is put on, what was worn goes into the hand | unused |
| hoe | grass or earth becomes farmland | the ground |
| seeds | are sown | the farmland |
| bone | makes wheat or a sapling grow | the plant |

`moveSlot` counts the armor as slot 36, which takes nothing but armor.

## 4. Messages from the server

| no. | name | content | meaning |
|---|---|---|---|
| 32 | welcome | u32 id, u32 seed, f32 x, y, z, f32 time | spawn point, seconds of the world clock |
| 33 | chunk | i32 cx, cz, compressed blocks | see section 5 |
| 34 | blockUpdate | i32 x, y, z, u8 block | |
| 35 | playerJoin | u32 id, string name | |
| 36 | playerLeave | u32 id | |
| 37 | playerPos | u32 id, f32 x, y, z, yaw, pitch | every tick, for every other player |
| 38 | disconnect | string reason | |
| 39 | timeUpdate | f32 time | every 2 seconds |
| 40 | chatMessage | string | one line |
| 41 | teleport | f32 x, y, z | the client has to put its player there |
| 42 | explosion | f32 x, y, z | particles, players are thrown back |
| 43 | entitySpawn | u32 id, u8 kind, u32 look, f32 x, y, z, yaw | kind: `EntityKind` in `entity.d`, arrows are entities too. `look`: colors, or `item + 256 count` |
| 44 | entityMove | u32 id, f32 x, y, z, yaw | only those that moved |
| 45 | entityRemove | u32 id, u8 reason | 0 vanished, 1 died, 2 collected |
| 46 | mount | u32 id | the minecart in which the player sits, 0: none |
| 47 | gameMode | u8 | 0 creative, 1 survival |
| 48 | health | u8 health, food, air | 0 to 20, 0 to 20, 0 to 10. Health 0: dead |
| 49 | inventory | 37 times u8 item, count, wear | the first 9 are the hotbar, the last one is the armor |
| 50 | knock | f32 dx, dy, dz | speed to add to the player |
| 51 | entityHurt | u32 id | is drawn red for a moment |
| 52 | shot | u32 player, u8 item, u8 $n$, $n$ times (f32 x, y, z, u8 hit) | where the bullets ended. hit: 0 nothing, 1 block, 2 body, 3 head |
| 53 | held | u32 player, u8 item | what another player has in the hand, 0: nothing |

Numbers of blocks are positions in `Block` (`world.d`), numbers from 200 on are other items (`items.d`). Both are also stored in files, so
new ones go at the end.

## 5. Chunks

A chunk has $16\times64\times16 = 16384$ blocks, one byte each. The block at the world position $(x,y,z)$ is in the chunk
$(c_x,c_z)=(\lfloor x/16\rfloor,\lfloor z/16\rfloor)$ at the index

$$
i = l_x+16\,(l_z+16\,y),\qquad l_x = x-16c_x,\quad l_z=z-16c_z
$$

so horizontal layers are stored one after another from the bottom to the top. Layers mostly consist of the same block (stone, air), which suits
**run length encoding**: a list of (u16 count, u8 block) until 16384 blocks are reached. With $r$ runs the size is

$$
S = 3r\ \text{bytes},\qquad 3\le S\le 49152 \qquad\text{(uncompressed: 16384)}
$$

It pays off if the runs are longer than 3 blocks on average. The worst case, alternating blocks everywhere, still fits into a message. The
receiver rejects runs of length 0, runs beyond the end, and unknown blocks.

### Which chunks

The server remembers which chunks a client has. In each tick it looks at growing squares around the player and sends up to 4 that are missing. For a
render distance $d$ these are $(2d+1)^2$ chunks, and at 20 ticks per second loading takes

$$
T = \frac{(2d+1)^2}{4\cdot 20}\ \text{s}\qquad (d=6:\ 2.1\,\text{s},\quad d=16:\ 13.6\,\text{s})
$$

After that only blockUpdate is sent, for the whole world and not only the part that a client sees.

## 6. Timing

The server calculates in steps of $\Delta t=1/20$ s: entities and survival rules in each one, redstone, falling sand and fuses in every second one.

**How much is sent.** A playerPos message has $4+1+24=29$ bytes, an entityMove message $4+1+20=25$ bytes. For $n$ players and $m$ moving entities the server sends per second

$$
B = 20\,n\,\big(29\,(n-1)+25\,m\big)\ \text{bytes}
$$

For 4 players and 40 entities that is about 87 kB/s, or 22 kB/s for each. The positions grow with the square of the number of players.

**Smooth movement.** 20 positions per second would look jerky. The client lets every entity follow its last known
position $x^*$ with

$$
x \leftarrow x + \min(12\,\Delta t_f,\,1)\,(x^*-x)
$$

per frame of the length $\Delta t_f$. The distance shrinks like $e^{-12t}$, half of it is gone after 58 ms. So entities are drawn a bit late but
without jumps. Angles take the shorter way, $\operatorname{atan2}(\sin\delta,\cos\delta)$.

**Time.** The client counts on by itself and is corrected every 2 seconds.

## 7. Prediction and correction

Waiting for the answer of the server would make every click feel slow. So the client **shows its own changes at once**: setBlock changes its world, moveSlot its inventory.
The server checks the request and
- if it is allowed, tells *everybody*, including the sender, what changed. This may be more than was asked for: the second half of a door, a rail that turns
- if not, it sends the sender what is really there, and the prediction is undone. In the survival mode the inventory follows as well

There are no numbers that connect a request with its answer. TCP keeps the order, so the last word is always the state of the server.

## 8. What the server checks

| | rule |
|---|---|
| position | finite, within $10^6$ blocks (height $10^3$). Ignored while riding or dead. Speed and walls are **not** checked |
| setBlock, interact | at most 10 blocks from the eyes, $\lVert B+\tfrac12-E\rVert\le10$ with $E$ 1.62 blocks above the feet |
| setBlock | no states that only the server creates (extended pistons, upper halves of doors, lit tnt, powered rails, heads of beds, wheat that has grown); torches, rails and plants need the right ground |
| hitEntity | at most 8 blocks, each entity at most every 0.3 s |
| interactEntity | at most 6 blocks, the cart is empty |
| survival: placing | the block is the item in the hand, and is used up |
| survival: breaking | startBreak came first, and enough time has passed, see below |
| survival: crafting | all ingredients are there, and the crafting table or furnace is near (5 blocks) |

**Breaking takes time.** With the hardness $H$ of the block and the speed $v$ of the tool (1 without the right one, else 2 / 4 / 6 for wood / stone / iron)

$$
t = \frac{H}{v}\cdot\begin{cases}1.5 & \text{the item in the hand can harvest it}\\ 5 & \text{otherwise (and nothing drops)}\end{cases}
$$

The server measures from the arrival of startBreak and accepts after $0.8\,t-0.1$ s, as the two messages may take a different time on their way.

**Shooting.** The client only says that it fires and in which direction. The server
- refuses shots that come faster than the gun can fire. With the interval $\Delta$ of the gun and the time $t_n$ from which it is ready, a shot at $t$ is accepted if
  $t+0.15\ \text{s}\ge t_n$, and then $t_n\leftarrow\max(t_n,t)+\Delta$. The tolerance is for messages that arrive unevenly; on average nobody is faster
- in the survival mode checks that the gun is in the hand, has bullets and is not being reloaded
- scatters the bullets itself, follows a ray for each through blocks, creatures and players (up to 100 blocks) and calculates the damage

Every client receives the end points and draws the traces. The marker for hits of the shooter also waits for this answer. Targets are where the server knows them, there is no
compensation for the delay: with a slow connection one has to aim ahead of what moves.

**Falling.** The server finds the height $\Delta y$ of a fall from the positions. More than 3.2 blocks take
$\lfloor\Delta y-3.2+1\rfloor$ of 20 health points. A changed client that does not send the way down could avoid this.

## 9. Files of the server

They use the same types.

**World** (`world.mcw`): `"MCW2"` (`"MCW1"`: made by the first version of the world generator, which is then used again), u32 seed, then one record of 13 bytes per change: i32 x, y, z, u8 block. The world itself is
not stored, it follows from the seed. On start the changes are applied in order. The file only grows, and a crash can at most damage the last record.

**State** (`world.mcw.state`): `"MCS2"`, u32 count, per minecart f32 x, y, z, yaw; u32 count, per survival player string name, u8 mode, f32 health,
food, x, y, z, 37 times u8 item, count, wear, and the bed: u8 1 if there is one, i32 x, y, z. The older `"MCS1"` has 36 slots and no bed, it can still be read. It is written every 15 seconds, when somebody leaves (with the next save) and when the
server stops. It is first written under another name and then renamed, so there is always a complete file.

## 10. Changing the protocol

1. Add the type to `MsgType` in `protocol.d` (server messages from 32 on) and describe it here.
2. Write it with `connection.send(type, (ref Writer w) { ... })`, read it with `Reader` in the same order. `r.ok` is false if something was missing;
   check it *before* using the values.
3. Values from the network can be anything. For floats write `if (!(x >= a && x <= b)) return;`, which also rejects NaN.
4. Increase `protocolVersion`.
