module functions;

// One implementation for both targets (see object.d):
//   version (WebAssembly): own allocator, output through the js console
//   otherwise:             libc, output through stdout
// no Phobos: small replacements for the std.* symbols the rest of the code base uses

version (WebAssembly) {
	import webassembly;
	public import object : free, memcpy, malloc;
} else {
	public import core.stdc.stdlib : malloc, free, realloc;
	public import core.stdc.string : memcpy, strcmp, memcmp;
}
public import core.lifetime : emplace;
public import core.internal.traits : Unqual, ReturnType, Parameters;

// to!string(integer) and to!integer(string)
// like idup, to!string is only usable in CTFE (there is no GC, so nothing is allocated behind your back)
string to(T : string, S)(S value) if (__traits(isIntegral, S)) {
	char[24] buf;
	size_t i = buf.length;
	bool negative = false;
	static if (__traits(isUnsigned, S)) {
		ulong v = value;
	} else {
		ulong v = value < 0 ? -cast(long) value : value;
		negative = value < 0;
	}
	do {
		buf[--i] = cast(char) ('0' + v % 10);
		v /= 10;
	} while (v);
	if (negative) buf[--i] = '-';
	return cast(string) buf[i .. $].idup;
}
T to(T, S : const(char)[])(S s) if (__traits(isIntegral, T)) {
	T r = 0;
	bool negative = false;
	size_t start = 0;
	static if (!__traits(isUnsigned, T)) {
		if (s.length > 0 && s[0] == '-') {
			negative = true;
			start = 1;
		}
	}
	foreach (c; s[start .. $]) r = cast(T) (r * 10 + (c - '0'));
	return negative ? cast(T) -r : r;
}

// to!float / to!double (string): [+-]digits[.digits][(e|E)[+-]digits]
T to(T, S : const(char)[])(S s) if (__traits(isFloating, T)) {
	double r = 0;
	bool negative = false;
	size_t i = 0;
	if (s.length > 0 && (s[0] == '-' || s[0] == '+')) {
		negative = s[0] == '-';
		i = 1;
	}
	for (; i < s.length && s[i] >= '0' && s[i] <= '9'; i++) r = r * 10 + (s[i] - '0');
	if (i < s.length && s[i] == '.') {
		i++;
		double scale = 0.1;
		for (; i < s.length && s[i] >= '0' && s[i] <= '9'; i++) {
			r += (s[i] - '0') * scale;
			scale /= 10;
		}
	}
	if (i < s.length && (s[i] == 'e' || s[i] == 'E')) {
		i++;
		bool negativeExponent = false;
		if (i < s.length && (s[i] == '-' || s[i] == '+')) {
			negativeExponent = s[i] == '-';
			i++;
		}
		int exponent = 0;
		for (; i < s.length && s[i] >= '0' && s[i] <= '9'; i++) exponent = exponent * 10 + (s[i] - '0');
		foreach (_; 0 .. exponent) {
			if (negativeExponent) r /= 10; else r *= 10;
		}
	}
	return cast(T) (negative ? -r : r);
}

// replacement for std.bitmanip.bitfields: mixin(bitfields!(uint, "a", 24, uint, "b", 8, ...));
// fields are packed from the least significant bit, total width must be 8, 16, 32 or 64
private string bitfieldNum(ulong n) {
	string r;
	do {
		r = cast(char) ('0' + n % 10) ~ r;
		n /= 10;
	} while (n);
	return r;
}
string bitfields(Fields...)() {
	static assert(Fields.length % 3 == 0, "bitfields expects (type, name, width) triples");
	ulong total = 0;
	static foreach (i; 0 .. Fields.length / 3) {
		total += Fields[i * 3 + 2];
	}
	string storage = total == 8 ? "ubyte" : total == 16 ? "ushort" : total == 32 ? "uint" : total == 64 ? "ulong" : "";
	assert(storage.length, "bitfields: total width must be 8, 16, 32 or 64");
	string code = storage ~ " _bitfields;\n";
	ulong offset = 0;
	static foreach (i; 0 .. Fields.length / 3) {{
		enum string name = Fields[i * 3 + 1];
		enum ulong width = Fields[i * 3 + 2];
		string type = Fields[i * 3].stringof;
		string mask = bitfieldNum((width == 64) ? ulong.max : ((1UL << width) - 1));
		string off = bitfieldNum(offset);
		code ~= "@property " ~ type ~ " " ~ name ~ "() const { return cast(" ~ type ~ ") ((_bitfields >> " ~ off ~ ") & " ~ mask ~ "UL); }\n";
		code ~= "@property void " ~ name ~ "(" ~ type ~ " v) { _bitfields = cast(typeof(_bitfields)) ((_bitfields & ~(" ~ mask ~ "UL << " ~ off ~ ")) | ((cast(ulong) v & " ~ mask ~ "UL) << " ~ off ~ ")); }\n";
		offset += width;
	}}
	return code;
}

version (WebAssembly) {
	// libc string functions
	int memcmp(const(void)* a, const(void)* b, size_t n) {
		auto x = cast(const(ubyte)*) a;
		auto y = cast(const(ubyte)*) b;
		foreach (i; 0 .. n) {
			if (x[i] != y[i]) return x[i] < y[i] ? -1 : 1;
		}
		return 0;
	}
	int strcmp(const(char)* a, const(char)* b) {
		while (*a && *a == *b) {
			a++;
			b++;
		}
		return (*a > *b) - (*a < *b);
	}

	// milliseconds (see webassembly.getTime)
	long ticks() {
		return getTime();
	}
	long ticksPerSecond() {
		return 1000;
	}
} else {
	private extern(C) int clock_gettime(int clk, void* ts);
	private extern(C) int printf(const(char)*, ...);
	private extern(C) int snprintf(char*, size_t, const(char)*, ...);

	long ticks() {
		long[2] ts;
		clock_gettime(1, ts.ptr); // CLOCK_MONOTONIC
		return ts[0] * 1_000_000_000 + ts[1];
	}
	long ticksPerSecond() {
		return 1_000_000_000;
	}
}

// writeln: strings, chars, bools, integers, floats, pointers and arrays of those.
// Everything is collected into one line and then written at once (browser console / stdout).
private struct LogLine {
	char* data;
	size_t length;
	size_t capacity;
	void put(const(char)[] s) {
		if (length + s.length > capacity) {
			size_t newCapacity = (length + s.length) * 2;
			auto n = cast(char*) malloc(newCapacity);
			if (length) memcpy(n, data, length);
			if (data !is null) free(data);
			data = n;
			capacity = newCapacity;
		}
		foreach (i, c; s) data[length + i] = c;
		length += s.length;
	}
	void put(char c) {
		put((&c)[0 .. 1]);
	}
	void flush(bool newline) {
		version (WebAssembly) {
			// the browser console always ends a message with a line break
			logString(cast(string) data[0 .. length]);
		} else {
			printf("%.*s%s", cast(int) length, data, newline ? "\n".ptr : "".ptr);
		}
		if (data !is null) free(data);
		data = null;
		length = 0;
		capacity = 0;
	}
}

private void putUnsigned(ref LogLine line, ulong v, uint base = 10) {
	char[64] buf;
	size_t i = buf.length;
	do {
		buf[--i] = "0123456789abcdef"[cast(size_t) (v % base)];
		v /= base;
	} while (v);
	line.put(buf[i .. $]);
}

private void writeOne(T)(ref LogLine line, T v) {
	static if (is(T : const(char)[])) {
		line.put(v);
	} else static if (is(T == char)) {
		line.put(v);
	} else static if (is(T == bool)) {
		line.put(v ? "true" : "false");
	} else static if (__traits(isIntegral, T) && __traits(isUnsigned, T)) {
		putUnsigned(line, v);
	} else static if (__traits(isIntegral, T)) {
		if (v < 0) {
			line.put('-');
			putUnsigned(line, -cast(long) v);
		} else {
			putUnsigned(line, v);
		}
	} else static if (__traits(isFloating, T)) {
		version (WebAssembly) {
			double d = v;
			if (d != d) {
				line.put("nan");
			} else {
				if (d < 0) {
					line.put('-');
					d = -d;
				}
				if (d > 1.8e19) {
					line.put("inf");
				} else {
					// integer part and 6 decimals (trailing zeros removed)
					ulong whole = cast(ulong) d;
					ulong frac = cast(ulong) ((d - whole) * 1_000_000 + 0.5);
					if (frac >= 1_000_000) {
						whole++;
						frac -= 1_000_000;
					}
					putUnsigned(line, whole);
					if (frac) {
						line.put('.');
						char[6] digits;
						foreach_reverse (i; 0 .. 6) {
							digits[i] = cast(char) ('0' + frac % 10);
							frac /= 10;
						}
						size_t end = 6;
						while (digits[end - 1] == '0') end--;
						line.put(digits[0 .. end]);
					}
				}
			}
		} else {
			char[32] buf;
			int n = snprintf(buf.ptr, buf.length, "%g", cast(double) v);
			line.put(buf[0 .. n]);
		}
	} else static if (is(T == enum)) {
		writeOne(line, cast(OriginalType!T) v);
	} else static if (is(T : const(void)*)) {
		line.put("0x");
		putUnsigned(line, cast(size_t) v, 16);
	} else static if (is(T == E[], E) || is(T == E[N], E, size_t N)) {
		line.put('[');
		foreach (i, ref e; v) {
			if (i) line.put(", ");
			writeOne(line, e);
		}
		line.put(']');
	} else static if (is(T == class)) {
		if (v is null) line.put("null"); else line.put(v.toString());
	} else {
		line.put(T.stringof);
		line.put("(...)");
	}
}
private template OriginalType(T) {
	static if (is(T O == enum)) alias OriginalType = O; else alias OriginalType = T;
}
void write(Args...)(Args args) {
	LogLine line;
	foreach (a; args) writeOne(line, a);
	line.flush(false);
}
void writeln(Args...)(Args args) {
	LogLine line;
	foreach (a; args) writeOne(line, a);
	line.flush(true);
}
