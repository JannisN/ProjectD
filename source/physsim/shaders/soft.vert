#version 300 es
layout(location = 0) in vec3 vertexPosition;
layout(location = 1) in vec3 vertexNormal;
layout(location = 2) in vec3 vertexColor;
uniform mat4 viewProjection;
out vec3 position;
out vec3 normal;
out vec3 color;
void main() {
	position = vertexPosition;
	normal = vertexNormal;
	color = vertexColor;
	gl_Position = viewProjection * vec4(position, 1.0);
}
