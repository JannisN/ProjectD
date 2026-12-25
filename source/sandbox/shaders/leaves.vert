#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "leaves.glsl"

layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec3 worldNormal;
layout(location = 2) out vec4 color; // w: light
layout(location = 3) out vec3 corner; // z: random

void main() {
	Card c = leafCard(1.0, 1);
	worldPosition = c.position;
	worldNormal = normalize(c.normal + vec3(0.0, 0.35, 0.0));
	// (multiplies the photo)
	vec3 green = mix(vec3(0.27, 0.27, 0.30), vec3(0.46, 0.39, 0.52), c.random);
	green = mix(green, vec3(0.95, 0.55, 0.65), tint.w * 0.35);
	float inside = length(c.center - vec3(row0.w, row1.w, row2.w)) / length(vec3(row0.x, row1.x, row2.x));
	color = vec4(green, clamp(0.30 + 0.45 * smoothstep(0.55, 1.0, inside) + 0.3 * c.normal.y, 0.12, 1.0));
	corner = vec3(c.corner, c.random);
	gl_Position = frame.viewProjection * vec4(worldPosition, 1.0);
}
