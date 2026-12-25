#version 460
#extension GL_GOOGLE_include_directive : require
#include "common.glsl"

// how finely a triangle of the terrain is divided

layout(vertices = 3) out;
layout(push_constant) uniform Push { int cascade; } pc; // -1: the picture, not a shadow

layout(location = 0) in vec3 position[];
layout(location = 1) in vec3 normal[];
layout(location = 2) in vec4 kinds[];
layout(location = 0) out vec3 positionOut[];
layout(location = 1) out vec3 normalOut[];
layout(location = 2) out vec4 kindsOut[];

// (both triangles at an edge get the same)
float parts(vec3 a, vec3 b) {
	return clamp(length(b - a) * (200.0 / max(distance((a + b) * 0.5, frame.camera.xyz), 0.5) - 8.5) * (pc.cascade < 0 ? 1.0 : 0.5), 1.0, 64.0);
}

bool invisible() {
	vec3 low = vec3(1e9), high = vec3(-1e9);
	bool away = pc.cascade < 0;
	for (int i = 0; i < 3; i++) {
		if (pc.cascade < 0) {
			vec4 c = frame.viewProjection * vec4(position[i], 1.0);
			low = min(low, vec3(c.xy - c.w, -c.w)); // > 0: outside
			high = max(high, vec3(c.xy + c.w, -c.w)); // < 0: outside
			vec3 d = position[i] - frame.camera.xyz;
			away = away && dot(normalize(normal[i]), d) > 0.5 * length(d) + 0.3;
		} else {
			vec2 q = (frame.shadow[pc.cascade] * vec4(position[i], 1.0)).xy;
			q.x = q.x * 3.0 - float(pc.cascade);
			low = min(low, vec3(q - 1.0, 0.0));
			high = max(high, vec3(q, 0.0));
		}
	}
	float margin = pc.cascade < 0 ? 0.35 : 0.02;
	return away || max(low.x, low.y) > margin || min(high.x, high.y) < -margin || low.z > 0.35;
}

void main() {
	positionOut[gl_InvocationID] = position[gl_InvocationID];
	normalOut[gl_InvocationID] = normal[gl_InvocationID];
	kindsOut[gl_InvocationID] = kinds[gl_InvocationID];
	if (gl_InvocationID == 0) {
		if (invisible()) {
			gl_TessLevelOuter[0] = gl_TessLevelOuter[1] = gl_TessLevelOuter[2] = gl_TessLevelInner[0] = 0.0;
		} else {
			gl_TessLevelOuter[0] = parts(position[1], position[2]);
			gl_TessLevelOuter[1] = parts(position[2], position[0]);
			gl_TessLevelOuter[2] = parts(position[0], position[1]);
			gl_TessLevelInner[0] = max(max(gl_TessLevelOuter[0], gl_TessLevelOuter[1]), gl_TessLevelOuter[2]);
		}
	}
}
