#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// terrain and parts of bodies: a mesh with a place and a color per instance

layout(location = 0) in vec3 position;
layout(location = 1) in vec3 normal;
layout(location = 2) in vec4 color;
layout(location = 3) in vec4 row0; // of the matrix mesh -> world
layout(location = 4) in vec4 row1;
layout(location = 5) in vec4 row2;
layout(location = 6) in vec4 tint;

layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec3 worldNormal;
layout(location = 2) out vec4 colorOut;
layout(location = 3) out vec3 localPosition;

void main() {
	vec4 p = vec4(position, 1.0);
	worldPosition = vec3(dot(row0, p), dot(row1, p), dot(row2, p));
	// the matrix can scale: normals are transformed with the cofactors
	mat3 m = transpose(mat3(row0.xyz, row1.xyz, row2.xyz));
	worldNormal = cross(m[1], m[2]) * normal.x + cross(m[2], m[0]) * normal.y + cross(m[0], m[1]) * normal.z;
	colorOut = color * tint;
	localPosition = position * vec3(length(m[0]), length(m[1]), length(m[2]));
	gl_Position = frame.viewProjection * vec4(worldPosition, 1.0);
}
