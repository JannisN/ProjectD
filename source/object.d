/*
ldc2 -defaultlib= -debuglib= -v -i=. -i=std -preview=in -J../views -i rttest.d object.d \
  -of=../app \
  -L../extern/glfw/build/src/libglfw3.a -L/usr/lib/libvulkan.so \
  -L../extern/build/stb.a -L-lGL -L-lX11

  ldc2 -defaultlib= -debuglib= -preview=in -J../views -i rttest.d object.d \
  -of=../app \
  -L../extern/glfw/build/src/libglfw3.a -L/usr/lib/libvulkan.so \
  -L../extern/build/stb.a -L-lGL -L-lX11
*/

module object;

// One runtime for both targets:
//   version (WebAssembly): own allocator, js bridge (webassembly.d), size_t = uint, no unwinding
//   otherwise:             libc + libgcc_s unwinder, size_t = ulong
version (WebAssembly) {
	import webassembly;
}

alias string = immutable(char)[];
alias wstring = immutable(wchar)[];
alias dstring = immutable(dchar)[];
version (WebAssembly) {
	// muss size_t = uint
	alias size_t = uint;
	alias ptrdiff_t = int;
} else {
	alias size_t = ulong;
	alias ptrdiff_t = long;
}
alias noreturn = typeof(*null);

extern(C) int _Dmain(string[] args);

version (WebAssembly) {
	extern extern(C) ubyte __heap_base;

	export extern(C) void _start() {
		// the address of the symbol is the start of the heap (its value would be the first byte there)
		memoryAllocator.baseAddress = cast(size_t)&__heap_base;
		memoryAllocator.initialize();
		_Dmain(null);
		// debug
		//memoryAllocator.log();
	}

	private MemoryAllocator memoryAllocator;
	void* malloc(size_t size) {
		return memoryAllocator.allocate(size);
	}
	void free(void* ptr) {
		memoryAllocator.free(ptr);
	}

	export extern(C) void* bridge_malloc(size_t size) {
		return malloc(size);
	}

	// Memory allocator: the heap is one contiguous region (from the end of the static data to the end of the
	// wasm memory) that is cut into blocks. Every block has a 16 byte header, so the returned pointers are
	// 16 byte aligned. Free blocks are merged with their free neighbours and kept in lists by size class,
	// the memory is only grown if no free block is big enough.
	struct Block {
		size_t size; // size of the whole block including the header, bit 0 is set if the block is in use
		size_t prevSize; // size of the block before this one in memory, 0 for the first block
		size_t[2] padding; // makes the header 16 bytes
	}
	// stored in the (unused) payload of free blocks
	struct FreeLinks {
		Block* next;
		Block* previous;
	}

	struct MemoryAllocator {
		enum size_t alignment = 16;
		enum size_t headerSize = Block.sizeof;
		enum size_t minBlockSize = 32; // header + FreeLinks, rounded up
		enum size_t binCount = 32;

		size_t incrementBy = 8 * memoryAllocateUnits;
		size_t baseAddress; // start of the heap, set in _start
		size_t heapEnd;
		Block* last; // last block in memory
		Block*[binCount] bins; // free blocks, bin i has the sizes 2^i .. 2^(i + 1) - 1

		static size_t sizeOf(Block* b) {
			return b.size & ~cast(size_t) 1;
		}
		static bool isUsed(Block* b) {
			return (b.size & 1) != 0;
		}
		static FreeLinks* links(Block* b) {
			return cast(FreeLinks*) (cast(size_t) b + headerSize);
		}
		// null if b is the last block
		Block* nextBlock(Block* b) {
			size_t address = cast(size_t) b + sizeOf(b);
			return address < heapEnd ? cast(Block*) address : null;
		}
		static size_t binOf(size_t size) {
			size_t bin = 0;
			while (size >> (bin + 1)) {
				bin++;
			}
			return bin;
		}
		void insertFree(Block* b) {
			size_t bin = binOf(sizeOf(b));
			links(b).previous = null;
			links(b).next = bins[bin];
			if (bins[bin] != null) {
				links(bins[bin]).previous = b;
			}
			bins[bin] = b;
		}
		void removeFree(Block* b) {
			FreeLinks* l = links(b);
			if (l.previous != null) {
				links(l.previous).next = l.next;
			} else {
				bins[binOf(sizeOf(b))] = l.next;
			}
			if (l.next != null) {
				links(l.next).previous = l.previous;
			}
		}
		// has to be called when the size of b changed
		void updateNext(Block* b) {
			Block* n = nextBlock(b);
			if (n != null) {
				n.prevSize = sizeOf(b);
			}
		}
		// sets up the heap with the memory between the start of the heap and the end of the memory
		void initialize() {
			baseAddress = (baseAddress + alignment - 1) & ~(alignment - 1);
			heapEnd = baseAddress;
			addMemory();
		}
		// makes the memory from heapEnd to the end of the wasm memory a free block
		void addMemory() {
			size_t newEnd = getMemorySize() & ~(alignment - 1);
			if (newEnd < heapEnd + minBlockSize) {
				return;
			}
			size_t added = newEnd - heapEnd;
			if (last != null && !isUsed(last)) {
				removeFree(last);
				last.size += added;
				heapEnd = newEnd;
				insertFree(last);
			} else {
				Block* b = cast(Block*) heapEnd;
				b.size = added;
				b.prevSize = last == null ? 0 : sizeOf(last);
				last = b;
				heapEnd = newEnd;
				insertFree(b);
			}
		}
		Block* findFit(size_t need) {
			for (size_t bin = binOf(need); bin < binCount; bin++) {
				for (Block* b = bins[bin]; b != null; b = links(b).next) {
					if (sizeOf(b) >= need) {
						return b;
					}
				}
			}
			return null;
		}
		void* allocate(size_t s) {
			size_t need = (s + headerSize + alignment - 1) & ~(alignment - 1);
			if (need < s) {
				return null; // overflow
			}
			if (need < minBlockSize) {
				need = minBlockSize;
			}
			Block* b = findFit(need);
			if (b == null) {
				growMemory(need > incrementBy ? need : incrementBy);
				addMemory();
				b = findFit(need);
				if (b == null) {
					abort();
				}
			}
			removeFree(b);
			size_t size = sizeOf(b);
			if (size - need >= minBlockSize) {
				// split, the rest stays free
				Block* rest = cast(Block*) (cast(size_t) b + need);
				rest.size = size - need;
				rest.prevSize = need;
				if (last == b) {
					last = rest;
				}
				b.size = need;
				updateNext(rest);
				insertFree(rest);
			}
			b.size |= 1;
			return cast(void*) (cast(size_t) b + headerSize);
		}
		void free(void* ptr) {
			// free(null) is allowed (Vector.resize frees empty vectors)
			if (ptr is null) return;
			Block* b = cast(Block*) (cast(size_t) ptr - headerSize);
			if (!isUsed(b)) {
				logString("free of a block that is not allocated (double free?)");
				abort();
			}
			b.size = sizeOf(b);
			Block* n = nextBlock(b);
			if (n != null && !isUsed(n)) {
				removeFree(n);
				b.size += sizeOf(n);
				if (last == n) {
					last = b;
				}
			}
			if (b.prevSize != 0) {
				Block* p = cast(Block*) (cast(size_t) b - b.prevSize);
				if (!isUsed(p)) {
					removeFree(p);
					p.size += sizeOf(b);
					if (last == b) {
						last = p;
					}
					b = p;
				}
			}
			updateNext(b);
			insertFree(b);
		}
		// debug: all blocks
		void log() {
			size_t address = baseAddress;
			while (address < heapEnd) {
				Block* b = cast(Block*) address;
				logInt(cast(int) address);
				logInt(cast(int) sizeOf(b));
				logInt(isUsed(b) ? 1 : 0);
				address += sizeOf(b);
			}
		}
	}

	extern(C) void* memset(void* s, int c, size_t n) pure nothrow {
		auto d = cast(ubyte*) s;
		while(n) {
			*d = cast(ubyte) c;
			d++;
			n--;
		}
		return s;
	}

	extern(C) void* memcpy(scope return void* s1, scope const(void*) s2, size_t n) {
		// kann man glaube ich verbessern indem man longs statt bytes am anfang kopiert
		foreach (i; 0 .. n) {
			(cast(ubyte*) s1)[i] = (cast(ubyte*) s2)[i];
		}
		return s1;
	}
} else {
	// libc's startup code (crt1.o) calls main
	extern(C) int main(int argc, char** argv) {
		return _Dmain(null);
	}

	// libc (private: modules importing core.stdc.* would otherwise see conflicting symbols)
	private extern(C) {
		void* malloc(size_t size) pure nothrow @nogc;
		void free(void* ptr);
		int printf(const(char)* format, ...);
		int clock_gettime(int clk, void* ts);
		void abort();
		void* memset(void* s, int c, size_t n) pure nothrow @nogc;
		void* memcpy(return void* s1, scope const(void*) s2, size_t n) pure nothrow @nogc;
	}

	// millisekunden (CLOCK_MONOTONIC = 1)
	extern(C) size_t getTime() {
		long[2] ts;
		clock_gettime(1, ts.ptr);
		return cast(size_t)(ts[0] * 1000 + ts[1] / 1_000_000);
	}

	double getSeconds() {
		return getTime / 1000.0;
	}
}

// adamdruppe
extern(C) void _d_array_slice_copy(void* dst, size_t dstlen, void* src, size_t srclen, size_t elemsz) {
	auto d = cast(ubyte*) dst;
	auto s = cast(ubyte*) src;
	auto len = dstlen * elemsz;
	while(len) {
		*d = *s;
		d++;
		s++;
		len--;
	}
}

extern(C) void _d_arraybounds(string file, size_t line) {
	version (WebAssembly) {
		eval(q{ console.error("Range error: " + $0 + ":" + $1); }, file, line);
	} else {
		printf("Range error: %.*s:%d\n", cast(int) file.length, file.ptr, cast(int) line);
	}
	abort();
}

extern(C) void _d_arraybounds_index(string file, uint line, size_t index, size_t length)
{
	version (WebAssembly) {
		eval(
			q{ console.error("Array index " + $0  + " out of bounds '[0.."+$1+"]' " + $2 + ":" + $3)},
			index, length, file, line);
	} else {
		printf("Array index %lu out of bounds [0..%lu] %.*s:%d\n", cast(ulong) index, cast(ulong) length, cast(int) file.length, file.ptr, cast(int) line);
	}
	abort();
}

extern(C) Object _d_allocclass(TypeInfo_Class ti) {
	ubyte[] ptr = (cast(ubyte*)malloc(ti.m_init.length))[0 .. ti.m_init.length];
	ptr[] = ti.m_init[];
	return cast(Object) ptr.ptr;
}

extern(C) void* _d_allocmemory(size_t sz) {
	return malloc(sz);
}

class Object {
	string toString() { return "Object"; }
	size_t toHash() @trusted nothrow { return cast(size_t) cast(void*) this; }
	int opCmp(Object o) {
		auto a = cast(size_t) cast(void*) this;
		auto b = cast(size_t) cast(void*) o;
		return a < b ? -1 : (a > b ? 1 : 0);
	}
	bool opEquals(Object o) { return this is o; }
}
class TypeInfo {
	const(TypeInfo) next() const { return this; }
	size_t size() const { return 1; }
}
struct Interface {
	TypeInfo_Class classinfo;
	void*[] vtbl;
	size_t offset;
}
struct OffsetTypeInfo {
	size_t offset;
	TypeInfo ti;
}

class TypeInfo_Class : TypeInfo {
	ubyte[] m_init;
	string name;
	void*[] vtbl;
	Interface[] interfaces;
	TypeInfo_Class base;
	void* dtor;
	void function(Object) ci;
	ushort flags;
	ushort depth;
	void* deallocator;
	OffsetTypeInfo[] offti;
	void function(Object) dctor;
	immutable(void)* rtInfo;

	uint[4] nameSig;

	override size_t size() const { return size_t.sizeof; }
}
alias ClassInfo = TypeInfo_Class;

class TypeInfo_Array : TypeInfo {
	TypeInfo value;
	override size_t size() const { return 2*size_t.sizeof; }
	override const(TypeInfo) next() const { return value; }
}

// arr.length = n: only allowed in CTFE (in CTFE the interpreter handles .length itself, this is just the fallback).
// Calling this at runtime is a link error: the symbol has no definition.
size_t _d_arraysetlengthT(Tarr : T[], T)(return scope ref Tarr arr, size_t newlength) @trusted {
	if (!__ctfe) ERROR_array_concat_append_dup_only_allowed_in_ctfe();
	immutable oldlength = arr.length;
	// shrinking (or same size): just narrow the slice
	if (newlength <= oldlength) {
		arr = arr[0 .. newlength];
		return newlength;
	}
	// growing: new array, keep the old elements, the new ones are T.init
	Unqual!T[] res;
	res.length = newlength;
	foreach (i; 0 .. oldlength) res[i] = cast(Unqual!T) arr[i];
	arr = cast(Tarr) res;
	return newlength;
}

alias AliasSeq(T...) = T;
static foreach(type; AliasSeq!(byte, char, dchar, double, float, int, long, short, ubyte, uint, ulong, ushort, void, wchar)) {
	mixin(q{
		class TypeInfo_}~type.mangleof~q{ : TypeInfo {
			override size_t size() const { return type.sizeof; }
		}
		class TypeInfo_A}~type.mangleof~q{ : TypeInfo_Array {
			override const(TypeInfo) next() const { return typeid(type); }
		}
	});
}

class TypeInfo_Aya : TypeInfo_Aa {
	void initZ() {}
	override string toString() { return "immutable(char)[]"; }
}
class _D12TypeInfo_Aya6__initZ : TypeInfo_Aa {
	void __initZ() {}
	override string toString() { return "immutable(char)[]"; }
}

class TypeInfo_Delegate : TypeInfo {
	TypeInfo next;
	string deco;
	override size_t size() const { return size_t.sizeof * 2; }
}
class TypeInfo_Const : TypeInfo {
	size_t getHash(in void*) nothrow { return 0; }
	TypeInfo base;
	override size_t size() const { return base.size; }
	override const(TypeInfo) next() const { return base; }
}
class TypeInfo_Invariant : TypeInfo {
	size_t getHash(in void*) nothrow { return 0; }
	TypeInfo base;
	override size_t size() const { return base.size; }
	override const(TypeInfo) next() const { return base; }
}
class TypeInfo_Shared : TypeInfo {
	size_t getHash(in void*) nothrow { return 0; }
	TypeInfo base;
	override size_t size() const { return base.size; }
	override const(TypeInfo) next() const { return base; }
}
class TypeInfo_Inout : TypeInfo {
	size_t getHash(in void*) nothrow { return 0; }
	TypeInfo base;
	override size_t size() const { return base.size; }
	override const(TypeInfo) next() const { return base; }
}

class TypeInfo_Struct : TypeInfo {
	string name;
	void[] m_init;
	void* xtohash;
	void* xopequals;
	void* xopcmp;
	void* xtostring;
	uint flags;
	union {
		void function(void*) dtor;
		void function(void*, const TypeInfo_Struct) xdtor;
	}
	void function(void*) postblit;
	uint align_;
	// m_arg1 and m_arg2 do not exist on wasm, ldc checks the number of fields
	version (WebAssembly) {} else {
		TypeInfo m_arg1;
		TypeInfo m_arg2;
	}
	immutable(void)* rtinfo;
	override size_t size() const { return m_init.length; }
}

extern(C) bool _xopEquals(void*, void*) { return false; } // muss gemacht werden, wichtig

public import core.internal.destruction : __ArrayDtor;

// can man core.internal benutzen?
void destroy(bool initialize = true, T)(ref T obj) if (is(T == struct))
{
    import core.internal.destruction : destructRecurse;

    destructRecurse(obj);

    static if (initialize)
    {
        import core.internal.lifetime : emplaceInitializer;
        emplaceInitializer(obj); // emplace T.init
    }
}

void destroy(bool initialize = true, T)(ref T obj)
    if (!is(T == struct) && !is(T == interface) && !is(T == class) && !__traits(isStaticArray, T))
{
    static if (initialize)
        obj = T.init;
}

TTo[] __ArrayCast(TFrom, TTo)(return scope TFrom[] from) nothrow
{
    const fromSize = from.length * TFrom.sizeof;
    const toLength = fromSize / TTo.sizeof;

    if ((fromSize % TTo.sizeof) != 0)
    {
		assert(false);
    }

    struct Array
    {
        size_t length;
        void* ptr;
    }
    auto a = cast(Array*)&from;
    a.length = toLength; // jam new length
    return *cast(TTo[]*)a;
}

extern(C) void _d_assert(string file, uint line)  @trusted
{
	version (WebAssembly) {
		eval(q{ console.error("Assert failure: " + $0 + ":" + $1); }, file, line);
	} else {
		printf("Assert failure: %.*s:%d\n", cast(int) file.length, file.ptr, cast(int) line);
	}
	abort();
}

extern(C) void _d_assert_msg(string msg, string file, uint line) @trusted
{
	version (WebAssembly) {
		eval(q{ console.error("Assert failure: " + $0 + ":" + $1 + "(" + $2 + ")"); }, file, line, msg);
	} else {
		printf("Assert failure: %.*s:%d (%.*s)\n", cast(int) file.length, file.ptr, cast(int) line, cast(int) msg.length, msg.ptr);
	}
	abort();
}

extern(C) void _d_arraybounds_slice(string file, uint line, size_t lower, size_t upper, size_t length) {
	version (WebAssembly) {
		eval(
			q{ console.error("Array slice [" + $0 + ".." + $1 + "] out of bounds (length " + $2 + ") " + $3 + ":" + $4); },
			lower, upper, length, file, line);
	} else {
		printf("Array slice [%lu..%lu] out of bounds (length %lu) %.*s:%d\n", cast(ulong) lower, cast(ulong) upper, cast(ulong) length, cast(int) file.length, file.ptr, cast(int) line);
	}
	abort();
}

// ---------------------------------------------------------------------------
// Exceptions
// ---------------------------------------------------------------------------

class Throwable : Object {
	string msg;
	string file;
	size_t line;
	Throwable next; // chained exception

	interface TraceInfo {
		int opApply(scope int delegate(ref const(char[]))) const;
		int opApply(scope int delegate(ref size_t, ref const(char[]))) const;
		string toString() const;
	}
	alias TraceDeallocator = void function(TraceInfo) nothrow;
	TraceInfo info; // no stack traces are produced
	TraceDeallocator infoDeallocator;

	this(string msg, Throwable next = null) @nogc @safe pure nothrow {
		this.msg = msg;
		this.next = next;
	}

	this(string msg, string file, size_t line, Throwable next = null) @nogc @safe pure nothrow {
		this.msg = msg;
		this.file = file;
		this.line = line;
		this.next = next;
	}

	override string toString() { return msg; }
	// compat with code that expects these
	@property inout(Throwable) nextInChain() inout @nogc @safe pure nothrow { return next; }
}

class Exception : Throwable {
	this(string msg, string file = __FILE__, size_t line = __LINE__, Throwable next = null) @nogc @safe pure nothrow {
		super(msg, file, line, next);
	}
	this(string msg, Throwable next, string file = __FILE__, size_t line = __LINE__) @nogc @safe pure nothrow {
		super(msg, file, line, next);
	}
}

class Error : Throwable {
	Throwable bypassedException;
	this(string msg, string file = __FILE__, size_t line = __LINE__, Throwable next = null) @nogc @safe pure nothrow {
		super(msg, file, line, next);
	}
	this(string msg, Throwable next, string file = __FILE__, size_t line = __LINE__) @nogc @safe pure nothrow {
		super(msg, file, line, next);
	}
}

version (WebAssembly) {
	// webassembly has no stack unwinding: a thrown exception is reported and aborts
	extern(C) void _d_throw_exception(Throwable t) {
		if (t is null) {
			eval(q{ console.error("throw null"); });
		} else {
			eval(q{ console.error("Unhandled exception: " + $0 + " (" + $1 + ":" + $2 + ")"); }, t.msg, t.file, t.line);
		}
		abort();
	}
} else {
	// --- unwinder (libgcc_s) ---------------------------------------------------

	private align(16) struct _Unwind_Exception {
		ulong exception_class;
		void* exception_cleanup;
		ulong private_1;
		ulong private_2;
	}

	// heap block handed to the unwinder: header first, so a header pointer is a block pointer
	private struct DExceptionBlock {
		_Unwind_Exception header;
		Throwable object;
	}

	private enum ulong dExceptionClass = 0x4C44435F44000000; // "LDC_D\0\0\0"

	private enum { // _Unwind_Reason_Code
		_URC_NO_REASON = 0,
		_URC_FATAL_PHASE1_ERROR = 3,
		_URC_FATAL_PHASE2_ERROR = 2,
		_URC_HANDLER_FOUND = 6,
		_URC_INSTALL_CONTEXT = 7,
		_URC_CONTINUE_UNWIND = 8,
	}
	private enum { // _Unwind_Action
		_UA_SEARCH_PHASE = 1,
		_UA_CLEANUP_PHASE = 2,
		_UA_HANDLER_FRAME = 4,
		_UA_FORCE_UNWIND = 8,
	}

	extern(C) {
		int _Unwind_RaiseException(_Unwind_Exception*);
		void _Unwind_Resume(void*);
		const(ubyte)* _Unwind_GetLanguageSpecificData(void* ctx);
		size_t _Unwind_GetRegionStart(void* ctx);
		size_t _Unwind_GetIPInfo(void* ctx, int* ipBefore);
		void _Unwind_SetGR(void* ctx, int reg, size_t value);
		void _Unwind_SetIP(void* ctx, size_t value);
	}

	extern(C) void _d_throw_exception(Throwable t) {
		if (t is null) {
			printf("throw null\n");
			abort();
		}
		auto block = cast(DExceptionBlock*) malloc(DExceptionBlock.sizeof);
		memset(block, 0, DExceptionBlock.sizeof);
		block.header.exception_class = dExceptionClass;
		block.object = t;
		_Unwind_RaiseException(&block.header);
		// no handler found (or unwinding failed)
		printf("Unhandled exception: %.*s (%.*s:%d)\n",
			cast(int) t.msg.length, t.msg.ptr, cast(int) t.file.length, t.file.ptr, cast(int) t.line);
		abort();
	}

	// called at the start of every catch block
	extern(C) Throwable _d_eh_enter_catch(void* unwindHeader) {
		auto block = cast(DExceptionBlock*) unwindHeader;
		auto t = block.object;
		free(block);
		return t;
	}

	private const(ubyte)* readULEB(const(ubyte)* p, out size_t result) {
		result = 0;
		uint shift = 0;
		ubyte b;
		do {
			b = *p++;
			result |= cast(size_t)(b & 0x7f) << shift;
			shift += 7;
		} while (b & 0x80);
		return p;
	}

	private const(ubyte)* readSLEB(const(ubyte)* p, out long result) {
		long r = 0;
		uint shift = 0;
		ubyte b;
		do {
			b = *p++;
			r |= cast(long)(b & 0x7f) << shift;
			shift += 7;
		} while (b & 0x80);
		if (shift < 64 && (b & 0x40)) r |= -(1L << shift);
		result = r;
		return p;
	}

	private T readRaw(T)(const(ubyte)* p) {
		T v;
		memcpy(&v, p, T.sizeof);
		return v;
	}

	private size_t encodedSize(ubyte enc) {
		switch (enc & 0x0f) {
			case 0x02, 0x0a: return 2;
			case 0x03, 0x0b: return 4;
			default: return 8;
		}
	}

	// DW_EH_PE_* encoded value
	private const(ubyte)* readEncoded(ubyte enc, const(ubyte)* p, out size_t result) {
		if (enc == 0xff) { result = 0; return p; }
		auto start = p;
		size_t v;
		switch (enc & 0x0f) {
			case 0x00: v = readRaw!size_t(p); p += 8; break;
			case 0x01: p = readULEB(p, v); break;
			case 0x02: v = readRaw!ushort(p); p += 2; break;
			case 0x03: v = readRaw!uint(p); p += 4; break;
			case 0x04: v = readRaw!ulong(p); p += 8; break;
			case 0x09: { long s; p = readSLEB(p, s); v = cast(size_t) s; break; }
			case 0x0a: v = cast(size_t) cast(long) readRaw!short(p); p += 2; break;
			case 0x0b: v = cast(size_t) cast(long) readRaw!int(p); p += 4; break;
			case 0x0c: v = readRaw!ulong(p); p += 8; break;
			default: printf("bad DW_EH_PE encoding %x\n", enc); abort();
		}
		if (v != 0) {
			if ((enc & 0x70) == 0x10) v += cast(size_t) start; // pcrel
			if (enc & 0x80) v = readRaw!size_t(cast(const(ubyte)*) v); // indirect
		}
		result = v;
		return p;
	}

	private bool isDerivedFrom(TypeInfo_Class thrown, TypeInfo_Class target) {
		for (auto c = thrown; c !is null; c = c.base) {
			if (c is target) return true;
		}
		return false;
	}

	// 0: cleanup only / nothing, >0: type table index of the matching catch clause
	private long findAction(const(ubyte)* actionTable, const(ubyte)* typeTableEnd, ubyte typeEnc, long firstAction, Throwable thrown) {
		auto thrownInfo = **cast(TypeInfo_Class**) cast(void*) thrown; // vtbl[0] is the ClassInfo
		long result = 0;
		auto p = actionTable + (firstAction - 1);
		while (true) {
			long filter;
			auto afterFilter = readSLEB(p, filter);
			if (filter > 0) {
				size_t entry;
				readEncoded(typeEnc, typeTableEnd - filter * encodedSize(typeEnc), entry);
				// null entry == catch all
				if (entry == 0 || isDerivedFrom(thrownInfo, cast(TypeInfo_Class) cast(void*) entry))
					return filter;
			}
			long disp;
			auto q = readSLEB(afterFilter, disp);
			if (disp == 0) break;
			p = afterFilter + disp;
		}
		return result;
	}

	extern(C) int _d_eh_personality(int ver, int actions, ulong exceptionClass, _Unwind_Exception* ue, void* ctx) {
		if (ver != 1) return _URC_FATAL_PHASE1_ERROR;
		if (actions & _UA_FORCE_UNWIND) return _URC_CONTINUE_UNWIND;

		auto lsda = _Unwind_GetLanguageSpecificData(ctx);
		if (lsda is null) return _URC_CONTINUE_UNWIND;

		int ipBefore;
		size_t ip = _Unwind_GetIPInfo(ctx, &ipBefore);
		if (!ipBefore) ip--;
		size_t regionStart = _Unwind_GetRegionStart(ctx);

		// LSDA header
		auto p = lsda;
		ubyte lpStartEnc = *p++;
		size_t lpStart = regionStart;
		if (lpStartEnc != 0xff) p = readEncoded(lpStartEnc, p, lpStart);
		ubyte typeEnc = *p++;
		const(ubyte)* typeTableEnd = null;
		if (typeEnc != 0xff) {
			size_t off;
			p = readULEB(p, off);
			typeTableEnd = p + off;
		}
		ubyte csEnc = *p++;
		size_t csLen;
		p = readULEB(p, csLen);
		auto csEnd = p + csLen;
		auto actionTable = csEnd;

		Throwable thrown = (exceptionClass == dExceptionClass) ? (cast(DExceptionBlock*) ue).object : null;

		while (p < csEnd) {
			size_t cStart, cLen, cLP, cAction;
			p = readEncoded(csEnc, p, cStart);
			p = readEncoded(csEnc, p, cLen);
			p = readEncoded(csEnc, p, cLP);
			p = readULEB(p, cAction);
			// pcrel makes no sense for call-site offsets; they are relative to lpStart
			// (readEncoded only adds the base for pcrel, LLVM uses uleb128 here)
			if (ip < lpStart + cStart) break; // table is sorted
			if (ip >= lpStart + cStart + cLen) continue;

			if (cLP == 0) return _URC_CONTINUE_UNWIND; // call in range without landing pad
			long selector = 0;
			if (cAction != 0 && thrown !is null)
				selector = findAction(actionTable, typeTableEnd, typeEnc, cast(long) cAction, thrown);

			if (actions & _UA_SEARCH_PHASE) {
				if (selector > 0) return _URC_HANDLER_FOUND;
				return _URC_CONTINUE_UNWIND; // cleanup only: nothing to do while searching
			}
			if (actions & _UA_CLEANUP_PHASE) {
				if ((actions & _UA_HANDLER_FRAME) && selector <= 0) return _URC_CONTINUE_UNWIND;
				_Unwind_SetGR(ctx, 0, cast(size_t) ue);
				_Unwind_SetGR(ctx, 1, cast(size_t) selector);
				_Unwind_SetIP(ctx, lpStart + cLP);
				return _URC_INSTALL_CONTEXT;
			}
			return _URC_CONTINUE_UNWIND;
		}
		return _URC_CONTINUE_UNWIND;
	}
}

private void outOfMemory() {
	version (WebAssembly) {
		eval(q{ console.error("out of memory"); });
	} else {
		printf("out of memory\n");
	}
	abort();
}

// ~, ~= and .dup are only allowed in CTFE. Calling this at runtime is a link error: the symbol has no definition.
private extern(C) void ERROR_array_concat_append_dup_only_allowed_in_ctfe() pure nothrow @nogc @trusted;

// a ~ b ~ c ...: every argument is either an array of T or a single T
Tret _d_arraycatnTX(Tret : Tret_El[], Tret_El, Tarr...)(auto ref Tarr froms) @trusted {
	alias T = typeof(Tret.init[0]);
	size_t totalLen = 0;
	static foreach (from; froms) {
		static if (is(typeof(from) : T))
			totalLen++;
		else
			totalLen += from.length;
	}
	if (!__ctfe) ERROR_array_concat_append_dup_only_allowed_in_ctfe();
	if (totalLen == 0) return null;

	Unqual!Tret_El[] res;
	res.length = totalLen;
	size_t i = 0;
	foreach (ref from; froms) {
		static if (is(typeof(from) : T))
			res[i++] = from;
		else
			foreach (ref e; from) res[i++] = e;
	}
	return cast(Tret) res;
}

bool _xopCmp(in void*, in void*) {
	version (WebAssembly) {
		eval(q{ console.error("TypeInfo.compare is not implemented"); });
	} else {
		printf("TypeInfo.compare is not implemented\n");
	}
	abort();
	return false;
}

// --- array duplication (plain memcpy, no postblits) -------------------------

private T[] dupImpl(T, S)(const(S)[] a) @trusted {
	if (!__ctfe) ERROR_array_concat_append_dup_only_allowed_in_ctfe();
	if (a.length == 0) return null;
	auto res = new Unqual!T[a.length];
	foreach (i, ref e; a) res[i] = cast(Unqual!T) e;
	return cast(T[]) res;
}

@property auto dup(T)(T[] a) {
	static if (is(T == const(U), U) || is(T == immutable(U), U) || is(T == inout(U), U))
		return dupImpl!U(a);
	else
		return dupImpl!T(a);
}

@property immutable(T)[] idup(T)(T[] a) {
	static if (is(T == void))
		return cast(immutable(T)[]) dupImpl!ubyte(cast(const(ubyte)[]) a);
	else
		return cast(immutable(T)[]) dupImpl!(Unqual!T)(a);
}

private template Unqual(T) {
	static if (is(T == const(U), U) || is(T == immutable(U), U) || is(T == inout(U), U) || is(T == shared(U), U))
		alias Unqual = Unqual!U;
	else
		alias Unqual = T;
}

public import core.internal.switch_ : __switch_error;

// new T[n]: zero memory, then copy T.init into each element when it is not all zeroes
T[] _d_newarrayT(T)(size_t length, bool isShared = false) @trusted {
	if (length == 0) return null;
	if (__ctfe) {
		Unqual!T[] res;
		res.length = length;
		return cast(T[]) res;
	}
	auto mem = cast(ubyte*) malloc(length * T.sizeof);
	if (mem is null) (cast(void function() pure nothrow @nogc @safe) &outOfMemory)();
	static if (__traits(isZeroInit, T)) {
		memset(mem, 0, length * T.sizeof);
	} else {
		static immutable T initValue = T.init;
		foreach (i; 0 .. length)
			memcpy(mem + i * T.sizeof, cast(const(void)*) &initValue, T.sizeof);
	}
	return (cast(T*) mem)[0 .. length];
}
alias _d_newarrayU(T) = _d_newarrayT!T; // contents are initialised anyway

// --- destroy for classes / interfaces ---------------------------------------

void destroy(bool initialize = true, T)(T obj) if (is(T == class)) {
	if (obj is null) return;
	auto ci = **cast(TypeInfo_Class**) cast(void*) obj;
	for (auto c = ci; c !is null; c = c.base) {
		if (c.dtor !is null) (cast(void function(Object)) c.dtor)(obj);
	}
	static if (initialize) {
		// keep vptr and monitor, restore the rest from the initializer
		auto init = ci.m_init;
		(cast(ubyte*) cast(void*) obj)[2 * size_t.sizeof .. init.length] = init[2 * size_t.sizeof .. $];
	}
}

void destroy(bool initialize = true, T)(T obj) if (is(T == interface)) {
	destroy!initialize(cast(Object) obj);
}

// --- more TypeInfo classes (layouts as the compiler emits them) -------------

class TypeInfo_Pointer : TypeInfo {
	TypeInfo m_next;
	override size_t size() const { return (void*).sizeof; }
	override const(TypeInfo) next() const { return m_next; }
}
class TypeInfo_StaticArray : TypeInfo {
	TypeInfo value;
	size_t len;
	override size_t size() const { return len * value.size; }
	override const(TypeInfo) next() const { return value; }
}
class TypeInfo_Enum : TypeInfo_Const {
	string name;
	void[] m_init;
}
class TypeInfo_Vector : TypeInfo {
	TypeInfo base;
	override size_t size() const { return base.size; }
}
class TypeInfo_AssociativeArray : TypeInfo {
	TypeInfo value;
	TypeInfo key;
	override size_t size() const { return (void*).sizeof; }
}
class TypeInfo_Function : TypeInfo {
	string deco;
	TypeInfo next_;
}
class TypeInfo_Interface : TypeInfo {
	TypeInfo_Class info;
	override size_t size() const { return (void*).sizeof; }
}
class TypeInfo_Tuple : TypeInfo {
	TypeInfo[] elements;
}

// --- appending (a ~= b) -----------------------------------------------------

// grow px by n elements; the new elements are T.init
ref Tarr _d_arrayappendcTX(Tarr : T[], T)(return ref scope Tarr px, size_t n) @trusted {
	if (!__ctfe) ERROR_array_concat_append_dup_only_allowed_in_ctfe();
	if (n == 0) return px;
	alias U = Unqual!T;
	immutable oldLength = px.length;
	U[] res;
	res.length = oldLength + n;
	foreach (i; 0 .. oldLength) res[i] = cast(U) px[i];
	px = cast(Tarr) res;
	return px;
}

// x ~= y
ref Tarr _d_arrayappendT(Tarr : T[], T)(return ref scope Tarr x, scope Tarr y) @trusted {
	if (!__ctfe) ERROR_array_concat_append_dup_only_allowed_in_ctfe();
	immutable oldLength = x.length;
	_d_arrayappendcTX(x, y.length);
	foreach (i; 0 .. y.length) (cast(Unqual!T[]) x)[oldLength + i] = cast(Unqual!T) y[i];
	return x;
}
