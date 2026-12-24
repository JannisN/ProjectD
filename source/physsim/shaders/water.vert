#version 300 es
// water particles as points that cover a sphere
layout(location = 0) in vec4 point; // position, radius
layout(location = 1) in float foam;
uniform mat4 viewProjection;
uniform vec3 cameraPosition;
uniform vec3 cameraBack;
uniform float focal; // pixels per meter at a distance of one meter
uniform float grow;
flat out vec4 sphere; // center relative to the camera, radius
flat out float white;
void main() {
	float radius = point.w * grow;
	gl_Position = viewProjection * vec4(point.xyz, 1.0);
	sphere = vec4(point.xyz - cameraPosition, radius);
	white = foam;
	float distance_ = -dot(sphere.xyz, cameraBack);
	// spheres at the border of the image are ellipses, the factor covers them
	gl_PointSize = distance_ > 0.15 ? 2.6 * radius * focal / distance_ : 0.0;
}
