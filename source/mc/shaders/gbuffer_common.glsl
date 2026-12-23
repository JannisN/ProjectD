layout(location = 0) in vec3 vColor;
layout(location = 1) in vec3 vFromCamera;
layout(location = 2) in vec3 vTex;
layout(location = 3) flat in uvec2 vMaterial;
layout(location = 4) in vec4 vNow;
layout(location = 5) in vec4 vBefore;
layout(location = 6) in vec3 vFromCameraBefore;

layout(location = 0) out vec2 outNormal;
layout(location = 1) out float outDistance;
layout(location = 2) out vec4 outAlbedo;
layout(location = 3) out vec2 outBumped;
layout(location = 4) out vec4 outMotion;
layout(location = 5) out float outWater;

#include "pack.glsl"

// the normal of the triangle. Blocks are along the axes, there the small errors of the derivatives are removed
vec3 faceNormal() {
	vec3 n = normalize(cross(dFdx(vFromCamera), dFdy(vFromCamera)));
	vec3 a = abs(n);
	if (max(a.x, max(a.y, a.z)) > 0.9995) n = round(n);
	return dot(n, vFromCamera) > 0.0 ? -n : n;
}
