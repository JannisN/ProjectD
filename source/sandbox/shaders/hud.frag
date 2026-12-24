#version 460

// solid rectangles (uv.x < 0) and bitmap font glyphs

layout(location = 0) in vec2 uv;
layout(location = 1) in vec4 color;

layout(location = 0) out vec4 outColor;

layout(set = 0, binding = 0, rgba8) uniform readonly image2D fontImage;

void main() {
	outColor = color;
	if (uv.x >= 0.0) outColor *= imageLoad(fontImage, ivec2(floor(uv)));
}
