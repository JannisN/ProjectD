#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// water in caves and below bridges, for the rest see surface.vert

layout(location = 0) in vec3 position;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec4 color; // depth (1 = 12 m), foam, velocity

layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec3 worldNormal;
layout(location = 2) out vec4 state; // depth in m, foam, velocity in m/s
layout(location = 3) out float sea; // how much of the swell is added

void main() {
	worldPosition = position;
	worldNormal = normal;
	state = vec4(color.x * 12.0, color.y, (color.zw * 255.0 - 128.0) / 16.0);
	sea = smoothstep(0.8, 0.4, abs(position.y - frame.water.y)) * clamp(state.x / 3.0, 0.0, 1.0);
	worldPosition.y += swell(position.xz).x * sea;
	gl_Position = frame.viewProjection * vec4(worldPosition, 1.0);
}
