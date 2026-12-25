// The leaves of a tree are cards with several leaves each, spread over a ball. No mesh: the number of the vertex decides

layout(location = 0) in vec4 row0; // of the matrix ball -> world
layout(location = 1) in vec4 row1;
layout(location = 2) in vec4 row2;
layout(location = 3) in vec4 tint; // w: random

struct Card {
	vec3 position, center;
	vec3 normal; // out of the ball
	vec2 corner;
	float random;
};

// larger: size of the cards. share: only every such card is there
Card leafCard(float larger, int share) {
	const vec2 corners[6] = vec2[6](vec2(-1, -1), vec2(1, -1), vec2(1, 1), vec2(-1, -1), vec2(1, 1), vec2(-1, 1));
	Card c;
	int index = gl_VertexIndex / 6 * share;
	c.corner = corners[gl_VertexIndex % 6];
	vec3 middle = vec3(row0.w, row1.w, row2.w);
	float radius = length(vec3(row0.x, row1.x, row2.x)), away = max(distance(middle, frame.camera.xyz) - radius, 0.0);
	// fewer and larger cards in the distance. They shrink one after the other, so nothing jumps
	float count = away < 16.0 ? mix(380.0, 170.0, smoothstep(6.0, 16.0, away)) : mix(170.0, 60.0, smoothstep(20.0, 40.0, away));
	count *= clamp(radius * 1.1, 0.35, 1.0); // (a bush needs fewer)
	vec3 seed = vec3(float(index), tint.w * 91.0, 3.0);
	float a = hash(seed), b = hash(seed + 7.1), d = hash(seed + 13.7), e = hash(seed + 29.3);
	float y = a * 2.0 - 1.0, turn = b * 6.2832, flatness = sqrt(1.0 - y * y);
	vec3 n = vec3(flatness * cos(turn), y, flatness * sin(turn));
	// not quite a ball: branches reach out, with gaps between them
	float branch = noise(n * 2.3 + tint.w * 37.0), bough = noise(n * 5.1 + tint.w * 71.0);
	vec3 inside = n * mix(0.38, 1.0, sqrt(d)) * (0.58 + 0.62 * branch + 0.28 * bough);
	inside.y *= n.y < 0.0 ? 0.82 : 1.0;
	c.center = middle + vec3(dot(row0.xyz, inside), dot(row1.xyz, inside), dot(row2.xyz, inside));
	c.normal = normalize(vec3(dot(row0.xyz, n), dot(row1.xyz, n), dot(row2.xyz, n)));
	c.random = e;
	// twigs grow outwards and hang down a bit, their flat side looks up more often than not
	vec3 r = vec3(b, fract(e * 17.0), fract(d * 23.0)) * 2.0 - 1.0;
	vec3 up = normalize(c.normal + r * 0.75 + vec3(0.0, -0.25, 0.0));
	vec3 facing = normalize(vec3(0.0, 0.8, 0.0) + r.zxy * 1.1 + c.normal * 0.35);
	vec3 side = normalize(cross(up, facing) + 1e-4);
	float size = 0.235 * larger * sqrt(250.0 / count) * mix(0.8, 1.25, d) * clamp(count - float(index), 0.0, 1.0) * mix(0.75, 1.0, min(radius, 1.0));
	vec2 q = c.corner * size;
	c.position = c.center + side * q.x + up * q.y;
	// (the photo has the stem below)
	c.corner.y = -c.corner.y;
	// wind
	float t = frame.camera.w, gust = noise(vec3(middle.xz * 0.05 - t * vec2(0.35, 0.2), t * 0.06));
	c.position += vec3(0.85, 0.1, 0.5) * (0.015 + 0.07 * gust) * sin(t * (1.7 + e) + dot(c.center, vec3(0.9, 0.7, 1.1))) + vec3(0.85, 0.0, 0.5) * 0.10 * gust * gust;
	return c;
}
