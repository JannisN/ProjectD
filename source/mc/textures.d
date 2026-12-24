module mc.textures;

// How the images in textures/ are arranged. texture_generator.d draws them, texture_images.d reads them.
// They can also be changed with an image editor, as long as their size stays the same.

import mc.mesh : Material;

// the three sets
enum int textureSets = 3;
static immutable int[textureSets] textureTexels = [8, 16, 128]; // per block
static immutable int[textureSets] textureBlocks = [4, 4, 2]; // that a tile covers
enum int maxTextureLevels = 9;

// every image is a grid of tiles: one per material in the order of Material, then the two sides that look different
enum int materialCount = Material.max + 1;
enum int layerGrassSide = materialCount, layerWoodTop = materialCount + 1;
enum int textureLayers = materialCount + 2;
enum int textureColumns = 8, textureRows = 4;
static assert(textureColumns * textureRows >= textureLayers);

// texels of a tile
int tileSize(int set) {
	return textureTexels[set] * textureBlocks[set];
}
int levelCount(int set) {
	int n = 1;
	while ((tileSize(set) >> n) > 0) n++;
	return n;
}
