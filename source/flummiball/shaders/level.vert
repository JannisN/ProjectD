#version 300 es
layout(location = 0) in vec3 vertexPosition;
layout(location = 1) in vec3 vertexNormal;
layout(location = 2) in vec4 vertexUv; // position on the face, size of the face
layout(location = 3) in float vertexSurface;
uniform mat4 viewProjection;
uniform vec3 offset;
out vec3 position;
out vec3 normal;
out vec4 uv;
flat out int surface;
void main() {
	position = vertexPosition + offset;
	normal = vertexNormal;
	uv = vertexUv;
	surface = int(vertexSurface + 0.5);
	gl_Position = viewProjection * vec4(position, 1.0);
}
