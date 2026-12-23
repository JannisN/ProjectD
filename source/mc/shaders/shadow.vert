#version 450
#extension GL_GOOGLE_include_directive : require

// depth as seen from the sun

layout(location = 0) in vec3 inPos;
#include "instance.glsl"

layout(push_constant) uniform PushConstants {
	mat4 lightViewProj;
} pc;

void main() {
	gl_Position = pc.lightViewProj * vec4(place(inPos), 1.0);
}
