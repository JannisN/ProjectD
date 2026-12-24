// Shared by all shaders: buffers, push constants, lattice geometry and SU(3) algebra.
#extension GL_GOOGLE_include_directive : enable

const float PI = 3.14159265358979;

// 64 invocations is a full wave on every current GPU
layout(local_size_x = 64) in;

// A link is stored as its first two columns, 12 floats in 3 vec4. The third column is conj(c0 x c1).
layout(std430, set = 0, binding = 0) buffer Links { vec4 links[]; };
// one element of the su(3) algebra per link (gradient flow), 8 floats in 2 vec4
layout(std430, set = 0, binding = 1) buffer Force { vec4 force[]; };
// partial sums for the cpu, see "Reductions" in the documentation
layout(std430, set = 0, binding = 2) buffer Sums { float sums[]; };
// densities per site: energy, topological charge
layout(std430, set = 0, binding = 3) buffer Density { vec2 density[]; };

// keep in sync with struct Push in gpu.d
layout(push_constant) uniform Push {
	uvec4 size;    // extent in x, y, z, t (t is the direction of the temperature)
	uint parity;   // 0: even sites, 1: odd sites
	uint mu;       // direction of the links that are updated
	uint sweep;    // counter of the random numbers
	uint seed;
	uint offset;   // where to write in sums
	float beta;
	float a, b;    // coefficients of the gradient flow
	uint flags;
} pc;

// ---------------------------------------------------------------- geometry

uint siteCount() {
	return pc.size.x * pc.size.y * pc.size.z * pc.size.w;
}
uint siteIndex(uvec4 x) {
	return x.x + pc.size.x * (x.y + pc.size.y * (x.z + pc.size.z * x.w));
}
uvec4 sitePosition(uint i) {
	uvec4 x;
	x.x = i % pc.size.x; i /= pc.size.x;
	x.y = i % pc.size.y; i /= pc.size.y;
	x.z = i % pc.size.z; i /= pc.size.z;
	x.w = i;
	return x;
}
// the i-th site of one colour of the checkerboard, i < siteCount() / 2
uvec4 checkerboardPosition(uint i, uint parity) {
	uint halfX = pc.size.x / 2;
	uvec4 x;
	uint h = i % halfX; i /= halfX;
	x.y = i % pc.size.y; i /= pc.size.y;
	x.z = i % pc.size.z; i /= pc.size.z;
	x.w = i;
	x.x = 2 * h + ((x.y + x.z + x.w + parity) & 1u);
	return x;
}
// neighbours, the lattice is periodic
uvec4 up(uvec4 x, uint mu) {
	x[mu] = x[mu] + 1 == pc.size[mu] ? 0 : x[mu] + 1;
	return x;
}
uvec4 down(uvec4 x, uint mu) {
	x[mu] = x[mu] == 0 ? pc.size[mu] - 1 : x[mu] - 1;
	return x;
}

// ---------------------------------------------------------------- complex 3x3 matrices

// glsl matrices are indexed [column][row]
struct Mat { mat3 re, im; };

Mat mul(Mat a, Mat b) {
	return Mat(a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re);
}
// a * b^+
Mat mulDagger(Mat a, Mat b) {
	mat3 re = transpose(b.re), im = transpose(b.im);
	return Mat(a.re * re + a.im * im, a.im * re - a.re * im);
}
// a^+ * b
Mat daggerMul(Mat a, Mat b) {
	mat3 re = transpose(a.re), im = transpose(a.im);
	return Mat(re * b.re + im * b.im, re * b.im - im * b.re);
}
Mat dagger(Mat a) {
	return Mat(transpose(a.re), -transpose(a.im));
}
Mat add(Mat a, Mat b) {
	return Mat(a.re + b.re, a.im + b.im);
}
Mat scale(Mat a, float s) {
	return Mat(a.re * s, a.im * s);
}
Mat zero() {
	return Mat(mat3(0), mat3(0));
}
Mat identity() {
	return Mat(mat3(1), mat3(0));
}
float reTrace(Mat a) {
	return a.re[0][0] + a.re[1][1] + a.re[2][2];
}
float imTrace(Mat a) {
	return a.im[0][0] + a.im[1][1] + a.im[2][2];
}
// Re tr(a b^+), the scalar product
float scalar(Mat a, Mat b) {
	return dot(a.re[0], b.re[0]) + dot(a.re[1], b.re[1]) + dot(a.re[2], b.re[2])
		+ dot(a.im[0], b.im[0]) + dot(a.im[1], b.im[1]) + dot(a.im[2], b.im[2]);
}
// projection onto the algebra: antihermitian and traceless
Mat algebra(Mat a) {
	Mat r = Mat(0.5 * (a.re - transpose(a.re)), 0.5 * (a.im + transpose(a.im)));
	float t = imTrace(r) / 3.0;
	r.im[0][0] -= t;
	r.im[1][1] -= t;
	r.im[2][2] -= t;
	return r;
}

// ---------------------------------------------------------------- links

void thirdColumn(inout Mat u) {
	u.re[2] = cross(u.re[0], u.re[1]) - cross(u.im[0], u.im[1]);
	u.im[2] = -cross(u.re[0], u.im[1]) - cross(u.im[0], u.re[1]);
}

Mat loadLink(uint site, uint mu) {
	uint i = 3 * (4 * site + mu);
	vec4 a = links[i], b = links[i + 1], c = links[i + 2];
	Mat u;
	u.re[0] = a.xyz;
	u.im[0] = vec3(a.w, b.xy);
	u.re[1] = vec3(b.zw, c.x);
	u.im[1] = c.yzw;
	thirdColumn(u);
	return u;
}
Mat link(uvec4 x, uint mu) {
	return loadLink(siteIndex(x), mu);
}

// Gram-Schmidt on the two stored columns, so rounding errors never accumulate
void storeLink(uint site, uint mu, Mat u) {
	float n = inversesqrt(dot(u.re[0], u.re[0]) + dot(u.im[0], u.im[0]));
	vec3 r0 = u.re[0] * n, i0 = u.im[0] * n;
	// c = c0^+ c1
	float cr = dot(r0, u.re[1]) + dot(i0, u.im[1]);
	float ci = dot(r0, u.im[1]) - dot(i0, u.re[1]);
	vec3 r1 = u.re[1] - (r0 * cr - i0 * ci);
	vec3 i1 = u.im[1] - (r0 * ci + i0 * cr);
	n = inversesqrt(dot(r1, r1) + dot(i1, i1));
	r1 *= n;
	i1 *= n;
	uint i = 3 * (4 * site + mu);
	links[i] = vec4(r0, i0.x);
	links[i + 1] = vec4(i0.yz, r1.xy);
	links[i + 2] = vec4(r1.z, i1);
}

// Sum over the staples S of a link, so that the plaquettes containing it are Re tr(U S).
// Only directions below `directions` are used: 4 for the action, 3 for spatial smearing.
Mat staples(uvec4 x, uint mu, uint directions) {
	Mat s = zero();
	uvec4 xm = up(x, mu);
	for (uint nu = 0; nu < directions; nu++) {
		if (nu == mu) continue;
		// U_nu(x + mu) U_mu(x + nu)^+ U_nu(x)^+
		s = add(s, mulDagger(mulDagger(link(xm, nu), link(up(x, nu), mu)), link(x, nu)));
		// U_nu(x + mu - nu)^+ U_mu(x - nu)^+ U_nu(x - nu)
		uvec4 xd = down(x, nu);
		s = add(s, daggerMul(mul(link(xd, mu), link(down(xm, nu), nu)), link(xd, nu)));
	}
	return s;
}

// U_mu(x) U_nu(x + mu) U_mu(x + nu)^+ U_nu(x)^+
Mat plaquette(uvec4 x, uint mu, uint nu) {
	return mulDagger(mulDagger(mul(link(x, mu), link(up(x, mu), nu)), link(up(x, nu), mu)), link(x, nu));
}
