#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "wood.glsl"

layout(location = 0) in vec3 position;
layout(location = 1) in vec3 normal;
layout(location = 3) in vec4 row0;
layout(location = 4) in vec4 row1;
layout(location = 5) in vec4 row2;
layout(location = 6) in vec4 tint;

layout(push_constant) uniform Push { int cascade; } pc;

void main() {
	vec4 p = vec4(position, 1.0);
	vec3 world = vec3(dot(row0, p), dot(row1, p), dot(row2, p));
	if (int(tint.w) == 7) { // bark
		vec3 x = vec3(row0.x, row1.x, row2.x), z = vec3(row0.z, row1.z, row2.z);
		world = grown(world, normalize(x * position.x + z * position.z), normalize(vec3(row0.y, row1.y, row2.y)), length(x));
	}
	vec3 q = (frame.shadow[pc.cascade] * vec4(world, 1.0)).xyz;
	// from the place in the atlas to the viewport of this cascade
	gl_Position = vec4((q.x * 3.0 - float(pc.cascade)) * 2.0 - 1.0, q.y * 2.0 - 1.0, q.z, 1.0);
}
