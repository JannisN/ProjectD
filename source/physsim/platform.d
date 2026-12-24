module physsim.platform;

// Functions of index.html, in addition to the ones of wasm/gl.d.

extern(C) void startLoop();
extern(C) double preciseTime(); // seconds
extern(C) void registerKey(int id, string code);
extern(C) int keyDown(int id);

extern(C) void uiAddScene(int index, string name, string group, string hint);
extern(C) void uiScene(int index);
extern(C) void uiStats(int bodies, int contacts, int tetrahedra, int waterParticles, float solverMs, float waterMs, float drawMs, float speed);

// ---- webgl ----
extern(C) int glCreateVertexArray();
extern(C) void glBindVertexArray(int array);
extern(C) void glVertexAttribDivisor(int location, int divisor);
extern(C) void glDrawInstanced(int first, int count, int instances);
extern(C) void glDrawPoints(int count);

// Targets have a color and a depth texture. With samples > 1 they can only be drawn to and resolved.
enum Format { none, rgba16f, r32f }
extern(C) int glCreateTarget(int width, int height, int format, int depth, int samples);
extern(C) void glDeleteTarget(int target);
extern(C) int glTargetTexture(int target, int depth); // depth = 1: the depth texture
extern(C) void glBindTarget(int target); // 0 = canvas
extern(C) void glResolveTarget(int from, int to, int width, int height);
extern(C) int glCreateShadowTarget(int size); // its depth texture is a sampler2DShadow
