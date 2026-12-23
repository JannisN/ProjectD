// Procedural textures, shared by the rasterizer and the path tracer. Every material has colors and a height
// that bends the normal (a normal map that is computed instead of stored). There are three sets to choose from,
// the normal map always has the same resolution as the colors:
//   0:   8 x   8 texels per block, only grain, the same for every material
//   1:  16 x  16 texels, pixel art, a pattern per material
//   2: 128 x 128 texels, detailed
// The formulas are explained in documentation/textures.md.
// They are looked up at the texture coordinates of the mesh: the position in the world for blocks, the
// position within the model for entities, so that the texture moves with them.

// the same numbers as in mc/mesh.d
const uint matPlain = 0u, matGrass = 1u, matDirt = 2u, matStone = 3u, matCobble = 4u, matWood = 5u;
const uint matLeaves = 6u, matSand = 7u, matPlanks = 8u, matSnow = 9u, matCloth = 10u, matSkin = 11u;
const uint matHair = 12u, matMetal = 13u, matWool = 14u, matCoalOre = 15u, matIronOre = 16u, matRedstoneOre = 17u;

const uint texturesCoarse = 0u, texturesPixel = 1u, texturesFine = 2u;

bool isOre(uint material) {
	return material >= matCoalOre && material <= matRedstoneOre;
}
vec3 oreColor(uint material) {
	return material == matCoalOre ? vec3(0.07, 0.07, 0.08) : (material == matIronOre ? vec3(0.78, 0.56, 0.42) : vec3(0.70, 0.04, 0.03));
}

float texHash(vec2 p, float seed) {
	vec3 q = fract(vec3(p, seed) * 0.1031);
	q += dot(q, q.zyx + 31.32);
	return fract((q.x + q.y) * q.z);
}

float texNoise(vec2 p, float seed) {
	vec2 i = floor(p), f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(texHash(i, seed), texHash(i + vec2(1, 0), seed), f.x),
		mix(texHash(i + vec2(0, 1), seed), texHash(i + vec2(1, 1), seed), f.x), f.y);
}

// cells around random points: x = distance to the border of the cell, y = random number of the cell
vec2 texCells(vec2 p, float seed) {
	vec2 i = floor(p);
	float first = 8.0, second = 8.0, id = 0.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 c = i + vec2(x, y);
			vec2 point = c + 0.15 + 0.7 * vec2(texHash(c, seed), texHash(c, seed + 3.0));
			float d = length(p - point);
			if (d < first) {
				second = first;
				first = d;
				id = texHash(c, seed + 7.0);
			} else if (d < second) {
				second = d;
			}
		}
	}
	return vec2(second - first, id);
}

// ---- 8 x 8: the grain of a texel is also its height ----

float grainTexel(vec3 position, vec3 normal) {
	// a quarter texel into the surface, models have faces on half texels
	vec3 cell = floor(position * 8.0 - normal * 0.25);
	vec3 q = fract(cell * 0.1031);
	q += dot(q, q.zyx + 31.32);
	return fract((q.x + q.y) * q.z);
}

// ---- 16 x 16 ----

// height of the surface in blocks. p: middle of a texel on the face in blocks, top: the face looks up or down
float pixelHeight(uint material, vec2 p, bool top, float seed) {
	if (material == matCobble) return 0.075 * smoothstep(0.0, 0.35, texCells(p * 3.0, seed).x) + 0.02 * texHash(floor(p * 16.0), seed);
	if (material == matStone || isOre(material)) {
		float h = 0.06 * texNoise(p * 3.0, seed) + 0.03 * texNoise(p * 9.0, seed + 1.0);
		return isOre(material) ? h + 0.03 * step(0.80, texNoise(p * 5.0, seed + 9.0) + 0.25 * texHash(floor(p * 16.0), seed + 9.0)) : h;
	}
	if (material == matPlanks) {
		float board = floor(p.y * 4.0);
		float across = fract(p.y * 4.0), along = fract(p.x + texHash(vec2(board, 0.0), seed) * 0.8);
		// (the gaps are as wide as a texel)
		return 0.04 * smoothstep(0.0, 0.33, min(across, 1.0 - across)) * smoothstep(0.0, 0.08, min(along, 1.0 - along))
			+ 0.012 * texNoise(vec2(p.x * 4.0, p.y * 32.0), seed);
	}
	if (material == matWood) {
		if (top) return 0.02 * sin(length(fract(p) - 0.5) * 50.0);
		return 0.07 * texNoise(vec2(p.x * 9.0, p.y * 1.7), seed) + 0.015 * texHash(floor(p * 16.0), seed);
	}
	if (material == matLeaves) return 0.10 * texNoise(p * 7.0, seed) + 0.03 * texHash(floor(p * 16.0), seed);
	if (material == matDirt) return 0.035 * texNoise(p * 6.0, seed) + 0.02 * texHash(floor(p * 16.0), seed);
	if (material == matGrass) return 0.03 * texHash(floor(p * 16.0), seed) + 0.02 * texNoise(p * 5.0, seed);
	if (material == matSand) return 0.014 * sin((p.x + 0.35 * texNoise(p * 2.0, seed)) * 18.85) + 0.01 * texHash(floor(p * 16.0), seed);
	if (material == matSnow) return 0.04 * texNoise(p * 3.0, seed);
	if (material == matCloth) return 0.008 * texHash(floor(p * 16.0), seed) + 0.012 * texNoise(vec2(p.x * 8.0, p.y * 4.0), seed);
	if (material == matHair) return 0.025 * texHash(vec2(floor(p.x * 16.0), floor(p.y * 4.0)), seed);
	if (material == matWool) return 0.04 * smoothstep(0.0, 0.5, texCells(p * 6.0, seed).x);
	if (material == matMetal) return 0.008 * texNoise(p * 12.0, seed);
	if (material == matSkin) return 0.004 * texHash(floor(p * 16.0), seed);
	return 0.012 * texHash(floor(p * 16.0), seed);
}

// base is the color of the vertex. t: the middle of the texel
vec3 pixelColor(uint material, vec3 base, vec2 t, vec2 p, bool top, bool up, float seed) {
	float grain = texHash(floor(p * 16.0), seed);
	if (material == matCobble) {
		vec2 c = texCells(t * 3.0, seed);
		return base * (c.x < 0.09 ? 0.6 : 0.82 + 0.38 * c.y + 0.1 * grain);
	}
	if (material == matStone || isOre(material)) {
		if (isOre(material) && texNoise(t * 5.0, seed + 9.0) + 0.25 * texHash(floor(p * 16.0), seed + 9.0) > 0.80) {
			return oreColor(material) * (0.85 + 0.35 * grain);
		}
		float crack = abs(texNoise(t * 3.0, seed + 5.0) - 0.5) < 0.035 ? 0.75 : 1.0;
		return base * crack * (0.84 + 0.22 * texNoise(t * 5.0, seed + 2.0) + 0.1 * grain);
	}
	if (material == matPlanks) {
		float board = floor(t.y * 4.0);
		float across = fract(t.y * 4.0), along = fract(t.x + texHash(vec2(board, 0.0), seed) * 0.8);
		float gap = across < 0.2 || along < 0.06 ? 0.68 : 1.0;
		return base * gap * (0.88 + 0.2 * texHash(vec2(board, 1.0), seed) + 0.16 * (texNoise(vec2(t.x * 3.0, t.y * 40.0), seed) - 0.5));
	}
	if (material == matWood) {
		if (top) {
			// growth rings
			float ring = 0.5 + 0.5 * sin(length(fract(t) - 0.5) * 50.0);
			return mix(base * 1.1, vec3(0.62, 0.46, 0.25) * (0.8 + 0.3 * ring), step(length(fract(t) - 0.5), 0.42));
		}
		return base * (0.65 + 0.65 * texNoise(vec2(t.x * 9.0, t.y * 1.7), seed) + 0.1 * grain);
	}
	if (material == matLeaves) {
		float n = texNoise(t * 7.0, seed);
		return base * (0.6 + 0.8 * n + 0.2 * grain) * mix(vec3(1.0), vec3(1.15, 1.05, 0.7), step(0.82, grain));
	}
	if (material == matDirt) return base * (0.82 + 0.28 * grain) * (grain > 0.93 ? vec3(1.3, 1.3, 1.35) : vec3(1.0));
	if (material == matGrass) {
		vec3 green = base * (0.8 + 0.3 * grain + 0.2 * texNoise(t * 4.0, seed));
		if (top && up) return green;
		// the sides and the bottom are dirt, the grass hangs over the edge
		vec3 dirt = vec3(0.45, 0.30, 0.17) * (0.82 + 0.28 * grain) * (base.g / 0.65);
		float edge = 0.82 - 0.2 * texHash(vec2(floor(p.x * 16.0), 0.0), seed);
		return !top && fract(t.y) > edge ? green : dirt;
	}
	if (material == matSand) return base * (0.92 + 0.14 * grain);
	if (material == matSnow) return base * (0.96 + 0.06 * grain);
	if (material == matCloth) return base * (0.9 + 0.14 * grain);
	if (material == matSkin) return base * (0.96 + 0.07 * grain);
	if (material == matHair) return base * (0.75 + 0.45 * texHash(vec2(floor(p.x * 32.0), floor(p.y * 6.0)), seed));
	if (material == matWool) return base * (0.88 + 0.18 * texCells(t * 8.0, seed).y);
	return base * (0.9 + 0.18 * grain);
}

// ---- 128 x 128 ----

float texPixel; // size of a pixel on the surface in blocks, finer noise than that is left out

// several octaves of noise, 0 .. 1 with 0.5 on average
float texFbm(vec2 p, float frequency, int octaves, float seed) {
	float sum = 0.5, amplitude = 0.5;
	p *= frequency;
	for (int i = 0; i < octaves; i++) {
		float visible = 1.0 - smoothstep(0.3, 0.8, texPixel * frequency);
		if (visible <= 0.0) break;
		sum += amplitude * visible * (texNoise(p, seed + float(i) * 13.0) - 0.5);
		p = p * 2.03 + 7.7;
		frequency *= 2.03;
		amplitude *= 0.55;
	}
	return sum;
}

// 0 in the middle of a crack, 1 beside it
float texCrack(vec2 p, float width, float seed) {
	vec2 bent = p + 0.35 * vec2(texNoise(p * 3.0, seed), texNoise(p * 3.0, seed + 1.0));
	// they do not run all the way through
	float gap = smoothstep(0.35, 0.6, texNoise(p * 1.7, seed + 2.0));
	return max(smoothstep(0.0, width, abs(texNoise(bent, seed + 3.0) - 0.5)), gap);
}

// Pointed leaves that lie on top of each other. x: height (0: a gap), y: random number of the leaf, z: distance to
// its middle vein
vec3 texLeaf(vec2 p, float seed) {
	vec2 i = floor(p);
	vec3 best = vec3(0.0, 0.0, 1.0);
	float top = -1.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 c = i + vec2(x, y);
			float id = texHash(c, seed);
			if (id < top) continue;
			vec2 d = p - c - 0.2 - 0.6 * vec2(texHash(c, seed + 1.0), texHash(c, seed + 2.0));
			float turn = 6.2832 * texHash(c, seed + 3.0);
			vec2 q = vec2(cos(turn) * d.x + sin(turn) * d.y, cos(turn) * d.y - sin(turn) * d.x);
			// the outline: two arcs
			float inside = 0.36 * (1.0 - q.x * q.x / 0.62) - abs(q.y);
			if (inside <= 0.0) continue;
			top = id;
			best = vec3(0.35 + 0.65 * id + 0.25 * smoothstep(0.0, 0.25, inside), id, abs(q.y));
		}
	}
	return best;
}

// one layer of grass blades, turned by an angle
float texBlades(vec2 p, float angle, float seed) {
	vec2 dir = vec2(cos(angle), sin(angle));
	return texNoise(vec2(dot(p, dir) * 6.0, (dir.x * p.y - dir.y * p.x) * 38.0), seed);
}

// the pattern of a material, everything else follows from it. x: height in blocks, y and z: masks for the colors
vec3 finePattern(uint material, vec2 p, bool top, float seed) {
	if (material == matStone || isOre(material)) {
		float crack = texCrack(p * 2.2, 0.035, seed);
		float rough = texFbm(p, 3.0, 5, seed);
		vec3 r = vec3(0.075 * rough - 0.035 * (1.0 - crack), rough, crack);
		if (isOre(material)) {
			// lumps that stick out
			vec2 lump = texCells(p * 5.0 + 0.6 * texNoise(p * 6.0, seed), seed + 9.0);
			float ore = lump.y > 0.62 ? smoothstep(0.08, 0.22, lump.x) : 0.0;
			r.x += 0.045 * ore;
			r.z = -ore; // negative: ore
			if (ore <= 0.0) r.z = crack;
		}
		return r;
	}
	if (material == matCobble) {
		vec2 c = texCells(p * 3.0 + 0.12 * texNoise(p * 9.0, seed + 4.0), seed);
		float dome = smoothstep(0.0, 0.45, c.x);
		return vec3(0.10 * dome * (2.0 - dome) * 0.75 + 0.03 * texFbm(p, 12.0, 4, seed), c.y, smoothstep(0.03, 0.14, c.x));
	}
	if (material == matPlanks) {
		float board = floor(p.y * 4.0);
		float across = fract(p.y * 4.0), along = fract(p.x + texHash(vec2(board, 0.0), seed) * 0.8);
		float gap = smoothstep(0.0, 0.05, min(across, 1.0 - across)) * smoothstep(0.0, 0.012, min(along, 1.0 - along));
		// the grain flows around a knot
		vec2 knot = vec2(p.x + texHash(vec2(board, floor(p.x)), seed + 5.0) - floor(p.x) - 0.9, (across - 0.5) * 0.25);
		float around = exp(-dot(knot, knot) * 260.0);
		float grain = 0.5 + 0.5 * sin((p.y + 0.02 * texNoise(vec2(p.x * 3.0, board), seed)) * 150.0 + around * 9.0 + 5.0 * texNoise(vec2(p.x * 1.6, p.y * 14.0), seed));
		grain = mix(0.5, grain, 1.0 - smoothstep(0.01, 0.04, texPixel));
		return vec3(0.03 * gap + 0.004 * grain + 0.006 * texFbm(vec2(p.x * 0.15, p.y), 40.0, 2, seed), grain, gap);
	}
	if (material == matWood) {
		if (top) {
			float r = length(fract(p) - 0.5) + 0.02 * texNoise(p * 5.0, seed);
			float ring = 0.5 + 0.5 * sin(r * 110.0);
			return vec3(0.006 * ring + 0.02 * step(0.43, r), ring, r);
		}
		// deep furrows between long plates of bark
		vec2 q = vec2(p.x * 6.0 + 0.7 * texNoise(p * vec2(3.0, 2.5), seed), p.y * 1.4);
		float furrow = texCells(q, seed).x;
		float plate = smoothstep(0.02, 0.35, furrow);
		return vec3(0.08 * plate + 0.03 * texFbm(p * vec2(1.0, 0.4), 16.0, 3, seed), plate, 0.0);
	}
	if (material == matLeaves) {
		vec3 leaf = texLeaf(p * 5.5, seed);
		return vec3(0.07 * leaf.x - 0.008 * (1.0 - smoothstep(0.0, 0.04, leaf.z)), leaf.y, leaf.x * (0.8 + 0.2 * smoothstep(0.01, 0.04, leaf.z)));
	}
	if (material == matDirt) {
		vec2 c = texCells(p * 9.0, seed + 6.0);
		float pebble = c.y > 0.8 ? smoothstep(0.1, 0.35, c.x) : 0.0;
		float clump = texFbm(p, 5.0, 5, seed);
		return vec3(0.07 * clump + 0.014 * pebble, clump, pebble);
	}
	if (material == matGrass) {
		// blades that lie across each other, the upper ones win
		float blade = max(max(texBlades(p, 0.5, seed), texBlades(p, 1.7, seed + 1.0)), texBlades(p, 2.7, seed + 2.0));
		blade = mix(0.72, blade, 1.0 - smoothstep(0.01, 0.04, texPixel));
		float patch_ = texFbm(p, 3.0, 3, seed + 2.0);
		return vec3(0.028 * blade + 0.03 * patch_, blade, patch_);
	}
	if (material == matSand) {
		float ripple = 0.5 + 0.5 * sin((p.x + 0.45 * texNoise(p * 1.7, seed) + 0.1 * p.y) * 31.4);
		float grains = texFbm(p, 48.0, 1, seed);
		return vec3(0.012 * ripple * ripple + 0.007 * grains, ripple, grains);
	}
	if (material == matSnow) {
		float soft = texFbm(p, 2.5, 4, seed);
		return vec3(0.05 * soft, soft, texHash(floor(p * 128.0), seed));
	}
	if (material == matCloth) {
		// threads over and under each other
		vec2 cell = floor(p * 40.0), f = abs(fract(p * 40.0) - 0.5);
		bool over = mod(cell.x + cell.y, 2.0) < 1.0;
		float thread = 1.0 - 2.0 * (over ? f.x : f.y);
		float fine = 1.0 - smoothstep(0.006, 0.02, texPixel);
		thread = mix(0.5, thread, fine);
		float folds = texFbm(p * vec2(1.0, 0.5), 7.0, 2, seed);
		return vec3(0.003 * thread + 0.02 * folds, thread, folds);
	}
	if (material == matHair) {
		float strand = texFbm(vec2(p.x + 0.02 * texNoise(p * 8.0, seed), p.y * 0.08), 55.0, 2, seed);
		return vec3(0.012 * strand, strand, 0.0);
	}
	if (material == matWool) {
		// curls
		vec2 c = texCells(p * 11.0, seed);
		float curl = 0.5 + 0.5 * sin(c.x * 14.0);
		float puff = smoothstep(0.0, 0.5, c.x);
		return vec3(0.035 * puff + 0.006 * curl, c.y, puff);
	}
	if (material == matMetal) {
		float scratch = texFbm(vec2(p.x * 0.06, p.y), 60.0, 2, seed);
		return vec3(0.003 * scratch + 0.008 * texFbm(p, 6.0, 2, seed), scratch, texFbm(p, 4.0, 3, seed + 3.0));
	}
	if (material == matSkin) {
		float pores = texFbm(p, 50.0, 1, seed);
		return vec3(0.0015 * pores, pores, texFbm(p, 6.0, 2, seed));
	}
	float rough = texFbm(p, 8.0, 4, seed);
	return vec3(0.02 * rough, rough, 0.0);
}

vec3 fineColor(uint material, vec3 base, vec2 t, bool top, bool up, float seed) {
	vec3 m = finePattern(material, t, top, seed);
	if (material == matStone || isOre(material)) {
		vec3 stone = base * (0.55 + 0.8 * m.y) * mix(0.55, 1.0, max(m.z, 0.0));
		if (m.z < 0.0) stone = mix(base * (0.55 + 0.8 * m.y), oreColor(material) * (0.75 + 0.6 * m.y), -m.z);
		return stone * mix(vec3(1.0), vec3(1.05, 1.0, 0.93), texNoise(t * 1.3, seed + 8.0));
	}
	if (material == matCobble) {
		vec3 stone = base * (0.72 + 0.5 * m.y) * (0.75 + 0.5 * texFbm(t, 9.0, 4, seed)) * mix(vec3(1.04, 1.0, 0.95), vec3(0.94, 0.99, 1.05), fract(m.y * 7.0));
		return mix(base * vec3(0.42, 0.40, 0.37), stone, m.z);
	}
	if (material == matPlanks) {
		float board = floor(t.y * 4.0);
		vec3 wood = base * (0.80 + 0.28 * texHash(vec2(board, 1.0), seed)) * mix(vec3(0.80, 0.74, 0.66), vec3(1.08), m.y);
		return wood * mix(0.38, 1.0, m.z);
	}
	if (material == matWood) {
		if (top) {
			vec3 heart = vec3(0.64, 0.47, 0.26) * mix(vec3(0.72, 0.66, 0.60), vec3(1.08), m.y);
			return m.z < 0.43 ? heart : base * (0.7 + 0.5 * texFbm(t, 20.0, 2, seed));
		}
		return base * (0.42 + 0.75 * m.y) * (0.75 + 0.5 * texFbm(t, 14.0, 3, seed));
	}
	if (material == matLeaves) return base * mix(vec3(0.22, 0.26, 0.28), mix(vec3(0.85, 0.95, 0.8), vec3(1.5, 1.3, 0.9), m.y * m.y), min(m.z, 1.0));
	if (material == matDirt || (material == matGrass && !(top && up))) {
		vec3 ground = material == matDirt ? base : vec3(0.45, 0.30, 0.17) * (base.g / 0.65);
		vec3 g = material == matDirt ? m : finePattern(matDirt, t, top, seed);
		vec3 dirt = mix(ground * (0.55 + 0.9 * g.y), ground * vec3(1.15, 1.25, 1.4), 0.75 * g.z);
		if (material == matDirt || top) return dirt;
		// blades of grass hang over the edge, with a shadow below them
		float edge = 0.86 - 0.16 * texNoise(vec2(t.x * 9.0, 1.0), seed) - 0.12 * texHash(vec2(floor(t.x * 42.0), 2.0), seed);
		float y = fract(t.y);
		if (y > edge) return base * (0.55 + 0.6 * texNoise(vec2(t.x * 42.0, t.y * 5.0), seed) + 0.15 * smoothstep(edge, 1.0, y));
		return dirt * mix(0.6, 1.0, smoothstep(0.0, 0.08, edge - y));
	}
	if (material == matGrass) return base * (0.18 + 0.88 * m.y + 0.42 * m.z) * mix(vec3(1.0), vec3(1.25, 1.06, 0.75), 0.7 * smoothstep(0.55, 0.85, m.z));
	if (material == matSand) return base * (0.86 + 0.10 * m.y + 0.16 * (m.z - 0.5) + 0.06 * texNoise(t * 3.0, seed));
	if (material == matSnow) return base * (0.93 + 0.1 * m.y) + 0.12 * step(0.985, m.z) * (1.0 - smoothstep(0.01, 0.03, texPixel));
	if (material == matCloth) return base * (0.78 + 0.22 * m.y + 0.16 * m.z);
	if (material == matHair) return base * (0.5 + 1.0 * m.y);
	if (material == matWool) return base * (0.70 + 0.28 * m.z + 0.08 * m.y);
	if (material == matMetal) return base * (0.82 + 0.22 * m.y + 0.16 * m.z);
	if (material == matSkin) return base * (0.90 + 0.10 * m.y + 0.10 * m.z);
	return base * (0.82 + 0.36 * m.y);
}

// ---- all sets ----

// textures: which set. position: texture coordinates, normal: of the face in texture coordinates, pixel: size
// of a pixel on the surface in blocks. Returns the color and in slope the gradient of the height
vec3 surfaceDetail(uint textures, uint material, vec3 base, vec3 position, vec3 normal, float pixel, out vec3 slope) {
	// the two axes of the face, v points up on the sides
	vec3 a = abs(normal);
	vec3 u = vec3(1, 0, 0), v = vec3(0, 1, 0);
	float depth = position.z, side = normal.z;
	bool top = false;
	if (a.x > a.y && a.x > a.z) {
		u = vec3(0, 0, 1);
		depth = position.x;
		side = normal.x;
	} else if (a.y > a.z) {
		v = vec3(0, 0, 1);
		depth = position.y;
		side = normal.y;
		top = true;
	}
	slope = vec3(0.0);
	texPixel = pixel;
	// Far away the patterns fade out, they would only flicker. The normal map is as coarse as the colors: the
	// height is taken in the middle of the texels, the slope is the difference between the neighbours of a texel
	float texels = textures == texturesCoarse ? 8.0 : (textures == texturesPixel ? 16.0 : 128.0);
	float strength = 1.0 - (textures == texturesFine ? smoothstep(0.02, 0.1, pixel) : smoothstep(0.4, 1.8, pixel * texels));
	float e = 1.0 / texels;
	if (textures == texturesCoarse) {
		float grain = grainTexel(position, normal);
		if (strength > 0.0) {
			float du = grainTexel(position + u * e, normal) - grainTexel(position - u * e, normal);
			float dv = grainTexel(position + v * e, normal) - grainTexel(position - v * e, normal);
			slope = (u * du + v * dv) * (0.5 / e) * 0.045 * strength;
		}
		if (isOre(material) && grainTexel(position + 40.0, normal) > 0.75) base = oreColor(material);
		return base * (0.86 + 0.24 * mix(grain, 0.5, smoothstep(0.16, 0.6, pixel)));
	}
	vec2 p = vec2(dot(position, u), dot(position, v));
	// every plane has its own pattern (a quarter texel into the surface to be safe on the border)
	float seed = mod(floor(depth * 8.0 - sign(side) * 0.25), 289.0) + (top ? 0.0 : (a.x > a.z ? 311.0 : 733.0));
	vec2 t = (floor(p * texels) + 0.5) / texels;
	vec3 color;
	vec2 d = vec2(0.0);
	if (textures == texturesPixel) {
		color = pixelColor(material, base, t, p, top, side > 0.0, seed);
		if (strength > 0.0) {
			d.x = pixelHeight(material, t + vec2(e, 0.0), top, seed) - pixelHeight(material, t - vec2(e, 0.0), top, seed);
			d.y = pixelHeight(material, t + vec2(0.0, e), top, seed) - pixelHeight(material, t - vec2(0.0, e), top, seed);
		}
	} else {
		color = fineColor(material, base, t, top, side > 0.0, seed);
		// the sides of grass blocks are dirt
		uint relief = material == matGrass && !(top && side > 0.0) ? matDirt : material;
		if (strength > 0.0) {
			d.x = finePattern(relief, t + vec2(e, 0.0), top, seed).x - finePattern(relief, t - vec2(e, 0.0), top, seed).x;
			d.y = finePattern(relief, t + vec2(0.0, e), top, seed).x - finePattern(relief, t - vec2(0.0, e), top, seed).x;
		}
	}
	slope = (u * d.x + v * d.y) * (0.5 / e) * strength;
	// a texel that sticks out far must not turn the normal over
	float steep = length(slope);
	if (steep > 1.2) slope *= 1.2 / steep;
	// (the sides of grass blocks stay brown)
	if (material != matGrass || (top && side > 0.0)) color = mix(color, base, smoothstep(0.08, 0.3, pixel));
	return color;
}

// The normal n of a surface bent by the slope of the height. dP1, dP2: two directions within the surface in
// the world, dT1, dT2: the same in texture coordinates
vec3 bumpNormal(vec3 n, vec3 slope, vec3 dP1, vec3 dP2, vec3 dT1, vec3 dT2) {
	vec3 r1 = cross(dP2, n), r2 = cross(n, dP1);
	float det = dot(dP1, r1);
	if (abs(det) < 1e-20) return n;
	return normalize(n - (r1 * dot(slope, dT1) + r2 * dot(slope, dT2)) / det);
}

// the normal of the face in texture coordinates
vec3 textureNormal(vec3 n, vec3 dP1, vec3 dP2, vec3 dT1, vec3 dT2) {
	vec3 t = cross(dT1, dT2);
	return normalize(dot(cross(dP1, dP2), n) < 0.0 ? -t : t);
}
