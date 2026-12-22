module wasm.gl;

import utils;
import functions;

// Thin wrapper over the WebGL2 functions provided by index.html.
// GL objects live in JS; D only holds integer handles.

extern(C) void glInit(int width, int height);
extern(C) int glCreateProgram(string vertexSource, string fragmentSource);
extern(C) void glUseProgram(int program);
extern(C) int glGetAttribLocation(int program, string name);
extern(C) int glGetUniformLocation(int program, string name);
extern(C) void glUniformMatrix4fv(int location, float[] matrix);
extern(C) int glCreateBuffer();
extern(C) void glBindBuffer(int buffer);
extern(C) void glBufferData(float[] data);
extern(C) void glDeleteBuffer(int buffer);
extern(C) void glEnableVertexAttribArray(int location);
extern(C) void glVertexAttribPointer(int location, int size);
extern(C) void glClearColor(float r, float g, float b, float a);
extern(C) void glClear();
extern(C) void glDrawTriangles(int first, int count);
extern(C) int glGetWidth();
extern(C) int glGetHeight();
extern(C) void glViewport(int x, int y, int width, int height);
extern(C) void glDepthMode(int mode);
extern(C) void glCullMode(int mode);
extern(C) void glBlend(int on);
extern(C) void glClearDepth(float depth);
extern(C) void glUniform1i(int location, int value);
extern(C) void glUniform1f(int location, float value);
extern(C) void glUniform2f(int location, float x, float y);
extern(C) void glUniform3f(int location, float x, float y, float z);
extern(C) int glCreateTexture();
extern(C) void glBindTexture(int unit, int texture);
extern(C) void glTextureFromImage(int texture, ubyte[] encodedImage);
extern(C) void glTextureAllocFloat(int texture, int width, int height);
extern(C) void glTextureUpdateFloat(int texture, int x, int y, int width, int height, float[] data);
extern(C) void glVertexAttribPointerInterleaved(int location, int size, int stride, int offset);
extern(C) void glBindIndexBuffer(int buffer);
extern(C) void glIndexBufferData(uint[] data);
extern(C) void glDrawIndexed(int count);

enum DepthMode { off, greaterEqual }
enum CullMode { none, front, back }

struct ShaderProgram {
	int handle;
	this(string vertexSource, string fragmentSource) {
		handle = glCreateProgram(vertexSource, fragmentSource);
	}
	void use() {
		glUseProgram(handle);
	}
	int attribute(string name) {
		return glGetAttribLocation(handle, name);
	}
	int uniform(string name) {
		return glGetUniformLocation(handle, name);
	}
}

// vertex data stays in D, the GPU copy is owned by the JS side
struct VertexBuffer {
	int handle;
	int attribute; // attribute location the buffer feeds
	int components; // floats per vertex
	int vertexCount;
	// for interleaved buffers: floats between the start of two vertices (0 = tightly packed) and floats before the attribute in a vertex
	int stride;
	int offset;

	this(int attribute, int components) {
		this.handle = glCreateBuffer();
		this.attribute = attribute;
		this.components = components;
	}
	// uploads (replaces) the buffer contents
	void upload(float[] data) {
		vertexCount = cast(int)(data.length / (stride == 0 ? components : stride));
		glBindBuffer(handle);
		glBufferData(data);
	}
	// binds the buffer to its attribute
	void bind() {
		glBindBuffer(handle);
		glEnableVertexAttribArray(attribute);
		if (stride == 0) {
			glVertexAttribPointer(attribute, components);
		} else {
			glVertexAttribPointerInterleaved(attribute, components, stride, offset);
		}
	}
	// bind() every buffer feeding the shader first, then draw once
	void draw() {
		glDrawTriangles(0, vertexCount);
	}
	void free() {
		glDeleteBuffer(handle);
		handle = 0;
	}
}

// buffer of vertex indices
struct IndexBuffer {
	int handle;
	int indexCount;
	this(uint[] indices) {
		handle = glCreateBuffer();
		indexCount = cast(int)indices.length;
		glBindIndexBuffer(handle);
		glIndexBufferData(indices);
	}
	void bind() {
		glBindIndexBuffer(handle);
	}
	void draw() {
		glDrawIndexed(indexCount);
	}
	void free() {
		glDeleteBuffer(handle);
		handle = 0;
	}
}

// texture, the pixels are read in the shader with texelFetch (no filtering)
struct Texture {
	int handle;
	static Texture create() {
		Texture t;
		t.handle = glCreateTexture();
		return t;
	}
	// png etc., decoded by the browser, the texture stays empty until the decoding is finished
	void loadImage(string encoded) {
		glTextureFromImage(handle, cast(ubyte[])encoded);
	}
	void allocFloat(int width, int height) {
		glTextureAllocFloat(handle, width, height);
	}
	void updateFloat(int x, int y, int width, int height, float[] data) {
		glTextureUpdateFloat(handle, x, y, width, height, data);
	}
	void bind(int unit) {
		glBindTexture(unit, handle);
	}
}

// Component of an entity that is part of a ShaderList, index of the element in the list
struct ShaderListIndex(T) {
	uint index;
}

// webgl replacement for ShaderList in vulkan_tools.d: the elements are kept in a float texture
// (webgl has no storage buffers), the shader reads element i with texelFetch.
// T is made of floats (and uints, which are converted to floats), its size has to be a multiple of 16 bytes.
// The ecs lists are used the same way as in vulkan_tools.d.
struct ShaderList(T) {
	enum size_t floatsPerElement = T.sizeof / float.sizeof;
	enum int texelsPerElement = cast(int)(T.sizeof / (4 * float.sizeof));
	static assert(T.sizeof % (4 * float.sizeof) == 0, "size of T has to be a multiple of 16 bytes");
	enum int elementsPerRow = 256;
	enum int width = elementsPerRow * texelsPerElement;
	enum int maxRows = 16;
	enum int maxLength = elementsPerRow * maxRows;

	uint length;
	Texture texture;
	Vector!float cpuData; // mirror of the texture content
	Vector!size_t entities;
	// rows that changed since the last upload
	int firstDirtyRow = int.max;
	int lastDirtyRow = -1;

	void initialize() {
		texture = Texture.create();
		texture.allocFloat(width, maxRows);
		cpuData = Vector!float(floatsPerElement * maxLength);
		entities = Vector!size_t(maxLength);
	}
	private void markDirty(size_t index) {
		int row = cast(int)(index / elementsPerRow);
		if (row < firstDirtyRow) firstDirtyRow = row;
		if (row > lastDirtyRow) lastDirtyRow = row;
	}
	private void set(size_t index, ref T value) {
		assert(index < maxLength, "ShaderList is full");
		memcpy(cast(void*)&cpuData[index * floatsPerElement], cast(void*)&value, T.sizeof);
		markDirty(index);
	}
	private void copyElement(size_t to, size_t from) {
		memcpy(cast(void*)&cpuData[to * floatsPerElement], cast(void*)&cpuData[from * floatsPerElement], T.sizeof);
		markDirty(to);
	}
	// uploads the changed rows
	private void upload() {
		if (lastDirtyRow < firstDirtyRow) return;
		int rows = lastDirtyRow - firstDirtyRow + 1;
		texture.updateFloat(0, firstDirtyRow, width, rows, cpuData[firstDirtyRow * elementsPerRow * floatsPerElement .. (firstDirtyRow + rows) * elementsPerRow * floatsPerElement]);
		firstDirtyRow = int.max;
		lastDirtyRow = -1;
	}
	void update2(Ecs)(ref Ecs ecs, bool clearLists = true) {
		static if (ecs.hasRemoveUpdateList!T()) {
			foreach (id; ecs.getRemoveIdsList!T()) {
				if (ecs.entityHas!(ShaderListIndex!T)(id)) {
					ecs.removeComponent!(ShaderListIndex!T)(id);
				}
			}
		}
		static if (ecs.hasRemoveUpdateList!(ShaderListIndex!T)()) {
			foreach (e; ecs.getRemoveUpdateList!(ShaderListIndex!T)()) {
				uint shaderListIndex = e.index;
				if (shaderListIndex != length - 1) {
					copyElement(shaderListIndex, length - 1);
					entities[shaderListIndex] = entities[length - 1];
					if (ecs.entityHas!(ShaderListIndex!T)(entities[shaderListIndex])) {
						ecs.getComponent!(ShaderListIndex!T)(entities[shaderListIndex]).index = shaderListIndex;
					}
				}
				length--;
			}
		}
		static if (ecs.hasAddUpdateList!T()) {
			foreach (id; ecs.getAddUpdateList!T()) {
				ecs.addComponent!(ShaderListIndex!T)(id, ShaderListIndex!T(length));
				T value = ecs.getForced!T(id);
				set(length, value);
				entities[length] = id;
				length++;
			}
		}
		static if (ecs.hasGeneralUpdateList!T()) {
			foreach (id; ecs.getGeneralUpdateList!T()) {
				uint shaderListIndex = ecs.getComponent!(ShaderListIndex!T)(id).index;
				T value = ecs.getForced!T(id);
				set(shaderListIndex, value);
			}
		}
		upload();
		if (clearLists) {
			static if (ecs.hasAddUpdateList!T()) {
				ecs.clearAddUpdateList!T();
			}
			static if (ecs.hasGeneralUpdateList!T()) {
				ecs.clearGeneralUpdateList!T();
			}
			static if (ecs.hasRemoveUpdateList!T()) {
				ecs.clearRemoveUpdateList!T();
			}
		}
		static if (ecs.hasRemoveUpdateList!(ShaderListIndex!T)()) {
			ecs.clearRemoveUpdateList!(ShaderListIndex!T)();
		}
	}
}
