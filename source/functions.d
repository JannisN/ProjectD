module functions;

version (Windows) {
	version = Desktop;
}
version (linux) {
	version = Desktop;
}
version (OSX) {
	version = Desktop;
}

version (Desktop) {
	// no Phobos: small replacements for the std.* symbols the rest of the code base uses
	public import core.lifetime : emplace;
	public import core.internal.traits : Unqual;
	public import core.stdc.stdlib : malloc, free, realloc;
	public import core.stdc.string : memcpy, strcmp, memcmp;
	public import std.traits : ReturnType, Parameters;
/*
	template ReturnType(alias func) {
		static if (is(typeof(func) R == return)) alias ReturnType = R;
		else static if (is(func R == return)) alias ReturnType = R;
		else static assert(false, "ReturnType: not a function");
	}
	template Parameters(alias func) {
		static if (is(typeof(func) P == __parameters)) alias Parameters = P;
		else static if (is(func P == __parameters)) alias Parameters = P;
		else static assert(false, "Parameters: not a function");
	}*/

	// to!string(integer) and to!integer(string)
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
		foreach (c; s) r = cast(T) (r * 10 + (c - '0'));
		return r;
	}

	// to!float / to!double (string); uses strtod on a null-terminated copy
	T to(T, S : const(char)[])(S s) if (__traits(isFloating, T)) {
		import core.stdc.stdlib : strtod;
		char[64] stackBuf;
		char* p = stackBuf.ptr;
		if (s.length >= stackBuf.length) p = cast(char*) malloc(s.length + 1);
		memcpy(p, s.ptr, s.length);
		p[s.length] = 0;
		double r = strtod(p, null);
		if (p !is stackBuf.ptr) free(p);
		return cast(T) r;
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

	private extern(C) int clock_gettime(int clk, void* ts);
	private extern(C) int printf(const(char)*, ...);
	private extern(C) int putchar(int);

	long ticks() {
		long[2] ts;
		clock_gettime(1, ts.ptr); // CLOCK_MONOTONIC
		return ts[0] * 1_000_000_000 + ts[1];
	}
	long ticksPerSecond() {
		return 1_000_000_000;
	}
	/*
	long ticks() {
		import core.time;
		return MonoTime.currTime().ticks();
	}
	long ticksPerSecond() {
		import core.time;
		return MonoTime().ticksPerSecond();
	}*/

	// writeln: strings, chars, bools, integers, floats, pointers and arrays of those
	private void writeOne(T)(T v) {
		static if (is(T : const(char)[])) {
			printf("%.*s", cast(int) v.length, v.ptr);
		} else static if (is(T == char)) {
			putchar(v);
		} else static if (is(T == bool)) {
			printf(v ? "true" : "false");
		} else static if (__traits(isIntegral, T) && __traits(isUnsigned, T)) {
			printf("%llu", cast(ulong) v);
		} else static if (__traits(isIntegral, T)) {
			printf("%lld", cast(long) v);
		} else static if (__traits(isFloating, T)) {
			printf("%g", cast(double) v);
		} else static if (is(T == enum)) {
			writeOne(cast(OriginalType!T) v);
		} else static if (is(T : const(void)*)) {
			printf("%p", cast(const(void)*) v);
		} else static if (is(T == E[], E) || is(T == E[N], E, size_t N)) {
			putchar('[');
			foreach (i, ref e; v) {
				if (i) printf(", ");
				writeOne(e);
			}
			putchar(']');
		} else static if (is(T == class)) {
			if (v is null) printf("null"); else writeOne(v.toString());
		} else {
			printf("%.*s(...)", cast(int) T.stringof.length, T.stringof.ptr);
		}
	}
	private template OriginalType(T) {
		static if (is(T O == enum)) alias OriginalType = O; else alias OriginalType = T;
	}
	void write(Args...)(Args args) {
		foreach (a; args) writeOne(a);
	}
	void writeln(Args...)(Args args) {
		foreach (a; args) writeOne(a);
		putchar('\n');
	}

}

version (WebAssembly) {
	
}