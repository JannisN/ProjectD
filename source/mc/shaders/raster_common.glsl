// Shared by the fragment shaders of the rasterizer: inputs, sky and lights.
//
// The light of a surface is made of
//  - the sun (or moon), where the shadow map says it is visible
//  - the light of the sky, as much as reaches that spot (flood filled on the cpu, see light.d)
//  - the light of glowing blocks (flood filled too)
// darkened by the ambient occlusion baked into the vertices.

layout(location = 0) in vec3 vColor;
layout(location = 1) in vec3 vWorld;
layout(location = 2) in float vAo;
layout(location = 3) in vec2 vLight; // sky, block: 1 = level 15
layout(location = 4) in vec3 vTex; // texture coordinates, see detail.glsl
layout(location = 5) flat in uint vMaterial;

layout(push_constant) uniform PushConstants {
	mat4 viewProj;
	vec4 camPos; // w: time in seconds
	vec4 sun; // w: distance at which the fog is complete
	vec4 settings; // x: blocks that a texture covers, see detail.glsl
} pc;

layout(set = 0, binding = 0) uniform ShadowParams {
	mat4 lightViewProj;
} shadowParams;
layout(set = 0, binding = 1) uniform sampler2D shadowMap;

layout(location = 0) out vec4 outColor;
// distance along the view direction for the anti aliasing pass, negative: moves with the camera
layout(location = 1) out float outDepth;

#define TEXTURE_BINDING 2
#include "detail.glsl"

#include "sky.glsl"

// the light levels are linear in the distance to the source, make them fall off naturally
float lightCurve(float level) {
	return level / (4.0 - 3.0 * level);
}

// 0 = in shadow, 1 = sees the sun / moon
float sunVisibility(vec3 position, vec3 n) {
	// moving the position out of the surface avoids shadowing itself
	vec4 p = shadowParams.lightViewProj * vec4(position + n * 0.06, 1.0);
	vec2 uv = p.xy * 0.5 + 0.5;
	if (any(lessThan(uv, vec2(0.0))) || any(greaterThan(uv, vec2(1.0))) || p.z > 1.0) return 1.0;
	// percentage closer filtering: average of 4x4 comparisons, weighted bilinearly
	vec2 size = vec2(textureSize(shadowMap, 0));
	vec2 t = uv * size - 0.5;
	vec2 f = fract(t);
	vec2 base = (floor(t) + 0.5) / size;
	float sum = 0.0;
	for (int j = -1; j <= 2; j++) {
		for (int i = -1; i <= 2; i++) {
			float lit = p.z <= texture(shadowMap, base + vec2(i, j) / size).r ? 1.0 : 0.0;
			float wx = i == -1 ? 1.0 - f.x : (i == 2 ? f.x : 1.0);
			float wy = j == -1 ? 1.0 - f.y : (j == 2 ? f.y : 1.0);
			sum += lit * wx * wy;
		}
	}
	float visible = sum / 9.0;
	// fade out at the border of the map
	vec2 edge = abs(p.xy);
	return mix(visible, 1.0, smoothstep(0.85, 1.0, max(edge.x, edge.y)));
}

// light that arrives at an opaque surface, in the same units as the path tracer.
// n: the normal bent by the normal map, face: the normal of the triangle
vec3 surfaceLight(vec3 n, vec3 face, vec3 sunDir) {
	float sky = lightCurve(vLight.x);
	float diffuse = max(dot(n, mainLightDirection(sunDir)), 0.0);
	// deep inside of caves there is no sun, even outside of the shadow map
	diffuse *= smoothstep(0.0, 0.5, vLight.x);
	if (dot(face, mainLightDirection(sunDir)) <= 0.0) diffuse = 0.0;
	if (diffuse > 0.0) diffuse *= sunVisibility(vWorld, face);
	vec3 direct = mainLightColor(sunDir) * diffuse;
	// what the path tracer collects from the sky and bouncing off the ground
	vec3 fromSky = mix(vec3(0.48, 0.52, 0.58), n.y > 0.0 ? vec3(0.40, 0.58, 0.88) : vec3(0.26, 0.27, 0.22), abs(n.y));
	// the bumps stay visible in the shade: a little more light comes from one side of the sky
	fromSky *= 1.0 + 0.4 * dot(n - face, vec3(0.45, 0.7, 0.3));
	vec3 ambient = mix(vec3(0.015, 0.022, 0.045), fromSky, dayFactor(sunDir)) * sky + vec3(0.008);
	vec3 glow = vec3(1.0, 0.72, 0.42) * lightCurve(vLight.y) * 2.2;
	return direct * mix(0.75, 1.0, vAo) + (ambient + glow) * vAo;
}

// 0 = clear, 1 = only fog
float fogAmount(vec3 toCam) {
	return smoothstep(pc.sun.w * 0.6, pc.sun.w, length(toCam));
}

// linear color of the surface with distance fog, towards the sky at the horizon
vec3 applyFog(vec3 color, vec3 toCam, vec3 sunDir) {
	float fog = fogAmount(toCam);
	return mix(color, skyGradient(normalize(-toCam), sunDir), fog);
}

// flat shading: the face normal comes from the screen space derivatives
vec3 faceNormal(vec3 toCam) {
	vec3 n = normalize(cross(dFdx(vWorld), dFdy(vWorld)));
	return dot(n, toCam) < 0.0 ? -n : n;
}
