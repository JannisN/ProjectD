#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "light.glsl"

layout(set = 0, binding = 4) uniform sampler2D sceneDepth;

layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec2 corner;
layout(location = 2) in vec4 color;
layout(location = 3) flat in float drop;

layout(location = 0) out vec4 outColor;

void main() {
	float r = dot(corner, corner);
	if (r > 1.0) discard;
	float alpha = color.a * (drop > 0.5 ? 1.0 - r * r : (1.0 - r) * (1.0 - r) * (0.55 + 0.9 * noise(worldPosition * 2.5 - vec3(0.0, frame.camera.w * 0.4, 0.0))));
	// fades where it touches something
	float d = texelFetch(sceneDepth, ivec2(gl_FragCoord.xy), 0).x;
	float behind = frame.screen.z * frame.screen.w / ((frame.screen.w - frame.screen.z) * d + frame.screen.z);
	float here = dot(worldPosition - frame.camera.xyz, frame.forward.xyz);
	alpha *= clamp((behind - here) / (drop > 0.5 ? 0.03 : 0.5), 0.0, 1.0) * clamp((here - 0.3) * 2.0, 0.0, 1.0);
	vec3 light = sunLight * 0.45 * sunShadow(worldPosition, vec3(0.0, 1.0, 0.0)) + vec3(0.32, 0.40, 0.52);
	outColor = vec4(fog(pow(color.rgb, vec3(1.8)) * light, worldPosition), clamp(alpha, 0.0, 1.0));
}
