module mc.hud;

// Heads up display: crosshair, hotbar, inventory, the block the player holds and the block they look at.
// Only builds vertices (on the cpu), renderer.d draws them on top of the finished image.
// Text is laid out by AsciiBitfont (font.d), the same way rttest.d does it.

import font;
import utils;
import mc.world;
import mc.chat;
import mc.models;
import mc.items;
import mc.perf;
import mc.guns;
import mc.gunplay;
import mc.debug_view;
public import mc.items : hotbarSlots;
import core.stdc.stdio : snprintf;
import core.stdc.string : strlen;
import core.stdc.math : fabsf;

// position in window pixels (origin top left), texture coordinate in font texture pixels, color
struct HudVertex {
	float x, y;
	float u, v; // u < 0: solid color
	float r, g, b, a;
}

struct HudState {
	uint width, height; // window
	const(Stack)[] hotbar; // hotbarSlots items
	int hotbarIndex;
	bool inventoryOpen;
	bool survival; // with an inventory that has contents, health and hunger
	const(Inventory)* inventory; // survival mode
	int carried = -1; // slot of the inventory whose contents hang on the cursor
	bool carryOne; // only one piece of it
	ubyte[recipes.length] recipeState; // 0: something is missing, 1: only the crafting table or furnace, 2: possible
	int health, food, air;
	float hurt = 0; // 1 right after being hurt, then falling to 0
	float mouseX = -1, mouseY = -1; // cursor in pixels while the inventory is open
	bool targetHit; // looking at a block within reach
	ubyte target;
	int targetX, targetY, targetZ;
	bool flying;
	bool paused; // the mouse is released
	bool underwater; // the eyes are in water
	bool inLava;
	ChatLog* chat;
	ChatInput* input;
	double time; // same clock as the times of the chat lines
	const(GunPlay)* guns;
	const(Perf)* perf; // null: not shown
	uint debugView; // what is on the screen instead of the picture, see debug_view.d
	const(HudVertex)[] marker; // of the block that is aimed at, see selection.d
}

enum int inventoryColumns = 9;
enum int gridColumns = 12; // of the recipes and of the creative mode
private int rowsFor(size_t n, int columns) {
	return (cast(int) n + columns - 1) / columns;
}

// where the slots are, the same for drawing and for clicking
struct UiLayout {
	float p; // size of a font pixel
	float slot;
	float barLeft, barTop;
	// creative mode: all blocks. Survival mode: the recipes, and below them the inventory
	float gridLeft, gridTop;
	float inventoryLeft, inventoryTop;
	float armorLeft; // next to the inventory
	bool survival;

	// at the smallest scale there are 360 font pixels from the top to the bottom
	static assert(rowsFor(recipes.length, gridColumns) <= 9 && rowsFor(creativeItems.length, gridColumns) <= 12);

	this(uint width, uint height, bool survival) {
		this.survival = survival;
		// whole pixels per font pixel, so that the text stays sharp
		int scale = cast(int) height / 360;
		if (scale > cast(int) width / 340) scale = cast(int) width / 340;
		if (scale < 1) scale = 1;
		p = scale;
		slot = 22 * p;
		barLeft = cast(int) ((width - hotbarSlots * slot) * 0.5f);
		barTop = height - slot - 4 * p;
		gridLeft = cast(int) ((width - gridColumns * slot) * 0.5f);
		inventoryLeft = barLeft;
		armorLeft = barLeft + (inventoryColumns + 0.5f) * slot;
		float rows = survival ? rowsFor(recipes.length, gridColumns) + 3 : rowsFor(creativeItems.length, gridColumns);
		float gap = survival ? 26 * p : 0;
		gridTop = cast(int) ((height - 30 * p - rows * slot - gap) * 0.5f + 6 * p);
		inventoryTop = gridTop + rowsFor(recipes.length, gridColumns) * slot + gap;
	}

	// -1 if there is no slot at (x, y)
	int hotbarSlotAt(float x, float y) const {
		if (x < barLeft || y < barTop || y >= barTop + slot) return -1;
		int i = cast(int) ((x - barLeft) / slot);
		return i < hotbarSlots ? i : -1;
	}

	private int cellAt(float x, float y, float left, float top, int columns, int n) const {
		if (x < left || y < top) return -1;
		int column = cast(int) ((x - left) / slot), row = cast(int) ((y - top) / slot);
		int i = row * columns + column;
		return column < columns && i < n ? i : -1;
	}

	// index into creativeItems or -1
	int itemAt(float x, float y) const {
		return survival ? -1 : cellAt(x, y, gridLeft, gridTop, gridColumns, creativeItems.length);
	}
	// index into recipes or -1
	int recipeAt(float x, float y) const {
		return survival ? cellAt(x, y, gridLeft, gridTop, gridColumns, recipes.length) : -1;
	}
	// slot of the inventory of the survival mode, the hotbar included, or -1
	int slotAt(float x, float y) const {
		int i = hotbarSlotAt(x, y);
		if (i >= 0 || !survival) return i;
		if (cellAt(x, y, armorLeft, inventoryTop, 1, 1) == 0) return armorSlot;
		i = cellAt(x, y, inventoryLeft, inventoryTop, inventoryColumns, inventorySlots - hotbarSlots);
		return i < 0 ? -1 : i + hotbarSlots;
	}
}

// ---- block icons ----
// a small isometric picture of every block, ray cast once from the boxes of its model

private enum int iconSize = 32;
private __gshared uint[iconSize * iconSize][Item.end] icons; // 0xAABBGGRR, 0 is transparent
private __gshared bool[Item.end] iconReady;

// what tells blocks apart whose color alone does not: joints, spines of books, rings. at: 0 .. 16
private void pattern(ubyte block, int axis, ref const float[3] at, ref float[3] c) {
	int u = cast(int) (axis == 0 ? at[2] : at[0]), v = cast(int) (axis == 1 ? at[2] : at[1]);
	void scale(float k) {
		foreach (ref x; c) x *= k;
	}
	bool moss = hash2(u / 3, v / 3, axis + 5) % 10 < 4;
	if (block == Block.stoneBricks || block == Block.mossyStoneBricks || block == Block.stoneBrickSlab || (isStairs(block) && wholeBlock(block) == Block.stoneBricks)) {
		if (v % 8 == 0 || (u + (v / 8) * 4) % 8 == 0) scale(0.6f);
		else if (block == Block.mossyStoneBricks && moss) c = [0.25f, 0.42f, 0.16f];
	} else if (block == Block.bricks) {
		if (v % 4 == 0 || (u + (v / 4) * 4) % 8 == 0) c = [0.62f, 0.58f, 0.54f];
	} else if (block == Block.mossyCobblestone) {
		if (moss) c = [0.25f, 0.42f, 0.16f];
	} else if (block == Block.sandstone) {
		if (axis != 1 && (v == 11 || v == 4)) scale(0.8f);
	} else if (block == Block.bookshelf && axis != 1) {
		if (v % 8 != 0) {
			static immutable float[3][4] books = [[0.55f, 0.12f, 0.10f], [0.14f, 0.30f, 0.50f], [0.18f, 0.40f, 0.16f], [0.60f, 0.45f, 0.14f]];
			c = books[hash2(u / 2, v / 8, axis) % 4];
			if (v % 8 == 7) scale(0.3f);
		}
	} else if (block == Block.birchWood) {
		if (axis == 1) c = [0.62f, 0.46f, 0.25f];
		else if (hash2(u / 4, v, axis) % 7 == 0) c = [0.12f, 0.11f, 0.10f];
	} else if (block == Block.spruceWood) {
		if (axis == 1) c = [0.42f, 0.30f, 0.17f];
	} else if (block == Block.hay) {
		if (axis != 1 && (u == 3 || u == 12)) c = [0.55f, 0.16f, 0.10f];
	}
}

private void makeIcon(ubyte block) {
	iconReady[block] = true;
	if (!isBlockItem(block)) {
		foreach (i; 0 .. iconSize * iconSize) icons[block][i] = itemPixel(block, i % iconSize / 2, i / iconSize / 2);
		return;
	}
	ModelBox[maxModelBoxes] boxes;
	int n;
	if (hasModel(block)) {
		uint connections = block == Block.wireOff || block == Block.wireOn ? connectWest | connectEast | connectNorth | connectSouth : block == Block.fence ? connectWest | connectEast : 0;
		n = blockModel(block, connections, boxes);
	} else {
		boxes[0].lo = [0.0f, 0.0f, 0.0f];
		boxes[0].hi = [16.0f, 16.0f, 16.0f];
		boxes[0].color = [blockColors[block][0], blockColors[block][1], blockColors[block][2]];
		boxes[0].emissive = blockEmissive[block];
		n = 1;
	}
	foreach (py; 0 .. iconSize) {
		foreach (px; 0 .. iconSize) {
			// looking down along (-1, -1, -1) at the top, south and east side
			float u = (px + 0.5f) / iconSize, v = (py + 0.5f) / iconSize;
			float sum = 4 * v + 2, difference = 2 * u - 1;
			float[3] origin = [(sum + difference) * 8, 2 * 16, (sum - difference) * 8];
			float best = 1e30f;
			uint color = 0;
			foreach (ref box; boxes[0 .. n]) {
				// the ray in the coordinates of the tilted box
				float dy = origin[1] - box.pivot[0], dz = origin[2] - box.pivot[1];
				float[3] o = [origin[0], box.pivot[0] + dy * box.tiltCos + dz * box.tiltSin, box.pivot[1] - dy * box.tiltSin + dz * box.tiltCos];
				float[3] d = [-1.0f, -box.tiltCos - box.tiltSin, box.tiltSin - box.tiltCos];
				float near = -1e30f, far = 1e30f;
				int axis = 0;
				foreach (i; 0 .. 3) {
					if (fabsf(d[i]) < 1e-6f) {
						if (o[i] < box.lo[i] || o[i] > box.hi[i]) far = -1e30f;
						continue;
					}
					float a = (box.lo[i] - o[i]) / d[i], b = (box.hi[i] - o[i]) / d[i];
					if (a > b) {
						float swap = a;
						a = b;
						b = swap;
					}
					if (a > near) {
						near = a;
						axis = i;
					}
					if (b < far) far = b;
				}
				if (near > far || near >= best) continue;
				best = near;
				float[3] c = box.color;
				float[3] at = [o[0] + d[0] * near, o[1] + d[1] * near, o[2] + d[2] * near];
				// grass grows only on top of the dirt
				if ((block == Block.coalOre || block == Block.ironOre || block == Block.redstoneOre || block == Block.goldOre || block == Block.diamondOre)
						&& hash2(cast(int) (at[axis == 0 ? 2 : 0] / 3), cast(int) (at[axis == 1 ? 2 : 1] / 3), axis) % 10 < 3) {
					c = block == Block.coalOre ? cast(float[3]) [0.10f, 0.10f, 0.11f] : block == Block.ironOre ? cast(float[3]) [0.80f, 0.60f, 0.46f] : block == Block.goldOre ? cast(float[3]) [0.98f, 0.76f, 0.18f]
						: block == Block.diamondOre ? cast(float[3]) [0.36f, 0.88f, 0.86f] : cast(float[3]) [0.80f, 0.06f, 0.04f];
				}
				pattern(block, axis, at, c);
				if (block == Block.grass && axis != 1 && at[1] < 12) c = [blockColors[Block.dirt][0], blockColors[Block.dirt][1], blockColors[Block.dirt][2]];
				// glowing faces are shaded less, so that the shape stays visible
				float shade = axis == 1 ? 1.0f : (axis == 2 ? 0.75f : 0.55f);
				if (box.emissive) shade = 0.5f + shade * 0.5f;
				// a coarse grain like the textures of the blocks
				int tu = cast(int) ((axis == 0 ? at[2] : at[0]) * 0.5f), tv = cast(int) ((axis == 1 ? at[2] : at[1]) * 0.5f);
				uint grain = (cast(uint) (tu * 374761393) + cast(uint) (tv * 668265263) + axis * 1274126177u) ^ block;
				grain = (grain ^ (grain >> 13)) * 1274126177u;
				if (!box.emissive) shade *= 0.9f + ((grain >> 16) % 5) * 0.05f;
				color = 0xff000000u;
				foreach (i; 0 .. 3) {
					float value = c[i] * shade * 255;
					color |= (value > 255 ? 255u : cast(uint) value) << (8 * i);
				}
			}
			icons[block][py * iconSize + px] = color;
		}
	}
	// flat things like wires are moved up to the middle
	int top = iconSize, bottom = -1;
	foreach (i; 0 .. iconSize * iconSize) {
		if (icons[block][i] == 0) continue;
		if (i / iconSize < top) top = i / iconSize;
		bottom = i / iconSize;
	}
	int shift = (top - (iconSize - 1 - bottom)) / 2;
	if (bottom < 0 || shift <= 0) return;
	foreach (i; 0 .. iconSize * iconSize) {
		int from = i + shift * iconSize;
		icons[block][i] = from < iconSize * iconSize ? icons[block][from] : 0;
	}
}

struct Hud {
	Vector!HudVertex vertices; // only the first count are valid
	size_t count;

	const(HudVertex)[] slice() {
		return count == 0 ? null : vertices[0 .. count];
	}

	void build(ref AsciiBitfont font, ref const HudState s) {
		count = 0;
		float w = s.width, h = s.height;
		UiLayout ui = UiLayout(s.width, s.height, s.survival);
		float p = ui.p;
		bool dead = s.survival && s.health <= 0;

		bool overview = s.debugView == debugOverview; // many small pictures, nothing in the middle fits to them

		if (s.marker.length > 0 && !dead && !overview) {
			if (vertices.length < s.marker.length) vertices.resize(s.marker.length + 1024);
			foreach (ref v; s.marker) vertices[count++] = v;
		}
		// (the colors of the debug views stay as they are)
		if (s.underwater && s.debugView == debugOff) rect(0, 0, w, h, 0.05f, 0.20f, 0.45f, 0.45f);
		if (s.inLava && s.debugView == debugOff) rect(0, 0, w, h, 0.95f, 0.30f, 0.02f, 0.75f);
		if (s.survival && s.hurt > 0) rect(0, 0, w, h, 0.8f, 0, 0, 0.35f * s.hurt);

		// crosshair
		float cx = cast(int) (w * 0.5f), cy = cast(int) (h * 0.5f);
		if (!s.inventoryOpen && !dead && !overview && (s.guns is null || s.guns.aim < 0.5f)) {
			rect(cx - 6 * p - 1, cy - p * 0.5f - 1, 12 * p + 2, p + 2, 0, 0, 0, 0.5f);
			rect(cx - p * 0.5f - 1, cy - 6 * p - 1, p + 2, 12 * p + 2, 0, 0, 0, 0.5f);
			rect(cx - 6 * p, cy - p * 0.5f, 12 * p, p, 1, 1, 1, 1);
			rect(cx - p * 0.5f, cy - 6 * p, p, 12 * p, 1, 1, 1, 1);
		}

		ubyte inHand = s.hotbarIndex < s.hotbar.length ? s.hotbar[s.hotbarIndex].item : 0;
		if (!s.inventoryOpen && !dead && !overview && isGun(inHand)) drawGun(font, s, ui, cx, cy);

		char[128] text_;

		// what the player looks at
		float below = 22 * p;
		if (s.debugView != debugOff) {
			below = drawDebugText(font, s, p);
		} else if (s.targetHit && s.target < Block.count) {
			snprintf(text_.ptr, text_.length, "looking at: %s (%d, %d, %d)", blockNames[s.target].ptr, s.targetX, s.targetY, s.targetZ);
		} else {
			snprintf(text_.ptr, text_.length, "looking at: nothing");
		}
		if (s.debugView == debugOff) label(font, text_[0 .. strlen(text_.ptr)], 6 * p, 6 * p, p);
		if (s.flying && !overview) label(font, "flying", 6 * p, below, p);

		if (s.perf !is null) drawPerf(font, *s.perf, w, p);
		if (s.inventoryOpen) rect(0, 0, w, h, 0, 0, 0, 0.45f);

		// hotbar
		float left = ui.barLeft, top = ui.barTop;
		panel(left, top, hotbarSlots * ui.slot, ui.slot, p);
		foreach (i; 0 .. hotbarSlots) {
			float x = left + i * ui.slot;
			bool hover = s.inventoryOpen && ui.hotbarSlotAt(s.mouseX, s.mouseY) == i;
			Stack stack = i < s.hotbar.length ? s.hotbar[i] : Stack();
			drawSlot(font, x, top, ui.slot, p, i == s.hotbarIndex, hover, shown(s, stack, i));
			char[1] digit;
			digit[0] = cast(char) ('1' + i);
			// small, to not cover the icon
			float small = p < 2 ? 1 : cast(int) (p * 0.5f);
			label(font, digit[0 .. 1], x + 2 * p, top + p, small);
		}
		const(char)[] held = s.hotbarIndex < s.hotbar.length && s.hotbar[s.hotbarIndex].item != 0 ? itemName(s.hotbar[s.hotbarIndex].item) : "";
		float above = top - 18 * p; // where the text above the hotbar goes
		if (s.survival) {
			drawHealth(s, left, top - 13 * p, hotbarSlots * ui.slot, p);
			above -= s.air < 10 ? 20 * p : 10 * p;
		}

		if (s.inventoryOpen) {
			if (s.survival) drawInventory(font, s, ui);
			else drawBlocks(font, s, ui);
		} else {
			if (s.chat !is null && s.input !is null) drawChat(font, s, p, above - 14 * p);
		}

		// the name of the selected block, above the hotbar
		if (!s.inventoryOpen || !s.survival) centered(font, held, w, above, p);

		if (dead) {
			rect(0, 0, w, h, 0.35f, 0, 0, 0.55f);
			centered(font, "you died", w, cast(int) (h * 0.35f), p * 2);
			centered(font, "press space or click to start again, your things lie where you died", w, cast(int) (h * 0.35f) + 34 * p, p);
		} else if (s.paused && !s.inventoryOpen) {
			centered(font, "click to resume, escape to quit", w, cy + 16 * p, p);
		}
	}

	// bullets, reloading and the marker for hits
	private void drawGun(ref AsciiBitfont font, ref const HudState s, ref const UiLayout ui, float cx, float cy) {
		if (s.guns is null) return;
		float p = ui.p;
		Stack gun = s.hotbar[s.hotbarIndex];
		if (s.guns.hitTime > 0) {
			float a = s.guns.hitTime / 0.22f;
			bool head = s.guns.headShot;
			foreach (i; 4 .. 9) {
				foreach (corner; 0 .. 4) {
					float x = cx + (corner & 1 ? i : -i) * p, y = cy + (corner & 2 ? i : -i) * p;
					rect(x - p * 0.5f, y - p * 0.5f, p, p, 1, head ? 0.45f : 1, head ? 0.1f : 1, a);
				}
			}
		}
		if (s.guns.reloading > 0) {
			float done = 1 - s.guns.reloading / gunType(gun.item).reload;
			rect(cx - 25 * p - 1, cy + 14 * p - 1, 50 * p + 2, 3 * p + 2, 0, 0, 0, 0.6f);
			rect(cx - 25 * p, cy + 14 * p, 50 * p * done, 3 * p, 1, 1, 1, 0.95f);
		} else if (s.survival && loaded(gun) == 0 && s.inventory.countOf(Item.bullets) == 0) {
			centered(font, "no bullets", s.width, cy + 12 * p, p);
		} else if (s.survival && loaded(gun) == 0) {
			centered(font, "R to reload", s.width, cy + 12 * p, p);
		}
		// to the right of the hotbar, above it if there is no room
		char[32] text_ = 0;
		int n = s.survival ? snprintf(text_.ptr, text_.length, "%d / %d", loaded(gun), s.inventory.countOf(Item.bullets))
			: snprintf(text_.ptr, text_.length, "unlimited");
		float width = textWidth(font, text_[0 .. n], p), x = ui.barLeft + hotbarSlots * ui.slot + 8 * p, y = ui.barTop + 6 * p;
		if (x + width + 4 * p > s.width) {
			x = s.width - width - 6 * p;
			y = ui.barTop - 40 * p;
		}
		label(font, text_[0 .. n], x, y, p);
	}

	// where the time goes: averages and maxima of the last frames
	// which images are shown. Returns where the next line of text goes
	private float drawDebugText(ref AsciiBitfont font, ref const HudState s, float p) {
		float y = 6 * p;
		if (s.debugView == debugOverview) {
			foreach (i; 0 .. cast(int) overviewViews.length) {
				float left = s.width * (i % overviewColumns) / overviewColumns, top = s.height * (i / overviewColumns) / overviewColumns;
				label(font, debugViews[overviewViews[i]].name, cast(int) left + 4 * p, cast(int) top + 3 * p, p);
			}
		} else if (s.debugView < debugViewCount) {
			auto view = &debugViews[s.debugView - firstDebugView];
			char[200] line = 0;
			int n = snprintf(line.ptr, line.length, "%s: %s", view.name.ptr, view.text.ptr);
			// as many words in a row as there is room for
			int start = 0;
			while (start < n) {
				int end = start;
				foreach (i; start + 1 .. n + 1) {
					if (i < n && line[i] != ' ') continue;
					if (end > start && textWidth(font, line[start .. i], p) > s.width - 12 * p) break;
					end = i;
				}
				rect(4 * p, y - 2 * p, textWidth(font, line[start .. end], p) + 5 * p, 15 * p, 0, 0, 0, 0.6f);
				label(font, line[start .. end], 6 * p, y, p);
				y += 15 * p;
				start = end + 1;
			}
		}
		return y;
	}

	private void drawPerf(ref AsciiBitfont font, ref const Perf perf, float width, float p) {
		if (perf.count == 0) return;
		p = p < 2 ? 1 : cast(int) (p * 0.5f + 0.5f);
		enum float columns = 322, row = 14;
		float left = width - (columns + 6) * p, top = 6 * p, y = top;
		size_t background = count;
		rect(0, 0, 0, 0, 0.02f, 0.02f, 0.04f, 0.82f); // gets its size at the end
		char[96] line = 0;
		ref const(FramePerf) last() { return perf.back(0); }

		void write(const(char)[] s, float x, float r, float g, float b) {
			text(font, s, left + x * p, y, p, r, g, b, 1);
		}
		// ends at x
		void number(float value, float x) {
			char[16] digits = 0;
			int n = snprintf(digits.ptr, digits.length, value < 99.95f ? "%.2f".ptr : "%.0f".ptr, value);
			write(digits[0 .. n], x - textWidth(font, digits[0 .. n], 1), 1, 1, 1);
		}
		float peak, total = perf.average((ref const FramePerf f) => f.total, peak);
		float scale = total > 0.01f ? total : 0.01f; // a full bar is the whole frame
		void part(const(char)[] name, float value, float largest, float r, float g, float b) {
			write(name, 6, 0.8f, 0.8f, 0.82f);
			number(value, 178);
			number(largest, 226);
			float share = value / scale;
			rect(left + 234 * p, y + 4 * p, 82 * p, 6 * p, 1, 1, 1, 0.08f);
			rect(left + 234 * p, y + 4 * p, 82 * p * (share > 1 ? 1 : share), 6 * p, r, g, b, 1);
			y += row * p;
		}
		void heading(const(char)[] name) {
			y += 4 * p;
			write(name, 3, 1, 0.85f, 0.45f);
			y += row * p;
		}

		int n = snprintf(line.ptr, line.length, "%.0f fps, %.1f ms (max %.1f)", 1000 / scale, total, peak);
		write(line[0 .. n], 3, 1, 1, 1);
		y += row * p;
		n = snprintf(line.ptr, line.length, "%s, %u x %u", last.pathTracing ? "path tracer".ptr : "rasterizer".ptr, last.width, last.height);
		write(line[0 .. n], 3, 0.8f, 0.8f, 0.82f);
		y += row * p;
		write(perf.verdict, 3, 0.55f, 0.9f, 0.55f);
		y += (row + 2) * p;

		// the last frames, the line is at 60 fps (or at the average if that is slower)
		enum float graph = 34;
		float full = 2 * (total > 1000 / 60.0f ? total : 1000 / 60.0f);
		foreach (i; 0 .. perf.count) {
			float whole = perf.back(i).total / full, gpu = perf.back(i).gpuTotal / full;
			if (whole > 1) whole = 1;
			if (gpu > whole) gpu = whole;
			float x = left + (3 + (perfWindow - 1 - i) * 2.64f) * p;
			rect(x, y + graph * (1 - whole) * p, 2.64f * p, graph * (whole - gpu) * p, 0.45f, 0.65f, 0.95f, 1);
			rect(x, y + graph * (1 - gpu) * p, 2.64f * p, graph * gpu * p, 0.95f, 0.55f, 0.25f, 1);
		}
		rect(left + 3 * p, y + graph * 0.5f * p, (columns - 6) * p, p, 1, 1, 1, 0.5f);
		y += graph * p;

		heading("gpu (ms)");
		y -= row * p;
		write("average", 178 - textWidth(font, "average", 1), 0.6f, 0.6f, 0.62f);
		write("max", 226 - textWidth(font, "max", 1), 0.6f, 0.6f, 0.62f);
		y += row * p;
		if (!last.gpuMeasured) {
			write("this device cannot measure it", 6, 0.8f, 0.8f, 0.82f);
			y += row * p;
		} else {
			foreach (i; 0 .. cast(int) GpuPass.count) {
				float most, value = perf.average((ref const FramePerf f) => f.gpu[i], most);
				if (most > 0) part(gpuNames[i], value, most, 0.95f, 0.55f, 0.25f);
			}
			float most, value = perf.average((ref const FramePerf f) => f.gpuTotal, most);
			part("together", value, most, 0.95f, 0.55f, 0.25f);
		}
		foreach (i; 0 .. cast(int) CpuPart.count) {
			if (i == 0) heading("cpu, game thread (ms)");
			if (i == gameParts) heading("cpu, render thread (ms)");
			float most, value = perf.average((ref const FramePerf f) => f.cpu[i], most);
			// waiting is not work
			bool waits = i == CpuPart.image || i == CpuPart.scenewait || i == CpuPart.gpu;
			part(cpuNames[i], value, most, waits ? 0.40f : 0.45f, waits ? 0.42f : 0.65f, waits ? 0.48f : 0.95f);
		}
		y += 4 * p;
		n = snprintf(line.ptr, line.length, "%u draws, %u thousand triangles", last.draws, last.triangles / 1000);
		write(line[0 .. n], 3, 0.8f, 0.8f, 0.82f);
		y += row * p;
		n = snprintf(line.ptr, line.length, "%u meshes, %.0f MB", last.meshes, last.meshMegabytes);
		write(line[0 .. n], 3, 0.8f, 0.8f, 0.82f);
		y += row * p;
		if (perf.recording) {
			n = snprintf(line.ptr, line.length, "recording, %u frames", perf.recorded);
			write(line[0 .. n], 3, 1, 0.4f, 0.4f);
			y += row * p;
		}
		static immutable int[6] cornerX = [0, 1, 1, 0, 1, 0], cornerY = [0, 0, 1, 0, 1, 1];
		foreach (i; 0 .. 6) {
			vertices[background + i].x = left + cornerX[i] * columns * p;
			vertices[background + i].y = top - 3 * p + cornerY[i] * (y - top + 5 * p);
		}
	}

	// the contents of a slot without what hangs on the cursor
	private static Stack shown(ref const HudState s, Stack stack, int slot) {
		if (slot != s.carried || stack.item == 0) return stack;
		if (!s.carryOne || stack.count <= 1) return Stack();
		stack.count--;
		return stack;
	}

	// creative mode: everything there is
	private void drawBlocks(ref AsciiBitfont font, ref const HudState s, ref const UiLayout ui) {
		float p = ui.p, gh = rowsFor(creativeItems.length, gridColumns) * ui.slot;
		panel(ui.gridLeft, ui.gridTop, gridColumns * ui.slot, gh, p);
		int hovered = ui.itemAt(s.mouseX, s.mouseY);
		foreach (i; 0 .. cast(int) creativeItems.length) {
			float x = ui.gridLeft + (i % gridColumns) * ui.slot, y = ui.gridTop + (i / gridColumns) * ui.slot;
			drawSlot(font, x, y, ui.slot, p, false, i == hovered, Stack(creativeItems[i], 1));
		}
		centered(font, "blocks", s.width, ui.gridTop - 18 * p, p);
		centered(font, "click or press 1-9 to put a block into the hotbar, E to close", s.width, ui.gridTop + gh + 6 * p, p);
		if (hovered >= 0) tooltip(font, s, p, itemName(creativeItems[hovered]), null, false);
	}

	// survival mode: what can be made and what is there
	private void drawInventory(ref AsciiBitfont font, ref const HudState s, ref const UiLayout ui) {
		float p = ui.p;
		panel(ui.gridLeft, ui.gridTop, gridColumns * ui.slot, rowsFor(recipes.length, gridColumns) * ui.slot, p);
		centered(font, "crafting", s.width, ui.gridTop - 16 * p, p);
		int recipe = ui.recipeAt(s.mouseX, s.mouseY);
		foreach (i; 0 .. cast(int) recipes.length) {
			float x = ui.gridLeft + (i % gridColumns) * ui.slot, y = ui.gridTop + (i / gridColumns) * ui.slot;
			drawSlot(font, x, y, ui.slot, p, false, i == recipe, Stack(recipes[i].item, recipes[i].count));
			if (s.recipeState[i] == 0) rect(x + p, y + p, ui.slot - 2 * p, ui.slot - 2 * p, 0.05f, 0.05f, 0.06f, 0.72f);
			else if (s.recipeState[i] == 1) rect(x + p, y + p, ui.slot - 2 * p, ui.slot - 2 * p, 0.25f, 0.18f, 0.02f, 0.55f);
		}
		panel(ui.inventoryLeft, ui.inventoryTop, inventoryColumns * ui.slot, 3 * ui.slot, p);
		panel(ui.armorLeft, ui.inventoryTop, ui.slot, ui.slot, p);
		centered(font, "inventory", s.width, ui.inventoryTop - 16 * p, p);
		int slot = ui.slotAt(s.mouseX, s.mouseY);
		foreach (i; hotbarSlots .. inventorySlots) {
			int k = i - hotbarSlots;
			float x = ui.inventoryLeft + (k % inventoryColumns) * ui.slot, y = ui.inventoryTop + (k / inventoryColumns) * ui.slot;
			drawSlot(font, x, y, ui.slot, p, false, i == slot, shown(s, s.inventory.slots[i], i));
		}
		drawSlot(font, ui.armorLeft, ui.inventoryTop, ui.slot, p, false, slot == armorSlot, shown(s, s.inventory.slots[armorSlot], armorSlot));
		if (s.carried >= 0 && s.inventory.slots[s.carried].item != 0) {
			Stack stack = s.inventory.slots[s.carried];
			if (s.carryOne) stack.count = 1;
			drawStack(font, s.mouseX - ui.slot * 0.5f, s.mouseY - ui.slot * 0.5f, ui.slot, p, stack);
		} else if (recipe >= 0) {
			// what it needs
			char[128] needs = 0;
			size_t n = 0;
			const Recipe* r = &recipes[recipe];
			foreach (ref need; r.needs) {
				if (need.item == 0) continue;
				n += snprintf(needs.ptr + n, needs.length - n, "%s%d %s", n > 0 ? ", ".ptr : "".ptr, need.count, itemName(need.item).ptr);
				if (n > needs.length - 1) n = needs.length - 1;
			}
			const(char)[] station = r.station == Station.craftingTable ? "close to a crafting table" : r.station == Station.furnace ? "close to a furnace" : null;
			tooltip(font, s, p, itemName(r.item), needs[0 .. n], s.recipeState[recipe] == 0, station, s.recipeState[recipe] != 2);
		} else if (slot >= 0 && s.inventory.slots[slot].item != 0) {
			tooltip(font, s, p, itemName(s.inventory.slots[slot].item), null, false);
		} else if (slot == armorSlot) {
			tooltip(font, s, p, "armor", null, false);
		}
	}

	// text next to the cursor
	private void tooltip(ref AsciiBitfont font, ref const HudState s, float p, const(char)[] title, const(char)[] second, bool missing,
			const(char)[] third = null, bool away = false) {
		float width = textWidth(font, title, p);
		int rows = 1;
		foreach (line; cast(const(char)[][2]) [second, third]) {
			if (line.length == 0) continue;
			rows++;
			if (textWidth(font, line, p) > width) width = textWidth(font, line, p);
		}
		float x = s.mouseX + 10 * p, y = s.mouseY - 14 * p;
		if (x + width + 4 * p > s.width) x = s.width - width - 4 * p;
		if (y < 3 * p) y = 3 * p;
		rect(x - 3 * p, y - 2 * p, width + 6 * p, 13 * p * rows + 2 * p, 0.08f, 0.04f, 0.14f, 0.95f);
		label(font, title, x, y, p);
		if (second.length > 0) text(font, second, x, y + 13 * p, p, missing ? 1.0f : 0.6f, missing ? 0.5f : 1.0f, 0.5f, 1);
		if (third.length > 0) text(font, third, x, y + 13 * p * (rows - 1), p, away ? 1.0f : 0.6f, away ? 0.8f : 1.0f, 0.4f, 1);
	}

	// ten hearts, ten pieces of food, and the air while diving. y: top of the row
	private void drawHealth(ref const HudState s, float left, float y, float width, float p) {
		static immutable string[7] heart = [".##.##.", "#######", "#######", "#######", ".#####.", "..###..", "...#..."];
		static immutable string[7] food = ["...###.", "..#####", "..#####", "..####.", ".####..", "##.....", "##....."];
		static immutable string[7] bubble = ["..###..", ".#...#.", "#..#..#", "#.....#", "#.....#", ".#...#.", "..###.."];
		foreach (i; 0 .. 10) {
			float x = left + i * 9 * p;
			picture(heart, x + p, y + p, p, 0, 0, 0, 0.7f, 7);
			picture(heart, x, y, p, 0.25f, 0.05f, 0.05f, 0.9f, 7);
			if (s.health > i * 2) picture(heart, x, y, p, 0.92f, 0.12f, 0.12f, 1, s.health > i * 2 + 1 ? 7 : 4);
			// from the right to the left
			float fx = left + width - 7 * p - i * 9 * p;
			picture(food, fx + p, y + p, p, 0, 0, 0, 0.7f, 7);
			picture(food, fx, y, p, 0.20f, 0.13f, 0.07f, 0.9f, 7);
			if (s.food > i * 2) picture(food, fx, y, p, 0.80f, 0.50f, 0.22f, 1, s.food > i * 2 + 1 ? 7 : 4);
			if (s.air < 10 && s.air > i) picture(bubble, fx, y - 10 * p, p, 0.55f, 0.80f, 1, 1, 7);
		}
	}

	private void picture(ref const string[7] rows, float x, float y, float p, float r, float g, float b, float a, int columns) {
		foreach (j; 0 .. 7) {
			int start = -1;
			foreach (i; 0 .. columns + 1) {
				bool set = i < columns && rows[j][i] == '#';
				if (set && start < 0) start = i;
				if (!set && start >= 0) {
					rect(x + start * p, y + j * p, (i - start) * p, p, r, g, b, a);
					start = -1;
				}
			}
		}
	}

	private void centered(ref AsciiBitfont font, const(char)[] text, float width, float y, float p) {
		label(font, text, cast(int) ((width - textWidth(font, text, p)) * 0.5f), y, p);
	}

	// dark background with a bevel
	private void panel(float x, float y, float w, float h, float p) {
		rect(x - 3 * p, y - 3 * p, w + 6 * p, h + 6 * p, 0, 0, 0, 0.8f);
		rect(x - 2 * p, y - 2 * p, w + 4 * p, p, 1, 1, 1, 0.3f);
		rect(x - 2 * p, y - p, p, h + 3 * p, 1, 1, 1, 0.3f);
		rect(x - p, y + h + p, w + 3 * p, p, 0, 0, 0, 0.6f);
		rect(x + w + p, y - p, p, h + 2 * p, 0, 0, 0, 0.6f);
	}

	private void drawSlot(ref AsciiBitfont font, float x, float y, float size, float p, bool selected, bool hover, Stack stack) {
		rect(x + p, y + p, size - 2 * p, size - 2 * p, 0.55f, 0.55f, 0.60f, hover ? 0.55f : 0.22f);
		if (selected) {
			rect(x - p, y - p, size + 2 * p, 2 * p, 1, 1, 1, 1);
			rect(x - p, y + size - p, size + 2 * p, 2 * p, 1, 1, 1, 1);
			rect(x - p, y + p, 2 * p, size - 2 * p, 1, 1, 1, 1);
			rect(x + size - p, y + p, 2 * p, size - 2 * p, 1, 1, 1, 1);
		}
		drawStack(font, x, y, size, p, stack);
	}

	private void drawStack(ref AsciiBitfont font, float x, float y, float size, float p, Stack stack) {
		if (!isItem(stack.item)) return;
		icon(stack.item, x + 3 * p, y + 3 * p, size - 6 * p);
		if (stack.wear > 0) {
			// how much of the tool or of the magazine is left
			float left = isGun(stack.item) ? loaded(stack) / cast(float) gunType(stack.item).magazine : 1 - stack.wear / cast(float) durability(stack.item);
			rect(x + 3 * p, y + size - 4 * p, size - 6 * p, 2 * p, 0, 0, 0, 0.8f);
			rect(x + 3 * p, y + size - 4 * p, (size - 6 * p) * left, p, 1 - left, 0.3f + 0.6f * left, 0.1f, 1);
		}
		if (stack.count > 1) {
			char[8] number;
			int n = snprintf(number.ptr, number.length, "%d", stack.count);
			// small, to not cover the icon
			float small = p < 2 ? 1 : cast(int) (p * 0.5f + 0.5f);
			label(font, number[0 .. n], x + size - 2 * p - textWidth(font, number[0 .. n], small), y + size - 2 * p - 11 * small, small);
		}
	}

	private void icon(ubyte block, float x, float y, float size) {
		if (!iconReady[block]) makeIcon(block);
		float cell = size / iconSize;
		foreach (row; 0 .. iconSize) {
			// pixels of the same color become one rectangle
			int start = 0;
			foreach (column; 1 .. iconSize + 1) {
				uint c = icons[block][row * iconSize + start];
				if (column < iconSize && icons[block][row * iconSize + column] == c) continue;
				if (c != 0) {
					rect(x + start * cell, y + row * cell, (column - start) * cell, cell,
							(c & 255) / 255.0f, ((c >> 8) & 255) / 255.0f, ((c >> 16) & 255) / 255.0f, 1);
				}
				start = column;
			}
		}
	}

	// the newest lines above bottom, for some seconds or while typing, and the input line
	private void drawChat(ref AsciiBitfont font, ref const HudState s, float p, float bottom) {
		ChatLog* log = cast(ChatLog*) s.chat;
		ChatInput* input = cast(ChatInput*) s.input;
		float maxWidth = s.width - 12 * p;
		float lineHeight = 14 * p;
		float y = bottom;
		if (input.open) {
			// the end of a long line stays visible
			char[maxChatLength + 3] line = void;
			line[0] = '>';
			line[1] = ' ';
			line[2 .. 2 + input.length] = input.current();
			line[2 + input.length] = (cast(long) (s.time * 2) & 1) ? ' ' : '_';
			const(char)[] shown = line[0 .. 3 + input.length];
			while (shown.length > 1 && textWidth(font, shown, p) > maxWidth) shown = shown[1 .. $];
			rect(4 * p, y - 2 * p, s.width - 8 * p, lineHeight, 0, 0, 0, 0.55f);
			label(font, shown, 6 * p, y, p);
		}
		y -= lineHeight + 2 * p;
		int rows = input.open ? 16 : 8;
		for (int back = 0; back < log.count() && rows > 0; back++) {
			double time;
			const(char)[] text = log.get(back, time);
			if (!input.open && s.time - time > 10) break;
			// wrap long lines, the last piece is at the bottom
			size_t[16] starts;
			int pieces = 0;
			size_t i = 0;
			while (i < text.length && pieces < starts.length) {
				starts[pieces++] = i;
				size_t end = i + 1;
				while (end < text.length && textWidth(font, text[i .. end + 1], p) <= maxWidth) end++;
				i = end;
			}
			for (int k = pieces - 1; k >= 0 && rows > 0 && y > 30 * p; k--) {
				size_t end = k + 1 < pieces ? starts[k + 1] : text.length;
				const(char)[] piece = text[starts[k] .. end];
				rect(4 * p, y - 2 * p, textWidth(font, piece, p) + 5 * p, lineHeight, 0, 0, 0, 0.35f);
				label(font, piece, 6 * p, y, p);
				y -= lineHeight;
				rows--;
			}
		}
	}

	// width in window pixels of a single line
	static float textWidth(ref AsciiBitfont font, const(char)[] text, float pixelSize) {
		uint width = 0;
		foreach (char c; text) width += font.letters[c].width;
		return width * pixelSize;
	}

	// white text with a shadow
	void label(ref AsciiBitfont font, const(char)[] text, float x, float y, float pixelSize) {
		this.text(font, text, x + pixelSize, y + pixelSize, pixelSize, 0, 0, 0, 0.8f);
		this.text(font, text, x, y, pixelSize, 1, 1, 1, 1);
	}

	void text(ref AsciiBitfont font, const(char)[] text, float x, float y, float pixelSize, float r, float g, float b, float a) {
		if (text.length > 255) text = text[0 .. 255]; // createText has room for 256 characters
		if (text.length == 0) return;
		// createText returns 6 vertices (x, y, u, v) per character, its scale is in percent
		auto quads = font.createText(cast(string) text, x, y, pixelSize * 100);
		foreach (i; 0 .. 6 * text.length) {
			add(HudVertex(quads[i * 4], quads[i * 4 + 1], quads[i * 4 + 2], quads[i * 4 + 3], r, g, b, a));
		}
	}

	void rect(float x, float y, float w, float h, float r, float g, float b, float a) {
		HudVertex v0 = HudVertex(x, y, -1, -1, r, g, b, a);
		HudVertex v1 = v0, v2 = v0, v3 = v0;
		v1.x += w;
		v2.x += w;
		v2.y += h;
		v3.y += h;
		add(v0);
		add(v1);
		add(v2);
		add(v0);
		add(v2);
		add(v3);
	}

	private void add(HudVertex v) {
		if (count >= vertices.length) vertices.resize(count * 2 + 256);
		vertices[count++] = v;
	}
}
