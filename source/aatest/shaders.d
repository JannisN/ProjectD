module aatest.shaders;

// Scene geometry. Every vertex knows all three corners of its triangle (webgl has no geometry shader),
// so the vertex shader can pass the screen space triangle on to the fragment shader.
// drawArrays is used, gl_VertexID / 3 is therefore a unique triangle number over all draw calls.
enum string sceneVertex = q{#version 300 es
layout(location = 0) in vec3 corner0;
layout(location = 1) in vec3 corner1;
layout(location = 2) in vec3 corner2;
layout(location = 3) in vec3 vertexColor;
uniform mat4 mvp;
uniform vec2 screenSize;
uniform vec2 jitter; // subpixel offset in pixels, only used by the reference
flat out vec3 color;
// xy: screen position in pixels (same as gl_FragCoord), z: depth
flat out vec4 tri0; // w: triangle id, 0 = background
flat out vec4 tri1; // w: 1 if the screen positions are usable
flat out vec4 tri2;

vec3 toScreen(vec4 clip) {
	vec3 ndc = clip.xyz / clip.w;
	return vec3((ndc.xy * 0.5 + 0.5) * screenSize, ndc.z);
}

void main() {
	vec4 c0 = mvp * vec4(corner0, 1);
	vec4 c1 = mvp * vec4(corner1, 1);
	vec4 c2 = mvp * vec4(corner2, 1);
	// a corner behind the camera has no meaningful screen position
	float valid = min(c0.w, min(c1.w, c2.w)) > 1e-4 ? 1.0 : 0.0;
	tri0 = vec4(toScreen(c0), float(gl_VertexID / 3 + 1));
	tri1 = vec4(toScreen(c1), valid);
	tri2 = vec4(toScreen(c2), 0);
	color = vertexColor;
	int corner = gl_VertexID % 3;
	vec4 position = corner == 0 ? c0 : corner == 1 ? c1 : c2;
	position.xy += jitter * 2.0 / screenSize * position.w;
	gl_Position = position;
}
};

// first pass of the analytic anti aliasing: color + the triangle of each pixel
enum string geometryFragment = q{#version 300 es
precision highp float;
precision highp sampler2D; // the default is lowp: the corner positions would lose their subpixel precision
flat in vec3 color;
flat in vec4 tri0;
flat in vec4 tri1;
flat in vec4 tri2;
layout(location = 0) out vec4 outColor;
layout(location = 1) out vec4 outTri0;
layout(location = 2) out vec4 outTri1;
layout(location = 3) out vec4 outTri2;
void main() {
	outColor = vec4(color, 1);
	outTri0 = tri0;
	outTri1 = tri1;
	outTri2 = tri2;
}
};

// color only, linear, for multisampling and the reference
enum string linearFragment = q{#version 300 es
precision highp float;
precision highp sampler2D; // the default is lowp: the corner positions would lose their subpixel precision
flat in vec3 color;
out vec4 fragColor;
void main() {
	fragColor = vec4(pow(color, vec3(2.2)), 1);
}
};

// one triangle covering the screen
enum string fullscreenVertex = q{#version 300 es
void main() {
	vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
	gl_Position = vec4(p * 2.0 - 1.0, 0, 1);
}
};

// second pass: coverage of the pixel square by the triangles of the 3x3 neighbourhood
enum string resolveFragment = q{#version 300 es
precision highp float;
precision highp sampler2D; // the default is lowp: the corner positions would lose their subpixel precision
precision highp int;
uniform sampler2D colorTexture;
uniform sampler2D tri0Texture;
uniform sampler2D tri1Texture;
uniform sampler2D tri2Texture;
uniform vec3 background;
uniform int blurMany; // 1: blur pixels with 3 or more triangles
uniform int showClass;
out vec4 fragColor;

const int maxTriangles = 9;

struct Triangle {
	float id;
	vec3 edges[3]; // inside: dot(edge.xy, p) + edge.z >= 0, p relative to the pixel center
	vec3 depth; // z = dot(depth.xy, p) + depth.z
	vec3 color; // linear
};

// convex polygon which is clipped by half planes
vec2 poly[12];
int polyCount;

void resetToPixel() {
	poly[0] = vec2(-0.5, -0.5);
	poly[1] = vec2(0.5, -0.5);
	poly[2] = vec2(0.5, 0.5);
	poly[3] = vec2(-0.5, 0.5);
	polyCount = 4;
}

// Sutherland-Hodgman
void clip(vec3 h) {
	vec2 result[12];
	int count = 0;
	for (int i = 0; i < polyCount; i++) {
		vec2 a = poly[i];
		vec2 b = poly[i + 1 == polyCount ? 0 : i + 1];
		float da = dot(h.xy, a) + h.z;
		float db = dot(h.xy, b) + h.z;
		if (da >= 0.0 && count < 12) result[count++] = a;
		if ((da >= 0.0) != (db >= 0.0) && count < 12) result[count++] = mix(a, b, da / (da - db));
	}
	poly = result;
	polyCount = count;
}

void clipTriangle(Triangle t) {
	clip(t.edges[0]);
	clip(t.edges[1]);
	clip(t.edges[2]);
}

float polyArea() {
	float a = 0.0;
	for (int i = 0; i < polyCount; i++) {
		vec2 p = poly[i];
		vec2 q = poly[i + 1 == polyCount ? 0 : i + 1];
		a += p.x * q.y - p.y * q.x;
	}
	return 0.5 * abs(a);
}

vec3 edgeLine(vec2 a, vec2 b, float orientation) {
	vec2 n = normalize(vec2(a.y - b.y, b.x - a.x)) * orientation;
	return vec3(n, -dot(n, a));
}

// returns false for degenerate triangles
bool makeTriangle(vec3 p0, vec3 p1, vec3 p2, out Triangle t) {
	vec2 e1 = p1.xy - p0.xy;
	vec2 e2 = p2.xy - p0.xy;
	float det = e1.x * e2.y - e1.y * e2.x;
	if (abs(det) < 1e-6) return false;
	float orientation = sign(det);
	t.edges[0] = edgeLine(p0.xy, p1.xy, orientation);
	t.edges[1] = edgeLine(p1.xy, p2.xy, orientation);
	t.edges[2] = edgeLine(p2.xy, p0.xy, orientation);
	float dz1 = p1.z - p0.z;
	float dz2 = p2.z - p0.z;
	vec2 gradient = vec2(dz1 * e2.y - dz2 * e1.y, dz2 * e1.x - dz1 * e2.x) / det;
	t.depth = vec3(gradient, p0.z - dot(gradient, p0.xy));
	return true;
}

vec3 toLinear(vec3 c) { return pow(c, vec3(2.2)); }
vec3 toSrgb(vec3 c) { return pow(c, vec3(1.0 / 2.2)); }

void main() {
	ivec2 pixel = ivec2(gl_FragCoord.xy);
	ivec2 last = textureSize(colorTexture, 0) - 1;
	vec3 own = texelFetch(colorTexture, pixel, 0).rgb;
	float ownId = texelFetch(tri0Texture, pixel, 0).w;

	// only pixels at a triangle edge need work. A (convex) triangle which covers all 9 centers
	// covers the whole pixel
	bool edge = false;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			if (texelFetch(tri0Texture, clamp(pixel + ivec2(x, y), ivec2(0), last), 0).w != ownId) edge = true;
		}
	}
	if (!edge) {
		fragColor = vec4(showClass == 1 ? own * 0.35 : own, 1);
		return;
	}

	// collect the different triangles of the neighbourhood
	Triangle triangles[maxTriangles];
	int count = 0;
	bool hasBackground = false;
	bool usable = true;
	vec3 blurred = vec3(0);
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			ivec2 q = clamp(pixel + ivec2(x, y), ivec2(0), last);
			vec3 c = toLinear(texelFetch(colorTexture, q, 0).rgb);
			blurred += c * float((2 - abs(x)) * (2 - abs(y))) / 16.0;
			vec4 a = texelFetch(tri0Texture, q, 0);
			if (a.w == 0.0) {
				hasBackground = true;
				continue;
			}
			bool known = false;
			for (int i = 0; i < count; i++) {
				if (triangles[i].id == a.w) known = true;
			}
			if (known) continue;
			vec4 b = texelFetch(tri1Texture, q, 0);
			vec3 d = texelFetch(tri2Texture, q, 0).xyz;
			if (b.w == 0.0) {
				usable = false;
				continue;
			}
			vec3 center = vec3(gl_FragCoord.xy, 0);
			Triangle t;
			if (!makeTriangle(a.xyz - center, b.xyz - center, d - center, t)) continue;
			t.id = a.w;
			t.color = c;
			triangles[count++] = t;
		}
	}
	if (!usable) {
		fragColor = vec4(own, 1);
		return;
	}

	float area[maxTriangles];
	for (int i = 0; i < count; i++) {
		resetToPixel();
		clipTriangle(triangles[i]);
		area[i] = polyArea();
	}

	vec3 sum = vec3(0);
	float covered = 0.0;
	int contributors = 0;
	for (int i = 0; i < count; i++) {
		float visible = area[i];
		if (visible <= 0.0) continue;
		// subtract the parts which are hidden by other triangles. This is exact as long as the
		// hiding triangles do not overlap each other (e.g. they belong to the same surface)
		for (int j = 0; j < count; j++) {
			if (j == i || area[j] <= 0.0) continue;
			// positive where j is closer than i
			vec3 closer = triangles[i].depth - triangles[j].depth;
			if (all(lessThan(abs(closer), vec3(1e-7)))) {
				closer = vec3(0, 0, triangles[j].id < triangles[i].id ? 1.0 : -1.0);
			}
			resetToPixel();
			clipTriangle(triangles[i]);
			clipTriangle(triangles[j]);
			clip(closer);
			visible -= polyArea();
		}
		if (visible <= 1.0 / 512.0) continue;
		sum += triangles[i].color * visible;
		covered += visible;
		contributors++;
	}

	vec3 result;
	if (hasBackground) {
		float rest = max(0.0, 1.0 - covered);
		result = (sum + toLinear(background) * rest) / (covered + rest);
		if (rest > 1.0 / 512.0) contributors++;
	} else if (covered > 0.0) {
		result = sum / covered;
	} else {
		result = toLinear(own);
	}
	if (blurMany == 1 && contributors >= 3) result = blurred;

	result = toSrgb(result);
	if (showClass == 1) {
		vec3 mark = contributors >= 3 ? vec3(1, 0, 0) : contributors == 2 ? vec3(0, 1, 0) : vec3(0, 0.4, 1);
		result = mix(result, mark, 0.75);
	}
	fragColor = vec4(result, 1);
}
};

// adds a texture to the accumulation buffer of the reference
enum string accumulateFragment = q{#version 300 es
precision highp float;
precision highp sampler2D; // the default is lowp: the corner positions would lose their subpixel precision
uniform sampler2D source; // srgb texture, sampling returns linear values
uniform float weight;
out vec4 fragColor;
void main() {
	fragColor = texelFetch(source, ivec2(gl_FragCoord.xy), 0) * weight;
}
};

// linear -> srgb
enum string encodeFragment = q{#version 300 es
precision highp float;
precision highp sampler2D; // the default is lowp: the corner positions would lose their subpixel precision
uniform sampler2D source;
out vec4 fragColor;
void main() {
	vec3 c = texelFetch(source, ivec2(gl_FragCoord.xy), 0).rgb;
	fragColor = vec4(pow(c, vec3(1.0 / 2.2)), 1);
}
};

// canvas: the selected image above, magnified views of all four methods below
enum string presentFragment = q{#version 300 es
precision highp float;
precision highp sampler2D; // the default is lowp: the corner positions would lose their subpixel precision
uniform sampler2D image0;
uniform sampler2D image1;
uniform sampler2D image2;
uniform sampler2D image3;
uniform int mode;
uniform vec2 loupe; // magnified position in the image
uniform float stripHeight;
uniform float zoom;
out vec4 fragColor;

vec3 fetch(int image, ivec2 p) {
	if (image == 0) return texelFetch(image0, p, 0).rgb;
	if (image == 1) return texelFetch(image1, p, 0).rgb;
	if (image == 2) return texelFetch(image2, p, 0).rgb;
	return texelFetch(image3, p, 0).rgb;
}

void main() {
	vec2 size = vec2(textureSize(image0, 0));
	vec2 p = gl_FragCoord.xy;
	float panel = size.x / 4.0;
	float half_ = 0.5 * panel / zoom;
	if (p.y >= stripHeight) {
		vec2 q = p - vec2(0, stripHeight);
		vec3 c = fetch(mode, ivec2(q));
		vec2 d = abs(q - loupe);
		if (max(d.x, d.y) <= half_ + 1.5 && max(d.x, d.y) > half_ + 0.5) c = vec3(1);
		fragColor = vec4(c, 1);
		return;
	}
	int image = int(p.x / panel);
	vec2 local = vec2(p.x - float(image) * panel, p.y) - 0.5 * panel;
	ivec2 source = clamp(ivec2(floor(loupe + local / zoom)), ivec2(0), ivec2(size) - 1);
	vec3 c = fetch(image, source);
	if (abs(local.x) > 0.5 * panel - 1.0 || abs(local.y) > 0.5 * panel - 1.0) {
		c = image == mode ? vec3(1) : vec3(0.3);
	}
	fragColor = vec4(c, 1);
}
};
