module mc.blue_noise;

// Draws textures/blue_noise.bin: 128 x 128 pairs of 16 bit numbers for shaders/random.glsl. Only needed after
// changing something here, textures/build.sh starts it.
//
// "Void and cluster" (Ulichney 1993): the numbers 0, 1, 2, ... are given to the pixels one after the other, each time to the
// one that is furthest away from all that have one already. So every threshold gives evenly spread points, and
// neighbouring pixels get numbers that differ a lot.

import functions;
import utils;
import core.stdc.math : expf;
import core.stdc.stdio : FILE, fopen, fclose, fwrite;

private enum int size = 128, total = size * size, reach = 9;

private __gshared float[reach * 2 + 1][reach * 2 + 1] weights;
private __gshared uint state = 12345;

private uint random() {
	state ^= state << 13;
	state ^= state >> 17;
	state ^= state << 5;
	return state;
}

private struct Pattern {
	float[total] energy = 0; // how crowded it is
	bool[total] set;

	void put(int at, bool value) {
		set[at] = value;
		float sign = value ? 1 : -1;
		int x = at % size, y = at / size;
		foreach (j; -reach .. reach + 1) {
			foreach (i; -reach .. reach + 1) {
				energy[((y + j) & (size - 1)) * size + ((x + i) & (size - 1))] += sign * weights[j + reach][i + reach];
			}
		}
	}
	// the most crowded pixel that is set, or the emptiest that is not
	int find(bool value) {
		int best = -1;
		foreach (i; 0 .. total) {
			if (set[i] != value) continue;
			if (best < 0 || (value ? energy[i] > energy[best] : energy[i] < energy[best])) best = i;
		}
		return best;
	}
}

private __gshared Pattern start, work;

private void draw(ushort* to) {
	start = Pattern.init;
	int points = total / 10;
	foreach (i; 0 .. points) {
		int at;
		do at = random() % total; while (start.set[at]);
		start.put(at, true);
	}
	// moves points from the crowded places to the empty ones until that changes nothing any more
	while (true) {
		int crowded = start.find(true);
		start.put(crowded, false);
		int empty = start.find(false);
		start.put(empty, true);
		if (empty == crowded) break;
	}
	void number(int at, int n) {
		to[at * 2] = cast(ushort) ((n * 65536.0 + 32768) / total);
	}
	work = start;
	foreach_reverse (n; 0 .. points) {
		int at = work.find(true);
		work.put(at, false);
		number(at, n);
	}
	work = start;
	foreach (n; points .. total) {
		int at = work.find(false);
		work.put(at, true);
		number(at, n);
	}
}

int main() {
	foreach (j; -reach .. reach + 1) {
		foreach (i; -reach .. reach + 1) weights[j + reach][i + reach] = expf(-(i * i + j * j) / (2 * 1.9f * 1.9f));
	}
	Vector!ushort numbers = Vector!ushort(total * 2);
	draw(numbers.ptr);
	draw(numbers.ptr + 1);
	FILE* f = fopen("textures/blue_noise.bin", "wb");
	bool ok = f !is null && fwrite(numbers.ptr, 4, total, f) == total;
	if (f !is null) fclose(f);
	writeln(ok ? "wrote textures/blue_noise.bin" : "could not write textures/blue_noise.bin, start this in the folder mc");
	return ok ? 0 : 1;
}
