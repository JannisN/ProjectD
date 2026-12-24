module latticeqft.main;

// Lattice simulation of SU(3) gauge theory (QCD without quarks) on the gpu, see README.md.
//   LQFT_PRESET=quick|default|long   how much statistics
//   LQFT_OUT=file                    where the report goes, default results.html
//   LQFT_SEED=n                      other random numbers
//   LQFT_DEVICE=n                    vulkan device, default: the first one that is not a cpu
//   LQFT_VALIDATION=1                vulkan validation layer
//   LQFT_TEST=1                      only run the tests

import latticeqft.gpu;
import latticeqft.report;
import latticeqft.simulation;
import latticeqft.tests;
import core.stdc.stdlib : getenv, atoi;
import core.stdc.string : strcmp;
import core.stdc.stdio : printf, fflush;

private int envNumber(const(char)* name, int otherwise) {
	const(char)* v = getenv(name);
	return v == null || *v == 0 ? otherwise : atoi(v);
}

int main() {
	static Gpu gpu; // the vulkan objects point at each other, so they must not move
	static Results results; // too large for the stack
	const(char)* wanted = getenv("LQFT_PRESET");
	if (wanted == null || *wanted == 0) wanted = "default";
	const(Preset)* preset = null;
	foreach (ref const p; presets) if (strcmp(p.name.ptr, wanted) == 0) preset = &p;
	if (preset == null) {
		printf("unknown preset %s, there are quick, default and long\n", wanted);
		return 1;
	}
	if (!gpu.initialize(maxSites, envNumber("LQFT_DEVICE", -1), envNumber("LQFT_VALIDATION", 0) != 0)) return 1;
	printf("%s\n", gpu.name.ptr);
	fflush(null);
	uint seed = envNumber("LQFT_SEED", 1);
	if (envNumber("LQFT_TEST", 0)) return runTests(gpu, seed) ? 0 : 1;

	if (!simulate(gpu, *preset, seed, results)) return 1;
	const(char)* path = getenv("LQFT_OUT");
	if (path == null || *path == 0) path = "results.html";
	if (!writeReport(results, gpu, preset.name, seed, path)) return 1;
	printf("%.0f s, the report is in %s\n", results.seconds, path);
	return 0;
}
