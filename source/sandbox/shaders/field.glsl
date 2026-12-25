// the distances of the terrain as they are shown (display.d), and the smooth surface through them

layout(set = 0, binding = 8) uniform sampler3D field; // the axes are y, x, z

// distance and its gradient from the 27 nodes around the point (quadratic B-spline), the same as smoothField() in display.d
vec4 smoothField(vec3 p) {
	vec3 f = p / voxel;
	ivec3 m = clamp(ivec3(floor(f + 0.5)), ivec3(1), textureSize(field, 0).yxz - 2);
	vec3 u = clamp(f - vec3(m), -0.5, 0.5);
	vec3 w[3] = vec3[3](0.5 * (0.5 - u) * (0.5 - u), 0.75 - u * u, 0.5 * (0.5 + u) * (0.5 + u));
	vec3 d[3] = vec3[3](u - 0.5, -2.0 * u, u + 0.5);
	vec4 sum = vec4(0.0);
	for (int z = 0; z < 3; z++) for (int x = 0; x < 3; x++) {
		float line = 0.0, slope = 0.0;
		for (int y = 0; y < 3; y++) {
			float n = texelFetch(field, ivec3(m.y + y - 1, m.x + x - 1, m.z + z - 1), 0).x;
			line += n * w[y].y;
			slope += n * d[y].y;
		}
		sum += vec4(line * d[x].x * w[z].z, slope * w[x].x * w[z].z, line * w[x].x * d[z].z, line * w[x].x * w[z].z);
	}
	return vec4(sum.xyz / voxel, sum.w);
}
