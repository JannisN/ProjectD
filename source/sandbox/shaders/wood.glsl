// Trunks and branches are not as straight and smooth as the cylinders that the simulation has.
// p: a point of the surface, side: out of the wood, along: axis of the piece, radius: of the piece

#include "field.glsl"

vec3 grown(vec3 p, vec3 side, vec3 along, float radius) {
	vec3 q = p;
	float above = 9.0;
	if (radius > 0.08) {
		// a standing trunk gets wider where it goes into the ground, with a few roots
		above = max(smoothField(p).w, 0.0);
		float standing = smoothstep(0.85, 0.97, along.y), angle = atan(side.z, side.x), turn = noise(vec3(p.xz * 0.7, 0.0)) * 20.0;
		float roots = pow(0.5 + 0.5 * cos(angle * 5.0 + turn + 1.3 * sin(angle * 2.0 + turn)), 1.5);
		q += side * radius * standing * (0.22 * exp(-above * 1.6) + 1.15 * roots * exp(-above * 5.5));
		q += side * radius * 0.16 * noised(p * vec3(3.1, 1.3, 3.1)).x;
	} else q += side * radius * 0.3 * noised(p * 5.3).x;
	// (the same everywhere in space, so that the pieces stay together)
	vec2 bend = vec2(noised(vec3(p.x * 0.25, p.y * 0.55, p.z * 0.25)).x, noised(vec3(p.z * 0.25 + 9.0, p.y * 0.55, p.x * 0.25)).x);
	q.xz += bend * 0.22 * smoothstep(0.0, 2.0, above);
	return q;
}
