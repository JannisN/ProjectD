#version 450
#extension GL_GOOGLE_include_directive : require

// water in front of the blocks. Only the last output is written, what is behind the water stays

#include "gbuffer_common.glsl"

void main() {
	outNormal = outBumped = vec2(0.0);
	outDistance = 0.0;
	outAlbedo = outMotion = vec4(0.0);
	outWater = packWater(length(vFromCamera), faceNormal());
}
