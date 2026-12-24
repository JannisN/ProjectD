#version 300 es
// Raytracer for the Schwarzschild metric. Units: rs = 1 (schwarzschild radius), c = 1, so M = 1/2.
//
// Every light ray stays in a plane through the center, so it is described by u(phi) = 1/r with
//     u'' = 3/2 u^2 - u
// (exact, not a weak field approximation). The ray is traced backwards from the camera with RK4 steps in phi.
// Advantages over steps in 3d space: few steps are needed, the horizon (u = 1) and infinity (u = 0) are normal
// points and the angles where the ray crosses the disk plane are known beforehand.
precision highp float;
precision highp int;
precision highp sampler2D;

uniform vec2 resolution;
uniform vec2 jitter; // subpixel offset, for the accumulation
uniform vec3 cameraPos;
uniform vec3 cameraRight;
uniform vec3 cameraUp;
uniform vec3 cameraForward;
uniform float tanHalfFov;

uniform float diskOuter;
uniform float diskTemperature; // peak temperature in kelvin
uniform float diskOpacity;
uniform float redshiftAmount; // 0 = no doppler effect and redshift, 1 = physical
// the gas pattern is sheared apart by the differential rotation, so two patterns with limited lifetime are
// blended: (time since the middle of the life, weight, seed) for each
uniform vec3 diskPhase0;
uniform vec3 diskPhase1;
uniform int skyMode; // 0 = stars, 1 = grid

uniform sampler2D tables; // see tables.d
uniform sampler2D history;
uniform float historyWeight;

out vec4 fragColor;

const float PI = 3.14159265359;
const float DISK_INNER = 3.0; // innermost stable circular orbit (6M)
const int MAX_STEPS = 160;
const float MAX_STEP = 0.12; // radians
const int MAX_HITS = 4;

// has to match tables.d
const int TABLE_SIZE = 512;
const float TABLE_LOG_T_MIN = 6.2146081; // ln(500)
const float TABLE_LOG_T_MAX = 11.512925; // ln(100000)
const float TABLE_DISK_R_MAX = 40.0;

vec4 readTable(int row, float x) {
	x = clamp(x, 0.0, 1.0) * float(TABLE_SIZE - 1);
	int i = min(int(x), TABLE_SIZE - 2);
	return mix(texelFetch(tables, ivec2(i, row), 0), texelFetch(tables, ivec2(i + 1, row), 0), x - float(i));
}
// rgb: linear srgb with luminance 1, a: ln(luminance)
vec4 blackbody(float temperature) {
	return readTable(0, (log(max(temperature, 1.0)) - TABLE_LOG_T_MIN) / (TABLE_LOG_T_MAX - TABLE_LOG_T_MIN));
}
// temperature of the disk relative to its peak
float diskProfile(float r) {
	return readTable(1, sqrt(max(r - DISK_INNER, 0.0) / (TABLE_DISK_R_MAX - DISK_INNER))).x;
}

// ---- noise ----

uvec3 pcg(uvec3 v) {
	v = v * 1664525u + 1013904223u;
	v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
	v ^= v >> 16u;
	v.x += v.y * v.z; v.y += v.z * v.x; v.z += v.x * v.y;
	return v;
}
vec3 hash(ivec3 p) {
	return vec3(pcg(uvec3(p)) >> 8u) / 16777216.0;
}
float noise(vec3 p) {
	vec3 f = floor(p);
	ivec3 i = ivec3(f);
	f = p - f;
	f = f * f * (3.0 - 2.0 * f);
	vec4 a = vec4(hash(i).x, hash(i + ivec3(1, 0, 0)).x, hash(i + ivec3(0, 1, 0)).x, hash(i + ivec3(1, 1, 0)).x);
	vec4 b = vec4(hash(i + ivec3(0, 0, 1)).x, hash(i + ivec3(1, 0, 1)).x, hash(i + ivec3(0, 1, 1)).x, hash(i + ivec3(1, 1, 1)).x);
	vec4 c = mix(a, b, f.z);
	vec2 d = mix(c.xz, c.yw, f.x);
	return mix(d.x, d.y, f.y);
}
float fbm(vec3 p, int octaves) {
	float sum = 0.0;
	float amplitude = 0.5;
	for (int i = 0; i < octaves; i++) {
		sum += amplitude * noise(p);
		p = p * 2.03 + 17.3;
		amplitude *= 0.5;
	}
	return sum;
}

// ---- sky ----

// Stars are points, so they are not looked up by direction but projected to the screen with the derivatives of
// the ray direction. They stay as small as a pixel and get brighter/darker with the magnification of the lens.
vec3 starLayer(vec3 dir, vec3 dx, vec3 dy, float cells, float brightness, float blueshift) {
	float a = dot(dx, dx), b = dot(dx, dy), c = dot(dy, dy);
	float det = a * c - b * b;
	// a pixel covers a large part of a cell or more, the stars are not resolvable
	float fade = 1.0 - smoothstep(0.1, 0.3, sqrt(a + c) * cells * 0.5);
	if (fade <= 0.0 || det <= 0.0) return vec3(0);

	// cube map cell with at most one star
	vec3 m = abs(dir);
	int axis = m.x > m.y && m.x > m.z ? 0 : (m.y > m.z ? 1 : 2);
	vec3 q = axis == 0 ? dir.xyz : (axis == 1 ? dir.yzx : dir.zxy);
	float side = sign(q.x);
	vec2 cellPos = (q.yz / abs(q.x) * 0.5 + 0.5) * cells;
	ivec2 cell = ivec2(floor(cellPos));
	ivec3 id = ivec3(cell, axis * 2 + int(side > 0.0) + int(cells) * 8);
	vec3 random = hash(id);
	vec3 random2 = hash(id + ivec3(0, 0, 100000));
	if (random.z > 0.6) return vec3(0);
	vec2 starPos = (vec2(cell) + 0.15 + 0.7 * random.xy) / cells * 2.0 - 1.0;
	vec3 s = normalize(vec3(side, starPos));
	s = axis == 0 ? s.xyz : (axis == 1 ? s.zxy : s.yzx);

	// offset of the star in pixels
	vec3 delta = s - dir;
	float ex = dot(delta, dx), ey = dot(delta, dy);
	vec2 pixels = vec2(c * ex - b * ey, a * ey - b * ex) / det;
	float sigma = max(0.55, resolution.y / 1800.0);
	float spot = exp(-dot(pixels, pixels) / (2.0 * sigma * sigma));
	float pixelAngle = 2.0 * tanHalfFov / resolution.y;
	float magnification = min(pixelAngle * pixelAngle / sqrt(det), 40.0);

	// number of stars brighter than f ~ f^-3/2
	float flux = brightness * min(pow(random2.x + 1e-4, -0.667), 60.0);
	float temperature = 2800.0 + 11000.0 * random2.y * random2.y;
	vec4 color = blackbody(temperature * blueshift);
	float gain = exp(color.a - blackbody(temperature).a);
	return color.rgb * min(flux * gain * spot * magnification, 60.0) * fade;
}
vec3 milkyWay(vec3 dir, float blueshift) {
	const vec3 pole = vec3(0.75, 0.50, -0.43);
	const vec3 center = vec3(-0.50, 0.0, -0.87);
	float latitude = dot(dir, pole);
	float toCenter = 0.5 + 0.5 * dot(dir, center);
	float width = 0.10 + 0.14 * toCenter * toCenter * toCenter;
	float clouds = fbm(dir * 5.0, 5);
	float dust = fbm(dir * 9.0 + 40.0, 5);
	float band = exp(-latitude * latitude / (width * width));
	float lane = exp(-latitude * latitude / 0.004) * smoothstep(0.3, 0.6, dust);
	float light = band * (0.3 + 1.4 * clouds * clouds) * (0.25 + toCenter * toCenter) * (1.0 - 0.8 * lane);
	float temperature = mix(7500.0, 4500.0, toCenter * band);
	vec4 color = blackbody(temperature * blueshift);
	return color.rgb * exp(color.a - blackbody(temperature).a) * (0.05 * light + 0.0008);
}
vec3 gridSky(vec3 dir, vec3 dx, vec3 dy) {
	const float lines = 12.0 / PI; // every 15 degrees
	vec2 p = vec2(atan(dir.z, dir.x), asin(clamp(dir.y, -1.0, 1.0)));
	vec2 distance = abs(fract(p * lines + 0.5) - 0.5) / lines;
	float cosLatitude = max(sqrt(1.0 - dir.y * dir.y), 1e-3);
	distance.x *= cosLatitude;
	float pixel = sqrt(max(dot(dx, dx), dot(dy, dy)));
	float width = 0.004 + pixel;
	float line = 1.0 - smoothstep(width * 0.5, width * 1.5, min(distance.x, distance.y));
	line *= clamp(0.1 / pixel, 0.0, 1.0);
	vec3 base = 0.5 + 0.5 * dir;
	return base * base * 0.12 + line * (0.2 + 0.6 * base);
}

// ---- disk ----

float diskPattern(float r, float angle, vec3 phase) {
	float omega = sqrt(0.5 / (r * r * r));
	float a = angle - omega * phase.x;
	vec3 p = vec3(cos(a) * 1.6, sin(a) * 1.6, r * 1.7) + phase.z * vec3(7.13, 3.71, 5.39);
	return fbm(p, 6);
}
// premultiplied color and alpha. lambda = angular momentum / energy of the photon around the y axis
vec4 shadeDisk(float r, float angle, float lambda, float cameraShift) {
	float pattern = diskPhase0.y * diskPattern(r, angle, diskPhase0) + diskPhase1.y * diskPattern(r, angle, diskPhase1);
	pattern = smoothstep(0.25, 0.75, pattern);
	float edge = smoothstep(DISK_INNER, DISK_INNER + 0.25, r) * (1.0 - smoothstep(0.6 * diskOuter, diskOuter, r));
	float density = edge * (0.12 + 1.8 * pattern * pattern);
	float alpha = 1.0 - exp(-density * diskOpacity);

	// observed / emitted frequency for gas on circular orbits, contains doppler effect and gravitational redshift
	float omega = sqrt(0.5 / (r * r * r));
	float g = sqrt(1.0 - 1.5 / r) / (1.0 - omega * lambda) * cameraShift;
	g = mix(1.0, g, redshiftAmount);
	// a shifted blackbody is exactly a blackbody with the temperature g * T, including the brightness
	vec4 color = blackbody(diskTemperature * diskProfile(r) * g);
	float luminance = exp(color.a - blackbody(diskTemperature).a);
	return vec4(color.rgb * luminance * (0.5 + pattern), 1.0) * alpha;
}

// ---- geodesic ----

vec2 derivative(vec2 y) {
	return vec2(y.y, y.x * (1.5 * y.x - 1.0));
}
vec2 rk4(vec2 y, float h) {
	vec2 k1 = derivative(y);
	vec2 k2 = derivative(y + 0.5 * h * k1);
	vec2 k3 = derivative(y + 0.5 * h * k2);
	vec2 k4 = derivative(y + h * k3);
	return y + h / 6.0 * (k1 + 2.0 * (k2 + k3) + k4);
}
// cubic interpolation of u inside of a step, t = 0..1
float interpolate(vec2 y0, vec2 y1, float h, float t) {
	float s = 1.0 - t;
	return s * s * ((1.0 + 2.0 * t) * y0.x + t * h * y0.y) + t * t * ((3.0 - 2.0 * t) * y1.x - s * h * y1.y);
}

struct Ray {
	bool escaped;
	vec3 dir; // direction at infinity
	int hitCount;
	vec2 hits[MAX_HITS]; // disk crossings: r, phi
	vec3 e1, e2; // the ray plane, phi = 0 is e1
	float b; // impact parameter
};

Ray trace(vec3 pos, vec3 dir) {
	Ray ray;
	ray.escaped = false;
	ray.dir = vec3(0);
	ray.hitCount = 0;
	for (int i = 0; i < MAX_HITS; i++) ray.hits[i] = vec2(0);

	float r0 = length(pos);
	ray.e1 = pos / r0;
	float cosPsi = dot(dir, ray.e1);
	vec3 tangential = dir - cosPsi * ray.e1;
	float sinPsi = length(tangential);
	if (sinPsi < 1e-5) { // exactly radial, any plane is fine
		tangential = cross(ray.e1, abs(ray.e1.y) < 0.9 ? vec3(0, 1, 0) : vec3(1, 0, 0));
		sinPsi = 1e-5;
	}
	ray.e2 = normalize(tangential);

	// dir is measured by a static observer (local orthonormal frame)
	float lapse = sqrt(1.0 - 1.0 / r0);
	ray.b = r0 * sinPsi / lapse;
	vec2 y = vec2(1.0 / r0, -cosPsi / sinPsi * lapse / r0);
	float phi = 0.0;

	// the ray plane crosses the disk plane every half turn
	float nextNode = atan(-ray.e1.y, ray.e2.y);
	if (nextNode <= 0.0) nextNode += PI;

	for (int i = 0; i < MAX_STEPS; i++) {
		float h = min(MAX_STEP, 0.08 / (abs(y.y) + 1e-3));
		vec2 next = rk4(y, h);

		float end = 1.0; // part of the step until infinity is reached
		if (next.x <= 0.0) {
			end = y.x / (y.x - next.x);
			for (int k = 0; k < 3; k++) {
				float slope = h * mix(y.y, next.y, end);
				end = clamp(end - interpolate(y, next, h, end) / slope, 0.0, 1.0);
			}
			ray.escaped = true;
		}
		if (nextNode <= phi + end * h) {
			float u = interpolate(y, next, h, (nextNode - phi) / h);
			if (u * DISK_INNER < 1.0 && u * diskOuter > 1.0 && ray.hitCount < MAX_HITS) {
				ray.hits[ray.hitCount++] = vec2(1.0 / u, nextNode);
			}
			nextNode += PI;
		}
		if (ray.escaped) {
			phi += end * h;
			ray.dir = cos(phi) * ray.e1 + sin(phi) * ray.e2;
			break;
		}
		if (next.x >= 1.0) break; // horizon
		phi += h;
		y = next;
	}
	return ray;
}

void main() {
	vec2 screen = (2.0 * (gl_FragCoord.xy + jitter) - resolution) / resolution.y * tanHalfFov;
	vec3 dir = normalize(cameraForward + screen.x * cameraRight + screen.y * cameraUp);
	Ray ray = trace(cameraPos, dir);
	// has to be outside of any branch
	vec3 dx = dFdx(ray.dir);
	vec3 dy = dFdy(ray.dir);

	float cameraShift = 1.0 / sqrt(1.0 - 1.0 / length(cameraPos));
	// the light travels in the opposite direction of the traced ray
	float lambda = -ray.b * cross(ray.e1, ray.e2).y;

	vec3 color = vec3(0);
	float transmittance = 1.0;
	for (int i = 0; i < ray.hitCount; i++) {
		if (transmittance < 0.005) break;
		vec3 p = cos(ray.hits[i].y) * ray.e1 + sin(ray.hits[i].y) * ray.e2;
		vec4 disk = shadeDisk(ray.hits[i].x, atan(-p.z, p.x), lambda, cameraShift);
		color += transmittance * disk.rgb;
		transmittance *= 1.0 - disk.a;
	}
	if (ray.escaped && transmittance >= 0.005) {
		vec3 sky;
		if (skyMode == 1) {
			sky = gridSky(ray.dir, dx, dy);
		} else {
			float blueshift = mix(1.0, cameraShift, redshiftAmount);
			sky = milkyWay(ray.dir, blueshift);
			sky += starLayer(ray.dir, dx, dy, 20.0, 0.12, blueshift);
			sky += starLayer(ray.dir, dx, dy, 55.0, 0.03, blueshift);
			sky += starLayer(ray.dir, dx, dy, 130.0, 0.01, blueshift);
		}
		color += transmittance * sky;
	}
	color = min(color, vec3(200));

	if (historyWeight > 0.0) {
		color = mix(color, texelFetch(history, ivec2(gl_FragCoord.xy), 0).rgb, historyWeight);
	}
	fragColor = vec4(color, 1);
}
