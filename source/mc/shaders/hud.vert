#version 460

// heads up display: positions in window pixels, see hud.d

layout(location = 0) in vec4 posUv; // xy: position, zw: font texture coordinate
layout(location = 1) in vec4 color;

layout(location = 0) out vec2 uv;
layout(location = 1) out vec4 colorOut;

layout(push_constant) uniform HudConstants {
	vec2 screenSize;
} pc;

void main() {
	uv = posUv.zw;
	colorOut = color;
	gl_Position = vec4(posUv.xy / pc.screenSize * 2.0 - 1.0, 0.0, 1.0);
}
