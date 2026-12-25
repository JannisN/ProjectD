#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// the terrain, far away as it is and near the camera for terrain.tesc

layout(location = 0) in vec3 position;
layout(location = 1) in vec3 normal; // its length is the light from the sky
layout(location = 2) in vec4 kinds; // how much grass, soil, sand and rock

layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec3 worldNormal;
layout(location = 2) out vec4 kindsOut;
layout(location = 3) out vec3 flatPosition;

void main() {
	worldPosition = flatPosition = position;
	worldNormal = normal;
	kindsOut = kinds;
	gl_Position = frame.viewProjection * vec4(position, 1.0);
}
