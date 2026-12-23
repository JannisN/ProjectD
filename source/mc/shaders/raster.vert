#version 450

layout(location = 0) in vec3 inPos;
layout(location = 1) in vec3 inColor;
layout(location = 2) in float inAo;
layout(location = 3) in vec2 inLight;

layout(push_constant) uniform PushConstants {
	mat4 viewProj;
	vec4 camPos; // xyz, w unused
	vec4 sun; // xyz direction to the sun
} pc;

layout(location = 0) out vec3 vColor;
layout(location = 1) out vec3 vWorld;
layout(location = 2) out float vAo;
layout(location = 3) out vec2 vLight;

void main() {
	gl_Position = pc.viewProj * vec4(inPos, 1.0);
	vColor = inColor;
	vWorld = inPos;
	vAo = inAo;
	vLight = inLight;
}
