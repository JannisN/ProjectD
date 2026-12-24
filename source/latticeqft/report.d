module latticeqft.report;

// Turns the measurements into physics and writes them into the html page (template.html). The page only draws,
// every number in it is calculated here.

import latticeqft.gpu;
import latticeqft.lattice : loopR, loopT;
import latticeqft.physics;
import latticeqft.simulation;
import latticeqft.statistics;
import core.stdc.stdio : FILE, fopen, fclose, fprintf, fwrite, printf;
import core.stdc.math : sqrt, log, exp, fabs;
import utils : Vector;

private struct Json {
	FILE* file;
	private bool comma; // before the next value

	void separate() {
		if (comma) fprintf(file, ",");
		comma = true;
	}
	void key(const(char)* name) {
		separate();
		fprintf(file, "\"%s\":", name);
		comma = false;
	}
	void open(char c) {
		separate();
		fprintf(file, "%c", c);
		comma = false;
	}
	void close(char c) {
		fprintf(file, "%c", c);
		comma = true;
	}
	void number(double v, int digits = 7) {
		separate();
		if (fabs(v) < double.infinity) fprintf(file, "%.*g", digits, v);
		else fprintf(file, "null"); // also nan
	}
	void text(const(char)* s) {
		separate();
		fprintf(file, "\"");
		for (; *s; s++) if (*s != '"' && *s != '\\' && *s != '<' && *s >= ' ') fprintf(file, "%c", *s);
		fprintf(file, "\"");
	}
	void field(const(char)* name, double v, int digits = 7) {
		key(name);
		number(v, digits);
	}
	void field(const(char)* name, Value v) {
		key(name);
		pair(v.value, v.error);
	}
	void pair(double a, double b) {
		open('[');
		number(a);
		number(b, 3);
		close(']');
	}
}

// flow time where t^2 E reaches 0.3
private double flowScale(const(double)[] energy, double interval) {
	double last = 0;
	foreach (i; 1 .. energy.length) {
		double t = i * interval;
		double now = t * t * energy[i];
		if (now >= 0.3) return t - interval * (now - 0.3) / (now - last);
		last = now;
	}
	return double.nan;
}

private struct Potential {
	uint time; // V(R) = ln W(R, time) / W(R, time + 1)
	uint used; // distances 1 .. used
	double[loopR] r = 0;
	Value[loopR] v;
	Cornell fit;
	Value r0, tension;
}
private double potentialAt(const(double)[] loops, uint r, uint time) {
	double a = loops[(r - 1) * loopT + time - 1], b = loops[(r - 1) * loopT + time];
	return a > 0 && b > 0 ? log(a / b) : double.nan;
}
private Potential staticPotential(ref FlowResult flow) {
	Potential p;
	// Excited states die out with exp(-gap time), the gap is a few / r0. Later the noise wins
	double time = 0.5 / spacing(flow.beta);
	p.time = time < 2 ? 2 : time > loopT - 1 ? loopT - 1 : cast(uint) (time + 0.5);
	enum uint width = loopR * loopT;
	double[loopR] error = 0;
	foreach (i; 0 .. loopR) {
		p.r[i] = i + 1;
		uint t = p.time;
		p.v[i] = jackknife(flow.loops.t, width, (const(double)[] m) => potentialAt(m, i + 1, t));
		bool good = p.v[i].error > 0 && p.v[i].error < 0.2;
		if (good && p.used == i) p.used = i + 1;
		// R = 1 has large lattice artefacts, R = L / 2 feels the periodic images
		if (p.used == i + 1 && i >= 1 && i < L / 2 - 1) error[i] = p.v[i].error;
	}
	double[] errors = error[];
	double[] rs = p.r[];
	uint t = p.time;
	Cornell fit(const(double)[] m) {
		double[loopR] v;
		foreach (i; 0 .. loopR) v[i] = potentialAt(m, i + 1, t);
		return fitCornell(rs, v[], errors);
	}
	jackknife(flow.loops.t, width, (const(double)[] m) {
		if (!(p.fit.tension == p.fit.tension)) p.fit = fit(m); // the first call has the full average
		return 0.0;
	});
	p.r0 = jackknife(flow.loops.t, width, (const(double)[] m) => fit(m).r0);
	p.tension = jackknife(flow.loops.t, width, (const(double)[] m) => fit(m).tension);
	return p;
}

private struct Thermo {
	double beta, temperature;
	Value anomaly, pressure, energy; // (e - 3p) / T^4, p / T^4, e / T^4
}
// Integral method: d(p / T^4) / d beta = 6 Nt^4 (P_T - P_0) with the plaquette P averaged over all planes
private void equationOfState(const(double)[] beta, const(Value)[] difference, Thermo[] result) {
	enum double factor = 6.0 * hotTimeSlices * hotTimeSlices * hotTimeSlices * hotTimeSlices;
	foreach (n; 0 .. beta.length) {
		double pressure = 0, variance = 0, cross = 0;
		foreach (i; 0 .. n + 1) {
			// weight of point i in the trapezoid rule up to point n
			double w = 0;
			if (i > 0) w += 0.5 * (beta[i] - beta[i - 1]);
			if (i < n) w += 0.5 * (beta[i + 1] - beta[i]);
			pressure += factor * w * difference[i].value;
			double e = factor * w * difference[i].error;
			variance += e * e;
			if (i == n) cross = e;
		}
		double slope = -betaFunction(beta[n]) * factor;
		Thermo t;
		t.beta = beta[n];
		t.temperature = temperature(beta[n]);
		t.anomaly = Value(slope * difference[n].value, slope * difference[n].error);
		t.pressure = Value(pressure, sqrt(variance));
		// e = anomaly + 3 p, the last point is in both
		double last = t.anomaly.error + 3 * cross;
		t.energy = Value(t.anomaly.value + 3 * pressure, sqrt(9 * (variance - cross * cross) + last * last));
		result[n] = t;
	}
}
private void writeThermo(ref Json json, const(char)* name, const(Thermo)[] thermo) {
	json.key(name);
	json.open('[');
	foreach (ref const t; thermo) {
		json.open('{');
		json.field("beta", t.beta);
		json.field("T", t.temperature);
		json.field("anomaly", t.anomaly);
		json.field("pressure", t.pressure);
		json.field("energy", t.energy);
		json.close('}');
	}
	json.close(']');
}

bool writeReport(ref Results results, ref Gpu gpu, string presetName, uint seed, const(char)* path) {
	enum string page = import("template.html");
	enum string marker = "/*DATA*/null";
	size_t split = size_t.max;
	foreach (i; 0 .. page.length - marker.length) {
		if (page[i .. i + marker.length] == marker) {
			split = i;
			break;
		}
	}
	FILE* file = fopen(path, "wb");
	if (file == null || split == size_t.max) {
		printf("%s could not be written\n", path);
		return false;
	}
	fwrite(page.ptr, 1, split, file);
	Json json = Json(file);
	json.open('{');
	json.key("device");
	json.text(gpu.name.ptr);
	json.key("preset");
	json.text(presetName.ptr);
	json.field("seconds", results.seconds, 5);
	json.field("seed", seed, 10);
	json.field("L", L);
	json.field("Nt", hotTimeSlices);

	Value[boyd.length] zeroAt; // plaquettes at the couplings of the equation of state
	json.key("zero");
	json.open('[');
	foreach (ref zero; results.zero) {
		json.open('{');
		json.field("beta", zero.beta);
		json.field("a", spacing(zero.beta));
		json.key("plaquette");
		json.pair(zero.plaquette.mean, zero.plaquette.error);
		json.field("tau", zero.plaquette.tau, 3);
		foreach (i, ref const row; boyd) {
			if (row.beta != zero.beta) continue;
			zeroAt[i] = Value(zero.plaquette.mean, zero.plaquette.error);
			json.key("boyd");
			json.pair(row.zero, row.zeroError);
		}
		json.close('}');
	}
	json.close(']');

	// ---- gradient flow and potential
	json.key("flow");
	json.open('[');
	foreach (ref flow; results.flow) {
		json.open('{');
		json.field("beta", flow.beta);
		json.field("a", spacing(flow.beta));
		json.field("configs", flow.configs);
		double interval = flow.interval;
		Value t0 = jackknife(flow.energy.t, flowPoints, (const(double)[] m) => flowScale(m, interval));
		json.field("t0", t0);
		json.field("t0plaquette", jackknife(flow.plaquetteEnergy.t, flowPoints, (const(double)[] m) => flowScale(m, interval)));
		foreach (ref const reference; luescher) {
			if (reference.beta != flow.beta) continue;
			json.key("luescher");
			json.pair(reference.t0, reference.error);
		}
		json.key("t");
		json.open('[');
		foreach (i; 0 .. flowPoints) json.number(i * interval, 5);
		json.close(']');
		json.key("energy"); // a^4 E
		json.open('[');
		foreach (i; 0 .. flowPoints) {
			Value e = jackknife(flow.energy.t, flowPoints, (const(double)[] m) => m[i]);
			json.pair(e.value, e.error);
		}
		json.close(']');
		json.key("plaquetteEnergy");
		json.open('[');
		foreach (i; 0 .. flowPoints) json.number(jackknife(flow.plaquetteEnergy.t, flowPoints, (const(double)[] m) => m[i]).value, 5);
		json.close(']');

		// topological charge at t0, or at the end if t0 is not reached
		size_t point = t0.value == t0.value ? cast(size_t) (t0.value / interval + 0.5) : flowPoints - 1;
		if (point >= flowPoints) point = flowPoints - 1;
		json.key("charge");
		json.open('[');
		auto squares = Vector!double(flow.configs);
		foreach (c; 0 .. flow.configs) {
			double q = flow.charge.t[c * flowPoints + point];
			squares.t[c] = q * q;
			json.number(q, 4);
		}
		json.close(']');
		SeriesResult q2 = analyse(squares.t);
		json.key("charge2");
		json.pair(q2.mean, q2.error);
		json.key("chargeFlow"); // of the first configurations as a function of the flow time
		json.open('[');
		foreach (c; 0 .. flow.configs < 12 ? flow.configs : 12) {
			json.open('[');
			foreach (i; 0 .. flowPoints) json.number(flow.charge.t[c * flowPoints + i], 4);
			json.close(']');
		}
		json.close(']');

		Potential p = staticPotential(flow);
		json.key("potential");
		json.open('{');
		json.field("time", p.time);
		json.field("r0", p.r0);
		json.field("tension", p.tension);
		json.key("fit");
		json.open('[');
		json.number(p.fit.constant);
		json.number(p.fit.coulomb);
		json.number(p.fit.tension);
		json.close(']');
		json.key("v");
		json.open('[');
		foreach (i; 0 .. p.used) {
			json.open('[');
			json.number(p.r[i]);
			json.number(p.v[i].value);
			json.number(p.v[i].error, 3);
			json.close(']');
		}
		json.close(']');
		json.close('}');
		json.close('}');
	}
	json.close(']');

	// ---- thermodynamics
	double[boyd.length] betas;
	Value[boyd.length] difference, differenceBoyd;
	json.key("hot");
	json.open('[');
	foreach (n, ref hot; results.hot) {
		size_t count = hot.re.length;
		SeriesResult spatial = analyse(hot.spatial.t), temporal = analyse(hot.temporal.t);
		auto work = Vector!double(count);
		foreach (i; 0 .. count) work.t[i] = 0.5 * (hot.spatial.t[i] + hot.temporal.t[i]);
		SeriesResult average = analyse(work.t);
		foreach (i; 0 .. count) work.t[i] = sqrt(hot.re.t[i] * hot.re.t[i] + hot.im.t[i] * hot.im.t[i]);
		SeriesResult loop = analyse(work.t);
		double variance = 0;
		foreach (v; work.t) variance += (v - loop.mean) * (v - loop.mean) / count;

		const(BoydRow)* row = &boyd[n];
		betas[n] = hot.beta;
		difference[n] = Value(average.mean - zeroAt[n].value, sqrt(average.error * average.error + zeroAt[n].error * zeroAt[n].error));
		// "the error on the sum is the same as on the individual quantities"
		differenceBoyd[n] = Value(0.5 * (row.spatial + row.temporal) - row.zero, sqrt(row.temporalError * row.temporalError + row.zeroError * row.zeroError));
		json.open('{');
		json.field("beta", hot.beta);
		json.field("T", temperature(hot.beta));
		json.key("spatial");
		json.pair(spatial.mean, spatial.error);
		json.key("temporal");
		json.pair(temporal.mean, temporal.error);
		json.key("boydSpatial");
		json.pair(row.spatial, row.spatialError);
		json.key("boydTemporal");
		json.pair(row.temporal, row.temporalError);
		json.key("loop");
		json.pair(loop.mean, loop.error);
		json.field("loopTau", loop.tau, 3);
		json.field("susceptibility", variance * L * L * L, 4);
		json.key("points");
		json.open('[');
		size_t stride = count > 400 ? count / 400 : 1;
		for (size_t i = 0; i < count; i += stride) {
			json.open('[');
			json.number(hot.re.t[i], 3);
			json.number(hot.im.t[i], 3);
			json.close(']');
		}
		json.close(']');
		json.close('}');
	}
	json.close(']');
	Thermo[boyd.length] thermo, thermoBoyd;
	equationOfState(betas[], difference[], thermo[]);
	equationOfState(betas[], differenceBoyd[], thermoBoyd[]);
	writeThermo(json, "thermo", thermo[]);
	writeThermo(json, "thermoBoyd", thermoBoyd[]);

	// ---- curves to compare with
	json.key("neccoSommer"); // beta, a / r0
	json.open('[');
	for (double beta = 5.7; beta < 6.31; beta += 0.02) json.pair(beta, spacing(beta));
	json.close(']');
	json.key("twoLoop");
	json.open('[');
	for (double beta = 5.7; beta < 6.31; beta += 0.02) json.pair(beta, twoLoopSpacing(beta) / twoLoopSpacing(6.17));
	json.close(']');
	json.key("perturbative"); // mu sqrt(8 t0), coupling in the flow scheme
	json.open('[');
	for (double x = 1.5; x < 8.01; x *= 1.05) json.pair(x, perturbativeFlowCoupling(x));
	json.close(']');

	if (results.snapshot.filled) {
		json.key("snapshot");
		json.open('{');
		json.field("beta", Snapshot.beta);
		json.field("a", spacing(Snapshot.beta));
		json.key("times");
		json.open('[');
		foreach (t; Snapshot.times) json.number(t);
		json.close(']');
		writeDensity(json, "energy", results.snapshot.energy);
		writeDensity(json, "charge", results.snapshot.charge);
		json.close('}');
	}
	json.close('}');
	fwrite(page.ptr + split + marker.length, 1, page.length - split - marker.length, file);
	fclose(file);
	return true;
}

// whole numbers from -999 to 999 in units of scale / 999
private void writeDensity(ref Json json, const(char)* name, ref float[L * L * L][snapshotTimes] density) {
	json.key(name);
	json.open('[');
	foreach (ref d; density) {
		double scale = 1e-30;
		foreach (v; d) if (fabs(v) > scale) scale = fabs(v);
		json.open('{');
		json.field("scale", scale, 5);
		json.key("data");
		json.open('[');
		foreach (v; d) json.number(cast(int) (v / scale * 999 + (v < 0 ? -0.5 : 0.5)));
		json.close(']');
		json.close('}');
	}
	json.close(']');
}
