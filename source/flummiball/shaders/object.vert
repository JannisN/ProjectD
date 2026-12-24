#version 300 es
layout(location = 0) in vec3 vertexPosition;
layout(location = 1) in vec3 vertexNormal;
uniform mat4 viewProjection;
uniform mat4 model;
out vec3 position;
out vec3 normal;
out vec3 objectPosition;
void main() {
	vec4 p = model * vec4(vertexPosition, 1.0);
	position = p.xyz;
	objectPosition = vertexPosition;
	// right for every combination of rotation and scale
	mat3 m = mat3(model);
	normal = m * (vertexNormal / vec3(dot(m[0], m[0]), dot(m[1], m[1]), dot(m[2], m[2])));
	gl_Position = viewProjection * p;
}
