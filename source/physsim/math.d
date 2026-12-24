module physsim.math;

// Vectors, rotations, matrices, small linear solvers and a growing list.
// Right handed, y is up, SI units everywhere.

import object;
import ldc.intrinsics : llvm_sqrt, llvm_fabs, llvm_floor;

extern(C) double sin(double);
extern(C) double cos(double);

enum float pi = 3.14159265358979f;

pragma(inline, true) {
	float sqrt(float x) { return llvm_sqrt(x); }
	float abs(float x) { return llvm_fabs(x); }
	float floor(float x) { return llvm_floor(x); }
	float min(float a, float b) { return a < b ? a : b; }
	float max(float a, float b) { return a > b ? a : b; }
	int min(int a, int b) { return a < b ? a : b; }
	int max(int a, int b) { return a > b ? a : b; }
	float clamp(float x, float low, float high) { return x < low ? low : x > high ? high : x; }
	int clamp(int x, int low, int high) { return x < low ? low : x > high ? high : x; }
	float mix(float a, float b, float t) { return a + (b - a) * t; }
	float square(float x) { return x * x; }
}
float sinf(float x) { return cast(float)sin(x); }
float cosf(float x) { return cast(float)cos(x); }

struct Vec3 {
	float x = 0, y = 0, z = 0;

	pragma(inline, true):
	Vec3 opBinary(string op)(Vec3 o) const if (op == "+" || op == "-" || op == "*") {
		return mixin("Vec3(x " ~ op ~ " o.x, y " ~ op ~ " o.y, z " ~ op ~ " o.z)");
	}
	Vec3 opBinary(string op : "*")(float s) const { return Vec3(x * s, y * s, z * s); }
	Vec3 opUnary(string op : "-")() const { return Vec3(-x, -y, -z); }
	void opOpAssign(string op)(Vec3 o) if (op == "+" || op == "-") {
		mixin("x " ~ op ~ "= o.x; y " ~ op ~ "= o.y; z " ~ op ~ "= o.z;");
	}
	void opOpAssign(string op : "*")(float s) { x *= s; y *= s; z *= s; }
	float opIndex(size_t i) const { return i == 0 ? x : i == 1 ? y : z; }
	float length() const { return sqrt(x * x + y * y + z * z); }
	float lengthSquared() const { return x * x + y * y + z * z; }
}

pragma(inline, true) {
	float dot(Vec3 a, Vec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
	Vec3 cross(Vec3 a, Vec3 b) {
		return Vec3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
	}
	Vec3 mix(Vec3 a, Vec3 b, float t) { return a + (b - a) * t; }
	Vec3 minimum(Vec3 a, Vec3 b) { return Vec3(min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)); }
	Vec3 maximum(Vec3 a, Vec3 b) { return Vec3(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)); }
	Vec3 axis(int i) { return Vec3(i == 0, i == 1, i == 2); }
}
// the zero vector stays zero
Vec3 normalize(Vec3 v) {
	float l = v.length;
	return l > 1e-12f ? v * (1 / l) : Vec3(0, 0, 0);
}
Vec3 anyPerpendicular(Vec3 n) {
	return normalize(cross(n, abs(n.y) < 0.9f ? Vec3(0, 1, 0) : Vec3(1, 0, 0)));
}
Vec3 limitLength(Vec3 v, float limit) {
	float l = v.length;
	return l > limit ? v * (limit / l) : v;
}

struct Quaternion {
	float x = 0, y = 0, z = 0, w = 1;

	static Quaternion rotation(Vec3 axis, float angle) {
		float s = sinf(angle / 2);
		return Quaternion(axis.x * s, axis.y * s, axis.z * s, cosf(angle / 2));
	}
	// exponential map: rotation by |v| radians around v
	static Quaternion fromVector(Vec3 v) {
		float angle = v.length;
		if (angle < 1e-4f) return Quaternion(v.x / 2, v.y / 2, v.z / 2, 1).normalized;
		return rotation(v * (1 / angle), angle);
	}
	// shortest rotation that turns the unit vector a into b
	static Quaternion between(Vec3 a, Vec3 b) {
		float d = dot(a, b);
		if (d < -0.9999f) return rotation(anyPerpendicular(a), pi);
		Vec3 c = cross(a, b);
		return Quaternion(c.x, c.y, c.z, 1 + d).normalized;
	}
	Quaternion normalized() const {
		float l = 1 / sqrt(x * x + y * y + z * z + w * w);
		return Quaternion(x * l, y * l, z * l, w * l);
	}
	Quaternion inverse() const { return Quaternion(-x, -y, -z, w); }
	// first o, then this
	Quaternion opBinary(string op : "*")(Quaternion o) const {
		return Quaternion(
			w * o.x + x * o.w + y * o.z - z * o.y,
			w * o.y - x * o.z + y * o.w + z * o.x,
			w * o.z + x * o.y - y * o.x + z * o.w,
			w * o.w - x * o.x - y * o.y - z * o.z);
	}
	Vec3 rotate(Vec3 v) const {
		Vec3 q = Vec3(x, y, z);
		Vec3 t = cross(q, v) * 2;
		return v + t * w + cross(q, t);
	}
}
Quaternion approach(Quaternion a, Quaternion b, float t) {
	float sign = a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w < 0 ? -1 : 1;
	return Quaternion(mix(a.x, b.x * sign, t), mix(a.y, b.y * sign, t), mix(a.z, b.z * sign, t), mix(a.w, b.w * sign, t)).normalized;
}

// symmetric 3x3 matrix
struct Sym3 {
	float xx = 0, yy = 0, zz = 0, xy = 0, xz = 0, yz = 0;

	pragma(inline, true):
	Vec3 opBinary(string op : "*")(Vec3 v) const {
		return Vec3(xx * v.x + xy * v.y + xz * v.z, xy * v.x + yy * v.y + yz * v.z, xz * v.x + yz * v.y + zz * v.z);
	}
	// this += s * v v^T
	void addOuter(Vec3 v, float s) {
		Vec3 t = v * s;
		xx += t.x * v.x; yy += t.y * v.y; zz += t.z * v.z;
		xy += t.x * v.y; xz += t.x * v.z; yz += t.y * v.z;
	}
	void addDiagonal(float s) { xx += s; yy += s; zz += s; }
	void add(ref const Sym3 o, float s) {
		xx += o.xx * s; yy += o.yy * s; zz += o.zz * s;
		xy += o.xy * s; xz += o.xz * s; yz += o.yz * s;
	}
	// solves this * x = b for a positive definite matrix, zero if it is singular
	Vec3 solve(Vec3 b) const {
		Vec3 c0 = Vec3(yy * zz - yz * yz, xz * yz - xy * zz, xy * yz - xz * yy);
		float d = xx * c0.x + xy * c0.y + xz * c0.z;
		if (abs(d) < 1e-30f) return Vec3(0, 0, 0);
		float s = 1 / d;
		return Vec3(
			dot(c0, b) * s,
			(c0.y * b.x + (xx * zz - xz * xz) * b.y + (xy * xz - xx * yz) * b.z) * s,
			(c0.z * b.x + (xy * xz - xx * yz) * b.y + (xx * yy - xy * xy) * b.z) * s);
	}
	Sym3 inverse() const {
		Vec3 a = solve(Vec3(1, 0, 0)), b = solve(Vec3(0, 1, 0)), c = solve(Vec3(0, 0, 1));
		return Sym3(a.x, b.y, c.z, a.y, a.z, b.z);
	}
	// R diag(d) R^T
	static Sym3 rotated(Quaternion q, Vec3 d) {
		Sym3 r;
		r.addOuter(q.rotate(Vec3(1, 0, 0)), d.x);
		r.addOuter(q.rotate(Vec3(0, 1, 0)), d.y);
		r.addOuter(q.rotate(Vec3(0, 0, 1)), d.z);
		return r;
	}
}

// Symmetric positive definite 6x6 system, the lower triangle is stored by rows. Solved by LDL^T decomposition.
struct System6 {
	float[21] a = 0;
	float[6] b = 0;

	pragma(inline, true)
	void addRow(Vec3 linear, Vec3 angular, float stiffness, float force) {
		float[6] j = [linear.x, linear.y, linear.z, angular.x, angular.y, angular.z];
		int k = 0;
		static foreach (r; 0 .. 6) {{
			float s = j[r] * stiffness;
			static foreach (c; 0 .. r + 1) a[k++] += s * j[c];
			b[r] += j[r] * force;
		}}
	}
	// Force and stiffness at a point with this arm. The stiffness is n along the unit vector normal and t across.
	// Same as three calls of addRow, but with blocks: K, [arm] K and [arm] K [arm]^T.
	pragma(inline, true)
	void addPoint(Vec3 arm, Vec3 normal, float n, float t, Vec3 force) {
		Vec3 s = normal * (n - t);
		Vec3 k0 = Vec3(s.x * normal.x + t, s.x * normal.y, s.x * normal.z);
		Vec3 k1 = Vec3(k0.y, s.y * normal.y + t, s.y * normal.z);
		Vec3 k2 = Vec3(k0.z, k1.z, s.z * normal.z + t);
		Vec3 c0 = cross(arm, k0), c1 = cross(arm, k1), c2 = cross(arm, k2); // columns of [arm] K
		Vec3 r0 = cross(arm, Vec3(c0.x, c1.x, c2.x)), r1 = cross(arm, Vec3(c0.y, c1.y, c2.y));
		float zz = arm.x * c1.z - arm.y * c0.z;
		a[0] += k0.x;
		a[1] += k0.y; a[2] += k1.y;
		a[3] += k0.z; a[4] += k1.z; a[5] += k2.z;
		a[6] += c0.x; a[7] += c1.x; a[8] += c2.x; a[9] += r0.x;
		a[10] += c0.y; a[11] += c1.y; a[12] += c2.y; a[13] += r0.y; a[14] += r1.y;
		a[15] += c0.z; a[16] += c1.z; a[17] += c2.z; a[18] += r0.z; a[19] += r1.z; a[20] += zz;
		Vec3 torque = cross(arm, force);
		b[0] += force.x; b[1] += force.y; b[2] += force.z;
		b[3] += torque.x; b[4] += torque.y; b[5] += torque.z;
	}
	void solve(out Vec3 linear, out Vec3 angular) {
		float[21] l = void;
		float[6] d = void, inverse = void, y = void;
		int row(int r) { return r * (r + 1) / 2; }
		foreach (i; 0 .. 6) {
			foreach (j; 0 .. i) {
				float s = a[row(i) + j];
				foreach (k; 0 .. j) s -= l[row(i) + k] * l[row(j) + k] * d[k];
				l[row(i) + j] = s * inverse[j];
			}
			float s = a[row(i) + i];
			foreach (k; 0 .. i) s -= square(l[row(i) + k]) * d[k];
			d[i] = s;
			inverse[i] = s > 1e-20f ? 1 / s : 0;
		}
		foreach (i; 0 .. 6) {
			float s = b[i];
			foreach (k; 0 .. i) s -= l[row(i) + k] * y[k];
			y[i] = s;
		}
		foreach_reverse (i; 0 .. 6) {
			float s = y[i] * inverse[i];
			foreach (k; i + 1 .. 6) s -= l[row(k) + i] * y[k];
			y[i] = s;
		}
		linear = Vec3(y[0], y[1], y[2]);
		angular = Vec3(y[3], y[4], y[5]);
	}
}

// column major like in glsl
struct Mat4 {
	float[16] m = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];

	static Mat4 columns(Vec3 a, Vec3 b, Vec3 c, Vec3 origin) {
		Mat4 r;
		r.m[0] = a.x; r.m[1] = a.y; r.m[2] = a.z;
		r.m[4] = b.x; r.m[5] = b.y; r.m[6] = b.z;
		r.m[8] = c.x; r.m[9] = c.y; r.m[10] = c.z;
		r.m[12] = origin.x; r.m[13] = origin.y; r.m[14] = origin.z;
		return r;
	}
	// orthonormal axes, back points from the target to the camera
	static Mat4 view(Vec3 position, Vec3 right, Vec3 up, Vec3 back) {
		return columns(Vec3(right.x, up.x, back.x), Vec3(right.y, up.y, back.y), Vec3(right.z, up.z, back.z),
			Vec3(-dot(right, position), -dot(up, position), -dot(back, position)));
	}
	// The depth is reversed (near = 1, far = -1), like everywhere in this repository: DepthMode.greaterEqual
	static Mat4 perspective(float tanHalfFov, float aspect, float near, float far) {
		Mat4 r;
		r.m[] = 0;
		r.m[0] = 1 / (tanHalfFov * aspect);
		r.m[5] = 1 / tanHalfFov;
		r.m[10] = (far + near) / (far - near);
		r.m[11] = -1;
		r.m[14] = 2 * far * near / (far - near);
		return r;
	}
	static Mat4 orthographic(float halfSize, float halfDepth) {
		Mat4 r;
		r.m[0] = 1 / halfSize;
		r.m[5] = 1 / halfSize;
		r.m[10] = 1 / halfDepth;
		return r;
	}
	Mat4 opBinary(string op : "*")(const Mat4 o) const {
		Mat4 r;
		foreach (c; 0 .. 4) {
			foreach (i; 0 .. 4) {
				float sum = 0;
				foreach (k; 0 .. 4) sum += m[k * 4 + i] * o.m[c * 4 + k];
				r.m[c * 4 + i] = sum;
			}
		}
		return r;
	}
}

// Growing array of plain values. Copies of the struct share the memory, it is only freed by free().
struct List(T) {
	T* data;
	int length;
	private int capacity;

	void reserve(int count) {
		if (count <= capacity) return;
		int size = max(count, max(16, capacity * 2));
		T* bigger = cast(T*)malloc(size * T.sizeof);
		if (length > 0) memcpy(bigger, data, length * T.sizeof);
		if (data !is null) .free(data);
		data = bigger;
		capacity = size;
	}
	pragma(inline, true)
	void put(T value) {
		if (length == capacity) reserve(length + 1);
		data[length++] = value;
	}
	// the new elements are not initialized
	void resize(int count) {
		reserve(count);
		length = count;
	}
	void clear() { length = 0; }
	void free() {
		if (data !is null) .free(data);
		data = null;
		length = capacity = 0;
	}
	// fills the place of the removed element with the last one
	void removeSwap(int i) {
		data[i] = data[--length];
	}
	pragma(inline, true)
	ref T opIndex(size_t i) { return data[i]; }
	T[] opSlice() { return data[0 .. length]; }
}

// small xorshift generator
uint randomState = 0x9E3779B9;
float random(float low, float high) {
	randomState ^= randomState << 13;
	randomState ^= randomState >> 17;
	randomState ^= randomState << 5;
	return low + (high - low) * ((randomState & 0xFFFFFF) / 16_777_216.0f);
}
Vec3 randomDirection() {
	float y = random(-1, 1), a = random(0, 2 * pi), r = sqrt(1 - y * y);
	return Vec3(r * cosf(a), y, r * sinf(a));
}
