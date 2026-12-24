#version 300 es
// frame of the tank: thin bars
layout(location = 0) in vec3 vertexPosition;
layout(location = 1) in vec3 vertexNormal;
uniform mat4 viewProjection;
uniform vec3 center;
uniform vec3 size;
out vec3 position;
out vec3 normal;
void main() {
	position = center + vertexPosition * size;
	normal = vertexNormal;
	gl_Position = viewProjection * vec4(position, 1.0);
}
