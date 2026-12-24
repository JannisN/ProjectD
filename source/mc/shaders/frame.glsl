// per frame parameters (uniform buffer, see FrameParams in renderer.d). FRAME_BINDING selects the binding.
layout(set = 0, binding = FRAME_BINDING, std140) uniform Frame {
	vec4 pos;
	vec4 forward; // w: tan(fov/2)
	vec4 right; // w: aspect ratio
	vec4 up;
	vec4 prevPos;
	vec4 prevForward;
	vec4 prevRight;
	vec4 prevUp;
	vec4 sun; // w: time
	uvec4 misc; // x: frame number, y: bounces of the reference, z: width, w: height (of the rendered image)
	uvec4 settings; // x: 1 = discard the history, y: maximum history length, z: blocks that a texture covers (detail.glsl), w: features
	uvec4 target; // x, y: size of the output image, z: 1 = discard the anti aliasing history, w: 1 = path traced
	vec4 jitter; // xy: offset of the image in pixels, zw: that of the last frame
	vec4 limits; // x: length of the longest ray, z: the averages of the radiance cache count this much less (1: no change)
	ivec4 grid; // the first cell of the light grid, see lights.glsl
	uvec4 changes[2]; // chunks that have changed, see cache.glsl
	mat4 viewProj; // with the jitter
	mat4 viewProjNow; // without it
	mat4 viewProjBefore; // of the last frame
} frame;

// bits of settings.w, to compare the picture with and without something (see PathFeature in render_thread.d)
const uint useLamps = 1u; // aims at lamps
const uint useTemporalReuse = 2u; // keeps good lamp samples for the next frames
const uint useSpatialReuse = 4u; // takes those of the neighbours
const uint useCache = 8u; // paths end in the radiance cache
const uint useGradients = 16u; // the history reacts to changes of the light
const uint useBlueNoise = 32u;
const uint useMeanVariance = 64u; // the filter knows how much the average still varies

bool feature(uint bit) {
	return (frame.settings.w & bit) != 0u;
}
