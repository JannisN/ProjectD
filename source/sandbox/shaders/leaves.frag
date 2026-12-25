#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "light.glsl"
#include "materials.glsl"

layout(location = 0) in vec3 worldPosition;
layout(location = 1) in vec3 worldNormal;
layout(location = 2) in vec4 color;
layout(location = 3) in vec3 corner;

layout(location = 0) out vec4 outColor;

void main() {
	float away = distance(worldPosition, frame.camera.xyz);
	if (away < 0.5) discard;
	// photos of four twigs
	vec3 at = vec3(corner.xy + 0.5 * step(0.5, fract(corner.z * 7.0)), float(TWIG));
	vec4 c = texture(colorMaps, at);
	// (small versions of the photo are blurred, without this distant trees would lose their leaves)
	float lod = textureQueryLod(colorMaps, at.xy).x;
	if (c.a < mix(0.5, 0.22, clamp(lod / 6.0, 0.0, 1.0))) discard;
	vec4 m = texture(surfaceMaps, at);

	vec3 n = normalize(worldNormal), dx = dFdx(worldPosition), dy = dFdy(worldPosition);
	vec2 ux = dFdx(corner.xy), uy = dFdy(corner.xy);
	vec3 u = normalize(dx * uy.y - dy * ux.y + 1e-9), v = normalize(dy * ux.x - dx * uy.x + 1e-9);
	if (ux.x * uy.y - uy.x * ux.y < 0.0) { u = -u; v = -v; }
	vec2 t = m.xy * 2.0 - 1.0;
	// round like the crown, and a bit like the twig
	vec3 card = normalize(cross(dx, dy));
	// (a card that is seen from its edge would look like a line)
	if (abs(dot(card, normalize(frame.camera.xyz - worldPosition))) < 0.10 + 0.14 * hash(vec3(gl_FragCoord.xy, 5.0 + fract(frame.camera.w * 2.9)))) discard;
	if (dot(card, n) < 0.0) card = -card;
	vec3 bumpy = normalize(mix(n, card, 0.35) + (u * t.x - v * t.y) * 0.8);
	vec3 albedo = c.rgb * color.rgb;
	vec3 light = illuminate(albedo, worldPosition, bumpy, n, color.w, m.w, mix(0.45, 0.7, m.z), 0.0);
	// light shines through the leaves
	vec3 toEye = normalize(frame.camera.xyz - worldPosition);
	float through = 0.18 + 0.82 * pow(max(dot(-toEye, frame.sun.xyz), 0.0), 3.0);
	light += albedo * vec3(1.15, 1.25, 0.5) * sunLight * through * 0.55 * color.w * sunShadow(worldPosition + frame.sun.xyz * 0.25, n);
	outColor = vec4(fog(light, worldPosition), 1.0);
}
