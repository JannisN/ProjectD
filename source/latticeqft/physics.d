module latticeqft.physics;

// Formulas and published numbers the simulation is compared with.

import core.stdc.math : exp, log, pow, sqrt, fabs;

enum double pi = 3.14159265358979323846;
enum double betaC4 = 5.6925; // deconfinement at Nt = 4, infinite volume (Boyd et al.)

// ln(a / r0) from Necco and Sommer (hep-lat/0108008), fitted for 5.7 <= beta <= 6.92
double logSpacing(double beta) {
	double x = beta - 6;
	return -1.6804 - 1.7331 * x + 0.7849 * x * x - 0.4428 * x * x * x;
}
// a / r0
double spacing(double beta) {
	return exp(logSpacing(beta));
}
// d beta / d ln a, negative
double betaFunction(double beta) {
	double x = beta - 6;
	return 1 / (-1.7331 + 2 * 0.7849 * x - 3 * 0.4428 * x * x);
}
// T / Tc = a(beta_c) / a(beta) at a fixed number of time slices Nt = 4
double temperature(double beta) {
	return spacing(betaC4) / spacing(beta);
}
// a Lambda_lattice from the two universal coefficients of the perturbative beta function in the bare coupling
double twoLoopSpacing(double beta) {
	enum double b0 = 11 / (16 * pi * pi);
	enum double b1 = 102 / (16 * pi * pi) / (16 * pi * pi);
	double g2 = 6 / beta;
	return pow(b0 * g2, -b1 / (2 * b0 * b0)) * exp(-1 / (2 * b0 * g2));
}

// energy density in the gradient flow <-> renormalized coupling: t^2 E = 3 / (4 pi) alpha (1 + ...)
double flowCoupling(double t2E) {
	return 4 * pi / 3 * t2E;
}
// Running coupling of the MS-bar scheme without quarks from the four loop beta function, x = mu / Lambda.
// ln(x^2) = 1/b0 [1/a + c1 ln(b0 a) + integral_0^a (1/(y^2 (1 + c1 y + c2 y^2 + c3 y^3)) - 1/y^2 + c1/y) dy],  a = alpha / pi
double runningCoupling(double x) {
	enum double b0 = 11.0 / 4, c1 = 102.0 / 16 / b0, c2 = 2857.0 / 128 / b0, c3 = 114.23 / b0;
	double logScale(double a) {
		double integral = 0;
		enum int n = 64;
		foreach (i; 0 .. n) {
			double y = a * (i + 0.5) / n;
			// (1/P - 1 + c1 y) / y^2 without cancellation, P = 1 + c1 y + c2 y^2 + c3 y^3
			double p = 1 + y * (c1 + y * (c2 + y * c3));
			integral += (c1 * c1 - c2 + y * (c1 * c2 - c3) + y * y * c1 * c3) / p * a / n;
		}
		return (1 / a + c1 * log(b0 * a) + integral) / b0;
	}
	double target = 2 * log(x);
	double low = 1e-4, high = 0.3; // logScale falls with a
	foreach (i; 0 .. 60) {
		double middle = 0.5 * (low + high);
		if (logScale(middle) > target) low = middle; else high = middle;
	}
	return low * pi;
}
// the coupling of the flow scheme at mu = 1 / sqrt(8 t) in perturbation theory (Luescher; Harlander, Neumann)
double perturbativeFlowCoupling(double sqrt8t0mu) {
	enum double lambda = 0.6227; // sqrt(8 t0) Lambda_MSbar, Dalla Brida and Ramos (arXiv:1905.05147)
	double alpha = runningCoupling(sqrt8t0mu / lambda);
	return alpha * (1 + 1.0978 * alpha - 0.982 * alpha * alpha);
}

struct BoydRow {
	double beta, spatial, spatialError, temporal, temporalError, zero, zeroError; // all 1 - P
}
// Table 4 of Boyd et al., hep-lat/9602007: 16^3 x 4 (spatial and temporal plaquettes) and 16^4
static immutable BoydRow[] boyd = [
	BoydRow(5.65, 0.537598, 37e-6, 0.537666, 34e-6, 0.537642, 36e-6),
	BoydRow(5.67, 0.542559, 36e-6, 0.542634, 36e-6, 0.542401, 43e-6),
	BoydRow(5.68, 0.545150, 58e-6, 0.545288, 63e-6, 0.544748, 35e-6),
	BoydRow(5.69, 0.548928, 153e-6, 0.549374, 180e-6, 0.547021, 32e-6),
	BoydRow(5.70, 0.552969, 63e-6, 0.553848, 76e-6, 0.549214, 29e-6),
	BoydRow(5.71, 0.555517, 33e-6, 0.556565, 37e-6, 0.551265, 33e-6),
	BoydRow(5.73, 0.559380, 27e-6, 0.560603, 28e-6, 0.555353, 30e-6),
	BoydRow(5.75, 0.562804, 24e-6, 0.564129, 25e-6, 0.559121, 41e-6),
	BoydRow(5.80, 0.570263, 20e-6, 0.571708, 20e-6, 0.567651, 21e-6),
	BoydRow(5.90, 0.582987, 17e-6, 0.584558, 17e-6, 0.581792, 21e-6),
	BoydRow(6.00, 0.594072, 16e-6, 0.595669, 16e-6, 0.593678, 24e-6),
	BoydRow(6.20, 0.613385, 14e-6, 0.615010, 14e-6, 0.613647, 20e-6),
	BoydRow(6.40, 0.630191, 13e-6, 0.631780, 13e-6, 0.630663, 19e-6),
];
struct ReferenceT0 {
	double beta, t0, error;
}
// t0 / a^2 from Table 1 of Luescher, arXiv:1006.4518v3
static immutable ReferenceT0[] luescher = [ReferenceT0(5.96, 2.7854, 0.0062), ReferenceT0(6.17, 5.489, 0.014)];
