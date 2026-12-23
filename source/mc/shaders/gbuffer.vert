#version 450
#extension GL_GOOGLE_include_directive : require

// first pass of the path tracer: what every pixel sees, see common.glsl

layout(location = 0) in vec3 inPos;
layout(location = 1) in vec3 inColor;
layout(location = 4) in vec3 inTex;
layout(location = 5) in uint inMaterial;
layout(location = 13) in vec3 inBefore; // the position in the last frame
#include "instance.glsl"

#define FRAME_BINDING 0
#include "frame.glsl"

layout(location = 0) out vec3 vColor;
layout(location = 1) out vec3 vFromCamera;
layout(location = 2) out vec3 vTex;
layout(location = 3) flat out uvec2 vMaterial; // y: moves
layout(location = 4) out vec4 vNow; // places on the screen without the jitter
layout(location = 5) out vec4 vBefore;
layout(location = 6) out vec3 vFromCameraBefore;

void main() {
	vec3 world = place(inPos), before = placeBefore(inBefore);
	gl_Position = frame.viewProj * vec4(world, 1.0);
	vColor = tint(inColor);
	vFromCamera = world - frame.pos.xyz;
	vTex = inTex;
	vMaterial = uvec2(inMaterial, state.y & 1u);
	vNow = frame.viewProjNow * vec4(world, 1.0);
	vBefore = frame.viewProjBefore * vec4(before, 1.0);
	vFromCameraBefore = before - frame.prevPos.xyz;
}
