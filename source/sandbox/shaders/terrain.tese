#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"
#include "field.glsl"
#include "ground.glsl"

// The new points of the terrain near the camera: they move onto the smooth surface, then the relief of the material is added

layout(triangles, fractional_odd_spacing, cw) in;
layout(push_constant) uniform Push { int cascade; } pc;

layout(location = 0) in vec3 position[];
layout(location = 1) in vec3 normal[];
layout(location = 2) in vec4 kinds[];
layout(location = 0) out vec3 worldPosition;
layout(location = 1) out vec3 worldNormal;
layout(location = 2) out vec4 kindsOut;
layout(location = 3) out vec3 flatPosition; // without the relief

float heightOf(int layer, vec3 p, vec3 n, float lod) {
	vec3 w = sideWeights(n);
	float second = version(p), h = 0.0;
	for (int k = 0; k < 2; k++) {
		float weight = k == 0 ? 1.0 - second : second;
		if (weight < 0.01) continue;
		float turn = turnOf(layer, k == 1), c = cos(turn), d = sin(turn), size = mapSize[layer];
		vec2 offset = k == 0 ? vec2(0.0) : secondOffset;
		mat2 m = mat2(c, -d, d, c); // the same axes as in project3()
		if (w.x > 0.0) h += weight * w.x * textureLod(colorMaps, vec3(m * vec2(p.z, -p.y) / size + offset, layer), lod).a;
		if (w.y > 0.0) h += weight * w.y * textureLod(colorMaps, vec3(m * vec2(p.x, p.z) / size + offset, layer), lod).a;
		if (w.z > 0.0) h += weight * w.z * textureLod(colorMaps, vec3(m * vec2(p.x, -p.y) / size + offset + 0.5, layer), lod).a;
	}
	return h;
}

void main() {
	precise vec3 p = gl_TessCoord.x * position[0] + gl_TessCoord.y * position[1] + gl_TessCoord.z * position[2];
	precise vec3 light = gl_TessCoord.x * normal[0] + gl_TessCoord.y * normal[1] + gl_TessCoord.z * normal[2];
	kindsOut = gl_TessCoord.x * kinds[0] + gl_TessCoord.y * kinds[1] + gl_TessCoord.z * kinds[2];
	flatPosition = p;
	float away = distance(p, frame.camera.xyz), near = smoothstep(19.0, 15.0, away);
	vec3 n = normalize(light);
	if (near > 0.0) {
		vec4 f = smoothField(p);
		// (where the ground is thinner than the grid there is no smooth surface)
		float slope = dot(f.xyz, f.xyz), good = near * smoothstep(0.1, 0.4, slope);
		p -= f.xyz * clamp(f.w / max(slope, 0.1), -0.2, 0.2) * good;
		n = normalize(mix(n, f.xyz / max(sqrt(slope), 1e-3), good));
		flatPosition = p;
		float high = smoothstep(16.0, 9.0, away);
		if (high > 0.0) {
			float w[6], sum = 0.0;
			groundWeights(p, n, kindsOut, w);
			float lod = clamp(log2(away * (pc.cascade < 0 ? 2.6 : 5.2)), 1.0, 7.0); // about the distance of the points
			for (int i = 0; i < groundLayers; i++) if (w[i] > 0.02) sum += w[i] * (relief[i] * (heightOf(i, p, n, lod) - 0.55) + lift[i]);
			sum += roughShape(p, w, smoothstep(12.0, 7.0, away)).w;
			p += n * sum * high;
		}
	}
	worldPosition = p;
	worldNormal = n * length(light);
	if (pc.cascade < 0) gl_Position = frame.viewProjection * vec4(p, 1.0);
	else {
		vec3 q = (frame.shadow[pc.cascade] * vec4(p, 1.0)).xyz;
		gl_Position = vec4((q.x * 3.0 - float(pc.cascade)) * 2.0 - 1.0, q.y * 2.0 - 1.0, q.z, 1.0);
	}
}
