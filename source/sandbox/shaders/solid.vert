#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "wood.glsl"

// parts of bodies: a mesh with a place and a color per instance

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
layout(location = 3) out vec3 localPosition; // in meters, turns with the part
layout(location = 4) out vec3 localNormal;
layout(location = 5) flat out vec3 size;
layout(location = 6) flat out vec3 axisX; // of the part in the world
layout(location = 7) flat out vec3 axisY;
layout(location = 9) flat out int form; // 0: with straight edges, 1: round, 2: others
layout(location = 8) flat out float look; // 2 + material + a random number (0 .. 0.5), see solid.frag

void main() {
	vec4 p = vec4(position, 1.0);
	worldPosition = vec3(dot(row0, p), dot(row1, p), dot(row2, p));
	// the matrix can scale: normals are transformed with the cofactors
	mat3 m = transpose(mat3(row0.xyz, row1.xyz, row2.xyz));
	worldNormal = cross(m[1], m[2]) * normal.x + cross(m[2], m[0]) * normal.y + cross(m[0], m[1]) * normal.z;
	colorOut = color * tint;
	size = vec3(length(m[0]), length(m[1]), length(m[2]));
	axisX = m[0] / size.x;
	axisY = m[1] / size.y;
	if (int(tint.w) == 7) worldPosition = grown(worldPosition, abs(normal.y) > 0.8 ? normalize(m[0] * position.x + m[2] * position.z) : normalize(worldNormal), axisY, size.x);
	localPosition = position * size;
	localNormal = normalize(normal / size);
	look = tint.w;
	form = min(min(abs(position.x), abs(position.y)), abs(position.z)) > 0.999 ? 0 : abs(length(position.xz) - 1.0) < 0.001 ? 1 : 2;
	gl_Position = frame.viewProjection * vec4(worldPosition, 1.0);
}
