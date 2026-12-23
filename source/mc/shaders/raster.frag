#version 450
#extension GL_GOOGLE_include_directive : require

layout(location = 0) in vec3 vColor;
layout(location = 1) in vec3 vWorld;
layout(location = 2) in float vAo;

layout(push_constant) uniform PushConstants {
	mat4 viewProj;
	vec4 camPos;
	vec4 sun;
} pc;

layout(location = 0) out vec4 outColor;
layout(location = 1) out float outDepth; // distance along the view direction, for the anti aliasing pass

#include "detail.glsl"


float dayFactor(vec3 sunDir) {
	return smoothstep(-0.12, 0.2, sunDir.y);
}

vec3 skyColor(vec3 dir, vec3 sunDir) {
	float t = clamp(dir.y * 0.5 + 0.5, 0.0, 1.0);
	float day = dayFactor(sunDir);
	vec3 dayColor = mix(vec3(0.75, 0.85, 0.95), vec3(0.25, 0.45, 0.85), pow(t, 0.7));
	vec3 nightColor = mix(vec3(0.02, 0.03, 0.06), vec3(0.004, 0.008, 0.025), pow(t, 0.7));
	vec3 color = mix(nightColor, dayColor, day);
	// red glow around the sun when it is low
	float low = 1.0 - smoothstep(0.0, 0.45, abs(sunDir.y));
	color += vec3(1.0, 0.45, 0.15) * pow(max(dot(dir, sunDir), 0.0), 6.0) * low * 0.6 * smoothstep(-0.2, 0.1, sunDir.y);
	return color;
}

// the main light is the sun during the day and a dim moon at night
vec3 mainLightDirection(vec3 sunDir) {
	return sunDir.y >= 0.0 ? sunDir : -sunDir;
}
vec3 mainLightColor(vec3 sunDir) {
	float sun = smoothstep(0.0, 0.2, sunDir.y);
	float moon = smoothstep(0.0, 0.2, -sunDir.y);
	vec3 sunColor = mix(vec3(3.0, 1.9, 1.1), vec3(3.0, 2.85, 2.6), smoothstep(0.0, 0.5, sunDir.y));
	return sunColor * sun + vec3(0.25, 0.32, 0.5) * moon * 0.5;
}

void main() {
	outDepth = 1.0 / gl_FragCoord.w;
	if (vColor.r < 0.0) {
		// emissive
		outColor = vec4(-vColor * 1.3, 1.0);
		return;
	}
	vec3 sunDir = normalize(pc.sun.xyz);
	// flat shading: the face normal comes from the screen space derivatives
	vec3 n = normalize(cross(dFdx(vWorld), dFdy(vWorld)));
	vec3 toCam = pc.camPos.xyz - vWorld;
	if (dot(n, toCam) < 0.0) n = -n;
	vec3 albedo = vColor * blockDetail(vWorld, n);
	float diffuse = max(dot(n, mainLightDirection(sunDir)), 0.0);
	vec3 light = mainLightColor(sunDir) / 3.0 * diffuse * 0.75 * (0.6 + 0.4 * vAo);
	float day = dayFactor(sunDir);
	vec3 ambient = mix(vec3(0.04, 0.05, 0.09), vec3(0.35 + 0.15 * n.y), day) * vAo;
	vec3 color = albedo * (ambient + light);
	float dist = length(toCam);
	float fog = smoothstep(60.0, 100.0, dist);
	outColor = vec4(mix(color, skyColor(normalize(-toCam), sunDir), fog), 1.0);
}
