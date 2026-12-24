// after water_ray.glsl: narrow-range filter (Truong and Yuksel 2018) in one direction
uniform sampler2D image; // distance, 0 = no water, negative = at the glass
uniform vec2 direction;
uniform float focal;
uniform float sigma; // m
out vec4 fragColor;
void main() {
	ivec2 p = ivec2(gl_FragCoord.xy), step_ = ivec2(direction);
	float center = texelFetch(image, p, 0).r;
	if (center <= 0.0) { fragColor = vec4(center, 0.0, 0.0, 1.0); return; } // the glass is flat already
	const float range = 0.32, step0 = 0.1; // m
	float pixels = clamp(sigma * focal / center, 0.7, 12.0);
	int count = int(ceil(pixels * 2.0));
	float sum = center, weights = 1.0;
	float low = center - range, high = center + range;
	for (int i = 1; i <= count; i++) {
		float a = texelFetch(image, p + step_ * i, 0).r, b = texelFetch(image, p - step_ * i, 0).r;
		float w = exp(-0.5 * float(i * i) / (pixels * pixels));
		// much further away: another surface. Both sides are left out, otherwise the edge would bend.
		if (a <= 0.0 || b <= 0.0 || a > high || b > high) continue;
		// much closer: only a small step in that direction
		if (a < low) a = center - step0; else { low = min(low, a - range); high = max(high, a + range); }
		if (b < low) b = center - step0; else { low = min(low, b - range); high = max(high, b + range); }
		sum += w * (a + b);
		weights += 2.0 * w;
	}
	fragColor = vec4(sum / weights, 0.0, 0.0, 1.0);
}
