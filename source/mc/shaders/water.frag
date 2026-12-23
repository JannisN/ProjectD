#version 450
#extension GL_GOOGLE_include_directive : require

// second pass over the water: adds the light that the water itself sends to the camera, the blue of
// deep water, the mirrored sky and the glitter of the sun

#include "water_common.glsl"

void main() {
	outDepth = 1.0 / gl_FragCoord.w;
	vec3 sunDir = normalize(pc.sun.xyz);
	vec3 toCam = pc.camPos.xyz - vWorld;
	Water w = waterSurface();
	float sky = lightCurve(vLight.x);

	// light scattered inside of the water. Its color does not depend on the color of the sun
	float brightness = dayFactor(sunDir) * (0.6 + 0.8 * clamp(sunDir.y, 0.0, 1.0)) + 0.04;
	vec3 scattered = vec3(0.012, 0.085, 0.17) * brightness * sky * (1.0 - exp(-w.path * 0.35));
	scattered += vec3(1.0, 0.72, 0.42) * lightCurve(vLight.y) * 0.05;

	// waves tilt the mirror towards the sky above, so the horizon is not reflected exactly
	vec3 r = reflect(-w.view, w.normal);
	r.y = 0.1 + 0.9 * abs(r.y);
	r = normalize(r);
	// without the disk of the sun, its reflection is the glitter below
	vec3 reflected = skyGradient(r, sunDir);
	// 1 while the sun is just above or below the horizon
	float lowSun = (1.0 - smoothstep(0.05, 0.5, abs(sunDir.y))) * dayFactor(sunDir);
	vec3 above = skyGradient(normalize(vec3(r.x, r.y + 0.8, r.z)), sunDir);
	reflected = mix(reflected, above, 0.6 * lowSun) * sky;
	if (w.fromBelow) reflected = vec3(0.0);

	// glitter of the sun
	const vec3 luminance = vec3(0.2126, 0.7152, 0.0722);
	vec3 light = mainLightDirection(sunDir);
	float highlight = pow(max(dot(reflect(-w.view, w.normal), light), 0.0), 350.0);
	if (highlight > 0.001) highlight *= sunVisibility(vWorld, vec3(0.0, 1.0, 0.0)) * smoothstep(0.5, 1.0, vLight.x);
	vec3 glint = mainLightColor(sunDir);
	glint = mix(glint, vec3(dot(glint, luminance)), 0.35 * lowSun) * (1.0 - 0.45 * lowSun);

	vec3 color = (1.0 - w.fresnel) * scattered + w.fresnel * reflected + glint * highlight;
	// in the fog only the sky is left, water_absorb.frag removes what was behind
	color = mix(color, skyGradient(normalize(-toCam), sunDir), fogAmount(toCam));
	outColor = vec4(tonemap(color), 1.0);
}
