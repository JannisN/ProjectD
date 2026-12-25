#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "columns.glsl"

// Water under the open sky. A patch is a grid of 16 x 16 cells, see waterPatches in water.d.
// The height comes from the nine columns around a point, weighted with a quadratic B-spline: a smooth surface, however
// coarse the columns are.

layout(location = 0) in vec4 patchPlace; // x, z, size of the cells, 1: around the world

layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec3 worldNormal;
layout(location = 2) out vec4 state; // depth in m, foam, velocity in m/s
layout(location = 3) out float sea; // how much of the swell is added

const int cells = 16;

void main() {
	float cell = patchPlace.z;
	ivec2 at = ivec2(gl_VertexIndex % (cells + 1), gl_VertexIndex / (cells + 1));
	vec2 p = patchPlace.xy + vec2(at) * cell;
	if (cell < 0.4 || patchPlace.w > 0.5) {
		// far away from the camera the points lie on the grid with cells of twice the size
		float morph = clamp((distance(p, frame.camera.xz) / (80.0 * cell) - 0.8) / 0.19, 0.0, 1.0);
		p -= vec2(at & 1) * cell * morph;
	}
	worldNormal = vec3(0.0, 1.0, 0.0);
	state = vec4(12.0, 0.0, 0.0, 0.0);
	float height = frame.water.y;
	if (p.x > -0.75 && p.y > -0.75 && p.x < worldSize + 0.75 && p.y < worldSize + 0.75) {
		vec2 f = p / voxel;
		ivec2 middle = ivec2(floor(f + 0.5));
		vec2 u = f - vec2(middle); // -0.5 .. 0.5
		vec2 w[3] = vec2[3](0.5 * (0.5 - u) * (0.5 - u), 0.75 - u * u, 0.5 * (0.5 + u) * (0.5 + u));
		vec2 dw[3] = vec2[3](u - 0.5, -2.0 * u, u + 0.5);
		vec2 total = vec2(0.0);
		float sum = 0.0, weight = 0.0, low = 1e6, high = -1e6, depth = 0.0, ground = 0.0, solid = 0.0;
		vec2 dSum = vec2(0.0), dWeight = vec2(0.0);
		vec3 flowing = vec3(0.0);
		float wet = 0.0;
		for (int i = 0; i < 9; i++) {
			ivec2 k = ivec2(i % 3, i / 3), c = middle + k - 1;
			Column o;
			if (any(lessThan(c, ivec2(0))) || any(greaterThanEqual(c, ivec2(columns)))) o = Column(frame.water.y, 0.0, frame.water.y - 12.0, 0x80800000u, frame.water.y);
			else o = column[c.y * columns + c.x];
			vec2 linear = max(1.0 - abs(f - vec2(c)), 0.0);
			ground += linear.x * linear.y * o.bottom;
			if (o.surface < -50.0) continue;
			float a = w[k.x].x * w[k.y].y;
			vec2 d = vec2(dw[k.x].x * w[k.y].y, w[k.x].x * dw[k.y].y);
			sum += a * o.surface;
			dSum += d * o.surface;
			weight += a;
			dWeight += d;
			low = min(low, o.surface);
			high = max(high, o.surface);
			bool water = o.level > -50.0;
			depth += a * (water ? o.level - o.bottom : -0.03);
			if (water) {
				flowing += a * vec3(float(o.state >> 8 & 255u) / 255.0, (vec2(o.state >> 16 & 255u, o.state >> 24) - 128.0) / 16.0);
				wet += a;
			}
		}
		if (weight < 0.02) {
			gl_Position = vec4(0.0 / 0.0);
			worldPosition = vec3(0.0);
			sea = 0.0;
			return;
		}
		height = sum / weight;
		vec2 slope = (dSum - height * dWeight) / weight / voxel;
		// where it falls it follows the ground
		float steep = smoothstep(0.25, 0.7, high - low);
		height = mix(height, ground + depth / weight + 0.07 * smoothstep(0.35, 0.8, wet / weight), steep);
		worldNormal = normalize(vec3(-slope.x, 1.0, -slope.y));
		state = vec4(max(height - ground, 0.0), flowing / max(wet, 1e-3));
	}
	float near = smoothstep(0.8, 0.4, abs(height - frame.water.y));
	sea = near * clamp(state.x / 3.0, 0.0, 1.0);
	height += swell(p).x * sea;
	// the waves run up the beach and back
	height += near * smoothstep(1.0, 0.0, state.x) * 0.045 * sin(frame.camera.w * 1.1 + 5.0 * noise(vec3(p * 0.12, 0.0)));
	worldPosition = vec3(p.x, height, p.y);
	gl_Position = frame.viewProjection * vec4(worldPosition, 1.0);
}
