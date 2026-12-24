// part of all fragment shaders, see render.d
precision highp float;
precision highp sampler2DShadow;

uniform vec3 cameraPosition;
uniform vec3 sunDirection; // to the sun
uniform vec3 sunColor;
uniform vec3 skyTop;
uniform vec3 skyHorizon;
uniform vec3 skyBottom;
uniform float starAmount;
uniform float time;
uniform mat4 shadowMatrix;
uniform sampler2DShadow shadowMap;
uniform vec3 ballPosition;

const float ballRadius = 0.3;

float hash(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.x + p.y) * p.z);
}
float noise(vec3 p) {
	vec3 i = floor(p), f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(
		mix(mix(hash(i), hash(i + vec3(1, 0, 0)), f.x), mix(hash(i + vec3(0, 1, 0)), hash(i + vec3(1, 1, 0)), f.x), f.y),
		mix(mix(hash(i + vec3(0, 0, 1)), hash(i + vec3(1, 0, 1)), f.x), mix(hash(i + vec3(0, 1, 1)), hash(i + vec3(1, 1, 1)), f.x), f.y),
		f.z);
}
float clouds(vec3 p) {
	return noise(p) * 0.55 + noise(p * 2.1 + 7.0) * 0.28 + noise(p * 4.3 + 3.0) * 0.17;
}

// sky without the sun and small details, used for fog and ambient light
vec3 skyGradient(vec3 d) {
	return d.y > 0.0 ? mix(skyHorizon, skyTop, pow(d.y, 0.6)) : mix(skyHorizon, skyBottom, pow(-d.y, 0.5));
}
vec3 sky(vec3 d) {
	vec3 color = skyGradient(d);
	// a layer of clouds above and a sea of clouds below, the levels float between them
	vec2 plane = d.xz / (abs(d.y) + 0.12);
	float c = clouds(vec3(plane * 1.3 + time * 0.012, d.y > 0.0 ? 0.0 : 5.0));
	float cover = smoothstep(0.48, 0.78, c) * smoothstep(0.0, 0.25, abs(d.y));
	vec3 cloudColor = mix(skyHorizon, sunColor * 0.45 + skyHorizon * 0.4, smoothstep(0.5, 0.9, c));
	color = mix(color, cloudColor, cover * (1.0 - 0.75 * starAmount));
	if (starAmount > 0.0) {
		vec3 p = d * 130.0;
		vec3 cell = floor(p);
		float star = hash(cell);
		float shape = smoothstep(0.35, 0.0, length(fract(p) - 0.5));
		color += starAmount * step(0.992, star) * shape * (1.0 - cover) * vec3(1.0, 0.95, 0.9) * (0.7 + 0.5 * sin(time * 2.0 + star * 900.0));
	}
	float s = max(dot(d, sunDirection), 0.0);
	color += sunColor * (smoothstep(0.9993, 0.9997, s) * 6.0 + pow(s, 300.0) * 0.5 + pow(s, 12.0) * 0.08);
	return color;
}

// 1 = in the sun
float sunlight(vec3 position, vec3 normal) {
	vec3 p = (shadowMatrix * vec4(position + normal * 0.04, 1.0)).xyz;
	vec2 border = abs(p.xy);
	if (max(border.x, border.y) > 0.98) return 1.0;
	p = p * 0.5 + 0.5;
	vec2 texel = 1.0 / vec2(textureSize(shadowMap, 0));
	float sum = 0.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			sum += texture(shadowMap, vec3(p.xy + vec2(x, y) * texel, p.z + 0.0006));
		}
	}
	sum /= 9.0;
	return mix(sum, 1.0, smoothstep(0.85, 0.98, max(border.x, border.y)));
}
// sky light that is blocked by the ball
float ballOcclusion(vec3 position, vec3 normal) {
	vec3 d = ballPosition - position;
	float l = length(d);
	return 1.0 - clamp(dot(normal, d / l), 0.0, 1.0) * min(1.0, ballRadius * ballRadius / (l * l)) * 0.9;
}

vec3 shade(vec3 albedo, float gloss, vec3 position, vec3 normal) {
	vec3 view = normalize(cameraPosition - position);
	float sun = max(dot(normal, sunDirection), 0.0);
	if (sun > 0.0) sun *= sunlight(position, normal);
	vec3 ambient = mix(skyBottom * 1.1 + skyHorizon * 0.6, skyTop * 0.45 + skyHorizon * 0.5, normal.y * 0.5 + 0.5);
	vec3 color = albedo * (sun * sunColor + ambient * ballOcclusion(position, normal));
	float fresnel = 0.04 + 0.96 * pow(1.0 - max(dot(normal, view), 0.0), 5.0);
	color += gloss * fresnel * skyGradient(reflect(-view, normal));
	vec3 halfway = normalize(view + sunDirection);
	color += sunColor * sun * gloss * pow(max(dot(normal, halfway), 0.0), 120.0) * 0.9;
	return color;
}
// distance fog and tone mapping
vec4 finishColor(vec3 color, vec3 position) {
	vec3 d = position - cameraPosition;
	float fog = 1.0 - exp(-max(length(d) - 25.0, 0.0) * 0.006);
	color = mix(color, skyGradient(normalize(d)), fog);
	color *= 0.55; // exposure
	color = color * (2.51 * color + 0.03) / (color * (2.43 * color + 0.59) + 0.14);
	return vec4(pow(clamp(color, 0.0, 1.0), vec3(1.0 / 2.2)), 1.0);
}
