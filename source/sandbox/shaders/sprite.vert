#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// soft spots: drops, mist, smoke

layout(location = 0) in vec4 place; // w: radius
layout(location = 1) in vec4 color;
layout(location = 2) in vec4 motion; // drops are drawn out along it. w: 1 = drop

layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec2 corner;
layout(location = 2) out vec4 colorOut;
layout(location = 3) flat out float drop;

void main() {
	const vec2 corners[6] = vec2[6](vec2(-1, -1), vec2(1, -1), vec2(1, 1), vec2(-1, -1), vec2(1, 1), vec2(-1, 1));
	corner = corners[gl_VertexIndex];
	vec3 toEye = normalize(frame.camera.xyz - place.xyz), up = normalize(frame.up.xyz);
	if (motion.w > 0.5 && length(motion.xyz) > 0.3) up = normalize(motion.xyz + 0.01);
	vec3 right = normalize(cross(up, toEye) + 1e-5);
	if (motion.w <= 0.5) up = cross(toEye, right);
	float stretch = motion.w > 0.5 ? 1.0 + 0.25 * length(motion.xyz) : 1.0;
	worldPosition = place.xyz + (right * corner.x + up * corner.y * stretch) * place.w;
	colorOut = color;
	drop = motion.w;
	gl_Position = frame.viewProjection * vec4(worldPosition, 1.0);
}
