module latticeqft.tests;

// LQFT_TEST=1: checks of the shaders against exact statements and published numbers.

import latticeqft.gpu;
import latticeqft.lattice;
import latticeqft.statistics;
import core.stdc.stdio : printf, fflush;
import core.stdc.math : fabs;
import utils : Vector, Timer;

private int failures;

private void check(const(char)* name, double value, double expected, double tolerance) {
	bool ok = fabs(value - expected) <= tolerance;
	if (!ok) failures++;
	printf("%s  %-58s %.7g (expected %.7g +- %.2g)\n", ok ? "ok  ".ptr : "FAIL".ptr, name, value, expected, tolerance);
	fflush(null);
}

bool runTests(ref Gpu gpu, uint seed) {
	failures = 0;
	Lattice l;
	l.gpu = &gpu;
	l.size = [8, 8, 8, 8];
	l.seed = seed;
	l.beta = 6;
	double[loopR * loopT] loops;

	// the unit configuration
	l.coldStart();
	Local m = l.measure(Field.gauge);
	check("cold start: plaquette", m.plaquettes.average, 1, 1e-6);
	check("cold start: energy", m.energy, 0, 1e-6);
	check("cold start: polyakov loop", l.polyakov().re, 1, 1e-6);
	l.wilsonLoops(Field.gauge, loops[]);
	check("cold start: largest wilson loop", loops[$ - 1], 1, 1e-5);

	foreach (i; 0 .. 40) l.update(4);
	Plaquettes p = l.plaquettes();
	// overrelaxation must not change the action
	foreach (i; 0 .. 20) l.overrelax();
	check("20 overrelaxation sweeps keep the action", l.plaquettes().average, p.average, 3e-6);
	// the same quantity from three shaders
	m = l.measure(Field.gauge);
	p = l.plaquettes();
	l.wilsonLoops(Field.gauge, loops[]);
	check("plaquette of measure.comp", m.plaquettes.average, p.average, 1e-6);
	check("W(1,1) of wilson.comp = temporal plaquette", loops[0], p.temporal, 1e-6);

	// The flow is a third order method: a step half as large has to agree
	l.startFlow();
	l.flow(1, 0.1);
	Local coarse = l.measure(Field.flow);
	l.startFlow();
	l.flow(1, 0.02);
	Local fine = l.measure(Field.flow);
	check("flow with steps of 0.1 and 0.02: t^2 E at t = 1", coarse.energy, fine.energy, 2e-4 * fine.energy);
	// The two definitions of the energy differ by O(a^2 / t): the difference has to shrink with the flow time
	double difference = fabs(1 - fine.energy / fine.plaquetteEnergy);
	l.flow(3, 0.1);
	Local late = l.measure(Field.flow);
	check("flow: the two definitions of E approach each other", fabs(1 - late.energy / late.plaquetteEnergy) / difference, 0.25, 0.25);
	// the configuration itself was not changed
	check("the flow works on a copy", l.plaquettes().average, p.average, 1e-9);
	l.startFlow();
	l.flow(6, 0.1);
	double charge = l.measure(Field.flow).charge;
	double nearest = cast(int) (charge + (charge < 0 ? -0.5 : 0.5));
	check("topological charge after a long flow is near an integer", charge, nearest, 0.2);

	// Strong coupling: P = beta / 18 + beta^2 / 216 + O(beta^4)
	l.beta = 0.5;
	foreach (i; 0 .. 20) l.update(1);
	auto series = Vector!double(300);
	foreach (ref v; series.t) {
		l.update(1);
		v = l.plaquettes().average;
	}
	SeriesResult s = analyse(series.t);
	check("strong coupling, beta = 0.5: plaquette", s.mean, 0.5 / 18 + 0.25 / 216, 5 * s.error + 2e-5);

	// Boyd et al., 16^4 at beta = 6: 1 - P = 0.593678(24) in their normalization is P
	l.size = [16, 16, 16, 16];
	l.beta = 6;
	l.coldStart();
	foreach (i; 0 .. 100) l.update(4);
	series.renew(200);
	foreach (ref v; series.t) {
		l.update(4);
		v = l.plaquettes().average;
	}
	s = analyse(series.t);
	check("16^4, beta = 6: plaquette of Boyd et al.", s.mean, 0.593678, 4 * s.error + 1e-5);

	Timer timer;
	timer.update();
	foreach (i; 0 .. 20) l.update(4);
	printf("one sweep of 16^4: %.2f ms\n", timer.update() * 1000 / 100);
	l.startFlow();
	timer.update();
	l.flow(2, 0.1);
	printf("one flow step of 16^4: %.2f ms\n", timer.update() * 1000 / 20);
	printf(failures ? "%d tests failed\n" : "all tests passed\n", failures);
	return failures == 0 && !gpu.failed;
}
