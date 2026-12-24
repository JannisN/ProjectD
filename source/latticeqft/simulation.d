module latticeqft.simulation;

// Which lattices are simulated, and the measurements that come out of it.

import latticeqft.gpu;
import latticeqft.lattice;
import latticeqft.physics;
import latticeqft.statistics;
import core.stdc.stdio : printf, fflush;
import core.stdc.math : sqrt;
import utils : Vector, Timer;

struct Preset {
	string name;
	uint zeroUpdates; // measured updates at T = 0, one update: 1 heatbath + 4 overrelaxation sweeps
	uint hotUpdates; // the same on the lattices with 4 time slices, which are 4 times smaller but fluctuate more
	uint thermalization; // updates before the first measurement of every beta
	uint flowConfigs; // configurations per beta for flow, potential and topology
}
static immutable Preset[] presets = [
	Preset("quick", 100, 300, 50, 12),
	Preset("default", 600, 2000, 150, 40),
	Preset("long", 4000, 16000, 400, 200),
];

enum uint overrelaxation = 4;
enum uint L = 16; // extent of the T = 0 lattices and spatial extent of the hot ones
enum uint hotTimeSlices = 4;
enum uint maxSites = L * L * L * L;
enum uint flowPoints = 41; // measured flow times including t = 0
enum double flowStep = 0.1;

// The couplings of the equation of state are those of the table of Boyd et al., so everything can be compared
static immutable double[] flowBetas = [5.70, 5.80, 5.90, 5.96, 6.05, 6.17];
static immutable double[] zeroBetas = [5.65, 5.67, 5.68, 5.69, 5.70, 5.71, 5.73, 5.75, 5.80, 5.90, 5.96, 6.00, 6.05, 6.17, 6.20, 6.40];

struct ZeroResult {
	double beta = 0;
	SeriesResult plaquette;
	int flow = -1; // index of the flow measurements
}
struct FlowResult {
	double beta = 0;
	uint configs;
	double interval = 0; // between two flow times
	double smearing = 0; // flow time of the spatial links for the potential
	Vector!double energy, plaquetteEnergy, charge; // [config * flowPoints + point]
	Vector!double loops; // [config * loopR * loopT + ...]
}
struct HotResult {
	double beta = 0;
	Vector!double spatial, temporal, re, im; // one entry per update
}
enum uint snapshotTimes = 5;
struct Snapshot {
	enum double beta = 6.05;
	static immutable double[snapshotTimes] times = [0, 0.5, 1, 2, 4];
	// one time slice of the lattice, [time][x + L (y + L z)]
	float[L * L * L][snapshotTimes] energy, charge;
	bool filled;
}

struct Results {
	ZeroResult[zeroBetas.length] zero;
	FlowResult[flowBetas.length] flow;
	HotResult[boyd.length] hot;
	Snapshot snapshot;
	double seconds = 0;
}

private void progress(ref Timer timer, ref double seconds, const(char)* what, double beta, uint done, uint total) {
	seconds += timer.update();
	printf("[%3u/%u] %6.0f s  %s  beta = %.3f", done, total, seconds, what, beta);
}

bool simulate(ref Gpu gpu, ref const(Preset) preset, uint seed, ref Results results) {
	Timer timer;
	timer.update();
	uint done, total = cast(uint) (zeroBetas.length + boyd.length);

	// ---- temperature zero. The couplings are ordered, so every one starts from the configuration of the one before
	Lattice l;
	l.gpu = &gpu;
	l.size = [L, L, L, L];
	l.seed = seed;
	l.coldStart();
	auto series = Vector!double(preset.zeroUpdates);
	foreach (n, beta; zeroBetas) {
		l.beta = beta;
		ZeroResult* zero = &results.zero[n];
		zero.beta = beta;
		FlowResult* flow = null;
		foreach (i, b; flowBetas) {
			if (b == beta) {
				zero.flow = cast(int) i;
				flow = &results.flow[i];
			}
		}
		uint every = preset.zeroUpdates / preset.flowConfigs;
		if (flow != null) {
			flow.beta = beta;
			flow.configs = preset.flowConfigs;
			// Up to 1.5 t0 (t0 = 0.111 r0^2), but the smoothed region must stay smaller than the lattice: sqrt(8 t) <= L / 2
			double a = spacing(beta);
			double end = 1.5 * 0.111 / (a * a);
			if (end > L * L / 32.0) end = L * L / 32.0;
			flow.interval = end / (flowPoints - 1);
			flow.smearing = 0.15 / (a * a); // with 0.06 excited states make r0 up to 7 % too small
			flow.energy.renew(flow.configs * flowPoints);
			flow.plaquetteEnergy.renew(flow.configs * flowPoints);
			flow.charge.renew(flow.configs * flowPoints);
			flow.loops.renew(flow.configs * loopR * loopT);
		}
		foreach (i; 0 .. preset.thermalization) l.update(overrelaxation);
		foreach (i; 0 .. preset.zeroUpdates) {
			l.update(overrelaxation);
			series.t[i] = l.plaquettes().average;
			if (flow != null && (i + 1) % every == 0 && (i + 1) / every <= flow.configs) measureFlow(l, *flow, (i + 1) / every - 1);
			if (gpu.failed) return false;
		}
		zero.plaquette = analyse(series.t);
		if (beta == Snapshot.beta) takeSnapshot(l, results.snapshot);
		progress(timer, results.seconds, "T = 0 ", beta, ++done, total);
		printf("  plaquette %.6f +- %.6f, tau %.1f\n", zero.plaquette.mean, zero.plaquette.error, zero.plaquette.tau);
		fflush(null);
	}

	// ---- finite temperature
	l.size = [L, L, L, hotTimeSlices];
	l.coldStart();
	foreach (n, ref const row; boyd) {
		l.beta = row.beta;
		HotResult* hot = &results.hot[n];
		hot.beta = row.beta;
		hot.spatial.renew(preset.hotUpdates);
		hot.temporal.renew(preset.hotUpdates);
		hot.re.renew(preset.hotUpdates);
		hot.im.renew(preset.hotUpdates);
		// the phase transition makes everything slow, small lattices are cheap
		foreach (i; 0 .. 4 * preset.thermalization) l.update(overrelaxation);
		double loop = 0;
		foreach (i; 0 .. preset.hotUpdates) {
			l.update(overrelaxation);
			Plaquettes p = l.plaquettes();
			Complex c = l.polyakov();
			hot.spatial.t[i] = p.spatial;
			hot.temporal.t[i] = p.temporal;
			hot.re.t[i] = c.re;
			hot.im.t[i] = c.im;
			loop += sqrt(c.re * c.re + c.im * c.im) / preset.hotUpdates;
			if (gpu.failed) return false;
		}
		progress(timer, results.seconds, "Nt = 4", row.beta, ++done, total);
		printf("  T / Tc = %.3f, polyakov loop %.4f\n", temperature(row.beta), loop);
		fflush(null);
	}
	return true;
}

private void measureFlow(ref Lattice l, ref FlowResult flow, uint config) {
	l.startFlow();
	foreach (i; 0 .. flowPoints) {
		if (i > 0) l.flow(flow.interval, flowStep);
		Local m = l.measure(Field.flow);
		flow.energy.t[config * flowPoints + i] = m.energy;
		flow.plaquetteEnergy.t[config * flowPoints + i] = m.plaquetteEnergy;
		flow.charge.t[config * flowPoints + i] = m.charge;
	}
	// smooth links in space give the static quarks a wave function that is close to the ground state
	l.startFlow();
	l.flow(flow.smearing, flowStep, true);
	l.wilsonLoops(Field.flow, flow.loops.t[config * loopR * loopT .. (config + 1) * loopR * loopT]);
}

private void takeSnapshot(ref Lattice l, ref Snapshot snapshot) {
	l.startFlow();
	foreach (i; 0 .. snapshotTimes) {
		if (i > 0) l.flow(Snapshot.times[i] - Snapshot.times[i - 1], flowStep);
		l.measure(Field.flow, true);
		foreach (site; 0 .. L * L * L) {
			snapshot.energy[i][site] = l.gpu.density[2 * site];
			snapshot.charge[i][site] = l.gpu.density[2 * site + 1];
		}
	}
	snapshot.filled = true;
}
