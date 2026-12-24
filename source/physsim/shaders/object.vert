#version 300 es
layout(location = 0) in vec3 vertexPosition;
layout(location = 1) in vec3 vertexNormal;
// one per body: matrix without the last row, color, kind of the shape
layout(location = 2) in vec4 row0;
layout(location = 3) in vec4 row1;
layout(location = 4) in vec4 row2;
layout(location = 5) in vec4 colorKind;
uniform mat4 viewProjection;
out vec3 position;
out vec3 normal;
out vec3 objectPosition;
flat out vec3 scale;
flat out vec4 look;
void main() {
	vec4 v = vec4(vertexPosition, 1.0);
	position = vec3(dot(row0, v), dot(row1, v), dot(row2, v));
	objectPosition = vertexPosition;
	look = colorKind;
	mat3 m = transpose(mat3(row0.xyz, row1.xyz, row2.xyz));
	vec3 size2 = vec3(dot(m[0], m[0]), dot(m[1], m[1]), dot(m[2], m[2]));
	scale = sqrt(size2);
	normal = m * (vertexNormal / size2);
	gl_Position = viewProjection * vec4(position, 1.0);
}
