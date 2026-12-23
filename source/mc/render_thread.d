module mc.render_thread;

// Everything that talks to the gpu runs in its own thread, so that input, network and physics go on while a frame is
// drawn, and the other way round. The two threads share nothing but what is in this file:
//  - the game thread fills a Frame, a complete description of what has to be drawn, and publishes it
//  - meshes are handed over as jobs. The game thread only knows their numbers
//
// There are three frames: one is being filled, one waits, one is being drawn. A new frame replaces the waiting
// one if that has not been taken yet, so nobody waits for the other thread longer than for a few assignments.
// Glfw is only used by the game thread, which has to be the first thread of the program.

import functions;
import utils;
import mc.mesh;
import mc.hud : HudVertex;
import mc.perf;
import mc.renderer;
import mc.threads;
import mc.vmath;
import core.stdc.string : memcpy;

// the number of a mesh, 0: none
alias MeshHandle = uint;

// a list that keeps its memory
struct List(T) {
	Vector!T items;
	size_t count;

	void clear() {
		count = 0;
	}
	void add(T t) {
		if (count >= items.length) items.resize(count * 2 + 64);
		items[count++] = t;
	}
	void set(const(T)[] from) {
		if (items.length < from.length) items.resize(from.length + from.length / 2);
		if (from.length > 0) memcpy(items.ptr, from.ptr, from.length * T.sizeof);
		count = from.length;
	}
	const(T)[] slice() const {
		return count == 0 ? null : items.t[0 .. count];
	}
}

// what the player can choose
struct RenderSettings {
	bool pathTracing;
	bool antiAliasing = true;
	uint textures = 1; // 0: 8 x 8, 1: 16 x 16, 2: 128 x 128 texels per block
	float scale = 1; // resolution of the scene, 1: that of the window
}

struct Frame {
	int width, height; // of the window
	RenderSettings settings;
	Camera camera;
	Vec3 sun;
	float time = 0;
	bool resetHistory; // nothing of the frames before can be used
	uint maxHistory = 64; // how many frames the path tracer averages
	float fogEnd = 100; // rasterizer: blocks at which the distance fog is complete
	List!MeshHandle opaque, water; // visible
	List!MeshHandle shadows; // rasterizer: everything that casts shadows, also outside of the view
	List!Vertex creatures; // models that change in every frame
	List!Vertex held; // what the player holds in the hand
	List!HudVertex hud;
	float[CpuPart.count] cpu = 0; // the times of the game thread
	private ulong jobEnd; // the jobs before this one belong to this frame or earlier ones
}

private struct MeshJob {
	MeshHandle handle;
	Vertex* vertices; // null: remove the mesh
	uint count;
}

struct RenderThread {
	Renderer renderer; // belongs to the render thread while it runs
	private Thread thread;
	private Mutex mutex; // protects everything down to `quit`
	private Frame[3] frames;
	private int waiting = -1; // the published frame that has not been taken yet
	private int drawing = 2;
	private List!MeshJob jobs;
	private ulong jobStart; // number of the first job in the list
	private FramePerf[16] done; // measurements that the game thread has not fetched yet
	private int doneCount;
	private uint framesDrawn;
	private bool quit;
	private Signal published, taken;
	// only used by the game thread
	private int filling = 0;
	private List!MeshHandle freeHandles;
	private MeshHandle nextHandle = 1;
	private bool initialized;
	// only used by the render thread
	private List!MeshJob work;

	@disable this(ref return scope RenderThread rhs);

	~this() {
		stop();
	}

	// the renderer has to be initialized
	bool start() {
		mutex.initialize();
		published.initialize();
		taken.initialize();
		initialized = true;
		return thread.start((void* self) { (cast(RenderThread*) self).loop(); }, &this);
	}

	void stop() {
		if (!initialized) return;
		mutex.lock();
		quit = true;
		mutex.unlock();
		published.set();
		thread.join();
		foreach (ref j; jobs.items[0 .. jobs.count]) {
			if (j.vertices !is null) free(j.vertices);
		}
		jobs.clear();
		mutex.dispose();
		published.dispose();
		taken.dispose();
		initialized = false;
	}

	// ---- game thread ----

	// the next frame to fill, it still has the contents of an older one
	Frame* frame() {
		return &frames[filling];
	}

	void publish() {
		mutex.lock();
		Frame* f = &frames[filling];
		f.jobEnd = jobStart + jobs.count;
		int free = -1;
		if (waiting >= 0) {
			// it is replaced, but what it says must not get lost
			free = waiting;
			if (frames[waiting].resetHistory) f.resetHistory = true;
			foreach (i, v; frames[waiting].cpu) f.cpu[i] += v;
		} else {
			foreach (i; 0 .. 3) {
				if (i != filling && i != drawing) free = i;
			}
		}
		waiting = filling;
		filling = free;
		mutex.unlock();
		published.set();
	}

	// has the last frame been taken, so that a new one is needed
	bool wantsFrame() {
		mutex.lock();
		scope (exit) mutex.unlock();
		return waiting < 0;
	}

	// returns as soon as a frame has been taken, or after that time
	void sleep(double seconds) {
		taken.wait(seconds);
	}

	// meshes that have not been uploaded yet
	size_t backlog() {
		mutex.lock();
		scope (exit) mutex.unlock();
		return jobs.count;
	}

	MeshHandle createMesh(const(Vertex)[] vertices) {
		if (vertices.length == 0) return 0;
		MeshJob job;
		if (freeHandles.count > 0) job.handle = freeHandles.items[--freeHandles.count];
		else job.handle = nextHandle++;
		job.vertices = cast(Vertex*) malloc(vertices.length * Vertex.sizeof);
		memcpy(job.vertices, vertices.ptr, vertices.length * Vertex.sizeof);
		job.count = cast(uint) vertices.length;
		addJob(job);
		return job.handle;
	}

	// the frames that were published before still show it
	void destroyMesh(MeshHandle handle) {
		if (handle == 0) return;
		addJob(MeshJob(handle, null, 0));
		// may be used again right away, the jobs are done in order
		freeHandles.add(handle);
	}

	private void addJob(MeshJob job) {
		mutex.lock();
		jobs.add(job);
		mutex.unlock();
	}

	// hands over the measurements of the frames since the last call, returns how many frames were drawn
	uint fetch(ref Perf perf) {
		FramePerf[16] copy = void;
		mutex.lock();
		int n = doneCount;
		copy[0 .. n] = done[0 .. n];
		doneCount = 0;
		uint drawn = framesDrawn;
		framesDrawn = 0;
		mutex.unlock();
		foreach (ref f; copy[0 .. n]) perf.add(f);
		return drawn;
	}

	// ---- render thread ----

	// the newest frame, null if there is none within a moment
	private Frame* take() {
		mutex.lock();
		while (waiting < 0 && !quit) {
			mutex.unlock();
			published.wait(0.1);
			mutex.lock();
		}
		if (quit) {
			mutex.unlock();
			return null;
		}
		drawing = waiting;
		waiting = -1;
		Frame* f = &frames[drawing];
		// the jobs up to this frame
		size_t n = cast(size_t) (f.jobEnd - jobStart);
		work.set(jobs.slice()[0 .. n]);
		foreach (i; n .. jobs.count) jobs.items[i - n] = jobs.items[i];
		jobs.count -= n;
		jobStart = f.jobEnd;
		mutex.unlock();
		taken.set();
		return f;
	}

	private bool quits() {
		mutex.lock();
		scope (exit) mutex.unlock();
		return quit;
	}

	private void loop() {
		Stopwatch watch, whole;
		watch.start();
		whole.start();
		float[CpuPart.count] cpu = 0;
		while (!quits()) {
			// First wait for the screen and only then take the frame, so that it is as new as possible
			bool ready = renderer.acquire();
			cpu[CpuPart.image] += watch.lap();
			if (!ready && !renderer.needsResize) continue;
			Frame* f = take();
			if (f is null) break;
			cpu[CpuPart.scenewait] += watch.lap();
			foreach (ref j; work.items[0 .. work.count]) {
				if (j.vertices is null) {
					renderer.destroyMesh(j.handle);
				} else {
					renderer.createMesh(j.handle, j.vertices[0 .. j.count]);
					free(j.vertices);
				}
			}
			uint uploads = cast(uint) work.count;
			work.clear();
			cpu[CpuPart.upload] += watch.lap();
			if (!renderer.prepare(*f)) continue;
			cpu[CpuPart.record] += watch.lap();
			renderer.submit();
			cpu[CpuPart.gpu] += watch.lap();
			renderer.present();
			cpu[CpuPart.present] += watch.lap();

			FramePerf p;
			renderer.measured(p);
			p.uploads = uploads;
			p.total = whole.lap();
			p.cpu = cpu;
			foreach (i; 0 .. gameParts) p.cpu[i] = f.cpu[i];
			cpu = 0;
			mutex.lock();
			framesDrawn++;
			if (doneCount < done.length) done[doneCount++] = p;
			mutex.unlock();
		}
	}
}
