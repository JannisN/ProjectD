// Random numbers. The same pixel and frame always give the same ones, gradient.comp depends on that

uint rngState;
uint nextUint() {
	rngState = rngState * 747796405u + 2891336453u;
	uint word = ((rngState >> ((rngState >> 28u) + 4u)) ^ rngState) * 277803737u;
	return (word >> 22u) ^ word;
}
float nextFloat() {
	return float(nextUint() >> 8) * (1.0 / 16777216.0);
}
// stream: another one for every pass
void seedRandom(ivec2 pixel, uint number, uint stream) {
	rngState = uint(pixel.x) * 1973u + uint(pixel.y) * 9277u + number * 26699u + stream * 1299709u + 1u;
	nextUint();
}

// Blue noise: 128 x 128 pairs of numbers in which neighbours differ as much as possible, so that the error of
// neighbouring pixels cancels out in the filters. See blue_noise.d
layout(set = 0, binding = 24, std430) readonly buffer BlueNoise {
	uint blueNoise[];
};

// which: another place of the pattern for every use. It moves by the golden ratio each frame, which fills the gaps in time
vec2 noisePair(ivec2 pixel, uint number, uint which) {
	if (!feature(useBlueNoise)) return vec2(nextFloat(), nextFloat());
	ivec2 p = (pixel + ivec2(which * 37u, which * 71u)) & 127;
	vec2 v = unpackUnorm2x16(blueNoise[p.y * 128 + p.x]);
	return fract(v + float(number & 1023u) * vec2(0.61803399, 0.75487767));
}
