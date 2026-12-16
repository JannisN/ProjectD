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