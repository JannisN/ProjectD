module sandbox.hud;

// Text and rectangles over the picture. Positions are in pixels of the window, the origin is at the top left.

import object;
import sandbox.math;
import font;
import core.stdc.stdio : snprintf;
import core.stdc.string : strlen;

struct HudVertex {
	float x, y, u, v; // u < 0: solid color
	float r, g, b, a;
}

struct Hud {
	List!HudVertex vertices;
	AsciiBitfont font;
	float p = 2; // size of a font pixel
	float width = 0, height = 0;

	void begin(int w, int h) {
		vertices.clear();
		width = w;
		height = h;
		p = max(1, min(h / 360, w / 480));
	}
	void rect(float x, float y, float w, float h, Vec3 color, float a) {
		HudVertex corner(float cx, float cy) { return HudVertex(cx, cy, -1, -1, color.x, color.y, color.z, a); }
		vertices.put(corner(x, y));
		vertices.put(corner(x + w, y));
		vertices.put(corner(x + w, y + h));
		vertices.put(corner(x, y));
		vertices.put(corner(x + w, y + h));
		vertices.put(corner(x, y + h));
	}
	float textWidth(const(char)[] s) const {
		uint w = 0;
		foreach (char c; s) w += font.letters[c].width;
		return w * p;
	}
	void text(const(char)[] s, float x, float y, Vec3 color = Vec3(1, 1, 1)) {
		plain(s, x + p, y + p, Vec3(0, 0, 0), 0.7f);
		plain(s, x, y, color, 1);
	}
	private void plain(const(char)[] s, float x, float y, Vec3 color, float a) {
		foreach (char c; s) {
			const BitfontLetter* l = &font.letters[c];
			if (l.texWidth > 0) {
				float x0 = x + l.offsetX * p, y0 = y + l.offsetY * p, x1 = x0 + l.texWidth * p, y1 = y0 + l.texHeight * p;
				enum float e = 0.001f;
				float u0 = l.texX + e, v0 = l.texY + e, u1 = l.texX + l.texWidth - e, v1 = l.texY + l.texHeight - e;
				HudVertex corner(float cx, float cy, float u, float v) { return HudVertex(cx, cy, u, v, color.x, color.y, color.z, a); }
				vertices.put(corner(x0, y0, u0, v0));
				vertices.put(corner(x1, y0, u1, v0));
				vertices.put(corner(x1, y1, u1, v1));
				vertices.put(corner(x0, y0, u0, v0));
				vertices.put(corner(x1, y1, u1, v1));
				vertices.put(corner(x0, y1, u0, v1));
			}
			x += l.width * p;
		}
	}
}

// formatted text that lives until the next call with the same buffer
const(char)[] format(Args...)(ref char[256] buffer, const(char)* pattern, Args args) {
	int n = snprintf(buffer.ptr, buffer.length, pattern, args);
	return buffer[0 .. min(n, cast(int)buffer.length - 1)];
}
