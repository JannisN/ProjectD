#version 300 es
layout(location = 0) in vec3 vertexPosition;
layout(location = 1) in vec2 vertexCorner;
layout(location = 2) in vec3 vertexColor;
uniform mat4 viewProjection;
out vec2 corner;
out vec3 color;
void main() {
	corner = vertexCorner;
	color = vertexColor;
	gl_Position = viewProjection * vec4(vertexPosition, 1.0);
}
