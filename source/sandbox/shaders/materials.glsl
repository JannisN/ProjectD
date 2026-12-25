// photographed materials, see textures/pack.py. The layers have the order of textureNames in renderer.d

layout(set = 0, binding = 9) uniform sampler2DArray colorMaps; // w: height (twig: opacity)
layout(set = 0, binding = 10) uniform sampler2DArray surfaceMaps; // normal, roughness, ambient occlusion

const int GRASS = 0, SOIL = 1, SAND = 2, ROCK = 3, CLIFF = 4, PEBBLES = 5, BARK = 6, PLANKS = 7, SLATES = 8, METAL = 9, TWIG = 10;
const float mapSize[11] = float[11](2.0, 1.3, 2.48, 1.83, 2.7, 2.16, 1.0, 1.87, 2.5, 2.0, 1.0); // meters

struct Material {
	vec3 albedo;
	float height; // 0 .. 1
	vec3 slope; // gradient of the height along the surface
	float rough, open;
};

// adds a flat projection of a map along the axes u and v (v goes down in the photo)
void project(inout Material s, float weight, int layer, float size, vec3 p, vec3 dx, vec3 dy, vec3 u, vec3 v, vec2 offset) {
	vec3 at = vec3(vec2(dot(p, u), dot(p, v)) / size + offset, float(layer));
	vec2 gx = vec2(dot(dx, u), dot(dx, v)) / size, gy = vec2(dot(dy, u), dot(dy, v)) / size;
	vec4 c = textureGrad(colorMaps, at, gx, gy), m = textureGrad(surfaceMaps, at, gx, gy);
	vec2 t = m.xy * 2.0 - 1.0;
	s.albedo += weight * c.rgb;
	s.height += weight * c.a;
	s.slope += weight * (v * t.y - u * t.x) / sqrt(max(1.0 - dot(t, t), 0.1));
	s.rough += weight * m.z;
	s.open += weight * m.w;
}
vec3 sideWeights(vec3 n) {
	vec3 w = pow(abs(n), vec3(6.0));
	w = max(w / (w.x + w.y + w.z) - 0.04, 0.0);
	return w / (w.x + w.y + w.z);
}
// from three sides. turn: of the photos in their planes
void project3(inout Material s, float weight, int layer, float size, vec3 p, vec3 n, vec3 dx, vec3 dy, float turn, vec2 offset) {
	vec3 w = sideWeights(n) * weight;
	float c = cos(turn), d = sin(turn);
	const vec3 X = vec3(1, 0, 0), Y = vec3(0, 1, 0), Z = vec3(0, 0, 1);
	if (w.x > 0.0) project(s, w.x, layer, size, p, dx, dy, c * Z - d * Y, -d * Z - c * Y, offset);
	if (w.y > 0.0) project(s, w.y, layer, size, p, dx, dy, c * X + d * Z, -d * X + c * Z, offset);
	if (w.z > 0.0) project(s, w.z, layer, size, p, dx, dy, c * X - d * Y, -d * X - c * Y, offset + 0.5);
}
// the same with a given size of the pixels instead of gradients. For branches that not all pixels of a quad take
void project3(inout Material s, float weight, int layer, float size, vec3 p, vec3 n, float seen, vec2 offset) {
	const vec3 X = vec3(1, 0, 0), Y = vec3(0, 1, 0), Z = vec3(0, 0, 1);
	vec3 w = sideWeights(n) * weight;
	float lod = log2(max(seen / size * float(textureSize(colorMaps, 0).x), 1.0));
	for (int i = 0; i < 3; i++) {
		if (w[i] <= 0.0) continue;
		vec3 u = i == 0 ? Z : X, v = i == 1 ? Z : -Y, at = vec3(vec2(dot(p, u), dot(p, v)) / size + offset, float(layer));
		vec4 c = textureLod(colorMaps, at, lod), m = textureLod(surfaceMaps, at, lod);
		vec2 t = m.xy * 2.0 - 1.0;
		s.albedo += w[i] * c.rgb;
		s.height += w[i] * c.a;
		s.slope += w[i] * (v * t.y - u * t.x) / sqrt(max(1.0 - dot(t, t), 0.1));
		s.rough += w[i] * m.z;
		s.open += w[i] * m.w;
	}
}
vec3 bend(vec3 n, vec3 slope) { return normalize(n - (slope - dot(slope, n) * n)); }
