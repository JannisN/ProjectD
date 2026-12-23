module mc.compare_images;

// Compares pictures that /capture and /reference have saved, see documentation/pathtracing-improvements.md
//   REFERENCE=reference.pfm PICTURES="a.pfm b.pfm" compare_images
// prints for each: the relative mean square error, the same without the worst 0.1 % of the pixels, and the brightness
// compared to the reference. Build (from source/): ldc2 -defaultlib= -debuglib= -preview=in -O -I. -i mc/compare_images.d object.d -of=mc/bin/compare_images

import functions;
import utils;
import mc.config;
import core.stdc.stdio : FILE, fopen, fclose, fscanf, fread, fgetc, printf;

struct Picture {
	uint width, height;
	Vector!float pixels;

	@disable this(ref return scope Picture rhs);

	bool load(const(char)* path) {
		FILE* f = fopen(path, "rb");
		if (f is null) return false;
		scope (exit) fclose(f);
		float order;
		if (fscanf(f, "PF %u %u %f", &width, &height, &order) != 3 || order >= 0) return false;
		fgetc(f); // the end of the line
		size_t n = cast(size_t) width * height * 3;
		pixels.resize(n);
		return fread(pixels.ptr, float.sizeof, n, f) == n;
	}
}

int main() {
	auto reference = envString("REFERENCE", ""), pictures = envString("PICTURES", "");
	Picture r;
	if (reference.length == 0 || !r.load(reference.ptr)) {
		printf("usage: REFERENCE=<reference.pfm> PICTURES=\"<picture.pfm> ...\" compare_images\n");
		return 1;
	}
	enum int bins = 4096;
	printf("%-40s %10s %10s %10s\n", "picture".ptr, "relMSE".ptr, "99.9%".ptr, "brightness".ptr);
	size_t at = 0;
	while (at < pictures.length) {
		char[300] name = 0;
		size_t length = 0;
		while (at < pictures.length && pictures[at] != ' ') {
			if (length < name.length - 1) name[length++] = pictures[at];
			at++;
		}
		at++;
		if (length == 0) continue;
		Picture p;
		if (!p.load(name.ptr) || p.width != r.width || p.height != r.height) {
			printf("%-40s cannot be read or has another size\n", name.ptr);
			continue;
		}
		size_t n = r.pixels.length;
		double sum = 0, a = 0, b = 0;
		// the errors sorted into classes, each 1 % larger than the one before
		static __gshared double[bins] total;
		static __gshared size_t[bins] count;
		total[] = 0;
		count[] = 0;
		foreach (k; 0 .. n) {
			double x = p.pixels[k], y = r.pixels[k];
			double e = (x - y) * (x - y) / (y * y + 0.01);
			sum += e;
			a += x;
			b += y;
			int bin = 0;
			for (double limit = 1e-9; e > limit && bin < bins - 1; limit *= 1.01) bin++;
			total[bin] += e;
			count[bin]++;
		}
		double kept = 0;
		size_t left = n - n / 1000;
		size_t number = left;
		foreach (k; 0 .. bins) {
			if (count[k] == 0) continue;
			size_t take = count[k] < left ? count[k] : left;
			kept += total[k] / count[k] * take;
			left -= take;
		}
		printf("%-40s %10.5f %10.5f %10.4f\n", name.ptr, sum / n, kept / number, b > 0 ? a / b : 0);
	}
	return 0;
}
