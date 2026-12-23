#version 450
#extension GL_GOOGLE_include_directive : require

// first pass over the water: darkens what is already there, the result is multiplied with it

#include "water_common.glsl"

void main() {
	outDepth = 0.0; // not written
	Water w = waterSurface();
	vec3 through = transmittance(w) * (1.0 - w.fresnel) * (1.0 - fogAmount(pc.camPos.xyz - vWorld));
	// the target holds display values (see tonemap)
	outColor = vec4(pow(through, vec3(1.0 / 2.2)), 1.0);
}
