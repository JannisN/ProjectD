module mc.capture;

// Saves pictures with the full range of brightness as .pfm files (portable float map: a line of text for the format,
// the size and -1.0, then three floats per pixel, the lowest row first). compare_images.d compares two of them.

import core.stdc.stdio : FILE, fopen, fclose, fprintf, fwrite;

// pixels: rgba with 16 bits per channel, the first row is the top one
bool writePfm(const(char)* path, const(ushort)* pixels, uint width, uint height) {
	FILE* f = fopen(path, "wb");
	if (f is null) return false;
	fprintf(f, "PF\n%u %u\n-1.0\n", width, height);
	bool ok = true;
	foreach (y; 0 .. height) {
		const(ushort)* row = pixels + cast(size_t) (height - 1 - y) * width * 4;
		foreach (x; 0 .. width) {
			float[3] c;
			foreach (i; 0 .. 3) c[i] = halfToFloat(row[x * 4 + i]);
			if (fwrite(c.ptr, float.sizeof, 3, f) != 3) ok = false;
		}
	}
	return fclose(f) == 0 && ok;
}

float halfToFloat(ushort h) {
	uint sign = (h & 0x8000u) << 16, exponent = (h >> 10) & 31, mantissa = h & 1023;
	if (exponent == 0) {
		float v = mantissa / 16777216.0f; // 2^-24
		return sign ? -v : v;
	}
	uint bits = sign | (exponent == 31 ? 0x7f800000u : (exponent + 112) << 23) | (mantissa << 13);
	return *cast(float*) &bits;
}
