module mc.vmath;

// Small vector/matrix helpers. Matrices are column major (like glsl).

import core.stdc.math : sinf, cosf, tanf, sqrtf, floorf;

struct Vec3 {
	float x = 0, y = 0, z = 0;
}

Vec3 add(Vec3 a, Vec3 b) { return Vec3(a.x + b.x, a.y + b.y, a.z + b.z); }
Vec3 sub(Vec3 a, Vec3 b) { return Vec3(a.x - b.x, a.y - b.y, a.z - b.z); }
Vec3 mul(Vec3 a, float s) { return Vec3(a.x * s, a.y * s, a.z * s); }
float dot(Vec3 a, Vec3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
Vec3 cross(Vec3 a, Vec3 b) {
	return Vec3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x);
}
Vec3 normalize(Vec3 a) {
	float l = sqrtf(dot(a, a));
	if (l < 1e-8f) return Vec3(0, 0, 0);
	return mul(a, 1.0f / l);
}

// yaw 0 looks along -z, positive yaw turns left (towards -x), positive pitch looks up
Vec3 forwardVector(float yaw, float pitch) {
	return Vec3(-sinf(yaw) * cosf(pitch), sinf(pitch), -cosf(yaw) * cosf(pitch));
}

struct Camera {
	Vec3 pos;
	Vec3 forward, right, up;
	float fov = 1.2f; // vertical, radians
}

Camera makeCamera(Vec3 pos, float yaw, float pitch, float fov) {
	Camera c;
	c.pos = pos;
	c.fov = fov;
	c.forward = forwardVector(yaw, pitch);
	c.right = normalize(cross(c.forward, Vec3(0, 1, 0)));
	c.up = cross(c.right, c.forward);
	return c;
}

alias Mat4 = float[16];

Mat4 multiply(ref const Mat4 a, ref const Mat4 b) {
	Mat4 r;
	foreach (col; 0 .. 4) {
		foreach (row; 0 .. 4) {
			float s = 0;
			foreach (k; 0 .. 4) s += a[k * 4 + row] * b[col * 4 + k];
			r[col * 4 + row] = s;
		}
	}
	return r;
}

// view * projection for vulkan (y down, depth 0..1)
Mat4 viewProjection(ref Camera c, float aspect, float near, float far, float jitterX = 0, float jitterY = 0, float width = 1, float height = 1) {
	Mat4 v;
	v[0] = c.right.x; v[4] = c.right.y; v[8] = c.right.z; v[12] = -dot(c.right, c.pos);
	v[1] = c.up.x; v[5] = c.up.y; v[9] = c.up.z; v[13] = -dot(c.up, c.pos);
	v[2] = -c.forward.x; v[6] = -c.forward.y; v[10] = -c.forward.z; v[14] = dot(c.forward, c.pos);
	v[3] = 0; v[7] = 0; v[11] = 0; v[15] = 1;
	float f = 1.0f / tanf(c.fov * 0.5f);
	Mat4 p;
	foreach (i; 0 .. 16) p[i] = 0;
	p[0] = f / aspect;
	p[5] = -f;
	p[10] = far / (near - far);
	p[11] = -1;
	p[14] = near * far / (near - far);
	// sub pixel jitter (in pixels) for temporal anti aliasing
	p[8] -= 2.0f * jitterX / width;
	p[9] -= 2.0f * jitterY / height;
	return multiply(p, v);
}

float smoothstep(float a, float b, float x) {
	float t = (x - a) / (b - a);
	t = t < 0 ? 0 : (t > 1 ? 1 : t);
	return t * t * (3 - 2 * t);
}

// orthographic view of the shadow map: a square of 2 * radius around center, looking along -toLight.
// The center is snapped to whole texels, otherwise the shadow edges shimmer while the camera moves
Mat4 shadowMatrix(Vec3 toLight, Vec3 center, float radius, float depthRange, uint mapSize) {
	Vec3 right = normalize(cross(Vec3(0, 0, 1), toLight)); // the sun is never exactly along z
	Vec3 up = cross(toLight, right);
	float texel = 2 * radius / mapSize;
	float cr = floorf(dot(center, right) / texel) * texel;
	float cu = floorf(dot(center, up) / texel) * texel;
	float cd = dot(center, toLight);
	Mat4 m;
	foreach (i; 0 .. 16) m[i] = 0;
	m[0] = right.x / radius; m[4] = right.y / radius; m[8] = right.z / radius; m[12] = -cr / radius;
	m[1] = up.x / radius; m[5] = up.y / radius; m[9] = up.z / radius; m[13] = -cu / radius;
	// depth 0 is closest to the light
	float k = 0.5f / depthRange;
	m[2] = -toLight.x * k; m[6] = -toLight.y * k; m[10] = -toLight.z * k; m[14] = 0.5f + cd * k;
	m[15] = 1;
	return m;
}

// direction to the sun, time in seconds. The day starts in the morning.
Vec3 sunDirection(float time, float dayLength) {
	float a = 0.5f + 6.2831853f * time / dayLength;
	return normalize(Vec3(cosf(a), sinf(a), 0.35f));
}

// 0 = night, 1 = day
float dayFactor(Vec3 sun) {
	return smoothstep(-0.12f, 0.2f, sun.y);
}

// low discrepancy sequence for the jitter
float halton(uint index, uint base) {
	float f = 1, r = 0;
	while (index > 0) {
		f /= base;
		r += f * (index % base);
		index /= base;
	}
	return r;
}
