module aatest.gl;

// Thin wrapper over the WebGL2 functions provided by index.html.
// GL objects live in JS; D only holds integer handles (0 = none / the canvas).

enum Format { rgba8, srgb8, rgba32f, depth }
enum depthAttachment = -1;

extern(C):
void glInit(int width, int height);
int glCreateProgram(string vertexSource, string fragmentSource);
void glUseProgram(int program);
int glGetUniformLocation(int program, string name);
void glUniform1i(int location, int value);
void glUniform1f(int location, float value);
void glUniform2f(int location, float x, float y);
void glUniform3f(int location, float x, float y, float z);
void glUniformMatrix4fv(int location, float[] matrix);
// interleaved vec3 attributes: corner0, corner1, corner2, color
int glCreateMesh(float[] data);
void glBindMesh(int mesh);
void glDrawTriangles(int first, int count);
void glDrawFullscreen();
int glCreateTexture(Format format, int width, int height);
void glBindTexture(int unit, int texture);
int glCreateRenderbuffer(Format format, int width, int height, int samples);
int glCreateFramebuffer();
void glAttachTexture(int framebuffer, int attachment, int texture);
void glAttachRenderbuffer(int framebuffer, int attachment, int renderbuffer);
void glFinishFramebuffer(int framebuffer, int colorAttachments);
void glBindFramebuffer(int framebuffer);
void glBlitFramebuffer(int source, int destination, int width, int height);
void glViewport(int x, int y, int width, int height);
void glClearColorBuffer(int index, float r, float g, float b, float a);
void glClearDepthBuffer();
void glDepthTest(int on);
void glAdditiveBlend(int on);
// compares the images in the framebuffers with the last one (the reference)
void measureError(int none, int analytic, int msaa, int reference);
