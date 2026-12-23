#version 450

// depth of the scene as seen from the sun

layout(location = 0) in vec3 inPos;

layout(push_constant) uniform PushConstants {
	mat4 lightViewProj;
} pc;

void main() {
	gl_Position = pc.lightViewProj * vec4(inPos, 1.0);
}
