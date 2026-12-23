#version 450
#extension GL_GOOGLE_include_directive : require

// water, blended over the opaque blocks: transparent when seen from above, a mirror at flat angles

#include "raster_common.glsl"

void main() {
	outDepth = 1.0 / gl_FragCoord.w;
	vec3 sunDir = normalize(pc.sun.xyz);
	vec3 toCam = pc.camPos.xyz - vWorld;
	vec3 view = normalize(toCam);
	vec3 n = faceNormal(toCam);
	float time = pc.camPos.w;
	if (abs(n.y) > 0.9) {
		// small waves
		vec2 p = vWorld.xz;
		float dx = 0.05 * cos(p.x * 1.7 + time * 1.3) + 0.04 * cos((p.x + p.y) * 0.9 - time * 1.7);
		float dz = 0.05 * cos(p.y * 1.9 - time * 1.1) + 0.04 * cos((p.x + p.y) * 0.9 - time * 1.7);
		n = normalize(vec3(-dx, sign(n.y), -dz));
	}
	float fresnel = 0.02 + 0.98 * pow(1.0 - clamp(dot(view, n), 0.0, 1.0), 5.0);
	float sky = lightCurve(vLight.x);
	vec3 body = vColor * surfaceLight(n, sunDir);
	vec3 reflected = skyView(reflect(-view, n), sunDir, time) * sky;
	// glitter of the sun
	vec3 light = mainLightDirection(sunDir);
	float highlight = pow(max(dot(reflect(-view, n), light), 0.0), 200.0);
	if (highlight > 0.001) highlight *= sunVisibility(vWorld, vec3(0.0, 1.0, 0.0)) * smoothstep(0.5, 1.0, vLight.x);
	vec3 color = mix(body, reflected, fresnel) + mainLightColor(sunDir) * highlight;
	float alpha = clamp(mix(0.62, 0.96, fresnel) + highlight, 0.0, 1.0);
	float fog = smoothstep(60.0, 100.0, length(toCam));
	outColor = vec4(tonemap(applyFog(color, toCam, sunDir)), mix(alpha, 1.0, fog));
}
