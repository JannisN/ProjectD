module flummiball.math;

// Vectors, rotations and matrices. Right handed, y is up at the start of every level, forward is -z.

import ldc.intrinsics : llvm_sqrt, llvm_fabs, llvm_floor;

extern(C) double sin(double);
extern(C) double cos(double);

enum float pi = 3.14159265358979f;

float sqrt(float x) { return llvm_sqrt(x); }
float abs(float x) { return llvm_fabs(x); }
float floor(float x) { return llvm_floor(x); }
float sinf(float x) { return cast(float)sin(x); }
float cosf(float x) { return cast(float)cos(x); }
float min(float a, float b) { return a < b ? a : b; }
float max(float a, float b) { return a > b ? a : b; }
float clamp(float x, float low, float high) { return x < low ? low : x > high ? high : x; }
float mix(float a, float b, float t) { return a + (b - a) * t; }
float radians(float degrees) { return degrees * pi / 180; }

struct Vec3 {
	float x = 0, y = 0, z = 0;

	Vec3 opBinary(string op)(Vec3 o) const if (op == "+" || op == "-" || op == "*") {
		return mixin("Vec3(x " ~ op ~ " o.x, y " ~ op ~ " o.y, z " ~ op ~ " o.z)");
	}
	Vec3 opBinary(string op : "*")(float s) const {
		return Vec3(x * s, y * s, z * s);
	}
	Vec3 opUnary(string op : "-")() const {
		return Vec3(-x, -y, -z);
	}
	void opOpAssign(string op)(Vec3 o) if (op == "+" || op == "-") {
		mixin("x " ~ op ~ "= o.x; y " ~ op ~ "= o.y; z " ~ op ~ "= o.z;");
	}
	void opOpAssign(string op : "*")(float s) {
		x *= s; y *= s; z *= s;
	}
	float length() const { return sqrt(dot(this, this)); }
}

float dot(Vec3 a, Vec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
Vec3 cross(Vec3 a, Vec3 b) {
	return Vec3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
}
// the zero vector stays zero
Vec3 normalize(Vec3 v) {
	float l = v.length;
	return l > 1e-12f ? v * (1 / l) : Vec3(0, 0, 0);
}
Vec3 mix(Vec3 a, Vec3 b, float t) { return a + (b - a) * t; }
Vec3 minimum(Vec3 a, Vec3 b) { return Vec3(min(a.x, b.x), min(a.y, b.y), min(a.z, b.z)); }
Vec3 maximum(Vec3 a, Vec3 b) { return Vec3(max(a.x, b.x), max(a.y, b.y), max(a.z, b.z)); }
// the part of v that is perpendicular to the unit vector n
Vec3 tangential(Vec3 v, Vec3 n) { return v - n * dot(v, n); }
Vec3 anyPerpendicular(Vec3 n) {
	return normalize(cross(n, abs(n.y) < 0.9f ? Vec3(0, 1, 0) : Vec3(1, 0, 0)));
}

struct Quaternion {
	float x = 0, y = 0, z = 0, w = 1;

	static Quaternion rotation(Vec3 axis, float angle) {
		float s = sinf(angle / 2);
		return Quaternion(axis.x * s, axis.y * s, axis.z * s, cosf(angle / 2));
	}
	// shortest rotation that turns the unit vector a into b, half turns go around the given axis
	static Quaternion between(Vec3 a, Vec3 b, Vec3 halfTurnAxis) {
		float d = dot(a, b);
		if (d < -0.9999f) return rotation(halfTurnAxis, pi);
		Vec3 c = cross(a, b);
		return Quaternion(c.x, c.y, c.z, 1 + d).normalized;
	}
	Quaternion normalized() const {
		float l = 1 / sqrt(x * x + y * y + z * z + w * w);
		return Quaternion(x * l, y * l, z * l, w * l);
	}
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
	static Mat4 transform(Vec3 position, Quaternion q, Vec3 scale) {
		return columns(q.rotate(Vec3(scale.x, 0, 0)), q.rotate(Vec3(0, scale.y, 0)), q.rotate(Vec3(0, 0, scale.z)), position);
	}
	static Mat4 translation(Vec3 v) {
		return columns(Vec3(1, 0, 0), Vec3(0, 1, 0), Vec3(0, 0, 1), v);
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

// small xorshift generator, only for effects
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
