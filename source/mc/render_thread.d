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
import mc.lights : Light;
public import mc.list;
import mc.threads;
import mc.vmath;
import core.stdc.string : memcpy;

// the number of a mesh, 0: none
alias MeshHandle = uint;

// parts of the path tracer that can be turned off to see what they do, the same bits as in shaders/frame.glsl
enum PathFeature : uint {
	lamps = 1, // aims at lamps
	temporalReuse = 2, // good lamp samples are kept for the next frames
	spatialReuse = 4, // and given to the neighbours
	cache = 8, // paths end in the radiance cache
	gradients = 16, // the history reacts to changes of the light
	blueNoise = 32,
	meanVariance = 64, // the filter knows how much the average still varies
}
enum uint defaultFeatures = PathFeature.lamps | PathFeature.cache | PathFeature.gradients | PathFeature.blueNoise | PathFeature.meanVariance;

// The path tracer without tricks, averaged over many frames, to compare with. The camera has to stand still
struct Reference {
	uint samples; // paths per pixel, 0: off
	uint bounces = 3;
	bool byChance; // does not aim at lamps
	char[200] file = 0; // where the picture is saved when it is finished
}

// Something whose vertices are made again for every frame, with a number by which it is found in the last one
struct MovingRange {
	uint id;
	uint first, count; // vertices
}
enum MovingKind : uint { player, entity, particle }
uint movingId(MovingKind kind, uint number) {
	return kind << 30 | (number & 0x3fffffff);
}

// something that is drawn with a mesh that never changes
struct Model {
	uint id;
	MeshHandle mesh;
	float[4][3] place; // rows of a matrix
	uint light; // sky and block light, 16 bits each
	bool hurt;
}

// what the player can choose
struct RenderSettings {
	bool pathTracing;
	uint features = defaultFeatures; // of the path tracer
	Reference reference;
	bool antiAliasing = true;
	uint textures = 1; // 0: 8 x 8, 1: 16 x 16, 2: 128 x 128 texels per block
	float scale = 1; // resolution of the scene, 1: that of the window
	uint debugView; // of the path tracer, see debug_view.d. 0: off
	float debugBrightness = 1; // factor for the views that show light
}

struct Frame {
	int width, height; // of the window
	RenderSettings settings;
	Camera camera;
	Vec3 sun;
	float time = 0;
	bool resetHistory; // nothing of the frames before can be used
	char[200] capture = 0; // save the scene as this file
	float fogEnd = 100; // rasterizer: blocks at which the distance fog is complete
	List!MeshHandle opaque, water; // visible
	List!MeshHandle around; // everything near, also outside of the view, for shadows and rays
	List!Vertex creatures; // models that change in every frame
	List!MovingRange ranges; // which vertices of them belong together
	List!Model models; // minecarts, things that lie around
	List!Vertex held; // what the player holds in the hand
	List!HudVertex hud;
	float[CpuPart.count] cpu = 0; // the times of the game thread
	private ulong jobEnd; // the jobs before this one belong to this frame or earlier ones
}

private struct MeshJob {
	MeshHandle handle;
	Vertex* vertices; // null: remove the mesh
	uint count;
	Light* lamps;
	uint lampCount;
	bool isChunk, blocksChanged;
	int cx, cz;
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
		foreach (ref j; jobs.items[0 .. jobs.count]) discard(j);
		jobs.clear();
		mutex.dispose();
		published.dispose();
		taken.dispose();
		initialized = false;
	}

	private static void discard(ref MeshJob j) {
		if (j.vertices !is null) free(j.vertices);
		if (j.lamps !is null) free(j.lamps);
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
			if (frames[waiting].capture[0] != 0) f.capture = frames[waiting].capture;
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

	// the blocks of a chunk and what glows there
	MeshHandle createChunk(const(Vertex)[] vertices, const(Light)[] lamps, int cx, int cz, bool blocksChanged) {
		MeshJob job;
		job.isChunk = true;
		job.blocksChanged = blocksChanged;
		job.cx = cx;
		job.cz = cz;
		if (lamps.length > 0) {
			job.lamps = cast(Light*) malloc(lamps.length * Light.sizeof);
			memcpy(job.lamps, lamps.ptr, lamps.length * Light.sizeof);
			job.lampCount = cast(uint) lamps.length;
		}
		return createMesh(vertices, job);
	}

	MeshHandle createMesh(const(Vertex)[] vertices) {
		return createMesh(vertices, MeshJob());
	}

	private MeshHandle createMesh(const(Vertex)[] vertices, MeshJob job) {
		if (vertices.length == 0) {
			discard(job);
			return 0;
		}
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
		addJob(MeshJob(handle));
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
			// First wait for the gpu and the screen and only then take the frame, so that it is as new as possible
			renderer.waitForGpu();
			cpu[CpuPart.gpu] += watch.lap();
			bool ready = renderer.acquire();
			cpu[CpuPart.image] += watch.lap();
			if (!ready && !renderer.needsResize) continue;
			Frame* f = take();
			if (f is null) break;
			cpu[CpuPart.scenewait] += watch.lap();
			foreach (ref j; work.items[0 .. work.count]) {
				if (j.vertices is null) {
					renderer.destroyMesh(j.handle);
					continue;
				}
				renderer.createMesh(j.handle, j.vertices[0 .. j.count]);
				if (j.isChunk) renderer.chunkChanged(j.handle, j.lamps[0 .. j.lampCount], j.cx, j.cz, j.blocksChanged);
				discard(j);
			}
			uint uploads = cast(uint) work.count;
			work.clear();
			cpu[CpuPart.upload] += watch.lap();
			if (!renderer.prepare(*f)) continue;
			renderer.submit();
			cpu[CpuPart.record] += watch.lap();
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
