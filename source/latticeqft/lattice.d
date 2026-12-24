module latticeqft.lattice;

// The operations of the simulation on one lattice: updates, gradient flow and measurements.

import latticeqft.gpu;

enum uint loopR = 8, loopT = 6; // extents of the wilson loops, same as in shaders/wilson.comp

struct Plaquettes {
	double spatial = 0, temporal = 0;
	double average() const {
		return 0.5 * (spatial + temporal);
	}
}
struct Local {
	Plaquettes plaquettes;
	double energy = 0; // clover definition, average per site in units of a^-4
	double charge = 0; // total topological charge
	// the energy density from the plaquettes, equal up to O(a^2)
	double plaquetteEnergy() const {
		return 36 * (1 - plaquettes.average);
	}
}
struct Complex {
	double re = 0, im = 0;
}

struct Lattice {
	Gpu* gpu;
	uint[4] size;
	double beta = 0;
	uint seed;
	uint sweep;

	uint sites() const {
		return size[0] * size[1] * size[2] * size[3];
	}
	uint spatialSites() const {
		return size[0] * size[1] * size[2];
	}
	private Push push() const {
		Push p;
		p.size = size;
		p.beta = beta;
		p.seed = seed;
		p.sweep = sweep;
		return p;
	}

	void coldStart() {
		gpu.begin();
		gpu.record(Kernel.init, Field.gauge, push(), sites);
		gpu.submit();
	}

	private void recordSweep(Kernel kernel) {
		Push p = push();
		foreach (mu; 0 .. 4) {
			foreach (parity; 0 .. 2) {
				p.mu = mu;
				p.parity = parity;
				gpu.record(kernel, Field.gauge, p, sites / 2);
			}
		}
		sweep++; // every sweep has its own random numbers
	}
	// one heatbath sweep and some overrelaxation sweeps
	void update(uint overrelaxation) {
		gpu.begin();
		recordSweep(Kernel.heatbath);
		foreach (i; 0 .. overrelaxation) recordSweep(Kernel.overrelax);
		gpu.submit();
	}
	void overrelax() {
		gpu.begin();
		recordSweep(Kernel.overrelax);
		gpu.submit();
	}

	Plaquettes plaquettes(Field field = Field.gauge) {
		gpu.begin();
		gpu.record(Kernel.plaquette, field, push(), sites);
		gpu.submit();
		Plaquettes r;
		foreach (i; 0 .. sites / 64) {
			r.spatial += gpu.sums[2 * i];
			r.temporal += gpu.sums[2 * i + 1];
		}
		r.spatial /= sites;
		r.temporal /= sites;
		return r;
	}
	// average over space
	Complex polyakov() {
		gpu.begin();
		gpu.record(Kernel.polyakov, Field.gauge, push(), spatialSites);
		gpu.submit();
		Complex r;
		foreach (i; 0 .. (spatialSites + 63) / 64) {
			r.re += gpu.sums[2 * i];
			r.im += gpu.sums[2 * i + 1];
		}
		r.re /= spatialSites;
		r.im /= spatialSites;
		return r;
	}
	// densities: also write energy and charge of every site to gpu.density
	Local measure(Field field, bool densities = false) {
		Push p = push();
		p.flags = densities;
		gpu.begin();
		gpu.record(Kernel.measure, field, p, sites);
		gpu.submit();
		Local r;
		foreach (i; 0 .. sites / 64) {
			r.plaquettes.spatial += gpu.sums[4 * i];
			r.plaquettes.temporal += gpu.sums[4 * i + 1];
			r.energy += gpu.sums[4 * i + 2];
			r.charge += gpu.sums[4 * i + 3];
		}
		r.plaquettes.spatial /= sites;
		r.plaquettes.temporal /= sites;
		r.energy /= sites;
		return r;
	}

	// copies the configuration, the flow never changes the markov chain
	void startFlow() {
		gpu.begin();
		gpu.copyGaugeToFlow(sites);
		gpu.submit();
	}
	// Integrates dV/dt = -(gradient of the action) V over a time (in units of a^2) with steps of at most maxStep.
	// Third order Runge-Kutta of Luescher (arXiv:1006.4518, appendix C), written so that it needs only one buffer:
	//   K = 1/4 Z0,  K = 8/9 Z1 - 17/9 K,  K = 3/4 Z2 - K,  after each one V = exp(K) V
	void flow(double time, double maxStep, bool spatialOnly = false) {
		uint steps = cast(uint) (time / maxStep + 0.9999);
		if (steps == 0) steps = 1;
		double step = time / steps;
		static immutable double[3] a = [1.0 / 4, 8.0 / 9, 3.0 / 4];
		static immutable double[3] b = [0, -17.0 / 9, -1];
		Push p = push();
		p.flags = spatialOnly;
		gpu.begin();
		foreach (s; 0 .. steps) {
			foreach (stage; 0 .. 3) {
				p.a = a[stage] * step;
				p.b = b[stage];
				gpu.record(Kernel.flowForce, Field.flow, p, sites);
				gpu.record(Kernel.flowStep, Field.flow, p, sites);
			}
			// short submissions, so the desktop stays responsive and no watchdog resets the gpu
			if (s % 4 == 3 && s + 1 < steps) {
				gpu.submit();
				gpu.begin();
			}
		}
		gpu.submit();
	}

	// loops[(R - 1) * loopT + T - 1], averaged over the lattice and the three spatial directions
	void wilsonLoops(Field field, double[] loops) {
		loops[] = 0;
		foreach (mu; 0 .. 3) {
			Push p = push();
			p.mu = mu;
			gpu.begin();
			gpu.record(Kernel.wilson, field, p, sites);
			gpu.submit();
			foreach (g; 0 .. sites / 64) {
				foreach (i; 0 .. loopR * loopT) loops[i] += gpu.sums[g * loopR * loopT + i];
			}
		}
		foreach (ref l; loops) l /= 3.0 * sites;
	}
}
