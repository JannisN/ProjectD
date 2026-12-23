module mc.light;

// Light propagation for the rasterizer (the path tracer computes its own lighting).
// Two values per voxel, 0..15:
//   sky light:   15 where the sky is visible straight above, spreads sideways and into caves losing 1 per block
//   block light: starts at glowing blocks, loses 1 per block
// Opaque blocks stop the light, water takes away one more level per block and leaves do so downwards.
// The light of a chunk depends on blocks up to 15 away, so it is computed for the chunk plus a margin.

import functions;
import mc.world;
import core.stdc.string : memset, memcpy;

enum int lightMargin = 15;
private enum int side = chunkSize + 2 * lightMargin;
private enum int layer = side * side;
private enum int volume = layer * chunkHeight;

struct LightEngine {
	ubyte* blocks;
	ubyte* sky;
	ubyte* block;
	int* queue;
	ubyte* queued;

	@disable this(ref return scope LightEngine rhs);
	~this() {
		if (blocks is null) return;
		free(blocks);
		free(sky);
		free(block);
		free(queue);
		free(queued);
	}

	private static int index(int x, int y, int z) {
		return y * layer + (z + lightMargin) * side + x + lightMargin;
	}

	// x and z relative to the chunk, from -lightMargin to chunkSize + lightMargin - 1
	int skyAt(int x, int y, int z) {
		if (y >= chunkHeight) return 15;
		if (y < 0) return 0;
		return sky[index(x, y, z)];
	}
	int blockAt(int x, int y, int z) {
		if (y < 0 || y >= chunkHeight) return 0;
		return block[index(x, y, z)];
	}

	// computes the light around the chunk and stores the values of the chunk itself in chunk.light
	void compute(ref World world, Chunk* chunk) {
		if (blocks is null) {
			blocks = cast(ubyte*) malloc(volume);
			sky = cast(ubyte*) malloc(volume);
			block = cast(ubyte*) malloc(volume);
			queue = cast(int*) malloc(volume * int.sizeof);
			queued = cast(ubyte*) malloc(volume);
		}
		gather(world, chunk);

		// direct sky light from above
		foreach (z; 0 .. side) {
			foreach (x; 0 .. side) {
				int level = 15;
				for (int y = chunkHeight - 1; y >= 0; y--) {
					int i = y * layer + z * side + x;
					ubyte b = blocks[i];
					if (blocksLight(b)) level = 0;
					else if (b == Block.water) level = level > 2 ? level - 2 : 0;
					else if (b == Block.leaves) level = level > 1 ? level - 1 : 0;
					sky[i] = cast(ubyte) level;
				}
			}
		}
		spread(sky);
		foreach (i; 0 .. volume) block[i] = lightEmission(blocks[i]);
		spread(block);

		foreach (y; 0 .. chunkHeight) {
			foreach (z; 0 .. chunkSize) {
				foreach (x; 0 .. chunkSize) {
					int i = index(x, y, z);
					chunk.light[blockIndex(x, y, z)] = cast(ubyte) ((sky[i] << 4) | block[i]);
				}
			}
		}
	}

	// copies the blocks of the chunk and its neighbours, missing chunks are air
	private void gather(ref World world, Chunk* chunk) {
		memset(blocks, Block.air, volume);
		foreach (dz; -1 .. 2) {
			foreach (dx; -1 .. 2) {
				Chunk* c = (dx == 0 && dz == 0) ? chunk : world.find(chunk.cx + dx, chunk.cz + dz);
				if (c is null) continue;
				int x0 = dx * chunkSize, z0 = dz * chunkSize;
				int from = x0 < -lightMargin ? -lightMargin : x0;
				int to = x0 + chunkSize > chunkSize + lightMargin ? chunkSize + lightMargin : x0 + chunkSize;
				foreach (y; 0 .. chunkHeight) {
					foreach (z; z0 .. z0 + chunkSize) {
						if (z < -lightMargin || z >= chunkSize + lightMargin) continue;
						memcpy(blocks + index(from, y, z), &c.blocks[blockIndex(from - x0, y, z - z0)], to - from);
					}
				}
			}
		}
	}

	// flood fill: every voxel passes its level - 1 on to its six neighbours
	private void spread(ubyte* levels) {
		memset(queued, 0, volume);
		// ring buffer, a voxel is at most once in it
		int head = 0, count = 0;
		void push(int i) {
			if (queued[i]) return;
			queued[i] = 1;
			int tail = head + count;
			if (tail >= volume) tail -= volume;
			queue[tail] = i;
			count++;
		}
		foreach (i; 0 .. volume) {
			if (levels[i] > 1) push(i);
		}
		while (count > 0) {
			int i = queue[head];
			head = head + 1 == volume ? 0 : head + 1;
			count--;
			queued[i] = 0;
			int level = levels[i];
			int y = i / layer, z = (i / side) % side, x = i % side;
			void visit(int j) {
				ubyte b = blocks[j];
				if (blocksLight(b)) return;
				int next = level - (b == Block.water ? 2 : 1);
				if (next > levels[j]) {
					levels[j] = cast(ubyte) next;
					if (next > 1) push(j);
				}
			}
			if (x > 0) visit(i - 1);
			if (x < side - 1) visit(i + 1);
			if (z > 0) visit(i - side);
			if (z < side - 1) visit(i + side);
			if (y > 0) visit(i - layer);
			if (y < chunkHeight - 1) visit(i + layer);
		}
	}
}
