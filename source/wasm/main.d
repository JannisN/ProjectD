module wasm.main;

import webassembly;
import object;

import functions;
import utils;
import gl;

extern(C) void startLoop();
extern(C) void registerKey(int id, string code);
extern(C) int keyDown(int id);
extern(C) double sin(double);
extern(C) double cos(double);

enum double targetFps = 60;
double lastFrame = 0;
double startTime = 0;

enum Key {
	left, right, up, down,
	w, a, s, d,
	space,
	count // number of keys, keep last
}

// KeyboardEvent.code for each Key, same order as the enum
immutable string[Key.count] keyCodes = [
	"ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown",
	"KeyW", "KeyA", "KeyS", "KeyD",
	"Space"
];

void initKeys() {
	for (int i = 0; i < Key.count; i++) {
		registerKey(i, keyCodes[i]);
	}
}

bool isKeyDown(Key key) {
	return keyDown(key) != 0;
}

enum float moveSpeed = 3; // units per second
float posX = 0, posY = 0, posZ = 0;

enum string vertexSource = q{#version 300 es
in vec3 vertexPosition;
in vec3 vertexColor;
uniform mat4 mvp;
out vec3 color;
void main() {
	color = vertexColor;
	gl_Position = mvp * vec4(vertexPosition, 1);
}
};
enum string fragmentSource = q{#version 300 es
precision highp float;
in vec3 color;
out vec4 fragColor;
void main() {
	fragColor = vec4(color, 1);
}
};

ShaderProgram program;
int mvpUniform;
// static geometry: uploaded once in main, only the matrix changes per frame
VertexBuffer positionBuffer;
VertexBuffer colorBuffer;

float[108] cubePositions; // 6 faces * 2 triangles * 3 vertices * xyz
float[108] cubeColors;

// 6 faces: for each axis a, the planes at -1 and +1
void buildCube() {
	int n = 0;
	for (int a = 0; a < 3; a++) {
		for (int side = 0; side < 2; side++) {
			float sign = side == 0 ? -1.0f : 1.0f;
			int u = (a + 1) % 3;
			int v = (a + 2) % 3;
			// two triangles from the quad corners 0,1,2 and 0,2,3
			static immutable int[6] order = [0, 1, 2, 0, 2, 3];
			static immutable float[4] cu = [-1, 1, 1, -1];
			static immutable float[4] cv = [-1, -1, 1, 1];
			for (int k = 0; k < 6; k++) {
				float[3] p;
				p[a] = sign;
				p[u] = cu[order[k]];
				p[v] = cv[order[k]];
				for (int i = 0; i < 3; i++) {
					cubePositions[n] = p[i];
					cubeColors[n] = p[i] * 0.5f + 0.5f; // corners of the RGB cube
					n++;
				}
			}
		}
	}
}

// column-major 4x4: out = a * b
float[16] mul(float[16] a, float[16] b) {
	float[16] o;
	for (int c = 0; c < 4; c++) {
		for (int r = 0; r < 4; r++) {
			float sum = 0;
			for (int k = 0; k < 4; k++) {
				sum += a[k * 4 + r] * b[c * 4 + k];
			}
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

float[16] rotationX(float angle) {
	float c = cast(float)cos(angle);
	float s = cast(float)sin(angle);
	float[16] m = identity();
	m[5] = c; m[6] = s; m[9] = -s; m[10] = c;
	return m;
}

float[16] rotationY(float angle) {
	float c = cast(float)cos(angle);
	float s = cast(float)sin(angle);
	float[16] m = identity();
	m[0] = c; m[2] = -s; m[8] = s; m[10] = c;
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

// Called by the browser once per display refresh (requestAnimationFrame).
// Frames that arrive sooner than 1 / targetFps after the last one are skipped.
export extern(C) void frame() {
	double now = getSeconds();
	if (now - lastFrame < 1.0 / targetFps) return;
	float dt = cast(float)(now - lastFrame);
	if (dt > 0.1f) dt = 0.1f; // first frame / tab was in the background
	lastFrame = now;

	float step = moveSpeed * dt;
	if (isKeyDown(Key.left) || isKeyDown(Key.a)) posX -= step;
	if (isKeyDown(Key.right) || isKeyDown(Key.d)) posX += step;
	if (isKeyDown(Key.up)) posY += step;
	if (isKeyDown(Key.down)) posY -= step;
	if (isKeyDown(Key.w)) posZ -= step; // away from the camera
	if (isKeyDown(Key.s)) posZ += step;
	if (isKeyDown(Key.space)) { posX = 0; posY = 0; posZ = 0; }

	float t = cast(float)(now - startTime);
	float[16] model = mul(translation(posX, posY, posZ), mul(rotationY(t), rotationX(t * 0.7f)));
	float[16] view = translation(0, 0, -5);
	float[16] mvp = mul(perspective(0.8f, 1.0f, 0.1f, 100.0f), mul(view, model));

	program.use();
	glUniformMatrix4fv(mvpUniform, mvp[]);
	glClearColor(0.1f, 0.1f, 0.15f, 1);
	glClear();
	positionBuffer.bind();
	colorBuffer.bind();
	positionBuffer.draw(); // one draw call, both attributes are bound
}

void main() {
	eval(q{
		console.log("hi " + $0);
		document.documentElement.innerHTML += "<div style='color:red;'>Hallo! bla</div>";
	}, 12);
	logInt(cast(size_t)getSeconds());

	int* a1;
	a1 = cast(int*)malloc(int.sizeof);
	*a1 = 123;
	logInt(*a1);
	double* a2;
	a2 = cast(double*)malloc(double.sizeof);
	*a2 = 123.456;
	logDouble(*a2);
	free(cast(void*) a2);
	Vector!int vec = Vector!int(10);
	for (int i = 0; i < 10; i++) {
		vec[i] = i + 1;
	}
	for (int i = 0; i < 10; i++) {
		logInt(vec[i]);
	}
	logDouble(*a2);

	eval(q{
		console.log("hi " + $0);
		document.documentElement.innerHTML += "<div style='color:red;'>Hallo!</div>";
	}, 12);
	initKeys();
	glInit(500, 500);
	program = ShaderProgram(vertexSource, fragmentSource);
	program.use();
	mvpUniform = program.uniform("mvp");
	buildCube();
	positionBuffer = VertexBuffer(program.attribute("vertexPosition"), 3);
	colorBuffer = VertexBuffer(program.attribute("vertexColor"), 3);
	positionBuffer.upload(cubePositions[]);
	colorBuffer.upload(cubeColors[]);
	startTime = getSeconds();
	// the browser has to regain control between frames, so the loop is driven by
	// requestAnimationFrame calling frame() instead of a blocking while(true)
	startLoop();
}

