/**
 * What a D runtime must provide for the LANGUAGE ITSELF to work (no library extras).
 * Planning file: declarations and comments only. Names and signatures follow druntime;
 * verify them against the compiler version you target.
 *
 * Legend
 *   WARNING [GC]  the stock druntime version allocates from the GC. In a GC-free runtime,
 *                 route it to your own allocator, or make the compiler reject it (@nogc).
 *   [GC-FREE]     never allocates.
 *   Each entry has an `e.g.` line: code that makes the compiler call it.
 *
 * Platform independence: everything below only needs three things from the platform:
 *   memory (malloc/free), a way to print + abort, and (optionally) stack unwinding for exceptions.
 */
module runtime.api;

// ============================================================================
// 1. Names the compiler looks up in module `object`
// ============================================================================
alias size_t    = typeof(int.sizeof);          // e.g. `auto n = arr.length;`
alias ptrdiff_t = typeof(cast(int*)0 - cast(int*)0);  // e.g. `auto d = &a[3] - &a[0];`
alias string    = immutable(char)[];           // e.g. `string s = "hello";`
alias wstring   = immutable(wchar)[];          // e.g. `wstring s = "hello"w;`
alias dstring   = immutable(dchar)[];          // e.g. `dstring s = "hello"d;`
alias noreturn  = typeof(*null);               // e.g. `noreturn fail() { assert(0); }`

// ============================================================================
// 2. Classes and interfaces
// ============================================================================
class Object                                   // e.g. `class A {}`: every class derives from it
{
    // The first two words of every class instance are fixed by the compiler: [vtable ptr][monitor ptr]
    string toString();                         // e.g. `writeln(obj)`. WARNING [GC]: stock version builds a string
    size_t toHash() @trusted nothrow;          // e.g. `int[Object] aa; aa[obj] = 1;`  [GC-FREE]
    int    opCmp(Object o);                    // e.g. `if (a < b)` on class refs      [GC-FREE]
    bool   opEquals(Object o);                 // e.g. `if (a == b)` on class refs     [GC-FREE]
}
bool opEquals(Object a, Object b);             // e.g. `a == b`: null-checks, then calls a.opEquals(b)  [GC-FREE]

struct Interface                               // e.g. `interface I {}  class C : I {}`: one entry per implemented interface
{
    TypeInfo_Class classinfo;                  // class that implements the interface
    void*[] vtbl;                              // interface's own vtable
    size_t  offset;                            // pointer adjustment from the class to the interface
}

// ---- Compiler-generated static data, the runtime defines the layout ----
class TypeInfo                                 // e.g. `typeid(int)`, and used internally by arrays/AAs/`new`
{
    size_t getHash(scope const void* p) @trusted nothrow const;  // e.g. key hashing in `int[string]`  [GC-FREE]
    bool   equals(in void* a, in void* b) const;                 // e.g. `arr1 == arr2`                [GC-FREE]
    int    compare(in void* a, in void* b) const;                // e.g. `arr1 < arr2`                 [GC-FREE]
    @property size_t tsize() nothrow pure const @safe @nogc;     // e.g. `new T[n]` needs element size [GC-FREE]
    const(void)[] initializer() nothrow pure const @safe @nogc;  // e.g. `new int[3]` for T.init != 0  [GC-FREE]
    void   destroy(void* p) const;                               // e.g. `delete arr` on struct arrays [GC-FREE]
    void   postblit(void* p) const;                              // e.g. `S[] b = a.dup;` copies structs [GC-FREE]
    @property uint flags() nothrow pure const @safe @nogc;       // e.g. tells whether T contains pointers
}
class TypeInfo_Class : TypeInfo                // e.g. `typeid(MyClass)`, `new MyClass`, `cast(Derived) obj`
{
    // name, vtbl[], interfaces[] (Interface), base (TypeInfo_Class), init[], destructor, defaultConstructor, flags
}
class TypeInfo_Interface : TypeInfo {}         // e.g. `typeid(I)`
class TypeInfo_Struct : TypeInfo               // e.g. `S s1, s2; if (s1 == s2)`, struct as AA key
{
    // init, xtoHash, xopEquals, xopCmp, xtoString, xdtor, xpostblit, align
}
class TypeInfo_Array : TypeInfo {}             // e.g. `int[] a;     a ~= 1;`
class TypeInfo_StaticArray : TypeInfo {}       // e.g. `int[4] a;    a == b`
class TypeInfo_AssociativeArray : TypeInfo {}  // e.g. `int[string] aa;`
class TypeInfo_Pointer : TypeInfo {}           // e.g. `int*[] a; a ~= null;`
class TypeInfo_Enum : TypeInfo {}              // e.g. `enum E { a }  E[] list; list ~= E.a;`
class TypeInfo_Const : TypeInfo {}             // e.g. `const(int)[] a; a ~= 1;` (also Immutable, Shared, Inout)
class TypeInfo_Function : TypeInfo {}          // e.g. `typeid(void function())`
class TypeInfo_Delegate : TypeInfo {}          // e.g. `void delegate()[] handlers; handlers ~= dg;`
class TypeInfo_Vector : TypeInfo {}            // e.g. `int4 v; typeid(v)` (SIMD types, only if supported)
class TypeInfo_Tuple : TypeInfo {}             // e.g. `void f(T...)(T args) { typeid(args); }`
// Basic types need a TypeInfo too: bool, byte, ubyte, short, ushort, int, uint, long, ulong,
// float, double, real, char, wchar, dchar, void, cfloat... e.g. `new int[5]`, `[1.0, 2.0] ~ [3.0]`

struct ModuleInfo                              // e.g. `static this() { ... }`, `unittest {}`, `import a;` (init order)
{
    // name, importedModules[], localClasses[], ctor/dtor/tlsctor/tlsdtor, unitTest, ictor, flags
}

// ---- Class instance hooks, called by the compiler ----
extern (C)
{
    Object _d_newclass(const TypeInfo_Class ci);           // e.g. `auto o = new MyClass();`
                                                           // WARNING [GC]: allocates the instance
    void   _d_callfinalizer(void* p);                      // e.g. `destroy(obj);` / destructor `~this() {}`  [GC-FREE]
    void   rt_finalize(void* p, bool det = true);          // e.g. `scope c = new C;` runs ~this at scope exit [GC-FREE]
    Object _d_dynamic_cast(Object o, TypeInfo_Class c);    // e.g. `auto d = cast(Derived) base;` (null if wrong) [GC-FREE]
    void*  _d_interface_cast(void* p, TypeInfo_Class c);   // e.g. `auto i = cast(IFoo) obj;`                  [GC-FREE]
    void*  _d_class_cast(Object o, TypeInfo_Class c);      // e.g. `auto b = cast(Base) derived;` with checks  [GC-FREE]
    void   _d_monitorenter(Object o);                      // e.g. `synchronized (obj) { ... }`  [GC-FREE]
    void   _d_monitorexit(Object o);                       // e.g. end of the `synchronized` block [GC-FREE]
    void   _d_initMonitor(Object o);                       // e.g. `synchronized class C {}` first use.
                                                           // WARNING [GC]: stock version allocates the monitor
}

// ============================================================================
// 3. `new` for non-class types, `delete`, closures
// ============================================================================
extern (C)
{
    void*  _d_newitemT(const TypeInfo ti);                 // e.g. `int* p = new int;` or `auto s = new S;`
                                                           // WARNING [GC]
    void*  _d_allocmemory(size_t sz);                      // e.g. `int x; auto dg = () => x; return dg;`
                                                           // WARNING [GC]: closure context is heap allocated when
                                                           // a delegate escapes its stack frame
    void   _d_delmemory(void** p);                         // e.g. `delete ptr;` (deprecated syntax)       [GC-FREE]
    void   _d_delstruct(void** p, const TypeInfo_Struct ti); // e.g. `delete structPtr;` runs ~this, frees [GC-FREE]
    void   _d_delclass(Object* p);                         // e.g. `delete obj;` (deprecated syntax)        [GC-FREE]
    void   _d_delarray_t(void[]* p, const TypeInfo_Struct ti); // e.g. `delete arr;` (deprecated syntax)    [GC-FREE]
}

// ============================================================================
// 4. Dynamic arrays (the largest source of hidden allocations)
// ============================================================================
extern (C)
{
    // ---- creating ----
    void[] _d_newarrayT(const TypeInfo ti, size_t length);        // e.g. `auto a = new int[10];`
                                                                  // WARNING [GC]
    void[] _d_newarrayiT(const TypeInfo ti, size_t length);       // e.g. `auto a = new float[10];` (init is NaN, not 0)
                                                                  // WARNING [GC]
    void[] _d_newarraymTX(const TypeInfo ti, size_t[] dims);      // e.g. `auto m = new int[][](3, 4);`
                                                                  // WARNING [GC]
    void*  _d_arrayliteralTX(const TypeInfo ti, size_t length);   // e.g. `int[] a = [x, y, z];` (non-constant elements)
                                                                  // WARNING [GC]
    void[] _adDupT(const TypeInfo ti, void[] a);                  // e.g. `auto b = a.dup;`  /  `a.idup`
                                                                  // WARNING [GC]
    // ---- growing ----
    void[] _d_arraysetlengthT(const TypeInfo ti, size_t n, void[]* p); // e.g. `a.length = 100;`
                                                                  // WARNING [GC]: grows/reallocates when n > capacity
    void[] _d_arrayappendcTX(const TypeInfo ti, ref byte[] a, size_t n); // e.g. `a ~= 5;`
                                                                  // WARNING [GC]
    void[] _d_arrayappendT(const TypeInfo ti, ref byte[] a, byte[] b);   // e.g. `a ~= b;`
                                                                  // WARNING [GC]
    void[] _d_arraycatT(const TypeInfo ti, byte[] a, byte[] b);   // e.g. `auto c = a ~ b;` / `"abc" ~ s`
                                                                  // WARNING [GC]
    void[] _d_arraycatnTX(const TypeInfo ti, byte[][] arrs);      // e.g. `auto d = a ~ b ~ c;`
                                                                  // WARNING [GC]
    size_t _d_arraycapacity(...);  // e.g. `a.capacity`                          [GC-FREE]
    size_t _d_arrayreserve(...);   // e.g. `a.reserve(1000);` WARNING [GC]: grows the block
    void   _d_arrayshrinkfit(...); // e.g. `a.length = 3; a.assumeSafeAppend();` [GC-FREE]

    // ---- copying / assigning / comparing ----
    void   _d_arraycopy(size_t size, void[] from, void[] to);                         // e.g. `dst[] = src[];`           [GC-FREE]
    void   _d_array_slice_copy(void* dst, size_t dl, void* src, size_t sl, size_t es); // e.g. `dst[0..4] = src[0..4];` [GC-FREE]
    void   _d_arraysetassign(void* p, void* value, size_t n, const TypeInfo ti);      // e.g. `a[] = 0;`                [GC-FREE]
    void   _d_arraysetctor(void* p, void* value, size_t n, const TypeInfo ti);        // e.g. `S[] a = ...; a[] = S(1);` (new elements) [GC-FREE]
    void   _d_arrayctor(const TypeInfo ti, void[] from, void[] to);                   // e.g. `S[4] b = a;` (struct copy-construct) [GC-FREE]
    void   _d_arrayassign_l(const TypeInfo ti, void[] from, void[] to);               // e.g. `structsB[] = structsA[];` (with postblit/dtor) [GC-FREE]
    void   _d_arrayassign_r(const TypeInfo ti, void[] from, void[] to);               // e.g. `structs[] = makeStructs();` [GC-FREE]
}
bool __equals(T1, T2)(scope const T1[] a, scope const T2[] b);    // e.g. `if (a == b)` on arrays, `if (s == "abc")`  [GC-FREE]
int  __cmp(T)(scope const T[] a, scope const T[] b);              // e.g. `if (a < b)` on arrays / strings             [GC-FREE]
// `cast(ubyte[]) intArray` reinterpretation is handled by `__ArrayCast` (template, no allocation) [GC-FREE]
// e.g. `auto bytes = cast(ubyte[]) ints;`

// ---- foreach over strings with decoding (UTF-8/16/32 conversion) ----
extern (C)
{
    int _aApplycd1(in char[] s, int delegate(void*) dg);          // e.g. `foreach (dchar c; "héllo") {}`   [GC-FREE]
    int _aApplycw1(in char[] s, int delegate(void*) dg);          // e.g. `foreach (wchar c; "héllo") {}`   [GC-FREE]
    int _aApplywd1(in wchar[] s, int delegate(void*) dg);         // e.g. `foreach (dchar c; "héllo"w) {}`  [GC-FREE]
    int _aApplycd2(in char[] s, int delegate(void*, void*) dg);   // e.g. `foreach (i, dchar c; "héllo") {}` [GC-FREE]
    // ...plus the reverse variants (_aApplyR*) for `foreach_reverse`, and wc/wd/dc/dw combinations
}

// ---- `switch` on strings ----
int __switch(T, caseLabels...)(/*in*/ const scope T[] condition) pure nothrow @safe @nogc;
// e.g. `switch (name) { case "a": ...; case "b": ...; default: ... }`   [GC-FREE]

// ============================================================================
// 5. Associative arrays (`V[K]`): every mutating operation can allocate
// ============================================================================
extern (C)
{
    void*  _d_assocarrayliteralTX(const TypeInfo_AssociativeArray ti, void[] keys, void[] values);
                                                       // e.g. `auto aa = ["a": 1, "b": 2];`
                                                       // WARNING [GC]
    void*  _aaGetY(void** aa, const TypeInfo_AssociativeArray ti, size_t valsz, void* pkey);
                                                       // e.g. `aa["x"] = 5;`  (insert or update)
                                                       // WARNING [GC]: inserting allocates a node and may rehash
    inout(void)* _aaGetRvalueX(inout void* aa, const TypeInfo keyti, size_t valsz, scope const void* pkey);
                                                       // e.g. `int v = aa["x"];` (throws RangeError if absent) [GC-FREE]
    inout(void)* _aaInX(inout void* aa, const TypeInfo keyti, scope const void* pkey);
                                                       // e.g. `if (auto p = "x" in aa) {}`   [GC-FREE]
    bool   _aaDelX(void* aa, const TypeInfo keyti, scope const void* pkey);
                                                       // e.g. `aa.remove("x");`              [GC-FREE]
    size_t _aaLen(inout void* aa);                     // e.g. `aa.length`                    [GC-FREE]
    void*  _aaRehash(void** paa, const TypeInfo keyti);// e.g. `aa.rehash;`        WARNING [GC]: builds a new table
    void*  _aaDup(void* aa, const TypeInfo_AssociativeArray ti); // e.g. `auto b = aa.dup;` WARNING [GC]
    void   _aaClear(void* aa);                         // e.g. `aa.clear();`                  [GC-FREE]
    void[] _aaKeys(inout void* aa, const size_t keysize, const TypeInfo tiKeyArray);
                                                       // e.g. `string[] k = aa.keys;`        WARNING [GC]: returns a new array
    void[] _aaValues(inout void* aa, const size_t keysize, const size_t valsize, const TypeInfo tiValueArray);
                                                       // e.g. `int[] v = aa.values;`         WARNING [GC]: returns a new array
    int    _aaApply(void* aa, size_t keysize, int delegate(void*) dg);
                                                       // e.g. `foreach (v; aa) {}`           [GC-FREE]
    int    _aaApply2(void* aa, size_t keysize, int delegate(void*, void*) dg);
                                                       // e.g. `foreach (k, v; aa) {}`        [GC-FREE]
    // `.byKey`, `.byValue`, `.byKeyValue` are built on a range struct over the hash table    [GC-FREE]
    // `.get(k, default)` and `.require(k, init)` map onto the lookup/insert hooks above.
}

// ============================================================================
// 6. Errors raised by language checks
// ============================================================================
// All noreturn: the program must stop or throw. Message output is up to the platform.
extern (C) @nogc nothrow noreturn
{
    void _d_assert(string file, uint line);                      // e.g. `assert(x > 0);`  failing         [GC-FREE]
    void _d_assert_msg(string msg, string file, uint line);      // e.g. `assert(x > 0, "x must be positive");`
                                                                 // (stock version may format the message: WARNING [GC] if it does)
    void _d_arraybounds_index(string file, uint line, size_t index, size_t length);  // e.g. `a[10]` with a.length == 3 [GC-FREE]
    void _d_arraybounds_slice(string file, uint line, size_t lo, size_t hi, size_t length); // e.g. `a[2..10]`         [GC-FREE]
    void _d_arraybounds(string file, uint line);                 // older non-detailed form of the above               [GC-FREE]
    void _d_switch_error(string file, uint line);                // e.g. `final switch (e) {}` with an unhandled value [GC-FREE]
    void _d_unittest(string file, uint line);                    // e.g. `unittest { assert(false); }`                 [GC-FREE]
    void _d_hidden_func();                                       // e.g. a call through an invalid hidden function     [GC-FREE]
}
// Contracts need no extra hooks: `in { assert(x); }` and `out { assert(r); }` become _d_assert calls.
// Null dereference, integer division by zero and invalid array lengths are left to the hardware/OS or to explicit checks.

// ============================================================================
// 7. Exceptions
// ============================================================================
class Throwable : Object                                 // e.g. `throw x;` requires x : Throwable
{
    string msg;       string file;  size_t line;           // e.g. `catch (Exception e) { print(e.msg); }`
    Throwable next;                                        // e.g. an exception thrown inside `scope(exit)` is chained here
    override string toString();                            // e.g. `writeln(e)`. WARNING [GC]: builds a string
    void toString(scope void delegate(in char[]) sink) const; // GC-free alternative: print through a sink      [GC-FREE]
    @nogc this(string msg, string file = __FILE__, size_t line = __LINE__); // e.g. `new Exception("oops")`
}
class Exception : Throwable {}   // e.g. `throw new Exception("bad input");`                 (caught by `catch (Exception e)`)
class Error     : Throwable {}   // e.g. `assert` failures and RangeError, not meant to be caught

extern (C)
{
    void  _d_throw_exception(Throwable t);          // e.g. `throw new Exception("x");`
                                                    // WARNING [GC]: the `new` is an allocation; the throw itself may allocate a
                                                    // stack trace (see `_d_createTrace`). Never returns.
    void* _d_createTrace(Throwable t, void* ctx);   // e.g. `catch (Exception e) { e.info }`. WARNING [GC]: builds the trace; may be a no-op
    int   _d_eh_personality(/* platform specific */);// e.g. `try { f(); } catch (MyErr e) { }` picks the matching catch/cleanup block
    // Cleanup blocks reuse the same unwinding path:
    //   `scope(exit) close(f);`, `scope(failure) rollback();`, `try { } finally { }`
}
// If the target has no unwinder, a valid minimal runtime makes `_d_throw_exception` print and abort,
// and code must then be compiled/checked as `nothrow`.

// ============================================================================
// 8. Variadics, typeid, RTTI helpers
// ============================================================================
// e.g. `void log(...) { foreach (i, t; _arguments) if (t is typeid(int)) va_arg!int(_argptr); }`
//   (D-style variadic functions get hidden `_arguments` (TypeInfo[]) and `_argptr`)  [GC-FREE]
// e.g. `void f(int[] a...) { }` called as `f(1, 2, 3)`: the compiler builds the array on the caller's stack [GC-FREE]
//   but if the callee stores it (escaping parameter), `a.dup` is needed: WARNING [GC]
// e.g. `auto ti = typeid(obj);` -> `Object.classinfo` / `TypeInfo_Class` (vtable slot 0)   [GC-FREE]
// e.g. `auto n = typeid(obj).name;` -> mangled class name string in TypeInfo_Class         [GC-FREE]
// e.g. `Object o = Object.factory("pkg.MyClass");` -> needs ModuleInfo.localClasses walk. WARNING [GC]: it calls `new`

// ============================================================================
// 9. Program start, static constructors, TLS
// ============================================================================
extern (C)
{
    int  main(int argc, char** argv);               // e.g. `void main() {}` / `int main(string[] args)`: C entry the runtime wraps
    int  _Dmain(string[] args);                     // e.g. the user's `main`, called by the runtime
    int  _d_run_main(int argc, char** argv, void* mainFunc);
                                                    // e.g. `string[] args` in `main(string[] args)`.
                                                    // WARNING [GC]: stock version allocates the args array; build it from a static buffer instead
    bool rt_init();                                 // sets up heap + registers modules + runs `static this()` [GC-FREE]
    bool rt_term();                                 // runs `static ~this()` and frees runtime state          [GC-FREE]
    void _d_dso_registry(void* data);               // e.g. every module's `ModuleInfo` is registered here at startup [GC-FREE]
}
// e.g. `static this() { table = ...; }`      -> run in dependency order from ModuleInfo.ctor / tlsctor
// e.g. `static ~this() { cleanup(); }`       -> run in reverse order from ModuleInfo.dtor
// e.g. `int counter;` (module scope)         -> thread-local by default: runtime must give each thread its own copy
// e.g. `__gshared int counter;` / `shared`   -> one copy, no runtime support needed
// e.g. `shared static this() {}`             -> run once, not per thread
