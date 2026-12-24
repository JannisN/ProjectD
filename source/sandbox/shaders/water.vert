#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

layout(location = 0) in vec3 position;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec4 color; // depth (1 = 12 m), foam, velocity

layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec3 worldNormal;
layout(location = 2) out vec4 state; // depth in m, foam, velocity in m/s

void main() {
	worldPosition = position;
	worldNormal = normal;
	state = vec4(color.x * 12.0, color.y, (color.zw * 255.0 - 128.0) / 16.0);
	bool outside = any(lessThan(position.xz, vec2(0.001))) || any(greaterThan(position.xz, vec2(worldSize - 0.001)));
	float sea = smoothstep(0.8, 0.4, abs(position.y - frame.water.y)) * clamp(state.x / 3.0, 0.0, 1.0);
	if (outside) {
		// (the border of the simulated water moves like this, see flow() in water.d)
		worldPosition.y = frame.water.y + 0.07 * sin(frame.camera.w * 1.1 + position.x / voxel * 0.05 + position.z / voxel * 0.03);
		worldNormal = vec3(0.0, 1.0, 0.0);
		sea = 1.0;
	}
	vec3 s = swell(position.xz) * sea;
	worldPosition.y += s.x;
	worldNormal = normalize(worldNormal / max(worldNormal.y, 0.05) - vec3(s.y, 0.0, s.z));
	gl_Position = frame.viewProjection * vec4(worldPosition, 1.0);
}
