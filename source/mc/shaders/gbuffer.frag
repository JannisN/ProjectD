#version 450
#extension GL_GOOGLE_include_directive : require

#define FRAME_BINDING 0
#include "frame.glsl"
#define TEXTURE_BINDING 1
#include "detail.glsl"
#include "gbuffer_common.glsl"

void main() {
	outWater = 0.0;
	vec3 n = faceNormal();
	outNormal = packNormal(n);
	outBumped = outNormal;
	outDistance = length(vFromCamera);
	vec2 motion = (vBefore.xy / vBefore.w - vNow.xy / vNow.w) * 0.5;
	// a camera at rest must not blur anything, so rounding errors are removed
	if (all(lessThan(abs(motion) * vec2(frame.misc.zw), vec2(0.02)))) motion = vec2(0.0);
	outMotion = vec4(motion, vBefore.w > 0.01 ? length(vFromCameraBefore) : -1.0, 0.0);
	float flags = float(vMaterial.y != 0u ? flagMoving : 0u) / 255.0;
	if (vColor.r < 0.0) {
		// it glows, light from outside does not matter
		outDistance = -outDistance;
		outAlbedo = vec4(-vColor, flags);
		return;
	}
	vec3 dP1 = dFdx(vFromCamera), dP2 = dFdy(vFromCamera), dT1 = dFdx(vTex), dT2 = dFdy(vTex);
	vec3 slope;
	TextureFace f = textureFace(vTex, textureNormal(n, dP1, dP2, dT1, dT2));
	vec3 albedo = surfaceDetail(float(frame.settings.z), vMaterial.x, vColor, f, vec2(dot(dT1, f.u), dot(dT1, f.v)), vec2(dot(dT2, f.u), dot(dT2, f.v)), slope);
	outBumped = packNormal(bumpNormal(n, slope, dP1, dP2, dT1, dT2));
	outAlbedo = vec4(albedo, flags);
}
