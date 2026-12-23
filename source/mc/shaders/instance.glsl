// what the vertex shaders know about a thing besides its vertices, see InstanceData in renderer.d

layout(location = 6) in vec4 rowX; // where it is: rows of a matrix
layout(location = 7) in vec4 rowY;
layout(location = 8) in vec4 rowZ;
layout(location = 9) in vec4 beforeX; // and in the last frame
layout(location = 10) in vec4 beforeY;
layout(location = 11) in vec4 beforeZ;
layout(location = 12) in uvec2 state; // x: sky and block light, all bits set: use that of the vertices, y: 1 = moves, 2 = was hit

vec3 place(vec3 p) {
	return vec3(dot(rowX, vec4(p, 1.0)), dot(rowY, vec4(p, 1.0)), dot(rowZ, vec4(p, 1.0)));
}
vec3 placeBefore(vec3 p) {
	return vec3(dot(beforeX, vec4(p, 1.0)), dot(beforeY, vec4(p, 1.0)), dot(beforeZ, vec4(p, 1.0)));
}
vec3 tint(vec3 color) {
	return (state.y & 2u) != 0u && color.r >= 0.0 ? color * vec3(0.4, 0.35, 0.35) + vec3(0.6, 0.0, 0.0) : color;
}
