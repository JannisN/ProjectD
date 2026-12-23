#version 450
#extension GL_GOOGLE_include_directive : require

// opaque blocks

#include "raster_common.glsl"

void main() {
	outDepth = (vMaterial & heldFlag) != 0u ? -1.0 / gl_FragCoord.w : 1.0 / gl_FragCoord.w;
	if (vColor.r < 0.0) {
		// emissive
		outColor = vec4(tonemap(-vColor * 9.0), 1.0);
		return;
	}
	vec3 sunDir = normalize(pc.sun.xyz);
	vec3 toCam = pc.camPos.xyz - vWorld;
	vec3 face = faceNormal(toCam);
	vec3 dP1 = dFdx(vWorld), dP2 = dFdy(vWorld), dT1 = dFdx(vTex), dT2 = dFdy(vTex);
	vec3 slope;
	TextureFace f = textureFace(vTex, textureNormal(face, dP1, dP2, dT1, dT2));
	vec3 albedo = surfaceDetail(pc.settings.x, vMaterial, vColor, f, vec2(dot(dT1, f.u), dot(dT1, f.v)), vec2(dot(dT2, f.u), dot(dT2, f.v)), slope);
	vec3 n = bumpNormal(face, slope, dP1, dP2, dT1, dT2);
	outColor = vec4(tonemap(applyFog(albedo * surfaceLight(n, face, sunDir), toCam, sunDir)), 1.0);
}
