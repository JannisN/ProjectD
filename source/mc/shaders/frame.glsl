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
	vec4 sun;
	uvec4 misc; // x: frame number, y: bounces, z: width, w: height (of the rendered image)
	uvec4 settings; // x: 1 = discard the history, y: maximum history length, z: blocks that a texture covers (detail.glsl)
	uvec4 target; // x, y: size of the output image, z: 1 = discard the anti aliasing history
} frame;
