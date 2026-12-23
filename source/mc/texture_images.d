module mc.texture_images;

// The images in textures/, which become a part of the program, and turning them into what the renderer uploads

import png;
import utils;
import mc.textures;
import core.stdc.math : powf;

private __gshared immutable string[2][textureSets] files = [
	[import("color_8.png"), import("normal_8.png")],
	[import("color_16.png"), import("normal_16.png")],
	[import("color_128.png"), import("normal_128.png")],
];

// The pixels (rgba) of all layers and all levels: level 0 with all layers, then level 1, and so on. Every level is
// half as large as the one before, for surfaces that are far away
struct TextureData {
	Vector!ubyte pixels;
	size_t[maxTextureLevels] offsets; // of the levels
	bool ok;

	@disable this(ref return scope TextureData rhs);

	void load(int set, bool normals) {
		auto image = Png(files[set][normals ? 1 : 0]);
		int size = tileSize(set), levels = levelCount(set);
		ok = image.content !is null && image.byteCount >= 3 && image.width == size * textureColumns && image.height == size * textureRows;
		if (!ok) return;
		size_t total = 0;
		foreach (level; 0 .. levels) {
			offsets[level] = total;
			total += cast(size_t) (size >> level) * (size >> level) * 4 * textureLayers;
		}
		pixels.resize(total);
		foreach (layer; 0 .. textureLayers) {
			int left = layer % textureColumns * size, above = layer / textureColumns * size;
			ubyte* to = pixels.ptr + cast(size_t) layer * size * size * 4;
			foreach (y; 0 .. size) {
				const(ubyte)* from = cast(const(ubyte)*) image.content + (cast(size_t) (above + y) * image.width + left) * image.byteCount;
				foreach (x; 0 .. size) {
					to[0] = from[0];
					to[1] = from[1];
					to[2] = from[2];
					to[3] = 255;
					to += 4;
					from += image.byteCount;
				}
			}
		}
		// averages of four texels. Colors are stored brighter than they are (sRGB), which has to be undone for that
		float[256] linear;
		foreach (i; 0 .. 256) {
			float v = i / 255.0f;
			linear[i] = normals ? v : v <= 0.04045f ? v / 12.92f : powf((v + 0.055f) / 1.055f, 2.4f);
		}
		// and back again, with a table because there are many of them
		enum int steps = 4096;
		Vector!ubyte stored = Vector!ubyte(steps + 1);
		foreach (i; 0 .. steps + 1) {
			float v = i / cast(float) steps;
			if (!normals) v = v <= 0.0031308f ? v * 12.92f : 1.055f * powf(v, 1 / 2.4f) - 0.055f;
			stored[i] = cast(ubyte) (v * 255 + 0.5f);
		}
		foreach (level; 1 .. levels) {
			int n = size >> level, before = size >> (level - 1);
			foreach (layer; 0 .. textureLayers) {
				const(ubyte)* from = pixels.ptr + offsets[level - 1] + cast(size_t) layer * before * before * 4;
				ubyte* to = pixels.ptr + offsets[level] + cast(size_t) layer * n * n * 4;
				foreach (y; 0 .. n) {
					foreach (x; 0 .. n) {
						const(ubyte)* p = from + (cast(size_t) y * 2 * before + x * 2) * 4;
						foreach (c; 0 .. 3) {
							float sum = linear[p[c]] + linear[p[4 + c]] + linear[p[before * 4 + c]] + linear[p[before * 4 + 4 + c]];
							to[c] = stored[cast(int) (sum * 0.25f * steps + 0.5f)];
						}
						to[3] = 255;
						to += 4;
					}
				}
			}
		}
	}
}
