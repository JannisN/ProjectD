module aatest.main;

// Analytic triangle anti aliasing:
//   1. render the scene and store for every pixel the screen space corners (+ depth) of its triangle
//   2. for pixels at an edge compute how much of the pixel square each neighbouring triangle covers
//      and mix the colors with these areas (resolveFragment in shaders.d)
// For comparison also: no anti aliasing, 4x MSAA and a 64 sample reference.

import webassembly;
import object;

import functions;
import utils;
import gl;
import shaders;

extern(C) void startLoop();
extern(C) void registerKey(int id, string code);
extern(C) int keyDown(int id);
extern(C) float mouseX(); // canvas pixels, y from the bottom
extern(C) float mouseY();
extern(C) double sin(double);
extern(C) double cos(double);

enum int width = 640;
enum int height = 480;
enum int stripHeight = width / 4; // magnified views below the image
enum float zoom = 8;
enum int referenceGrid = 8; // referenceGrid^2 samples per pixel
immutable float[3] background = [0.08f, 0.09f, 0.12f];

enum Key {
	mode1, mode2, mode3, mode4,
	blur, classes, pause, measure, reset,
	count // number of keys, keep last
}
immutable string[Key.count] keyCodes = [
	"Digit1", "Digit2", "Digit3", "Digit4",
	"KeyT", "KeyV", "KeyP", "KeyE", "KeyR",
];
bool[Key.count] wasDown;

// true only in the frame in which the key went down
bool pressed(Key key) {
	bool down = keyDown(key) != 0;
	bool result = down && !wasDown[key];
	wasDown[key] = down;
	return result;
}

// ---- scene ------------------------------------------------------------------

enum int maxTriangles = 256;
enum int floatsPerVertex = 12;
__gshared float[maxTriangles * 3 * floatsPerVertex] vertexData;
int vertexCount = 0;

enum SceneObject { star, cube, crossing, slivers, count }
int[SceneObject.count] firstVertex;
int[SceneObject.count] objectVertices;

struct Vec3 { float x, y, z; }

void addTriangle(Vec3 a, Vec3 b, Vec3 c, Vec3 color) {
	Vec3[3] corners;
	corners[0] = a; corners[1] = b; corners[2] = c;
	foreach (v; 0 .. 3) {
		float* out_ = &vertexData[vertexCount * floatsPerVertex];
		foreach (i; 0 .. 3) {
			out_[3 * i + 0] = corners[i].x;
			out_[3 * i + 1] = corners[i].y;
			out_[3 * i + 2] = corners[i].z;
		}
		out_[9] = color.x;
		out_[10] = color.y;
		out_[11] = color.z;
		vertexCount++;
	}
}

void buildScene() {
	enum double pi = 3.14159265358979;

	// fan of thin triangles: many triangles meet in the center
	firstVertex[SceneObject.star] = vertexCount;
	enum int spokes = 28;
	foreach (i; 0 .. spokes) {
		double a = 2 * pi * i / spokes;
		double b = 2 * pi * (i + 0.5) / spokes;
		Vec3 color = i % 2 == 0 ? Vec3(0.95f, 0.93f, 0.85f) : Vec3(0.9f, 0.45f, 0.15f);
		addTriangle(Vec3(0, 0, 0), Vec3(cast(float)cos(a), cast(float)sin(a), 0),
			Vec3(cast(float)cos(b), cast(float)sin(b), 0), color);
	}
	objectVertices[SceneObject.star] = vertexCount - firstVertex[SceneObject.star];

	// cube: silhouettes and edges between triangles of the same and of different color
	firstVertex[SceneObject.cube] = vertexCount;
	foreach (axis; 0 .. 3) {
		foreach (side; 0 .. 2) {
			float s = side == 0 ? -0.7f : 0.7f;
			Vec3[4] q;
			foreach (k; 0 .. 4) {
				float[3] p;
				p[axis] = s;
				p[(axis + 1) % 3] = (k == 1 || k == 2) ? 0.7f : -0.7f;
				p[(axis + 2) % 3] = k >= 2 ? 0.7f : -0.7f;
				q[k] = Vec3(p[0], p[1], p[2]);
			}
			Vec3 color = Vec3(axis == 0 ? 0.9f : 0.15f, axis == 1 ? 0.8f : 0.2f, axis == 2 ? 0.95f : 0.2f);
			if (side == 1) color = Vec3(1 - color.x * 0.7f, 1 - color.y * 0.7f, 1 - color.z * 0.7f);
			addTriangle(q[0], q[1], q[2], color);
			addTriangle(q[0], q[2], q[3], color);
		}
	}
	objectVertices[SceneObject.cube] = vertexCount - firstVertex[SceneObject.cube];

	// two triangles which penetrate each other: the intersection line is not a triangle edge
	firstVertex[SceneObject.crossing] = vertexCount;
	addTriangle(Vec3(-1.2f, -0.7f, -0.5f), Vec3(1.2f, -0.4f, 0.5f), Vec3(-0.2f, 0.9f, 0), Vec3(0.2f, 0.75f, 0.9f));
	addTriangle(Vec3(-1.1f, 0.2f, 0.5f), Vec3(1.1f, -0.9f, -0.5f), Vec3(1.0f, 0.8f, 0), Vec3(0.85f, 0.2f, 0.45f));
	objectVertices[SceneObject.crossing] = vertexCount - firstVertex[SceneObject.crossing];

	// needles getting thinner than a pixel
	firstVertex[SceneObject.slivers] = vertexCount;
	foreach (i; 0 .. 5) {
		float y = 0.7f - 0.35f * i;
		float thickness = 0.16f / (1 << i);
		addTriangle(Vec3(-1.2f, y, 0), Vec3(1.2f, y + 0.15f, 0), Vec3(-1.2f, y + thickness, 0), Vec3(0.55f, 0.9f, 0.4f));
	}
	objectVertices[SceneObject.slivers] = vertexCount - firstVertex[SceneObject.slivers];
}

// ---- matrices (column major) ------------------------------------------------

float[16] mul(float[16] a, float[16] b) {
	float[16] o;
	foreach (c; 0 .. 4) {
		foreach (r; 0 .. 4) {
			float sum = 0;
			foreach (k; 0 .. 4) sum += a[k * 4 + r] * b[c * 4 + k];
			o[c * 4 + r] = sum;
		}
	}
	return o;
}

float[16] identity() {
	float[16] m = 0;
	m[0] = 1; m[5] = 1; m[10] = 1; m[15] = 1;
	return m;
}

float[16] rotationX(double angle) {
	float c = cast(float)cos(angle);
	float s = cast(float)sin(angle);
	float[16] m = identity();
	m[5] = c; m[6] = s; m[9] = -s; m[10] = c;
	return m;
}

float[16] rotationY(double angle) {
	float c = cast(float)cos(angle);
	float s = cast(float)sin(angle);
	float[16] m = identity();
	m[0] = c; m[2] = -s; m[8] = s; m[10] = c;
	return m;
}

float[16] rotationZ(double angle) {
	float c = cast(float)cos(angle);
	float s = cast(float)sin(angle);
	float[16] m = identity();
	m[0] = c; m[1] = s; m[4] = -s; m[5] = c;
	return m;
}

float[16] translation(float x, float y, float z) {
	float[16] m = identity();
	m[12] = x; m[13] = y; m[14] = z;
	return m;
}

float[16] perspective(float fovY, float aspect, float near, float far) {
	float f = 1.0f / cast(float)(sin(fovY / 2) / cos(fovY / 2));
	float[16] m = 0;
	m[0] = f / aspect;
	m[5] = f;
	m[10] = (far + near) / (near - far);
	m[11] = -1;
	m[14] = 2 * far * near / (near - far);
	return m;
}

float[16][SceneObject.count] matrices;

void updateMatrices(double t) {
	float[16] viewProjection = mul(perspective(0.8f, cast(float)width / height, 1.0f, 20.0f), translation(0, 0, -6));
	matrices[SceneObject.star] = mul(viewProjection, mul(translation(-1.7f, 1.05f, 0), rotationZ(t * 0.05)));
	matrices[SceneObject.cube] = mul(viewProjection, mul(translation(1.6f, 1.0f, 0), mul(rotationY(0.6 + t * 0.2), rotationX(0.5 + t * 0.13))));
	matrices[SceneObject.crossing] = mul(viewProjection, mul(translation(-1.6f, -1.15f, 0), rotationY(sin(t * 0.3) * 0.5)));
	matrices[SceneObject.slivers] = mul(viewProjection, mul(translation(1.6f, -1.15f, 0), rotationZ(0.05 + sin(t * 0.1) * 0.12)));
}

// ---- rendering --------------------------------------------------------------

struct SceneProgram {
	int handle, mvp, screenSize, jitter;
	static SceneProgram create(string fragmentSource) {
		SceneProgram p;
		p.handle = glCreateProgram(sceneVertex, fragmentSource);
		p.mvp = glGetUniformLocation(p.handle, "mvp");
		p.screenSize = glGetUniformLocation(p.handle, "screenSize");
		p.jitter = glGetUniformLocation(p.handle, "jitter");
		return p;
	}
	void drawScene(float jitterX, float jitterY) {
		glUseProgram(handle);
		glUniform2f(screenSize, width, height);
		glUniform2f(jitter, jitterX, jitterY);
		glBindMesh(mesh);
		for (int i = 0; i < SceneObject.count; i++) {
			glUniformMatrix4fv(mvp, matrices[i][]);
			glDrawTriangles(firstVertex[i], objectVertices[i]);
		}
	}
}

SceneProgram geometryProgram;
SceneProgram linearProgram;
int resolveProgram, accumulateProgram, encodeProgram, presentProgram;
int blurUniform, classUniform, backgroundUniform, weightUniform, modeUniform, loupeUniform, stripUniform, zoomUniform;
int mesh;

int[4] geometryTextures;
int geometryBuffer;
// the final images: none, analytic, msaa, reference
int[4] images;
int[4] imageBuffers;
int multisampleBuffer, multisampleResolveTexture, multisampleResolveBuffer;
int sampleTexture, sampleBuffer;
int accumulateTexture, accumulateBuffer;

int colorBufferOf(int texture) {
	int fb = glCreateFramebuffer();
	glAttachTexture(fb, 0, texture);
	glFinishFramebuffer(fb, 1);
	return fb;
}

void createTargets() {
	geometryBuffer = glCreateFramebuffer();
	geometryTextures[0] = glCreateTexture(Format.rgba8, width, height);
	foreach (i; 1 .. 4) geometryTextures[i] = glCreateTexture(Format.rgba32f, width, height);
	foreach (i; 0 .. 4) glAttachTexture(geometryBuffer, i, geometryTextures[i]);
	glAttachRenderbuffer(geometryBuffer, depthAttachment, glCreateRenderbuffer(Format.depth, width, height, 0));
	glFinishFramebuffer(geometryBuffer, 4);

	// without anti aliasing the color of the geometry pass is the image
	images[0] = geometryTextures[0];
	imageBuffers[0] = colorBufferOf(images[0]);
	foreach (i; 1 .. 4) {
		images[i] = glCreateTexture(Format.rgba8, width, height);
		imageBuffers[i] = colorBufferOf(images[i]);
	}

	multisampleBuffer = glCreateFramebuffer();
	glAttachRenderbuffer(multisampleBuffer, 0, glCreateRenderbuffer(Format.srgb8, width, height, 4));
	glAttachRenderbuffer(multisampleBuffer, depthAttachment, glCreateRenderbuffer(Format.depth, width, height, 4));
	glFinishFramebuffer(multisampleBuffer, 1);
	multisampleResolveTexture = glCreateTexture(Format.srgb8, width, height);
	multisampleResolveBuffer = colorBufferOf(multisampleResolveTexture);

	sampleTexture = glCreateTexture(Format.srgb8, width, height);
	sampleBuffer = glCreateFramebuffer();
	glAttachTexture(sampleBuffer, 0, sampleTexture);
	glAttachRenderbuffer(sampleBuffer, depthAttachment, glCreateRenderbuffer(Format.depth, width, height, 0));
	glFinishFramebuffer(sampleBuffer, 1);

	// 16 bit floats are too coarse to add up referenceGrid^2 samples
	accumulateTexture = glCreateTexture(Format.rgba32f, width, height);
	accumulateBuffer = colorBufferOf(accumulateTexture);
}

float linear(float c) {
	return cast(float)powLinear(c);
}
// pow(c, 2.2) for the clear color, computed by the browser
extern(C) double powLinear(double c);

void clearLinearScene() {
	glClearColorBuffer(0, linear(background[0]), linear(background[1]), linear(background[2]), 1);
	glClearDepthBuffer();
}

void fullscreenPass(int target, int program) {
	glBindFramebuffer(target);
	glDepthTest(0);
	glUseProgram(program);
	glDrawFullscreen();
}

void renderAnalytic(bool blur, bool showClass) {
	glBindFramebuffer(geometryBuffer);
	glClearColorBuffer(0, background[0], background[1], background[2], 1);
	foreach (i; 1 .. 4) glClearColorBuffer(i, 0, 0, 0, 0);
	glClearDepthBuffer();
	glDepthTest(1);
	geometryProgram.drawScene(0, 0);

	foreach (i; 0 .. 4) glBindTexture(i, geometryTextures[i]);
	glUseProgram(resolveProgram);
	glUniform1i(blurUniform, blur);
	glUniform1i(classUniform, showClass);
	glUniform3f(backgroundUniform, background[0], background[1], background[2]);
	fullscreenPass(imageBuffers[1], resolveProgram);
}

void renderMultisample() {
	glBindFramebuffer(multisampleBuffer);
	clearLinearScene();
	glDepthTest(1);
	linearProgram.drawScene(0, 0);
	glBlitFramebuffer(multisampleBuffer, multisampleResolveBuffer, width, height);
	glBindTexture(0, multisampleResolveTexture);
	fullscreenPass(imageBuffers[2], encodeProgram);
}

void renderReference() {
	glBindFramebuffer(accumulateBuffer);
	glClearColorBuffer(0, 0, 0, 0, 0);
	foreach (y; 0 .. referenceGrid) {
		foreach (x; 0 .. referenceGrid) {
			glBindTexture(0, 0);
			glBindFramebuffer(sampleBuffer);
			clearLinearScene();
			glDepthTest(1);
			linearProgram.drawScene((x + 0.5f) / referenceGrid - 0.5f, (y + 0.5f) / referenceGrid - 0.5f);

			glBindTexture(0, sampleTexture);
			glUseProgram(accumulateProgram);
			glUniform1f(weightUniform, 1.0f / (referenceGrid * referenceGrid));
			glAdditiveBlend(1);
			fullscreenPass(accumulateBuffer, accumulateProgram);
			glAdditiveBlend(0);
		}
	}
	glBindTexture(0, accumulateTexture);
	fullscreenPass(imageBuffers[3], encodeProgram);
}

int mode = 1;
bool blurMany = false;
bool showClasses = false;
bool paused = false;
double sceneTime = 0;
double lastFrame = 0;

export extern(C) void frame() {
	double now = getSeconds();
	double dt = now - lastFrame;
	lastFrame = now;
	if (dt > 0.1) dt = 0.1;
	if (pressed(Key.pause)) paused = !paused;
	if (!paused) sceneTime += dt;
	if (pressed(Key.reset)) sceneTime = 0;

	foreach (i; 0 .. 4) {
		if (pressed(cast(Key)(Key.mode1 + i))) mode = i;
	}
	if (pressed(Key.blur)) blurMany = !blurMany;
	if (pressed(Key.classes)) showClasses = !showClasses;

	updateMatrices(sceneTime);
	glViewport(0, 0, width, height);
	// no textures of the previous frame may stay bound while they are rendered to
	foreach (i; 0 .. 4) glBindTexture(i, 0);
	renderAnalytic(blurMany, showClasses);
	foreach (i; 0 .. 4) glBindTexture(i, 0);
	renderMultisample();
	renderReference();

	glViewport(0, 0, width, height + stripHeight);
	foreach (i; 0 .. 4) glBindTexture(i, images[i]);
	glUseProgram(presentProgram);
	glUniform1i(modeUniform, mode);
	float x = mouseX();
	float y = mouseY() - stripHeight;
	if (y >= 0) {
		loupeX = x;
		loupeY = y;
	}
	glUniform2f(loupeUniform, loupeX, loupeY);
	glUniform1f(stripUniform, stripHeight);
	glUniform1f(zoomUniform, zoom);
	fullscreenPass(0, presentProgram);

	if (pressed(Key.measure)) {
		// the class colors would falsify the result
		if (showClasses) {
			foreach (i; 0 .. 4) glBindTexture(i, 0);
			glViewport(0, 0, width, height);
			renderAnalytic(blurMany, false);
		}
		measureError(imageBuffers[0], imageBuffers[1], imageBuffers[2], imageBuffers[3]);
	}
}

// magnified position, starts at the center of the star
float loupeX = 143;
float loupeY = 339;

void main() {
	for (int i = 0; i < Key.count; i++) registerKey(i, keyCodes[i]);
	glInit(width, height + stripHeight);

	geometryProgram = SceneProgram.create(geometryFragment);
	linearProgram = SceneProgram.create(linearFragment);

	resolveProgram = glCreateProgram(fullscreenVertex, resolveFragment);
	glUseProgram(resolveProgram);
	glUniform1i(glGetUniformLocation(resolveProgram, "colorTexture"), 0);
	glUniform1i(glGetUniformLocation(resolveProgram, "tri0Texture"), 1);
	glUniform1i(glGetUniformLocation(resolveProgram, "tri1Texture"), 2);
	glUniform1i(glGetUniformLocation(resolveProgram, "tri2Texture"), 3);
	blurUniform = glGetUniformLocation(resolveProgram, "blurMany");
	classUniform = glGetUniformLocation(resolveProgram, "showClass");
	backgroundUniform = glGetUniformLocation(resolveProgram, "background");

	accumulateProgram = glCreateProgram(fullscreenVertex, accumulateFragment);
	weightUniform = glGetUniformLocation(accumulateProgram, "weight");
	encodeProgram = glCreateProgram(fullscreenVertex, encodeFragment);

	presentProgram = glCreateProgram(fullscreenVertex, presentFragment);
	glUseProgram(presentProgram);
	glUniform1i(glGetUniformLocation(presentProgram, "image0"), 0);
	glUniform1i(glGetUniformLocation(presentProgram, "image1"), 1);
	glUniform1i(glGetUniformLocation(presentProgram, "image2"), 2);
	glUniform1i(glGetUniformLocation(presentProgram, "image3"), 3);
	modeUniform = glGetUniformLocation(presentProgram, "mode");
	loupeUniform = glGetUniformLocation(presentProgram, "loupe");
	stripUniform = glGetUniformLocation(presentProgram, "stripHeight");
	zoomUniform = glGetUniformLocation(presentProgram, "zoom");

	buildScene();
	mesh = glCreateMesh(vertexData[0 .. vertexCount * floatsPerVertex]);
	createTargets();
	lastFrame = getSeconds();
	startLoop();
}
