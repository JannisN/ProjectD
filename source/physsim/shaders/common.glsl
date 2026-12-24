#version 300 es
// start of all fragment shaders that calculate light, see render.d
precision highp float;
precision highp int;
precision highp sampler2D;
precision highp sampler2DShadow;

uniform vec3 cameraPosition;
uniform mat4 shadowMatrix;
uniform sampler2DShadow shadowMap;
uniform float time;

const vec3 sunDirection = vec3(0.3939, 0.8363, 0.3813);
const vec3 sunColor = vec3(2.15, 1.95, 1.65);
const vec3 tank = vec3(4.8, 6.0, 3.2); // half size, height, half size

// a bright studio: warm horizon, blue above, two soft lights
vec3 environment(vec3 d) {
	vec3 horizon = vec3(0.66, 0.71, 0.76), top = vec3(0.17, 0.32, 0.56), bottom = vec3(0.36, 0.36, 0.37);
	vec3 color = d.y > 0.0 ? mix(horizon, top, pow(d.y, 0.55)) : mix(horizon, bottom, pow(-d.y, 0.4));
	float s = max(dot(d, sunDirection), 0.0);
	color += sunColor * (pow(s, 900.0) * 5.0 + pow(s, 24.0) * 0.12);
	float panel = smoothstep(0.72, 0.8, d.y) * smoothstep(0.5, 0.42, abs(d.x + 0.25)) * smoothstep(0.22, 0.16, abs(d.z + 0.3));
	return color + panel * vec3(0.9, 0.95, 1.0);
}
vec3 ambient(vec3 n) {
	return mix(vec3(0.26, 0.25, 0.24), vec3(0.36, 0.43, 0.54), n.y * 0.5 + 0.5);
}

// 1 = in the sun
float sunlight(vec3 position, vec3 normal) {
	vec3 p = (shadowMatrix * vec4(position + normal * 0.03, 1.0)).xyz;
	vec2 border = abs(p.xy);
	if (max(border.x, border.y) > 0.98) return 1.0;
	p = p * 0.5 + 0.5;
	vec2 texel = 1.3 / vec2(textureSize(shadowMap, 0));
	float sum = 0.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) sum += texture(shadowMap, vec3(p.xy + vec2(x, y) * texel, p.z + 0.0008));
	}
	return sum / 9.0;
}

vec3 shade(vec3 albedo, float gloss, vec3 position, vec3 normal, float occlusion) {
	vec3 view = normalize(cameraPosition - position);
	float sun = max(dot(normal, sunDirection), 0.0);
	if (sun > 0.0) sun *= sunlight(position, normal);
	vec3 color = albedo * (sun * sunColor + ambient(normal) * occlusion);
	float fresnel = 0.04 + 0.96 * pow(1.0 - max(dot(normal, view), 0.0), 5.0);
	color += gloss * fresnel * environment(reflect(-view, normal)) * occlusion;
	vec3 halfway = normalize(view + sunDirection);
	return color + sunColor * sun * gloss * pow(max(dot(normal, halfway), 0.0), 90.0) * 0.6;
}
