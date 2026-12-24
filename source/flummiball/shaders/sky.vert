#version 300 es
// one triangle that covers the whole screen, needs no vertex buffer
uniform vec3 cameraRight;
uniform vec3 cameraUp;
uniform vec3 cameraBack;
uniform vec2 tanHalfFov;
out vec3 direction;
void main() {
	vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2) * 2.0 - 1.0;
	direction = cameraRight * p.x * tanHalfFov.x + cameraUp * p.y * tanHalfFov.y - cameraBack;
	gl_Position = vec4(p, 0.0, 1.0);
}
