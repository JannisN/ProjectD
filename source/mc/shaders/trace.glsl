// Rays. Needs GL_EXT_ray_query and GL_EXT_buffer_reference2

layout(set = 0, binding = 0) uniform accelerationStructureEXT tlas;

// vertex layout: 12 floats, see Vertex in mc/mesh.d
layout(buffer_reference, std430, buffer_reference_align = 4) readonly buffer Vertices {
	float v[];
};
layout(set = 0, binding = 1, std430) readonly buffer Meshes {
	Vertices meshes[];
};
const uint movingInstance = 0x800000u; // the rest of the instance index is that of the mesh

#define TEXTURE_BINDING 11
#include "detail.glsl"

const float rayOffset = 0.003; // new rays start this far above the surface

struct Hit {
	bool hit;
	bool emissive;
	bool moving;
	float t;
	vec3 normal;
	vec3 albedo;
};

// the first thing that is not water. (Neither water nor what the player holds is in the acceleration structure)
Hit trace(vec3 origin, vec3 dir) {
	Hit h;
	h.hit = false;
	h.emissive = false;
	h.moving = false;
	rayQueryEXT rq;
	rayQueryInitializeEXT(rq, tlas, gl_RayFlagsOpaqueEXT, 0xff, origin, 0.001, dir, frame.limits.x);
	while (rayQueryProceedEXT(rq)) {}
	if (rayQueryGetIntersectionTypeEXT(rq, true) == gl_RayQueryCommittedIntersectionNoneEXT) return h;
	uint instance = uint(rayQueryGetIntersectionInstanceCustomIndexEXT(rq, true));
	h.moving = (instance & movingInstance) != 0u;
	Vertices vb = meshes[instance & (movingInstance - 1u)];
	int base = rayQueryGetIntersectionPrimitiveIndexEXT(rq, true) * 36;
	mat3 toWorld = mat3(rayQueryGetIntersectionObjectToWorldEXT(rq, true));
	vec3 p0 = vec3(vb.v[base], vb.v[base + 1], vb.v[base + 2]);
	vec3 e1 = toWorld * (vec3(vb.v[base + 12], vb.v[base + 13], vb.v[base + 14]) - p0);
	vec3 e2 = toWorld * (vec3(vb.v[base + 24], vb.v[base + 25], vb.v[base + 26]) - p0);
	h.albedo = vec3(vb.v[base + 3], vb.v[base + 4], vb.v[base + 5]);
	h.normal = normalize(cross(e1, e2));
	if (dot(h.normal, dir) > 0.0) h.normal = -h.normal;
	h.t = rayQueryGetIntersectionTEXT(rq, true);
	h.hit = true;
	// what glows has negative colors
	h.emissive = h.albedo.r < 0.0;
	if (h.emissive) {
		h.albedo = -h.albedo;
		return h;
	}
	vec3 t0 = vec3(vb.v[base + 8], vb.v[base + 9], vb.v[base + 10]);
	vec3 dT1 = vec3(vb.v[base + 20], vb.v[base + 21], vb.v[base + 22]) - t0;
	vec3 dT2 = vec3(vb.v[base + 32], vb.v[base + 33], vb.v[base + 34]) - t0;
	vec2 bary = rayQueryGetIntersectionBarycentricsEXT(rq, true);
	TextureFace f = textureFace(t0 + dT1 * bary.x + dT2 * bary.y, textureNormal(h.normal, e1, e2, dT1, dT2));
	// the light of a path does not need the details, and small versions of the textures are faster to read
	h.albedo = surfaceColor(float(frame.settings.z), floatBitsToUint(vb.v[base + 11]), h.albedo, f, max(h.t * 0.05, 0.125));
	return h;
}

// is there something on the way
bool occluded(vec3 origin, vec3 dir, float distance) {
	rayQueryEXT rq;
	rayQueryInitializeEXT(rq, tlas, gl_RayFlagsOpaqueEXT | gl_RayFlagsTerminateOnFirstHitEXT, 0xff, origin, 0.001, dir, distance);
	while (rayQueryProceedEXT(rq)) {}
	return rayQueryGetIntersectionTypeEXT(rq, true) != gl_RayQueryCommittedIntersectionNoneEXT;
}

vec3 tangentOf(vec3 n) {
	return normalize(abs(n.y) < 0.99 ? cross(n, vec3(0, 1, 0)) : cross(n, vec3(1, 0, 0)));
}

vec3 cosineSample(vec3 n, vec2 u) {
	float r = sqrt(u.x);
	float phi = 2.0 * PI * u.y;
	vec3 t = tangentOf(n);
	vec3 b = cross(n, t);
	return normalize(t * (r * cos(phi)) + b * (r * sin(phi)) + n * sqrt(max(0.0, 1.0 - u.x)));
}

// a direction to the disk of the sun (or moon)
vec3 sunSample(vec3 lightDir, vec2 u) {
	vec3 t = tangentOf(lightDir);
	float r = 0.011 * sqrt(u.x), phi = 2.0 * PI * u.y;
	return normalize(lightDir + r * (cos(phi) * t + sin(phi) * cross(lightDir, t)));
}
