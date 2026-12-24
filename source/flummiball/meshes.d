module flummiball.meshes;

// Simple shapes for the items and the ball, all in one vertex buffer.

import flummiball.math;
import flummiball.level : List;

struct Mesh {
	int first, count; // vertices
}
enum int meshFloats = 6; // position, normal

List!float meshVertices;
Mesh cube, sphere, cylinder, cone, torus, crystal;

private void put(Vec3 p, Vec3 n) {
	float[meshFloats] v = [p.x, p.y, p.z, n.x, n.y, n.z];
	foreach (value; v) meshVertices.put(value);
}
private void flat(Vec3 a, Vec3 b, Vec3 c) {
	Vec3 n = normalize(cross(b - a, c - a));
	put(a, n); put(b, n); put(c, n);
}
private int vertexCount() { return cast(int)(meshVertices.length / meshFloats); }
private Mesh since(int first) { return Mesh(first, vertexCount - first); }

// grid of points of a round surface, point gets angles as fractions of a full circle
private Mesh surface(int columns, int rows, scope void delegate(float u, float v, out Vec3 p, out Vec3 n) point) {
	int first = vertexCount;
	immutable int[2][6] corners = [[0, 0], [1, 0], [1, 1], [0, 0], [1, 1], [0, 1]];
	foreach (r; 0 .. rows) {
		foreach (c; 0 .. columns) {
			foreach (k; corners) {
				Vec3 p, n;
				point(cast(float)(c + k[0]) / columns, cast(float)(r + k[1]) / rows, p, n);
				put(p, n);
			}
		}
	}
	return since(first);
}
private Vec3 circle(float u, float y = 0) { return Vec3(cosf(u * 2 * pi), y, sinf(u * 2 * pi)); }

// all of them have radius 1 and height 2 (from -1 to 1) around the origin
void buildMeshes() {
	int first = vertexCount;
	foreach (axis; 0 .. 3) {
		foreach (side; 0 .. 2) {
			float s = side == 0 ? -1 : 1;
			Vec3 n = Vec3(axis == 0 ? s : 0, axis == 1 ? s : 0, axis == 2 ? s : 0);
			Vec3 a = Vec3(n.y, n.z, n.x), b = cross(n, a);
			flat(n - a - b, n + a - b, n + a + b);
			flat(n - a - b, n + a + b, n - a + b);
		}
	}
	cube = since(first);

	sphere = surface(40, 24, (float u, float v, out Vec3 p, out Vec3 n) {
		p = circle(u) * sinf(v * pi) + Vec3(0, cosf(v * pi), 0);
		n = p;
	});

	first = vertexCount;
	surface(24, 1, (float u, float v, out Vec3 p, out Vec3 n) {
		p = circle(u, v * 2 - 1);
		n = circle(u);
	});
	foreach (i; 0 .. 24) {
		flat(Vec3(0, 1, 0), circle((i + 1) / 24.0f, 1), circle(i / 24.0f, 1));
		flat(Vec3(0, -1, 0), circle(i / 24.0f, -1), circle((i + 1) / 24.0f, -1));
	}
	cylinder = since(first);

	first = vertexCount;
	surface(24, 1, (float u, float v, out Vec3 p, out Vec3 n) {
		p = circle(u) * (1 - v) + Vec3(0, v * 2 - 1, 0);
		n = normalize(circle(u, 0.5));
	});
	foreach (i; 0 .. 24) flat(Vec3(0, -1, 0), circle(i / 24.0f, -1), circle((i + 1) / 24.0f, -1));
	cone = since(first);

	// ring in the plane y = 0
	torus = surface(32, 10, (float u, float v, out Vec3 p, out Vec3 n) {
		Vec3 c = circle(u);
		n = c * cosf(v * 2 * pi) + Vec3(0, sinf(v * 2 * pi), 0);
		p = c * 0.85f + n * 0.15f;
	});

	// cut gem: flat top, belt, point at the bottom
	first = vertexCount;
	foreach (i; 0 .. 8) {
		Vec3 a = circle(i / 8.0f), b = circle((i + 1) / 8.0f), m = circle((i + 0.5f) / 8.0f);
		Vec3 top0 = a * 0.55f + Vec3(0, 0.6, 0), top1 = b * 0.55f + Vec3(0, 0.6, 0);
		Vec3 belt0 = a + Vec3(0, 0.15, 0), belt1 = b + Vec3(0, 0.15, 0), middle = m * 1.0f + Vec3(0, 0.15, 0);
		flat(Vec3(0, 0.6, 0), top1, top0);
		flat(top0, middle, belt0);
		flat(top0, top1, middle);
		flat(top1, belt1, middle);
		flat(belt0, middle, Vec3(0, -1, 0));
		flat(middle, belt1, Vec3(0, -1, 0));
	}
	crystal = since(first);
}
