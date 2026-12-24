// after common.glsl
in vec3 position;
in vec3 normal;
in vec4 uv;
flat in int surface;
uniform vec3 tileA;
uniform vec3 tileB;
uniform vec3 trimColor;
out vec4 fragColor;

// 1 in every second square, filtered
float checker(vec2 p) {
	vec2 w = fwidth(p) + 1e-4;
	vec2 i = 2.0 * (abs(fract((p - 0.5 * w) * 0.5) - 0.5) - abs(fract((p + 0.5 * w) * 0.5) - 0.5)) / w;
	return mix(0.5, 0.5 - 0.5 * i.x * i.y, exp(-0.5 * max(w.x, w.y)));
}
// 1 on lines between the integers
float lines(vec2 p, float width) {
	vec2 w = fwidth(p) + 1e-4;
	vec2 d = abs(fract(p - 0.5) - 0.5);
	vec2 l = 1.0 - smoothstep(vec2(width) - w * 0.5, vec2(width) + w, d);
	return max(l.x, l.y) * clamp(0.5 / max(w.x, w.y), 0.0, 1.0);
}
float stripes(float x, float width) {
	float w = fwidth(x) + 1e-4;
	return smoothstep(-w, w, abs(fract(x) - 0.5) - 0.5 + width);
}

void main() {
	vec2 p = uv.xy;
	vec2 toEdge = min(p, uv.zw - p);
	float edge = min(toEdge.x, toEdge.y);
	float edgeWidth = fwidth(edge) + 1e-4;
	float border = 1.0 - smoothstep(0.14 - edgeWidth, 0.14 + edgeWidth, edge);
	vec3 n = normalize(normal);
	vec3 color;
	float gloss = 0.5;
	vec3 glow = vec3(0.0);
	float grain = noise(position * 9.0) * 0.6 + noise(position * 31.0) * 0.4;

	if (surface == 0 || surface == 10) { // floor, looping
		color = mix(tileA, tileB, checker(p));
		color *= 1.0 - 0.4 * lines(p, 0.02);
		color = mix(color, trimColor, border);
	} else if (surface == 1) { // wall
		color = mix(tileA, vec3(0.32), 0.55) * 0.75;
		color *= 1.0 - 0.3 * lines(p * vec2(0.5, 1.0), 0.02);
		color = mix(color, trimColor * 0.8, border * step(0.45, min(uv.z, uv.w)));
		gloss = 0.15;
	} else if (surface == 2) { // ice
		float crack = abs(noise(position * 1.7) - 0.5) + abs(noise(position * 4.0) - 0.5) * 0.4;
		color = mix(vec3(0.42, 0.72, 0.9), vec3(0.75, 0.92, 1.0), noise(position * 0.8));
		color = mix(vec3(0.95), color, smoothstep(0.0, 0.05, crack));
		color = mix(color, vec3(0.9, 0.97, 1.0), border);
		gloss = 2.5;
	} else if (surface == 3) { // rubber
		vec2 q = fract(p * 1.5) - 0.5;
		float w = fwidth(p.x * 1.5) + fwidth(p.y * 1.5);
		color = mix(vec3(1.0, 0.55, 0.75), vec3(0.85, 0.12, 0.4), smoothstep(0.22 - w, 0.22 + w, length(q)));
		color = mix(color, vec3(0.6, 0.05, 0.25), border);
	} else if (surface == 4) { // sand
		color = mix(vec3(0.62, 0.45, 0.24), vec3(0.82, 0.66, 0.4), grain);
		color *= 0.92 + 0.08 * sin(p.y * 9.0 + noise(position * 1.5) * 8.0);
		gloss = 0.0;
	} else if (surface == 5) { // start
		vec2 q = p / uv.zw * 2.0 - 1.0;
		float ring = abs(length(q) - 0.78);
		color = mix(vec3(0.12, 0.3, 0.75), vec3(0.85, 0.93, 1.0), 1.0 - smoothstep(0.05, 0.07, ring));
		if (max(abs(q.x), abs(q.y)) > 0.96) color = vec3(0.9);
	} else if (surface == 6) { // finish
		vec2 q = p / uv.zw * 2.0 - 1.0;
		float r = length(q);
		float wave = 0.5 + 0.5 * sin(r * 16.0 - time * 5.0);
		color = mix(vec3(0.02, 0.35, 0.12), vec3(0.3, 1.0, 0.45), checker((q + 1.0) * 4.0));
		glow = vec3(0.15, 0.9, 0.3) * wave * smoothstep(1.0, 0.2, r) * 0.8;
	} else if (surface == 7) { // trapdoor
		color = mix(vec3(0.12), vec3(0.85, 0.2, 0.12), stripes((p.x + p.y) * 0.8, 0.25));
		color = mix(color, vec3(0.2), border);
	} else if (surface == 8) { // moving platform
		color = mix(vec3(0.95, 0.65, 0.08), vec3(0.8, 0.48, 0.04), checker(p * 2.0));
		color = mix(color, vec3(0.18, 0.18, 0.2), border);
		gloss = 1.0;
	} else { // rails, borders
		color = trimColor;
		gloss = 1.0;
	}
	color *= 0.9 + 0.2 * grain;
	fragColor = finishColor(shade(color, gloss, position, n) + glow, position);
}
