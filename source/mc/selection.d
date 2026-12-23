module mc.selection;

// The marker of the block that is aimed at: a thin frame that lies on its faces, a faint glow on the face where
// a new block would go, and cracks while it is being broken. It is computed on the cpu as triangles on the
// screen, so it looks the same in both renderers and at every render scale. What hides it is found by rays
// through the blocks: every frame is made of short pieces, and those behind another block are left out.

import utils;
import mc.world;
import mc.models : selectionBounds;
import mc.vmath;
import mc.hud : HudVertex;
import core.stdc.math : sinf, cosf, sqrtf, tanf, fabsf;

private enum int pieces = 8; // of every side of a frame

struct Selection {
	Vector!HudVertex vertices; // only the first count are valid
	size_t count;
	private Camera camera;
	private float width = 0, height = 0, scaleX = 0, scaleY = 0;
	private RayHit target;

	const(HudVertex)[] slice() {
		return count == 0 ? null : vertices[0 .. count];
	}

	// width, height: of the window in pixels. progress: 0 .. 1, how far the block is broken
	void build(ref World world, ref Camera camera, uint width, uint height, ref const RayHit hit, float progress, float time) {
		count = 0;
		if (!hit.hit) return;
		this.camera = camera;
		this.width = width;
		this.height = height;
		target = hit;
		scaleY = 1 / tanf(camera.fov * 0.5f);
		scaleX = scaleY * height / width;
		float[3] lo, hi, eye = [camera.pos.x, camera.pos.y, camera.pos.z];
		int[3] block = [hit.x, hit.y, hit.z];
		selectionBounds(world.getBlock(hit.x, hit.y, hit.z), lo, hi);
		// as wide as a 45th of a block, but always more than one pixel
		Vec3 middle = Vec3(hit.x + (lo[0] + hi[0]) * 0.5f, hit.y + (lo[1] + hi[1]) * 0.5f, hit.z + (lo[2] + hi[2]) * 0.5f);
		float distance = dot(sub(middle, camera.pos), camera.forward);
		float line = 1.6f * 2 * distance / (scaleY * height);
		if (line < 0.022f) line = 0.022f;
		int aimed = -1; // the face that the ray came through
		int[3] step = [hit.px - hit.x, hit.py - hit.y, hit.pz - hit.z];
		foreach (axis; 0 .. 3) {
			if (step[axis] != 0) aimed = axis * 2 + (step[axis] > 0 ? 1 : 0);
		}
		foreach (axis; 0 .. 3) {
			foreach (side; 0 .. 2) {
				float plane = block[axis] + (side ? hi[axis] : lo[axis]);
				if (side ? eye[axis] <= plane : eye[axis] >= plane) continue; // faces away
				// covered by the neighbour
				if (side ? hi[axis] >= 1 : lo[axis] <= 0) {
					int[3] n = block;
					n[axis] += side ? 1 : -1;
					if (isOpaqueCube(world.getBlock(n[0], n[1], n[2]))) continue;
				}
				Face f;
				f.axis = axis;
				f.u = (axis + 1) % 3;
				f.v = (axis + 2) % 3;
				f.plane = plane + (side ? 0.002f : -0.002f);
				f.u0 = block[f.u] + lo[f.u];
				f.u1 = block[f.u] + hi[f.u];
				f.v0 = block[f.v] + lo[f.v];
				f.v1 = block[f.v] + hi[f.v];
				if (axis * 2 + side == aimed) glow(world, f, 0.075f + 0.035f * sinf(time * 4));
				if (progress > 0) cracks(world, f, progress, axis * 2 + side);
				frame(world, f, line, eye);
			}
		}
	}

	// ---- one face of the box ----

	private struct Face {
		int axis, u, v;
		float plane, u0, u1, v0, v1;

		Vec3 at(float u_, float v_) const {
			float[3] p;
			p[axis] = plane;
			p[u] = u_;
			p[v] = v_;
			return Vec3(p[0], p[1], p[2]);
		}
	}

	private void frame(ref World world, ref const Face f, float line, ref const float[3] eye) {
		float most = f.u1 - f.u0 < f.v1 - f.v0 ? f.u1 - f.u0 : f.v1 - f.v0;
		if (line > most * 0.2f) line = most * 0.2f;
		// position at a distance from the edge, s: along the edge
		Vec3 inset(int edge, float d, float s) {
			float a = f.u0 + d, b = f.u1 - d, c = f.v0 + d, e = f.v1 - d;
			if (edge == 0) return f.at(a + (b - a) * s, c);
			if (edge == 1) return f.at(b, c + (e - c) * s);
			if (edge == 2) return f.at(a + (b - a) * s, e);
			return f.at(a, c + (e - c) * s);
		}
		foreach (edge; 0 .. 4) {
			// is it on the outline of the whole box: the face on the other side of the edge is not visible
			int other = (edge & 1) ? f.u : f.v;
			bool high = edge == 1 || edge == 2;
			float border = edge == 0 ? f.v0 : edge == 1 ? f.u1 : edge == 2 ? f.v1 : f.u0;
			bool outline = high ? eye[other] <= border : eye[other] >= border;
			foreach (i; 0 .. pieces) {
				float s0 = i / cast(float) pieces, s1 = (i + 1) / cast(float) pieces;
				if (hidden(world, inset(edge, line * 0.5f, (s0 + s1) * 0.5f))) continue;
				Vec3 a = inset(edge, 0, s0), b = inset(edge, 0, s1);
				Vec3 c = inset(edge, line, s1), d = inset(edge, line, s0);
				float[4] light = [1, 1, 1, 0.80f], shade = [0, 0, 0, 0.42f], none = [0, 0, 0, 0];
				quad(a, b, c, d, light, light);
				// a soft shadow on the inside, and outside of the outline, so that it stands out on every color
				quad(d, c, inset(edge, line * 3, s1), inset(edge, line * 3, s0), shade, none);
				if (outline) feather(a, b, f.at((f.u0 + f.u1) * 0.5f, (f.v0 + f.v1) * 0.5f), shade);
			}
		}
	}

	private void glow(ref World world, ref const Face f, float strength) {
		enum int cells = 4;
		float[4] color = [1, 1, 1, strength];
		foreach (i; 0 .. cells * cells) {
			float a = f.u0 + (f.u1 - f.u0) * (i % cells) / cells, b = f.u0 + (f.u1 - f.u0) * (i % cells + 1) / cells;
			float c = f.v0 + (f.v1 - f.v0) * (i / cells) / cells, d = f.v0 + (f.v1 - f.v0) * (i / cells + 1) / cells;
			if (hidden(world, f.at((a + b) * 0.5f, (c + d) * 0.5f))) continue;
			quad(f.at(a, c), f.at(b, c), f.at(b, d), f.at(a, d), color, color);
		}
	}

	// jagged lines that grow from the middle to the border
	private void cracks(ref World world, ref const Face f, float progress, uint seed) {
		enum int branches = 7, steps = 6;
		float sizeU = f.u1 - f.u0, sizeV = f.v1 - f.v0;
		foreach (branch; 0 .. branches) {
			uint h = hash2(branch, cast(int) seed, 4711);
			float angle = (branch + (h % 100) / 140.0f) * 6.2831853f / branches;
			float u = 0.5f + 0.06f * cosf(angle), v = 0.5f + 0.06f * sinf(angle);
			float length = progress * steps * (0.75f + ((h >> 8) % 100) / 200.0f);
			foreach (i; 0 .. steps) {
				float part = length - i > 1 ? 1 : length - i;
				if (part <= 0) break;
				h = hash2(cast(int) h, i, 99);
				float bend = angle + ((h % 200) / 100.0f - 1) * 0.9f;
				float nu = u + cosf(bend) * 0.10f * part, nv = v + sinf(bend) * 0.10f * part;
				if (nu < 0.02f || nu > 0.98f || nv < 0.02f || nv > 0.98f) break;
				float w0 = 0.018f * (1 - i / cast(float) steps) + 0.004f, w1 = w0 * 0.8f;
				float sideU = -sinf(bend), sideV = cosf(bend);
				Vec3 at(float x, float y) {
					return f.at(f.u0 + x * sizeU, f.v0 + y * sizeV);
				}
				float[4] color = [0.04f, 0.03f, 0.03f, 0.75f];
				if (!hidden(world, at((u + nu) * 0.5f, (v + nv) * 0.5f))) {
					quad(at(u + sideU * w0, v + sideV * w0), at(nu + sideU * w1, nv + sideV * w1),
							at(nu - sideU * w1, nv - sideV * w1), at(u - sideU * w0, v - sideV * w0), color, color);
				}
				u = nu;
				v = nv;
			}
		}
	}

	// is another block between the eye and the point
	private bool hidden(ref World world, Vec3 p) {
		Vec3 d = sub(p, camera.pos);
		float distance = sqrtf(dot(d, d));
		if (distance < 0.01f) return false;
		d = mul(d, 1 / distance);
		RayHit h = raycast(world, camera.pos.x, camera.pos.y, camera.pos.z, d.x, d.y, d.z, distance);
		return h.hit && h.distance < distance - 0.01f && (h.x != target.x || h.y != target.y || h.z != target.z);
	}

	// ---- triangles on the screen ----

	private bool project(Vec3 p, ref float x, ref float y) {
		Vec3 d = sub(p, camera.pos);
		float z = dot(d, camera.forward);
		if (z < 0.05f) return false; // behind the camera
		x = (dot(d, camera.right) * scaleX / z * 0.5f + 0.5f) * width;
		y = (0.5f - dot(d, camera.up) * scaleY / z * 0.5f) * height;
		return true;
	}

	// the first color belongs to a and b, the second one to c and d
	private void quad(Vec3 a, Vec3 b, Vec3 c, Vec3 d, float[4] first, float[4] second) {
		HudVertex[4] v;
		Vec3[4] p = [a, b, c, d];
		foreach (i; 0 .. 4) {
			float x, y;
			if (!project(p[i], x, y)) return;
			v[i] = vertex(x, y, i < 2 ? first : second);
		}
		push(v);
	}

	// two pixels that fade out on the side of the edge a b that is away from the point inside
	private void feather(Vec3 a, Vec3 b, Vec3 inside, float[4] color) {
		float ax, ay, bx, by, mx, my;
		if (!project(a, ax, ay) || !project(b, bx, by) || !project(inside, mx, my)) return;
		float dx = bx - ax, dy = by - ay, length = sqrtf(dx * dx + dy * dy);
		if (length < 0.01f) return;
		float nx = dy / length * 2, ny = -dx / length * 2;
		if (nx * (mx - ax) + ny * (my - ay) > 0) {
			nx = -nx;
			ny = -ny;
		}
		float[4] none = [color[0], color[1], color[2], 0];
		HudVertex[4] v = [vertex(ax, ay, color), vertex(bx, by, color), vertex(bx + nx, by + ny, none), vertex(ax + nx, ay + ny, none)];
		push(v);
	}

	private static HudVertex vertex(float x, float y, float[4] c) {
		return HudVertex(x, y, -1, -1, c[0], c[1], c[2], c[3]);
	}

	private void push(ref const HudVertex[4] v) {
		static immutable int[6] order = [0, 1, 2, 0, 2, 3];
		if (count + 6 > vertices.length) vertices.resize(count * 2 + 512);
		foreach (i; order) vertices[count++] = v[i];
	}
}
