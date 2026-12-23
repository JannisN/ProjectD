module mc.selection;

// The marker of the block that is aimed at: its edges as thin dark lines, and cracks while it is being broken.
// It is computed on the cpu as triangles on the screen, so it looks the same in both renderers and at every render
// scale. The lines are anti aliased by fading out over the last pixel on every side. What hides them is found by
// rays through the blocks.

import utils;
import mc.world;
import mc.models : selectionBounds;
import mc.vmath;
import mc.hud : HudVertex;
import core.stdc.math : sinf, cosf, sqrtf, tanf;

private enum int samples = 12; // rays per edge
private enum float[4] lineColor = [0.02f, 0.02f, 0.02f, 0.9f];
private enum float[4] crackColor = [0.04f, 0.03f, 0.03f, 0.8f];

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
	void build(ref World world, ref Camera camera, uint width, uint height, ref const RayHit hit, float progress) {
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
		float[3][2] corner;
		bool[2][3] visible; // sides of the box
		foreach (axis; 0 .. 3) {
			corner[0][axis] = block[axis] + lo[axis];
			corner[1][axis] = block[axis] + hi[axis];
			foreach (side; 0 .. 2) {
				if (side ? eye[axis] <= corner[1][axis] : eye[axis] >= corner[0][axis]) continue; // faces away
				// covered by the neighbour
				if (side ? hi[axis] >= 1 : lo[axis] <= 0) {
					int[3] n = block;
					n[axis] += side ? 1 : -1;
					if (isOpaqueCube(world.getBlock(n[0], n[1], n[2]))) continue;
				}
				visible[axis][side] = true;
			}
		}
		if (progress > 0) {
			foreach (axis; 0 .. 3) {
				foreach (side; 0 .. 2) {
					if (visible[axis][side]) cracks(world, corner, axis, side, progress);
				}
			}
		}
		// the edges, each one is between two sides
		float line = height / 720.0f * 2;
		if (line < 1.5f) line = 1.5f;
		foreach (axis; 0 .. 3) {
			int u = (axis + 1) % 3, v = (axis + 2) % 3;
			foreach (i; 0 .. 4) {
				int su = i & 1, sv = i >> 1;
				if (!visible[u][su] && !visible[v][sv]) continue;
				float[3] a, b;
				a[axis] = corner[0][axis];
				b[axis] = corner[1][axis];
				// a tiny bit in front of the block
				a[u] = b[u] = corner[su][u] + (visible[u][su] ? (su ? 0.002f : -0.002f) : 0);
				a[v] = b[v] = corner[sv][v] + (visible[v][sv] ? (sv ? 0.002f : -0.002f) : 0);
				edge(world, Vec3(a[0], a[1], a[2]), Vec3(b[0], b[1], b[2]), line);
			}
		}
	}

	// the parts of an edge that nothing hides
	private void edge(ref World world, Vec3 a, Vec3 b, float line) {
		Vec3 at(float s) {
			return add(a, mul(sub(b, a), s));
		}
		// where it changes between two samples
		float border(float shown, float covered) {
			foreach (i; 0 .. 5) {
				float middle = (shown + covered) * 0.5f;
				if (hidden(world, at(middle))) covered = middle;
				else shown = middle;
			}
			return shown;
		}
		float start = -1, last = 0;
		foreach (i; 0 .. samples + 1) {
			// not exactly at the corners, where several blocks meet
			float s = i == 0 ? 0.004f : i == samples ? 0.996f : i / cast(float) samples;
			bool h = hidden(world, at(s));
			if (!h && start < 0) start = i == 0 ? 0 : border(s, last);
			if (h && start >= 0) {
				segment(at(start), at(border(last, s)), line, line, lineColor);
				start = -1;
			}
			last = s;
		}
		if (start >= 0) segment(at(start), b, line, line, lineColor);
	}

	// jagged lines that grow from the middle to the border
	private void cracks(ref World world, ref const float[3][2] corner, int axis, int side, float progress) {
		enum int branches = 7, steps = 6;
		int iu = (axis + 1) % 3, iv = (axis + 2) % 3;
		uint seed = axis * 2 + side;
		Vec3 at(float x, float y) {
			float[3] p;
			p[axis] = corner[side][axis] + (side ? 0.002f : -0.002f);
			p[iu] = corner[0][iu] + (corner[1][iu] - corner[0][iu]) * x;
			p[iv] = corner[0][iv] + (corner[1][iv] - corner[0][iv]) * y;
			return Vec3(p[0], p[1], p[2]);
		}
		// blocks -> pixels
		Vec3 middle = at(0.5f, 0.5f);
		float distance = dot(sub(middle, camera.pos), camera.forward);
		float pixels = scaleY * height * 0.5f / (distance > 0.3f ? distance : 0.3f);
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
				float w0 = (0.036f * (1 - i / cast(float) steps) + 0.008f) * pixels;
				if (!hidden(world, at((u + nu) * 0.5f, (v + nv) * 0.5f))) segment(at(u, v), at(nu, nv), w0, w0 * 0.8f, crackColor);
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

	// a straight line with a width in pixels at both ends
	private void segment(Vec3 a, Vec3 b, float widthA, float widthB, float[4] color) {
		// cut off what is behind the camera
		enum float near = 0.05f;
		float za = dot(sub(a, camera.pos), camera.forward), zb = dot(sub(b, camera.pos), camera.forward);
		if (za < near && zb < near) return;
		if (za < near) a = add(a, mul(sub(b, a), (near - za) / (zb - za)));
		if (zb < near) b = add(b, mul(sub(a, b), (near - zb) / (za - zb)));
		float ax, ay, bx, by;
		project(a, ax, ay);
		project(b, bx, by);
		float dx = bx - ax, dy = by - ay, length = sqrtf(dx * dx + dy * dy);
		if (length < 0.01f) return;
		dx /= length;
		dy /= length;
		// thinner than a pixel: fainter instead
		if (widthA < 1) color[3] *= widthA;
		if (widthA < 1) widthA = 1;
		if (widthB < 1) widthB = 1;
		// 4 x 4 points, the outer ones are transparent. The ends reach as far as the sides, so that corners are closed
		HudVertex[4][4] v = void;
		foreach (i; 0 .. 4) {
			float half = (i < 2 ? widthA : widthB) * 0.5f;
			float along = i == 0 ? -half - 0.5f : i == 1 ? 0.5f - half : i == 2 ? half - 0.5f : half + 0.5f;
			float x = (i < 2 ? ax : bx) + dx * along, y = (i < 2 ? ay : by) + dy * along;
			foreach (j; 0 .. 4) {
				float across = j == 0 ? -half - 0.5f : j == 1 ? 0.5f - half : j == 2 ? half - 0.5f : half + 0.5f;
				bool inside = i > 0 && i < 3 && j > 0 && j < 3;
				v[i][j] = HudVertex(x - dy * across, y + dx * across, -1, -1, color[0], color[1], color[2], inside ? color[3] : 0);
			}
		}
		if (count + 54 > vertices.length) vertices.resize(count * 2 + 1024);
		foreach (i; 0 .. 3) {
			foreach (j; 0 .. 3) {
				// in the corners the diagonal starts at the inner point, so that they fade out in both directions
				if (i == j || i == 1 || j == 1) {
					triangle(v[i][j], v[i + 1][j], v[i + 1][j + 1]);
					triangle(v[i][j], v[i + 1][j + 1], v[i][j + 1]);
				} else {
					triangle(v[i][j], v[i + 1][j], v[i][j + 1]);
					triangle(v[i + 1][j], v[i + 1][j + 1], v[i][j + 1]);
				}
			}
		}
	}

	private void project(Vec3 p, ref float x, ref float y) {
		Vec3 d = sub(p, camera.pos);
		float z = dot(d, camera.forward);
		x = (dot(d, camera.right) * scaleX / z * 0.5f + 0.5f) * width;
		y = (0.5f - dot(d, camera.up) * scaleY / z * 0.5f) * height;
	}

	private void triangle(ref const HudVertex a, ref const HudVertex b, ref const HudVertex c) {
		vertices[count++] = a;
		vertices[count++] = b;
		vertices[count++] = c;
	}
}
