#version 300 es
layout(location = 0) in vec3 vertexPosition;
uniform mat4 matrix;
void main() {
	gl_Position = matrix * vec4(vertexPosition, 1.0);
}
