// what all shaders of the scene share, see FrameData in renderer.d

layout(set = 0, binding = 0, std140) uniform Frame {
	mat4 viewProjection;
	mat4 shadow[3]; // world -> place in the atlas and depth
	vec4 camera; // w: time
	vec4 sun; // w: distance of the fog
	vec4 right, up, forward; // of the camera, scaled to the borders of the picture
	vec4 screen; // width, height, near, far
	vec4 water; // x: 1 = the camera is under water, y: level of the sea
} frame;

const vec3 sunLight = vec3(3.3, 2.9, 2.35);
const float worldSize = 127.5, voxel = 0.5;
const int columns = 256;

// ---- noise ----

float hash(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yzx + 33.33);
	return fract((p.x + p.y) * p.z);
}
// value (-1 .. 1) in x and its gradient
vec4 noised(vec3 x) {
	vec3 i = floor(x), w = fract(x);
	vec3 u = w * w * w * (w * (w * 6.0 - 15.0) + 10.0), du = 30.0 * w * w * (w * (w - 2.0) + 1.0);
	float a = hash(i), b = hash(i + vec3(1, 0, 0)), c = hash(i + vec3(0, 1, 0)), d = hash(i + vec3(1, 1, 0));
	float e = hash(i + vec3(0, 0, 1)), f = hash(i + vec3(1, 0, 1)), g = hash(i + vec3(0, 1, 1)), h = hash(i + vec3(1, 1, 1));
	float k1 = b - a, k2 = c - a, k3 = e - a, k4 = a - b - c + d, k5 = a - c - e + g, k6 = a - b - e + f, k7 = -a + b + c - d + e - f - g + h;
	return vec4(-1.0 + 2.0 * (a + k1 * u.x + k2 * u.y + k3 * u.z + k4 * u.x * u.y + k5 * u.y * u.z + k6 * u.z * u.x + k7 * u.x * u.y * u.z),
		2.0 * du * vec3(k1 + k4 * u.y + k6 * u.z + k7 * u.y * u.z, k2 + k5 * u.z + k4 * u.x + k7 * u.z * u.x, k3 + k6 * u.x + k5 * u.y + k7 * u.x * u.y));
}
float noise(vec3 x) { return noised(x).x * 0.5 + 0.5; }

// ---- sky ----

vec3 skyGradient(vec3 d) {
	float up = max(d.y, 0.0), s = max(dot(d, frame.sun.xyz), 0.0);
	vec3 sky = mix(vec3(0.62, 0.72, 0.82), vec3(0.10, 0.24, 0.56), pow(up, 0.5));
	return sky + vec3(1.0, 0.72, 0.42) * (pow(s, 6.0) * 0.16 + pow(s, 64.0) * 0.25);
}
vec3 skyColor(vec3 d) {
	float s = max(dot(d, frame.sun.xyz), 0.0);
	return skyGradient(d) + vec3(1.0, 0.85, 0.6) * pow(s, 1500.0) * 40.0;
}
const vec3 waterFog = vec3(0.015, 0.10, 0.12);
vec3 fog(vec3 color, vec3 position) {
	vec3 d = position - frame.camera.xyz;
	float l = length(d), f = l / frame.sun.w;
	if (frame.water.x > 0.5) return mix(waterFog, color * exp(-l * vec3(0.16, 0.045, 0.035)), exp(-f * f * 2.0));
	return mix(color, skyGradient(normalize(vec3(d.x, max(d.y, 0.0) + 0.02 * l, d.z))), 1.0 - exp(-f * f * 1.6));
}

// ---- water ----

const vec4 swellWaves[4] = vec4[4](vec4(0.36, 0.22, 0.11, 2.03), vec4(0.28, 0.62, 0.06, 2.58), vec4(1.02, 0.05, 0.035, 3.16), vec4(0.9, -1.2, 0.018, 3.84));

// the same as swell() in water.d. Height and slope
vec3 swell(vec2 p) {
	vec3 r = vec3(0.0);
	for (int i = 0; i < 4; i++) {
		vec4 w = swellWaves[i];
		float a = dot(w.xy, p) + w.w * frame.camera.w;
		r += vec3(w.z * sin(a), w.xy * w.z * cos(a));
	}
	return r;
}
