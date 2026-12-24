#version 300 es
// start of the water shaders: rays through the pixels. Distances are measured along the view direction.
precision highp float;
precision highp int;
precision highp sampler2D;
uniform vec3 cameraRight;
uniform vec3 cameraUp;
uniform vec3 cameraBack;
uniform vec2 tanHalfFov;
uniform vec2 size; // of the target in pixels
// position = camera + ray * distance
vec3 ray(vec2 pixel) {
	vec2 p = (pixel / size * 2.0 - 1.0) * tanHalfFov;
	return cameraRight * p.x + cameraUp * p.y - cameraBack;
}
