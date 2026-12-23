// procedural texture: every block face has 8x8 texels with a slightly different brightness
float hash31(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.zyx + 31.32);
	return fract((p.x + p.y) * p.z);
}
float blockDetail(vec3 worldPos, vec3 normal) {
	// a quarter texel into the surface, models have faces on half texels
	vec3 cell = floor(worldPos * 8.0 - normal * 0.25);
	return 0.86 + 0.24 * hash31(cell);
}
