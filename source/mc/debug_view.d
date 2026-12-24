module mc.debug_view;

// The debug views of the path tracer (F4, /debug): what the passes write into their images and buffers, drawn on the
// screen instead of the picture. debug.comp draws one right after the pass that it belongs to, since later passes
// change some of the images. This table says which ones there are. No graphics in here.

// after which pass of the path tracer
enum DebugStage : ubyte { gbuffer, cache, direct, indirect, gradient, gradientFilter, temporal, filter1, filter2, filter3, filter4, filter5 }

// what debug.comp draws, the same numbers as there
enum DebugImage : ubyte {
	color, normal, bumped, distance, motion, water, moving, rays,
	cache, cacheSmooth, samples, age, cells, table,
	lamps, direct, indirect, added, shaded, sun, reservoirs,
	changes,
	averageDirect, averageIndirect, frames, moments, noise,
	filteredDirect, filteredIndirect, light, result,
}

struct DebugView {
	string name; // for /debug
	DebugImage image;
	uint parameter; // depends on the image
	DebugStage stage;
	string text;
}

static immutable DebugView[41] debugViews = [
	DebugView("color", DebugImage.color, 0, DebugStage.gbuffer, "g-buffer: color of the surface with its texture"),
	DebugView("normal", DebugImage.normal, 0, DebugStage.gbuffer, "g-buffer: direction of the surface, red x, green y, blue z"),
	DebugView("bumped", DebugImage.bumped, 0, DebugStage.gbuffer, "g-buffer: the same, bent by the normal map"),
	DebugView("distance", DebugImage.distance, 0, DebugStage.gbuffer, "g-buffer: distance (logarithmic), orange: glows, dark blue: sky"),
	DebugView("motion", DebugImage.motion, 0, DebugStage.direct, "motion to the last frame, gray: none, red/green: x/y, full at 16 pixels, magenta: unknown"),
	DebugView("water", DebugImage.water, 0, DebugStage.gbuffer, "g-buffer: distance of the water in front, green: surface, red/blue: sides"),
	DebugView("moving", DebugImage.moving, 0, DebugStage.gbuffer, "g-buffer: things that move (white), they have no entries in the cache"),
	DebugView("rays", DebugImage.rays, 0, DebugStage.gbuffer, "what rays can hit: a color per mesh, no water and no held item"),
	DebugView("cache", DebugImage.cache, 0, DebugStage.cache, "radiance cache: average of the cell, dark magenta: no entry"),
	DebugView("cachesmooth", DebugImage.cacheSmooth, 0, DebugStage.cache, "radiance cache as rays see it on average: 32 readings, magenta: too few samples"),
	DebugView("samples", DebugImage.samples, 0, DebugStage.cache, "radiance cache: samples in the average, blue: few, red: 128 or more"),
	DebugView("age", DebugImage.age, 0, DebugStage.cache, "radiance cache: frames since the last sample, blue: 0, red: 600, then it is freed (from 120 on if there is little room)"),
	DebugView("cells", DebugImage.cells, 0, DebugStage.cache, "radiance cache: a color per entry, so the size of the cells"),
	DebugView("table", DebugImage.table, 0, DebugStage.cache, "radiance cache: the whole table in memory, 512 x 512 entries, dark blue: free"),
	DebugView("lamps", DebugImage.lamps, 0, DebugStage.direct, "light grid: lamps in the list of the cell of 8 blocks, black: 0, red: 32"),
	DebugView("direct", DebugImage.direct, 0, DebugStage.direct, "direct light of this frame: one ray to the sun, one to a lamp"),
	DebugView("indirect", DebugImage.indirect, 0, DebugStage.indirect, "indirect light of this frame: one ray that ends in the cache"),
	DebugView("added", DebugImage.added, 0, DebugStage.direct, "light that is not filtered: sky, glowing things, reflections"),
	DebugView("shaded", DebugImage.shaded, 0, DebugStage.direct, "color after the direct pass: with normal map and absorption by the water"),
	DebugView("sun", DebugImage.sun, 0, DebugStage.direct, "pixels that the sun shines on (their history is kept short in motion)"),
	DebugView("reservoirs", DebugImage.reservoirs, 0, DebugStage.direct, "kept lamp samples: a color per lamp. Needs /tracing temporal or spatial"),
	DebugView("changesraw", DebugImage.changes, 0, DebugStage.gradient, "changes of the light, one pixel of 3 x 3, red: direct, green: indirect"),
	DebugView("changes", DebugImage.changes, 1, DebugStage.gradientFilter, "the same, blurred: this part of the history is replaced"),
	DebugView("averagedirect", DebugImage.averageDirect, 0, DebugStage.temporal, "direct light, averaged over the frames"),
	DebugView("averageindirect", DebugImage.averageIndirect, 0, DebugStage.temporal, "indirect light, averaged over the frames"),
	DebugView("framesdirect", DebugImage.frames, 0, DebugStage.temporal, "frames in the average of the direct light, white: 64, yellow: near the light of the sun"),
	DebugView("framesindirect", DebugImage.frames, 1, DebugStage.temporal, "frames in the average of the indirect light, white: 64"),
	DebugView("moments", DebugImage.moments, 0, DebugStage.temporal, "spread of the single samples, red: direct, green: indirect"),
	DebugView("noise", DebugImage.noise, 0, DebugStage.temporal, "noise that the filter expects, red: direct, green: indirect"),
	DebugView("direct1", DebugImage.filteredDirect, 1, DebugStage.filter1, "direct light, filtered once"),
	DebugView("direct2", DebugImage.filteredDirect, 2, DebugStage.filter2, "direct light, filtered 2 times"),
	DebugView("direct3", DebugImage.filteredDirect, 3, DebugStage.filter3, "direct light, filtered 3 times (from here on only short averages of lamps)"),
	DebugView("direct4", DebugImage.filteredDirect, 4, DebugStage.filter4, "direct light, filtered 4 times"),
	DebugView("direct5", DebugImage.filteredDirect, 5, DebugStage.filter5, "direct light, finished"),
	DebugView("indirect1", DebugImage.filteredIndirect, 1, DebugStage.filter1, "indirect light, filtered once (goes into the history)"),
	DebugView("indirect2", DebugImage.filteredIndirect, 2, DebugStage.filter2, "indirect light, filtered 2 times"),
	DebugView("indirect3", DebugImage.filteredIndirect, 3, DebugStage.filter3, "indirect light, filtered 3 times"),
	DebugView("indirect4", DebugImage.filteredIndirect, 4, DebugStage.filter4, "indirect light, filtered 4 times"),
	DebugView("indirect5", DebugImage.filteredIndirect, 5, DebugStage.filter5, "indirect light, finished"),
	DebugView("light", DebugImage.light, 5, DebugStage.filter5, "direct and indirect light together, without the colors"),
	DebugView("result", DebugImage.result, 5, DebugStage.filter5, "the finished picture before the anti aliasing"),
];

// The overview shows 4 x 4 of them, in the order in which they are made
enum uint overviewColumns = 4;
static immutable string[overviewColumns * overviewColumns] overviewNames = [
	"color", "normal", "distance", "motion",
	"cache", "samples", "direct", "indirect",
	"added", "changes", "averagedirect", "averageindirect",
	"direct5", "indirect5", "light", "result",
];

// what RenderSettings.debugView means: 0 is off, 1 the overview, then the views follow
enum uint debugOff = 0, debugOverview = 1, firstDebugView = 2;
enum uint debugViewCount = firstDebugView + debugViews.length;

// -1: there is none with that name
int findDebugView(const(char)[] name) {
	foreach (i; 0 .. debugViews.length) {
		if (debugViews[i].name == name) return cast(int) i;
	}
	return -1;
}

// indices into debugViews, known at compile time
private int[overviewNames.length] findOverview() {
	int[overviewNames.length] result;
	foreach (i; 0 .. overviewNames.length) result[i] = findDebugView(overviewNames[i]);
	return result;
}
static immutable int[overviewNames.length] overviewViews = findOverview();
static foreach (i; 0 .. overviewNames.length) static assert(overviewViews[i] >= 0, "unknown view " ~ overviewNames[i]);
