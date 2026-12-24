module blackhole.tables;

// Lookup table for the shader, a float texture with two rows:
//   row 0: color of a blackbody over ln(temperature): linear srgb with luminance 1, ln(luminance)
//   row 1: temperature of the accretion disk relative to its peak, over sqrt(r - inner radius)

extern(C) double exp(double);
extern(C) double log(double);
extern(C) double sqrt(double);

// have to match scene.frag
enum int tableSize = 512;
enum double temperatureMin = 500;
enum double temperatureMax = 100_000;
enum double diskInner = 3; // in schwarzschild radii
enum double diskRadiusMax = 40;

float[tableSize * 2 * 4] tableData;

private double lobe(double x, double center, double widthLeft, double widthRight) {
	double t = (x - center) / (x < center ? widthLeft : widthRight);
	return exp(-0.5 * t * t);
}

private void blackbodyColor(double temperature, float[] result) {
	double x = 0, y = 0, z = 0;
	for (int nm = 380; nm <= 780; nm += 5) {
		// planck's law, wavelength in micrometers, constant factors left out
		double l = nm / 1000.0;
		double radiance = 1 / (l * l * l * l * l * (exp(14_387.77 / (l * temperature)) - 1));
		// cie 1931 color matching functions, fit by Wyman et al. 2013
		x += radiance * (1.056 * lobe(nm, 599.8, 37.9, 31.0) + 0.362 * lobe(nm, 442.0, 16.0, 26.7) - 0.065 * lobe(nm, 501.1, 20.4, 26.2));
		y += radiance * (0.821 * lobe(nm, 568.8, 46.9, 40.5) + 0.286 * lobe(nm, 530.9, 16.3, 31.1));
		z += radiance * (1.217 * lobe(nm, 437.0, 11.8, 36.0) + 0.681 * lobe(nm, 459.0, 26.0, 13.8));
	}
	x /= y;
	z /= y;
	double[3] rgb;
	rgb[0] = 3.2406 * x - 1.5372 - 0.4986 * z;
	rgb[1] = -0.9689 * x + 1.8758 + 0.0415 * z;
	rgb[2] = 0.0557 * x - 0.2040 + 1.0570 * z;
	// colors outside of srgb are clamped
	for (int i = 0; i < 3; i++) {
		if (rgb[i] < 0) rgb[i] = 0;
	}
	double luminance = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2];
	for (int i = 0; i < 3; i++) {
		result[i] = cast(float)(rgb[i] / luminance);
	}
	result[3] = cast(float)log(y);
}

// energy flux of a thin disk around a black hole without spin (Page & Thorne 1974), constant factors left out
private double diskFlux(double r) {
	double x = sqrt(2 * r); // sqrt(r / M)
	double x0 = sqrt(2 * diskInner);
	double s = sqrt(3.0);
	if (x <= x0) return 0;
	double integral = x - x0 + s / 2 * log((x + s) * (x0 - s) / ((x - s) * (x0 + s)));
	return integral / (x * x * x * x * x * (x * x - 3));
}

float[] buildTables() {
	for (int i = 0; i < tableSize; i++) {
		double t = i / (tableSize - 1.0);
		double temperature = exp(log(temperatureMin) + t * (log(temperatureMax) - log(temperatureMin)));
		blackbodyColor(temperature, tableData[i * 4 .. i * 4 + 4]);
	}
	double peak = 0;
	for (int i = 0; i < tableSize; i++) {
		double t = i / (tableSize - 1.0);
		double flux = diskFlux(diskInner + t * t * (diskRadiusMax - diskInner));
		if (flux > peak) peak = flux;
		tableData[(tableSize + i) * 4] = cast(float)flux;
	}
	for (int i = 0; i < tableSize; i++) {
		// stefan boltzmann: flux ~ T^4
		float* value = &tableData[(tableSize + i) * 4];
		*value = cast(float)sqrt(sqrt(*value / peak));
		value[1] = 0;
		value[2] = 0;
		value[3] = 0;
	}
	return tableData[];
}
