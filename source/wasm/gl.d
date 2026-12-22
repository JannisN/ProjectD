module wasm.gl;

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

	this(int attribute, int components) {
		this.handle = glCreateBuffer();
		this.attribute = attribute;
		this.components = components;
	}
	// uploads (replaces) the buffer contents
	void upload(float[] data) {
		vertexCount = cast(int)(data.length / components);
		glBindBuffer(handle);
		glBufferData(data);
	}
	// binds the buffer to its attribute
	void bind() {
		glBindBuffer(handle);
		glEnableVertexAttribArray(attribute);
		glVertexAttribPointer(attribute, components);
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
