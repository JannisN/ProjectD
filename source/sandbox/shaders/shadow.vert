#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

layout(location = 0) in vec3 position;
layout(location = 3) in vec4 row0;
layout(location = 4) in vec4 row1;
layout(location = 5) in vec4 row2;

layout(push_constant) uniform Push { int cascade; } pc;

void main() {
	vec4 p = vec4(position, 1.0);
	vec3 q = (frame.shadow[pc.cascade] * vec4(dot(row0, p), dot(row1, p), dot(row2, p), 1.0)).xyz;
	// from the place in the atlas to the viewport of this cascade
	gl_Position = vec4((q.x * 3.0 - float(pc.cascade)) * 2.0 - 1.0, q.y * 2.0 - 1.0, q.z, 1.0);
}
