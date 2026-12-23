module mc.perf;

// Measures how long the parts of a frame take, to find out what is slow. F3 shows the result on the screen,
// /perf writes every frame as a line of a table into a file. See documentation/performance.md

import utils;
import core.stdc.stdio : FILE, fopen, fclose, fprintf;
static import functions;

// what the processor does
enum CpuPart {
	// game thread
	network, // messages, moving the entities to where they are now
	game, // input, physics, particles
	meshing, // turning changed chunks into triangles
	scene, // choosing what is visible, models of the creatures, hud
	// render thread
	image, // waits until the screen has an image to draw into
	scenewait, // waits for the game thread
	upload, // copies new chunks to the gpu
	record, // tells the gpu what to do
	gpu, // waits until the gpu has finished the last frame but one
	present,
	count
}
enum int gameParts = CpuPart.scene + 1; // the rest belongs to the render thread
static immutable string[CpuPart.count] cpuNames = ["network", "game", "meshing", "scene", "wait screen", "wait game", "upload", "record", "wait gpu", "present"];

// what the gpu does
enum GpuPass {
	acceleration, shadow, opaque, water, gbuffer, cache, direct, indirect, gradient, temporal, filter, composite, antialiasing, hud, count
}
static immutable string[GpuPass.count] gpuNames = ["accel. structures", "shadow map", "blocks, sky", "water", "g-buffer", "radiance cache", "direct light", "indirect light", "changes", "temporal", "a-trous filter", "composite", "anti aliasing", "hud"];

struct FramePerf {
	float total = 0; // milliseconds since the last frame was finished
	float[CpuPart.count] cpu = 0; // milliseconds
	float[GpuPass.count] gpu = 0;
	float gpuTotal = 0; // from the beginning of the first to the end of the last pass
	bool gpuMeasured; // not every device can
	bool pathTracing;
	uint width, height; // that was rendered
	uint draws, triangles, meshes, uploads, hudTriangles;
	float meshMegabytes = 0;
}

// measures the time between its calls
struct Stopwatch {
	private long last;

	void start() {
		last = functions.ticks();
	}
	// milliseconds since the last call
	float lap() {
		long now = functions.ticks();
		float ms = cast(float) ((now - last) * 1000.0 / functions.ticksPerSecond());
		last = now;
		return ms;
	}
}

enum int perfWindow = 120; // frames that the averages are made of

struct Perf {
	FramePerf[perfWindow] frames; // a ring
	int next, count;
	bool visible;
	private FILE* file;
	private uint written;

	@disable this(ref return scope Perf rhs);
	~this() {
		stopRecording();
	}

	bool recording() const {
		return file !is null;
	}
	uint recorded() const {
		return written;
	}

	void add(ref const FramePerf f) {
		frames[next] = f;
		next = (next + 1) % perfWindow;
		if (count < perfWindow) count++;
		if (file is null) return;
		written++;
		fprintf(file, "%u,%s,%u,%u,%.3f,%.3f", written, f.pathTracing ? "pathtrace".ptr : "raster".ptr, f.width, f.height, f.total, f.gpuTotal);
		foreach (v; f.gpu) fprintf(file, ",%.3f", v);
		foreach (v; f.cpu) fprintf(file, ",%.3f", v);
		fprintf(file, ",%u,%u,%u,%u,%.1f\n", f.draws, f.triangles, f.meshes, f.uploads, f.meshMegabytes);
	}

	// writes one line per frame into a file from now on
	bool record(const(char)* path) {
		stopRecording();
		file = fopen(path, "w");
		if (file is null) return false;
		written = 0;
		fprintf(file, "frame,renderer,width,height,total ms,gpu ms");
		foreach (name; gpuNames) fprintf(file, ",gpu %.*s", cast(int) (name == "blocks, sky" ? 6 : name.length), name.ptr);
		foreach (name; cpuNames) fprintf(file, ",cpu %s", name.ptr);
		fprintf(file, ",draws,triangles,meshes,uploads,mesh MB\n");
		return true;
	}
	void stopRecording() {
		if (file !is null) fclose(file);
		file = null;
	}

	// the i-th newest frame
	ref const(FramePerf) back(int i) const {
		return frames[(next + perfWindow - 1 - i) % perfWindow];
	}

	// average (and the largest value in peak) of what get(frame) returns
	float average(scope float delegate(ref const FramePerf) get, ref float peak) const {
		float sum = 0;
		peak = 0;
		foreach (i; 0 .. count) {
			float v = get(back(i));
			sum += v;
			if (v > peak) peak = v;
		}
		return count == 0 ? 0 : sum / count;
	}

	// what the time of a frame depends on at the moment
	string verdict() const {
		if (count == 0) return "";
		float peak;
		float gpu = average((ref const FramePerf f) => f.cpu[CpuPart.gpu], peak);
		float screen = average((ref const FramePerf f) => f.cpu[CpuPart.image] + f.cpu[CpuPart.present], peak);
		float game = average((ref const FramePerf f) => f.cpu[CpuPart.scenewait], peak);
		float render = average((ref const FramePerf f) => f.cpu[CpuPart.upload] + f.cpu[CpuPart.record], peak);
		if (screen >= gpu && screen >= game && screen >= render) return "limit: refresh rate of the screen";
		if (gpu >= game && gpu >= render) return "limit: gpu";
		return game >= render ? "limit: game thread" : "limit: render thread";
	}
}
