#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// a triangle that covers the picture

layout(location = 0) out vec3 direction;

void main() {
	vec2 p = vec2(gl_VertexIndex == 1 ? 3.0 : -1.0, gl_VertexIndex == 2 ? 3.0 : -1.0);
	direction = frame.right.xyz * p.x - frame.up.xyz * p.y + frame.forward.xyz;
	gl_Position = vec4(p, 0.0, 1.0);
}
