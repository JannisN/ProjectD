// after water_ray.glsl, added up: way through the water in meters, and foam
flat in vec4 sphere;
flat in float white;
uniform float volume; // of a particle
out vec4 fragColor;
void main() {
	vec3 d = ray(gl_FragCoord.xy);
	float a = dot(d, d), b = dot(d, sphere.xyz), c = dot(sphere.xyz, sphere.xyz) - sphere.w * sphere.w;
	float root = b * b - a * c;
	if (root < 0.0) discard;
	float r3 = sphere.w * sphere.w * sphere.w, way = 2.0 * sqrt(root / a);
	// the spheres overlap, together they have the volume of the water
	fragColor = vec4(way * volume / (4.18879 * r3), white * root / (a * sphere.w * sphere.w), 0.0, 0.0);
}
