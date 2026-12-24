module latticeqft.statistics;

// Averages and errors of correlated data, and the least squares fit of the static potential.

import core.stdc.math : sqrt, fabs;
import utils : Vector;

struct Value {
	double value = double.nan, error = double.nan;
}

struct SeriesResult {
	double mean = 0, error = 0;
	double tau = 0.5; // integrated autocorrelation time in measurements, 1/2: independent
	alias value = mean;
}

// Mean of a time series of the markov chain. The error is sqrt(2 tau / N) sigma, tau is summed up to
// a window of 6 tau (Madras, Sokal).
SeriesResult analyse(const(double)[] x) {
	SeriesResult r;
	size_t n = x.length;
	if (n == 0) return r;
	foreach (v; x) r.mean += v;
	r.mean /= n;
	double c0 = 0;
	foreach (v; x) c0 += (v - r.mean) * (v - r.mean);
	c0 /= n;
	if (n < 2 || c0 <= 0) return r;
	foreach (lag; 1 .. n / 2) {
		double c = 0;
		foreach (i; 0 .. n - lag) c += (x[i] - r.mean) * (x[i + lag] - r.mean);
		r.tau += c / (n - lag) / c0;
		if (lag >= 6 * r.tau) break;
	}
	if (r.tau < 0.5) r.tau = 0.5;
	r.error = sqrt(c0 / (n - 1) * 2 * r.tau);
	return r;
}

enum uint maxBins = 20;

// Jackknife with bins of neighbouring measurements. `data` holds `width` numbers per measurement, f calculates the
// observable from their averages. Handles the correlation between them and nonlinear functions like t0 or r0.
Value jackknife(const(double)[] data, size_t width, scope double delegate(const(double)[] mean) f) {
	size_t n = data.length / width;
	Value r;
	if (n < 2) return r;
	size_t bins = n < maxBins ? n : maxBins;
	auto total = Vector!double(width);
	auto part = Vector!double(width);
	total.t[] = 0;
	foreach (i; 0 .. n) foreach (k; 0 .. width) total.t[k] += data[i * width + k];
	foreach (k; 0 .. width) part.t[k] = total.t[k] / n;
	r.value = f(part.t);
	double[maxBins] samples;
	double average = 0;
	foreach (b; 0 .. bins) {
		size_t from = b * n / bins, to = (b + 1) * n / bins;
		foreach (k; 0 .. width) {
			double s = total.t[k];
			foreach (i; from .. to) s -= data[i * width + k];
			part.t[k] = s / (n - (to - from));
		}
		samples[b] = f(part.t);
		average += samples[b] / bins;
	}
	double sum = 0;
	foreach (b; 0 .. bins) sum += (samples[b] - average) * (samples[b] - average);
	r.error = sqrt(sum * (bins - 1) / bins);
	return r;
}

// V(R) = constant - coulomb / R + tension R
struct Cornell {
	double constant = double.nan, coulomb = double.nan, tension = double.nan;
	double opCall(double r) const {
		return constant - coulomb / r + tension * r;
	}
	// Sommer scale: r0^2 V'(r0) = 1.65
	double r0() const {
		return sqrt((1.65 - coulomb) / tension);
	}
}
// weighted least squares, points with an error that is not positive are ignored
Cornell fitCornell(const(double)[] r, const(double)[] v, const(double)[] error) {
	double[4][3] m = 0;
	uint used = 0;
	foreach (i; 0 .. r.length) {
		if (!(error[i] > 0) || !(fabs(v[i]) < 1e9)) continue;
		used++;
		double w = 1 / (error[i] * error[i]);
		double[4] row = [1, -1 / r[i], r[i], v[i]];
		foreach (a; 0 .. 3) foreach (b; 0 .. 4) m[a][b] += w * row[a] * row[b];
	}
	Cornell c;
	if (used < 3) return c;
	foreach (p; 0 .. 3) { // gauss-jordan with pivoting
		size_t best = p;
		foreach (q; p + 1 .. 3) if (fabs(m[q][p]) > fabs(m[best][p])) best = q;
		double[4] swap = m[p];
		m[p] = m[best];
		m[best] = swap;
		if (m[p][p] == 0) return c;
		foreach (q; 0 .. 3) {
			if (q == p) continue;
			double factor = m[q][p] / m[p][p];
			foreach (k; 0 .. 4) m[q][k] -= factor * m[p][k];
		}
	}
	c.constant = m[0][3] / m[0][0];
	c.coulomb = m[1][3] / m[1][1];
	c.tension = m[2][3] / m[2][2];
	return c;
}
