module mc.config;

// The custom runtime does not pass command line arguments to main,
// so the programs are configured with environment variables.

import core.stdc.stdlib : getenv, atoi;
import core.stdc.string : strlen;

// the returned string is owned by the environment
const(char)[] envString(const(char)* name, const(char)[] fallback) {
	const(char)* v = getenv(name);
	if (v is null || v[0] == 0) return fallback;
	return v[0 .. strlen(v)];
}

int envInt(const(char)* name, int fallback) {
	const(char)* v = getenv(name);
	if (v is null || v[0] == 0) return fallback;
	return atoi(v);
}

bool envFlag(const(char)* name) {
	const(char)* v = getenv(name);
	return v !is null && v[0] != 0 && v[0] != '0';
}
