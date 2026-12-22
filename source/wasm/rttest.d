module wasm.rttest;

// WebAssembly + WebGL2 version of rttest.d (rasterized version only, no raytracing).
// The structure follows rttest.d: a TestApp with initialize/update/receive, the models, the drawables
// and the texts are kept in DynamicECS instances and the render loop is driven by the browser
// (index.html calls frame() once per display refresh).
// Differences to rttest.d:
//   - vulkan -> webgl2: no storage buffers, the drawables are in a float texture (ShaderList in gl.d),
//     the font texture is decoded by the browser
//   - the rasterizer renders directly to the canvas, the temporal anti aliasing/upscaling
//     (imageAssembler and the images it needs) of the original is left out
//   - glfw window -> canvas with keyboard/mouse events from index.html

import webassembly;
import object;

import functions;
import utils;
import ecs2;
import wavefront;
import tensor;
import font;
import gl;

extern(C) void startLoop();
extern(C) void registerKey(int id, string code);
extern(C) int keyDown(int id);
extern(C) double sin(double);
extern(C) double cos(double);
extern(C) double sqrt(double);

// no libc rand() in webassembly: small xorshift generator
struct Random {
	uint state = 42;
	uint next() {
		state ^= state << 13;
		state ^= state >> 17;
		state ^= state << 5;
		return state;
	}
	void seed(uint s) {
		state = s == 0 ? 1 : s;
	}
}
Random random;

/// Uniform random float in [lo, hi)
float uniformRand(float lo, float hi) {
	return lo + (hi - lo) * (random.next() / (uint.max + 1.0));
}

// Key codes of the browser (KeyboardEvent.code), the order is the id passed to registerKey
enum Key {
	w, a, s, d,
	space, leftControl,
	right, left, down, up,
	count // number of keys, keep last
}
immutable string[Key.count] keyCodes = [
	"KeyW", "KeyA", "KeyS", "KeyD",
	"Space", "ControlLeft",
	"ArrowRight", "ArrowLeft", "ArrowDown", "ArrowUp",
];
bool getKey(Key key) {
	return keyDown(key) != 0;
}

enum MouseButton { left, right }
enum MouseButtonAction { release, press }
struct MouseButtonEvent {
	MouseButton button;
	MouseButtonAction action;
}

// "%f" of snprintf: sign, integer part and 6 decimals. Returns the used part of buf
char[] formatFloat(char[] buf, float value) {
	size_t n = 0;
	double v = value;
	if (v < 0) {
		buf[n++] = '-';
		v = -v;
	}
	ulong integer = cast(ulong) v;
	ulong fraction = cast(ulong) ((v - integer) * 1_000_000.0 + 0.5);
	if (fraction >= 1_000_000) {
		integer++;
		fraction -= 1_000_000;
	}
	char[20] digits;
	size_t count = 0;
	do {
		digits[count++] = cast(char) ('0' + integer % 10);
		integer /= 10;
	} while (integer);
	while (count) {
		buf[n++] = digits[--count];
	}
	buf[n++] = '.';
	foreach_reverse (i; 0 .. 6) {
		buf[n + i] = cast(char) ('0' + fraction % 10);
		fraction /= 10;
	}
	n += 6;
	return buf[0 .. n];
}

enum string rasterVertexSource = q{#version 300 es
precision highp float;
precision highp int;
precision highp sampler2D;

in vec3 pos;
in vec3 normal;
out vec3 normalOut;
flat out vec3 colorOut;

// all drawables, 4 texels per drawable (see struct Drawable), index of the drawable is set per draw call
uniform sampler2D drawables;
uniform int drawableIndex;
// camera
uniform vec3 cameraPos;
uniform float cameraRotX;
uniform float cameraRotY;
uniform float screenRatio;

void main() {
	ivec2 texel = ivec2((drawableIndex % 256) * 4, drawableIndex / 256);
	vec4 d0 = texelFetch(drawables, texel, 0); // pos, dpos.x
	vec4 d1 = texelFetch(drawables, texel + ivec2(1, 0), 0); // dpos.yz, scale.xy
	vec4 d2 = texelFetch(drawables, texel + ivec2(2, 0), 0); // scale.z, rot
	vec4 d3 = texelFetch(drawables, texel + ivec2(3, 0), 0); // rgb, modelId
	vec3 drawablePos = d0.xyz;
	vec3 drawableScale = vec3(d1.zw, d2.x);
	colorOut = d3.rgb;
	mat3 rotXinv = mat3(
		cos(-cameraRotX), 0.0, sin(-cameraRotX),
		0.0, 1.0, 0.0,
		-sin(-cameraRotX), 0.0, cos(-cameraRotX)
	);
	mat3 rotYinv = mat3(
		1.0, 0.0, 0.0,
		0.0, cos(-cameraRotY), sin(-cameraRotY),
		0.0, -sin(-cameraRotY), cos(-cameraRotY)
	);
	normalOut = normal;
	vec3 finalPos = pos * drawableScale + drawablePos - cameraPos;
	finalPos = rotYinv * rotXinv * finalPos;
	finalPos.x *= screenRatio * 2.0;
	// opengl has the y axis pointing up, vulkan down
	finalPos.y *= 2.0;
	gl_Position = vec4(finalPos.xy, 0.01, finalPos.z);
}
};
enum string rasterFragmentSource = q{#version 300 es
precision highp float;

in vec3 normalOut;
flat in vec3 colorOut;
out vec4 o_color;

void main() {
	vec3 object = colorOut * (0.25 * -dot(normalize(vec3(1, -1, 1)), normalOut) + 0.75);
	o_color = vec4(object, 1.0);
}
};

enum string textVertexSource = q{#version 300 es
in vec2 pos;
in vec2 uv;
out vec2 uvout;

void main() {
	uvout = uv;
	// opengl has the y axis pointing up, vulkan down
	gl_Position = vec4(pos.x, -pos.y, 1.0, 1.0);
}
};
enum string textFragmentSource = q{#version 300 es
precision highp float;

in vec2 uvout;
out vec4 o_color;
uniform sampler2D texelBuffer;

void main() {
	vec4 texel = texelFetch(texelBuffer, ivec2(uvout.x, uvout.y), 0);
	o_color = vec4(0.3 * texel.rgb, texel.a);
}
};

struct TestApp {
	void initialize() {
		initKeys();
		initWebGl();

		char[32] fval;
		timeCounter = dynEcs.add().entityId;
		dynEcs.addComponent!Text(timeCounter);
		dynEcs.getComponent!Text(timeCounter).text = String(formatFloat(fval[], 0f));
		dynEcs.getComponent!Text(timeCounter).x = -1;
		dynEcs.getComponent!Text(timeCounter).y = -1;
		dynEcs.getComponent!Text(timeCounter).scale = 1;
		pos[0] = -2.0;
		pos[1] = 2.0;
		pos[2] = -10.0;
		rot[0] = 0.0;
		rot[1] = 0.0;

		enum string cubeCode = import("cube.wobj");
		enum string sphereCode = import("sphere.wobj");
		enum string objCode = import("wand2.wobj");
		cubeModel = models.add().add!WavefrontModel(cubeCode).entityId;
		sphereModel = models.add().add!WavefrontModel(sphereCode).add!ProceduralModel(0, array(-1.0f, -1.0f, -1.0f), array(1.0f, 1.0f, 1.0f)).entityId;
		objModel = models.add().add!WavefrontModel(objCode).entityId;

		updateModels();

		Drawable drawable;
		drawable.pos = Tensor!(float, 3)(0, -5, -7);
		drawable.dpos = Tensor!(float, 3)(0, 0, 0);
		drawable.scale = Tensor!(float, 3)(5, 5, 5);
		drawable.rot = Tensor!(float, 3)(0, 0, 0);
		drawable.rgb = Tensor!(float, 3)(0.9, 0.8, 0.6);
		drawable.modelId = cast(uint)cubeModel;

		Drawable drawable2;
		drawable2.pos = Tensor!(float, 3)(0, 0, 14);
		drawable2.dpos = Tensor!(float, 3)(0, 0, 0);
		drawable2.scale = Tensor!(float, 3)(5, 5, 4);
		drawable2.rot = Tensor!(float, 3)(0, 0, 0);
		drawable2.rgb = Tensor!(float, 3)(1.0, 0.7, 0.7);
		drawable2.modelId = cast(uint)cubeModel;

		Drawable drawable3;
		drawable3.pos = Tensor!(float, 3)(0, -1.5, 10);
		drawable3.dpos = Tensor!(float, 3)(0, 0, 0);
		drawable3.scale = Tensor!(float, 3)(1, 1, 1);
		drawable3.rot = Tensor!(float, 3)(0, 0, 0);
		drawable3.rgb = Tensor!(float, 3)(1.0, 1.0, 1.0);
		drawable3.modelId = cast(uint)objModel;

		objects.add().add!Drawable(drawable);
		objects.add().add!Drawable(drawable2);
		objects.add().add!Drawable(drawable3);

		random.seed(42);
		timer.update();
	}
	void receive(MouseButtonEvent event) {
		writeln("event");
		if (event.action == MouseButtonAction.press) {
			char[64] fval;
			if (event.button == MouseButton.right) {
				char[] number = formatFloat(fval[], passedTime);
				char[96] message;
				enum string prefix = "Die Zeit ist:\n";
				foreach (i, c; prefix) {
					message[i] = c;
				}
				foreach (i, c; number) {
					message[prefix.length + i] = c;
				}
				dynEcs.getComponent!Text(timeCounter).text = String(message[0 .. prefix.length + number.length]);
				dynEcs.getComponent!Text(timeCounter).x = -1;
				dynEcs.getComponent!Text(timeCounter).y = -1;
				dynEcs.getComponent!Text(timeCounter).scale = 1;

				Drawable drawable;
				drawable.pos = Tensor!(float, 3)(2.0 * sin(passedTime), 1, 2.0 * cos(passedTime));
				drawable.dpos = Tensor!(float, 3)(0, 0, 0);
				drawable.scale = Tensor!(float, 3)(1, 1, 1);
				drawable.rot = Tensor!(float, 3)(0, 0, 0);
				drawable.rgb = Tensor!(float, 3)(0.0, 1.0, 1.0);
				drawable.modelId = cast(uint)sphereModel;
				objects.add().add!Drawable(drawable);
			} else {
				Tensor!(float, 3) rgb;
				rgb[0] = uniformRand(sampleLocationRange[0], sampleLocationRange[1]);
				rgb[1] = uniformRand(sampleLocationRange[0], sampleLocationRange[1]);
				rgb[2] = uniformRand(sampleLocationRange[0], sampleLocationRange[1]);

				Drawable drawable;
				drawable.pos = Tensor!(float, 3)(pos[0], pos[1], pos[2]);
				drawable.dpos = Tensor!(float, 3)(0, 0, 0);
				drawable.scale = Tensor!(float, 3)(1, 1, 1);
				drawable.rot = Tensor!(float, 3)(0, 0, 0);
				drawable.rgb = Tensor!(float, 3)(rgb[0], rgb[1], rgb[2]);
				drawable.modelId = cast(uint)sphereModel;
				objects.add().add!Drawable(drawable);
			}
		}
	}
	void initKeys() {
		for (int i = 0; i < Key.count; i++) {
			registerKey(i, keyCodes[i]);
		}
	}
	void initWebGl() {
		glInit(1280, 720);

		rasterizer.program = ShaderProgram(rasterVertexSource, rasterFragmentSource);
		rasterizer.posAttribute = rasterizer.program.attribute("pos");
		rasterizer.normalAttribute = rasterizer.program.attribute("normal");
		rasterizer.drawablesUniform = rasterizer.program.uniform("drawables");
		rasterizer.drawableIndexUniform = rasterizer.program.uniform("drawableIndex");
		rasterizer.cameraPosUniform = rasterizer.program.uniform("cameraPos");
		rasterizer.cameraRotXUniform = rasterizer.program.uniform("cameraRotX");
		rasterizer.cameraRotYUniform = rasterizer.program.uniform("cameraRotY");
		rasterizer.screenRatioUniform = rasterizer.program.uniform("screenRatio");

		gui.program = ShaderProgram(textVertexSource, textFragmentSource);
		gui.posAttribute = gui.program.attribute("pos");
		gui.uvAttribute = gui.program.attribute("uv");
		gui.textureUniform = gui.program.uniform("texelBuffer");

		uploadVertexData();
		drawables.initialize();
	}
	void uploadVertexData() {
		enum string fontfile = import("free_pixel_regular_16test.xml");
		font = AsciiBitfont(fontfile);
		enum string pngData = import("free_pixel_regular_16test.PNG");
		fontTexture = Texture.create();
		fontTexture.loadImage(pngData);
	}
	void updateModels() {
		foreach (id; models.getAddUpdateList!WavefrontModel()) {
			auto entity = models.getEntity(id);
			entity.add!RasterizedModel();
			bool isSmooth = entity.get!WavefrontModel().isSmooth;
			float[] vertices = entity.get!WavefrontModel().vertices;
			uint[] vertexIndices = entity.get!WavefrontModel().indicesVertices;
			float[] normals = entity.get!WavefrontModel().normals;
			uint[] normalIndices = entity.get!WavefrontModel().indicesNormals;
			RasterizedModel* model = &entity.get!RasterizedModel();
			model.isSmooth = isSmooth;
			model.vertexBuffer = VertexBuffer(rasterizer.posAttribute, 3);
			model.normalBuffer = VertexBuffer(rasterizer.normalAttribute, 3);
			if (isSmooth) {
				Vector!float normalsOrdered = Vector!float(vertices.length);
				foreach (i, e; normalIndices) {
					normalsOrdered[vertexIndices[i] * 3] = normals[e * 3];
					normalsOrdered[vertexIndices[i] * 3 + 1] = normals[e * 3 + 1];
					normalsOrdered[vertexIndices[i] * 3 + 2] = normals[e * 3 + 2];
				}
				model.vertexCount = cast(uint)vertices.length / 3;
				model.indexCount = cast(uint)vertexIndices.length;

				model.vertexBuffer.upload(vertices);
				model.normalBuffer.upload(normalsOrdered.t);
				model.vertexIndexBuffer = IndexBuffer(vertexIndices);
			} else {
				uint verticesLength = cast(uint)(3 * vertexIndices.length);
				Vector!float verticesOrdered = Vector!float(verticesLength);
				Vector!float normalsOrdered = Vector!float(verticesLength);
				for (uint j = 0; j < vertexIndices.length; j++) {
					verticesOrdered[3 * j] = vertices[3 * vertexIndices[j]];
					verticesOrdered[3 * j + 1] = vertices[3 * vertexIndices[j] + 1];
					verticesOrdered[3 * j + 2] = vertices[3 * vertexIndices[j] + 2];
					normalsOrdered[3 * j] = normals[3 * normalIndices[j]];
					normalsOrdered[3 * j + 1] = normals[3 * normalIndices[j] + 1];
					normalsOrdered[3 * j + 2] = normals[3 * normalIndices[j] + 2];
				}
				model.vertexCount = cast(uint)vertexIndices.length;
				model.indexCount = cast(uint)vertexIndices.length;

				model.vertexBuffer.upload(verticesOrdered.t);
				model.normalBuffer.upload(normalsOrdered.t);
			}
		}
		models.clearAddUpdateList!WavefrontModel();
	}
	// called once per frame by the browser
	void update() {
		auto dt = timer.update();
		if (dt > 0.1) dt = 0.1; // first frame / tab was in the background
		passedTime += dt;

		oldPos[0] = pos[0];
		oldPos[1] = pos[1];
		oldPos[2] = pos[2];
		oldRot[0] = rot[0];
		oldRot[1] = rot[1];
		if (getKey(Key.w)) {
			pos[2] += 2.0 * dt * cos(rot[1]);
			pos[0] += -2.0 * dt * sin(rot[1]);
		}
		if (getKey(Key.s)) {
			pos[2] += -2.0 * dt * cos(rot[1]);
			pos[0] += 2.0 * dt * sin(rot[1]);
		}
		if (getKey(Key.a)) {
			pos[2] += -2.0 * dt * sin(rot[1]);
			pos[0] += -2.0 * dt * cos(rot[1]);
		}
		if (getKey(Key.d)) {
			pos[2] += 2.0 * dt * sin(rot[1]);
			pos[0] += 2.0 * dt * cos(rot[1]);
		}
		if (getKey(Key.space)) {
			pos[1] += 2.0 * dt;
		}
		if (getKey(Key.leftControl)) {
			pos[1] += -2.0 * dt;
		}

		if (getKey(Key.right)) {
			rot[1] += -2.0 * dt;
		}
		if (getKey(Key.left)) {
			rot[1] += 2.0 * dt;
		}
		if (getKey(Key.down)) {
			rot[0] += 2.0 * dt;
		}
		if (getKey(Key.up)) {
			rot[0] += -2.0 * dt;
		}

		if (objects.getComponentEntityIds!Drawable().length >= 4) {
			auto entity = objects.getEntity(objects.getComponentEntityIds!Drawable()[3]);
			// nachher noch umstellen dass shader dt bekommt
			entity.get!Drawable().dpos[0] = (sin(passedTime) - entity.get!Drawable().pos[0]);
			entity.get!Drawable().pos[0] = sin(passedTime);
		}

		foreach (id; dynEcs.getGeneralUpdateList!Text()) {
			Text text = dynEcs.getForced!Text(id);
			dynEcs.removeComponent!Text(id);
			if (dynEcs.getEntity(id).has!(GpuLocal!VertexBuffer)) {
				dynEcs.getComponent!(GpuLocal!VertexBuffer)(id).free();
				dynEcs.removeComponent!(GpuLocal!VertexBuffer)(id);
			}
			dynEcs.addComponent!Text(id, text);
		}
		foreach (i; dynEcs.getAddUpdateList!Text()) {
			auto textRef = dynEcs.getComponent!Text(i);
			auto vertPos = font.createText(cast(string)textRef.text, textRef.x, textRef.y, textRef.scale);
			dynEcs.addComponent!(GpuLocal!VertexBuffer)(i);
			auto gpuBuffer = &dynEcs.getComponent!(GpuLocal!VertexBuffer)(i);
			// x, y, u, v per vertex
			gpuBuffer.resource = VertexBuffer(gui.posAttribute, 2);
			gpuBuffer.resource.stride = 4;
			gpuBuffer.resource.upload(vertPos.t[0 .. 24 * textRef.text.length]);
		}
		dynEcs.clearAddUpdateList!Text();
		dynEcs.clearGeneralUpdateList!Text();

		if (objects.getAddUpdateList!Drawable().length > 0 || objects.getRemoveUpdateList!Drawable().length > 0 || objects.getGeneralUpdateList!Drawable().length > 0) {
			drawables.update2(objects, false);
		}
		objects.clearAddUpdateList!Drawable();
		objects.clearGeneralUpdateList!Drawable();
		objects.clearRemoveUpdateList!Drawable();

		render();
	}
	void render() {
		int width = glGetWidth();
		int height = glGetHeight();
		glViewport(0, 0, width, height);
		glClearColor(1, 1, 1, 1);
		// the depth is larger the closer a fragment is
		glClearDepth(0);
		glDepthMode(DepthMode.greaterEqual);
		glCullMode(CullMode.front);
		glBlend(0);
		glClear();

		rasterizer.program.use();
		drawables.texture.bind(0);
		glUniform1i(rasterizer.drawablesUniform, 0);
		glUniform3f(rasterizer.cameraPosUniform, pos[0], pos[1], pos[2]);
		glUniform1f(rasterizer.cameraRotXUniform, rot[1]);
		glUniform1f(rasterizer.cameraRotYUniform, rot[0]);
		glUniform1f(rasterizer.screenRatioUniform, cast(float)height / cast(float)width);
		foreach (i; objects.getComponentEntityIds!Drawable()) {
			RasterizedModel* model = &models.getEntity(cast(size_t)objects.getForced!Drawable(i).modelId).get!RasterizedModel();
			glUniform1i(rasterizer.drawableIndexUniform, cast(int)objects.getForced!(ShaderListIndex!Drawable)(i).index);
			model.vertexBuffer.bind();
			model.normalBuffer.bind();
			if (model.isSmooth) {
				model.vertexIndexBuffer.bind();
				model.vertexIndexBuffer.draw();
			} else {
				model.vertexBuffer.draw();
			}
		}

		// gui
		glDepthMode(DepthMode.off);
		glCullMode(CullMode.none);
		glBlend(1);
		gui.program.use();
		fontTexture.bind(0);
		glUniform1i(gui.textureUniform, 0);
		foreach (i; dynEcs.getComponentEntityIds!Text()) {
			auto gpuBuffer = &dynEcs.getComponent!(GpuLocal!VertexBuffer)(i);
			gpuBuffer.resource.bind();
			// uv follows the position in the same buffer
			glEnableVertexAttribArray(gui.uvAttribute);
			glVertexAttribPointerInterleaved(gui.uvAttribute, 2, 4, 2);
			gpuBuffer.resource.draw();
		}
	}

	Timer timer;
	float passedTime = 0;
	float[3] pos;
	float[2] rot;
	float[3] oldPos;
	float[2] oldRot;

	Texture fontTexture;
	alias PartialVec(T) = PartialVector!(T, 100);
	AsciiBitfont font;
	DynamicECS!(
		PartialVec,
		TypeSeqStruct!(
			GpuLocal!VertexBuffer,
			Text,
			Dummy,
		),
		TypeSeqStruct!(Text), // general
		// empty lists do not compile for 32 bit, so there is a dummy entry
		TypeSeqStruct!(TypeSeqStruct!(Dummy, "x")),
		TypeSeqStruct!(),
		TypeSeqStruct!(),
		TypeSeqStruct!(Text), // add
		TypeSeqStruct!(), // remove
		TypeSeqStruct!(),
		ECSConfig(true, true)
	) dynEcs;
	size_t timeCounter;

	struct RasterizerPackage {
		ShaderProgram program;
		int posAttribute, normalAttribute;
		int drawablesUniform, drawableIndexUniform;
		int cameraPosUniform, cameraRotXUniform, cameraRotYUniform, screenRatioUniform;
	}
	RasterizerPackage rasterizer;
	struct GuiPackage {
		ShaderProgram program;
		int posAttribute, uvAttribute;
		int textureUniform;
	}
	GuiPackage gui;

	DynamicECS!(
		Vector,
		TypeSeqStruct!(
			WavefrontModel,
			ProceduralModel,
			RasterizedModel,
			Dummy,
		),
		TypeSeqStruct!(ProceduralModel), // general
		TypeSeqStruct!(TypeSeqStruct!(Dummy, "x")),
		TypeSeqStruct!(),
		TypeSeqStruct!(),
		TypeSeqStruct!(WavefrontModel), // add
		TypeSeqStruct!(), // remove
		TypeSeqStruct!(),
		ECSConfig(false, false)
	) models;

	DynamicECS!(
		PartialVec,
		TypeSeqStruct!(
			Drawable,
			ShaderListIndex!Drawable,
			Dummy,
		),
		TypeSeqStruct!(Drawable, ShaderListIndex!Drawable), // general
		TypeSeqStruct!(TypeSeqStruct!(Dummy, "x")),
		TypeSeqStruct!(),
		TypeSeqStruct!(),
		TypeSeqStruct!(Drawable), // add
		TypeSeqStruct!(Drawable, ShaderListIndex!Drawable), // remove
		TypeSeqStruct!(),
		ECSConfig(true, true)
	) objects;
	ShaderList!Drawable drawables;

	size_t cubeModel;
	size_t sphereModel;
	size_t objModel;

	// range of the sample locations of the vulkan device, used for random colors
	float[2] sampleLocationRange = [0.0f, 0.9375f];
}

struct ProceduralModel {
	uint id;
	float[3] min;
	float[3] max;
}

struct RasterizedModel {
	bool isSmooth;
	VertexBuffer vertexBuffer;
	IndexBuffer vertexIndexBuffer;
	VertexBuffer normalBuffer;
	uint vertexCount;
	uint indexCount;
}

// layout has to match the 4 texels per drawable the vertex shader reads
struct Drawable {
	Tensor!(float, 3) pos;
	Tensor!(float, 3) dpos;
	Tensor!(float, 3) scale;
	Tensor!(float, 3) rot;
	Tensor!(float, 3) rgb;
	uint modelId;
}

struct Text {
	String text;
	float x, y;
	float scale;
}

// only there so that the empty update lists of the ecs have an entry
struct Dummy {
	int x;
}

struct GpuLocal(Resource) {
	Resource resource;
	alias resource this;
}

TestApp app;

export extern(C) void frame() {
	app.update();
}

// action: 0 = release, 1 = press
export extern(C) void mouseButton(int button, int action) {
	app.receive(MouseButtonEvent(cast(MouseButton)button, cast(MouseButtonAction)action));
}

void main() {
	app.initialize();
	// the browser has to regain control between frames, so the loop is driven by
	// requestAnimationFrame calling frame() instead of a blocking while(true)
	startLoop();
}
