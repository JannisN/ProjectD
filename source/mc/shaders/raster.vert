#version 450
#extension GL_GOOGLE_include_directive : require

layout(location = 0) in vec3 inPos;
layout(location = 1) in vec3 inColor;
layout(location = 2) in float inAo;
layout(location = 3) in vec2 inLight;
layout(location = 4) in vec3 inTex;
layout(location = 5) in uint inMaterial;
#include "instance.glsl"

layout(push_constant) uniform PushConstants {
	mat4 viewProj;
	vec4 camPos; // xyz, w unused
	vec4 sun; // xyz direction to the sun
} pc;

layout(location = 0) out vec3 vColor;
layout(location = 1) out vec3 vWorld;
layout(location = 2) out float vAo;
layout(location = 3) out vec2 vLight;
layout(location = 4) out vec3 vTex;
layout(location = 5) flat out uint vMaterial;

void main() {
	vWorld = place(inPos);
	gl_Position = pc.viewProj * vec4(vWorld, 1.0);
	vColor = tint(inColor);
	vAo = inAo;
	vLight = state.x == 0xffffffffu ? inLight : unpackUnorm2x16(state.x);
	vTex = inTex;
	vMaterial = inMaterial;
}
