// after common.glsl: water particles as separate balls, the color shows the speed
layout(location = 0) in vec4 point; // position, radius (only for the surface)
layout(location = 2) in float speed; // m/s
uniform mat4 viewProjection;
uniform vec3 cameraBack;
uniform float focal; // pixels per meter at a distance of one meter
uniform float radius;
flat out vec3 center; // relative to the camera
flat out vec3 albedo;
flat out float sun;
void main() {
	gl_Position = viewProjection * vec4(point.xyz, 1.0);
	center = point.xyz - cameraPosition;
	float distance_ = -dot(center, cameraBack);
	// spheres at the border of the image are ellipses, the factor covers them
	gl_PointSize = distance_ > 0.15 ? 2.6 * radius * focal / distance_ : 0.0;
	vec3 slow = vec3(0.02, 0.13, 0.50), middle = vec3(0.05, 0.60, 0.75), fast = vec3(0.95, 0.96, 0.92);
	albedo = mix(mix(slow, middle, smoothstep(0.0, 2.0, speed)), fast, smoothstep(2.0, 6.0, speed));
	sun = sunlight(point.xyz, sunDirection); // once per ball
}
