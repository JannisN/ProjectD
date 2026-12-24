# Structure files (`.mcs`)

A structure is a stack of horizontal layers, drawn as text. The server places instances of it randomly in the world.

```
# lines starting with
mcstructure 1
spacing 64
chance 40

block C cobblestone
block L lamp

layer
CCC
CCC
CCC

layer 3
C.C
._.
CCC

layer
___
_L_
___
```

Here `layer 3` adds the same layer three times. Comments must be on their own lines.

## Header

| line | meaning | default |
|---|---|---|
| `mcstructure 1` | format version, must come first | required |
| `spacing N` | the world is divided into N x N cells, each holds at most one instance. Must be larger than the structure | required |
| `chance P` | percentage of the cells that get one (cells on water or steep ground stay empty anyway) | 0 |
| `salt N` | decimal number that changes where the instances are | derived from the name |
| `ground N` | index of the layer that replaces the ground surface, 0 = lowest. Layers below it are buried (cellars) | 0 |
| `biomes name name ...` | the middle has to be in one of these biomes: `ocean`, `beach`, `plains`, `forest`, `desert`, `snow`, `taiga`, `birchForest`, `swamp`, `meadow` | all with dry land |
| `tries N` | how many places in a cell are tried until one fits. For large or rare structures that seldom find flat ground | 1 |
| `shore N` | there has to be water N blocks away from the middle, in one of eight directions, like at the lighthouse | does not matter |
| `floats N` | the structure swims: layer N (0 = lowest) is at the surface of the sea, and the ground has to be deeper than the hull. One piece only, `ship.mcs` uses it | stands on the ground |
| `foundation name` | block that fills gaps between the lowest layer and the ground | cobblestone |
| `block c name` | the character `c` stands for that block | |
| `block c name:W name:W ...` | a random mix: one of the blocks, picked by weight for every position (at most 6). `air` is allowed, for walls with holes | |

Block names are the members of `enum Block` in `../world.d`, for example `planks`, `water`, `leverOff`,
`wireOff`, `redstoneLampOff`, `inverterOn`.

## Layers

`layer` or `layer N` (N identical layers), followed by the rows. From bottom to top; in a layer every line is a row
along z, every character a block along x. All rows have the same length and all layers the same number of rows.

* `.` clears the block (air)
* `_` keeps whatever the terrain has there
* every other character needs a `block` line

Limits: 32 x 32 blocks, 40 layers. Structures are rotated randomly, including the direction of doors and
pistons.

## Stitched (procedural) structures

A file can describe several *pieces* that are put together at random, like the village in `village.mcs`.
Every `piece name` line starts a new piece, followed by its layers. The first piece of the file is the start.

```
mcstructure 1
spacing 128          # has to be more than 2 * radius + 1
radius 44
chance 60

block s cobblestone:5 stone:2
connector > roads cobblestone cobblestone
pool roads road=6 crossing=3 nothing=1

piece plaza
layer
s>s
sss
sss

piece road
limit 10
layer
s>s
sss
s>s
```

(Comments after a line are only for this explanation, in a file they need their own line.)

A **connector** is a character on the edge of a piece (not in a corner). `connector c pool open closed` says:

* the connector faces out of the edge it is on,
* a piece drawn from `pool` is attached there, so that one of its connectors with the same character `c`
  touches it, at the same height and facing back. Pieces are turned as needed,
* the block at `c` becomes `open` if a piece is attached (also on the attached piece's side), `closed` if not.

A **pool** is a list of `piece=weight` choices. A piece with weight 6 is picked twice as often as one with
weight 3. `nothing=weight` is the chance that the connector stays closed.

| line | meaning | default |
|---|---|---|
| `radius N` | pieces stay within N blocks of the middle of the start, up to 96 | required |
| `pieces N` | largest number of pieces of one instance, up to 96 | 96 |
| `depth N` | largest number of connections from the start to a piece | 8 |
| `slope N` | how many blocks the ground below a piece may differ from the ground of the start | 3 |
| `underground N` | the floor of the start is N blocks below the surface, see below | 0 (on the surface) |

Inside a piece, before its first layer:

| line | meaning |
|---|---|
| `limit N` | at most N of this piece per instance |
| `min_depth N` | only that many connections away from the start or further |
| `repeat_up N` | first piece of an underground structure only: see below |

Doorways are usually two blocks high: `above c open closed` makes `c` become `open` if the connector further down
in the same column is connected, `closed` if not.

```
connector > rooms air cobblestone
above ^ air cobblestone
```

## Underground structures

With `underground N` pieces are placed below the ground (also below water). They never break through the surface,
and structures on the surface can stand above them. Pieces go up and down if the connectors of a piece are at
different heights, like the stairs in `dungeon.mcs`.

To get in, give the first piece `repeat_up N`: its top N layers are repeated until one block above the ground.
Cells that are `_` in these layers keep the terrain, the others are also cleared up to the sky. The dungeon uses
this for a spiral staircase with one step per layer and N = 8.

Pieces are added breadth first. A piece is dropped if it would overlap another one, leave the radius, stand on
water or too steep ground, or overlap another structure; then a few other choices are tried. The result only
depends on the world seed and the position.

Limits: 24 pieces, 8 pools, 16 connector kinds, 8 connectors per piece.

## Adding one

Put the file into this folder and add it to `loadStructures()` in `../structures.d` (and raise `structureCount`). Add it at the end: the ones further up win when two overlap.
Structures from number `firstStructures` on only appear in worlds of the current generator, older worlds keep their landscape.
Mistakes are reported with file and line when the server generates its first chunk.
