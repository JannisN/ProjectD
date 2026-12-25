#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "leaves.glsl"

layout(push_constant) uniform Push { int cascade; } pc;

void main() {
	// (the leaves do not fill the cards)
	vec3 q = (frame.shadow[pc.cascade] * vec4(leafCard(1.05, 3).position, 1.0)).xyz;
	gl_Position = vec4((q.x * 3.0 - float(pc.cascade)) * 2.0 - 1.0, q.y * 2.0 - 1.0, q.z, 1.0);
}
