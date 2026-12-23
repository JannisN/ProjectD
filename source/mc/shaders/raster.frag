#version 450
#extension GL_GOOGLE_include_directive : require

// opaque blocks

#include "raster_common.glsl"

void main() {
	outDepth = 1.0 / gl_FragCoord.w;
	if (vColor.r < 0.0) {
		// emissive
		outColor = vec4(tonemap(-vColor * 9.0), 1.0);
		return;
	}
	vec3 sunDir = normalize(pc.sun.xyz);
	vec3 toCam = pc.camPos.xyz - vWorld;
	vec3 n = faceNormal(toCam);
	vec3 albedo = vColor * blockDetail(vWorld, n);
	outColor = vec4(tonemap(applyFog(albedo * surfaceLight(n, sunDir), toCam, sunDir)), 1.0);
}
