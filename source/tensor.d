module tensor;

import utils;

struct Tensor(T, Args...) if (isValueCompatible!(size_t, Args)) {
	this(Args2...)(Args2 args) {
		static foreach (i; 0 .. args.length) {
			data[i] = args[i];
		}
	}
	T[multiplyArgs!(Args)] data;
	/*ref T opCall(Args2...)(Args2 args) const {
		static assert(args.length == Args.length);
		size_t index;
		static foreach (i; 0 .. args.length) {
			index += args[i] * multiplyArgs!(Args[i + 1 .. $]);
		}
		return cast(T)data[index];
	}*/
	ref T opIndex(Args2...)(Args2 args) const {
		static assert(args.length == Args.length);
		size_t index;
		static foreach (i; 0 .. args.length) {
			index += args[i] * multiplyArgs!(Args[i + 1 .. $]);
		}
		return cast(T)data[index];
	}
}

private bool isIn(size_t v, const size_t[] arr) {
	foreach (x; arr) {
		if (x == v) {
			return true;
		}
	}
	return false;
}

/// Dimensions of a Tensor type as an array.
private template tensorDims(TT) {
	static if (is(TT == Tensor!(T, Args), T, Args...)) {
		enum size_t[] tensorDims = [Args];
	} else {
		static assert(false, "not a Tensor");
	}
}

/// Remove the indices listed in `skip` from `dims` (keeps order).
private size_t[] freeDimsOf(const size_t[] dims, const size_t[] skip) {
	size_t[] result;
	foreach (i, d; dims) {
		if (!isIn(i, skip)) {
			result ~= d;
		}
	}
	return result;
}

/// Type of the dimension arguments of a Tensor (e.g. int for Tensor!(double, 2, 3)); int for rank 0.
private template dimType(TT) {
	static if (is(TT == Tensor!(T, Args), T, Args...)) {
		static if (Args.length > 0) {
			alias dimType = typeof(Args[0]);
		} else {
			alias dimType = int;
		}
	}
}

private template TensorOfDims(T, D, size_t[] dims) {
	import std.meta : AliasSeq;
	template Build(size_t i) {
		static if (i == dims.length) {
			alias Build = AliasSeq!();
		} else {
			alias Build = AliasSeq!(cast(D) dims[i], Build!(i + 1));
		}
	}
	alias TensorOfDims = Tensor!(T, Build!0);
}

/**
 * Contracts tensor `a` with tensor `b`.
 * `ia[k]` (an axis of `a`) is summed against `ib[k]` (an axis of `b`).
 * The result has the remaining axes of `a` (in order) followed by the remaining axes of `b`.
 * Contracting nothing yields the outer product; contracting everything yields a rank-0 tensor.
 *
 * Example: matrix product  C[i,k] = sum_j A[i,j] * B[j,k]
 *   auto c = contract!([1], [0])(a, b);
 */
auto contract(size_t[] ia, size_t[] ib, T, TA, TB)(const ref TA a, const ref TB b) {
	enum size_t[] dimsA = tensorDims!TA;
	enum size_t[] dimsB = tensorDims!TB;
	static assert(ia.length == ib.length, "contract: index lists must have the same length");
	static foreach (k; 0 .. ia.length) {
		static assert(ia[k] < dimsA.length, "contract: index out of range for first tensor");
		static assert(ib[k] < dimsB.length, "contract: index out of range for second tensor");
		static assert(dimsA[ia[k]] == dimsB[ib[k]], "contract: contracted dimensions must match");
		static foreach (l; 0 .. k) {
			static assert(ia[k] != ia[l], "contract: duplicate index in first tensor");
			static assert(ib[k] != ib[l], "contract: duplicate index in second tensor");
		}
	}
	enum size_t[] freeA = freeDimsOf(dimsA, ia);
	enum size_t[] freeB = freeDimsOf(dimsB, ib);
	static if (dimsA.length > 0) {
		alias D = dimType!TA;
	} else {
		alias D = dimType!TB;
	}
	alias R = TensorOfDims!(T, D, freeA ~ freeB);

	// row-major strides
	size_t[dimsA.length] strideA;
	size_t[dimsB.length] strideB;
	{
		size_t s = 1;
		foreach_reverse (i; 0 .. dimsA.length) {
			strideA[i] = s;
			s *= dimsA[i];
		}
		s = 1;
		foreach_reverse (i; 0 .. dimsB.length) {
			strideB[i] = s;
			s *= dimsB[i];
		}
	}
	// strides/extents of the free axes and of the summed axes
	size_t[freeA.length + freeB.length] outDim, outStrideA, outStrideB;
	{
		size_t n = 0;
		foreach (i; 0 .. dimsA.length) {
			if (!isIn(i, ia)) {
				outDim[n] = dimsA[i];
				outStrideA[n] = strideA[i];
				outStrideB[n] = 0;
				n++;
			}
		}
		foreach (i; 0 .. dimsB.length) {
			if (!isIn(i, ib)) {
				outDim[n] = dimsB[i];
				outStrideA[n] = 0;
				outStrideB[n] = strideB[i];
				n++;
			}
		}
	}
	size_t[ia.length] sumDim, sumStrideA, sumStrideB;
	size_t sumCount = 1;
	static foreach (k; 0 .. ia.length) {
		sumDim[k] = dimsA[ia[k]];
		sumStrideA[k] = strideA[ia[k]];
		sumStrideB[k] = strideB[ib[k]];
		sumCount *= dimsA[ia[k]];
	}

	R result;
	foreach (r; 0 .. result.data.length) {
		size_t offA = 0, offB = 0, rem = r;
		foreach_reverse (n; 0 .. outDim.length) {
			immutable idx = rem % outDim[n];
			rem /= outDim[n];
			offA += idx * outStrideA[n];
			offB += idx * outStrideB[n];
		}
		T sum = 0;
		foreach (c; 0 .. sumCount) {
			size_t oa = offA, ob = offB, crem = c;
			foreach_reverse (k; 0 .. sumDim.length) {
				immutable idx = crem % sumDim[k];
				crem /= sumDim[k];
				oa += idx * sumStrideA[k];
				ob += idx * sumStrideB[k];
			}
			sum += a.data[oa] * b.data[ob];
		}
		result.data[r] = sum;
	}
	return result;
}

/// Convenience overload: element type is deduced from the first tensor.
auto contract(size_t[] ia, size_t[] ib, TA, TB)(const ref TA a, const ref TB b) {
	import std.traits : Unqual;
	return contract!(ia, ib, Unqual!(typeof(a.data[0])), TA, TB)(a, b);
}

unittest {
	// matrix product
	auto a = Tensor!(double, 2, 3)(1.0, 2, 3, 4, 5, 6);
	auto b = Tensor!(double, 3, 2)(7.0, 8, 9, 10, 11, 12);
	auto c = contract!([1], [0])(a, b);
	static assert(is(typeof(c) == Tensor!(double, 2, 2)));
	assert(c.data == [58, 64, 139, 154]);
	// full contraction (dot product / trace-like), rank 0
	auto d = contract!([0, 1], [1, 0])(a, b);
	static assert(is(typeof(d) == Tensor!(double)));
	assert(d.data[0] == 1 * 7 + 2 * 9 + 3 * 11 + 4 * 8 + 5 * 10 + 6 * 12);
	// outer product
	auto e = contract!([], [])(a, b);
	static assert(is(typeof(e) == Tensor!(double, 2, 3, 3, 2)));
	assert(e.data[0] == 7 && e.data[$ - 1] == 72);
}

/// Compile-time parser for einsum-style expressions, see `einsum`.
string einsumCode(string expr) {
	import functions : to;

	struct Factor {
		string name;
		string[] idx;
	}

	Factor[] factors;
	size_t i = 0;
	void skipWs() {
		while (i < expr.length && (expr[i] == ' ' || expr[i] == '\t')) {
			i++;
		}
	}

	string ident() {
		skipWs();
		size_t start = i;
		while (i < expr.length && ((expr[i] >= 'a' && expr[i] <= 'z') || (expr[i] >= 'A' && expr[i] <= 'Z') || (expr[i] >= '0' && expr[i] <= '9') || expr[i] == '_')) {
			i++;
		}
		assert(i > start, "einsum: identifier expected in \"" ~ expr ~ "\"");
		return expr[start .. i];
	}

	void expect(char c) {
		skipWs();
		assert(i < expr.length && expr[i] == c, "einsum: expected '" ~ c ~ "' in \"" ~ expr ~ "\"");
		i++;
	}

	while (true) {
		Factor f;
		f.name = ident();
		expect('[');
		while (true) {
			f.idx ~= ident();
			skipWs();
			if (i < expr.length && expr[i] == ',') {
				i++;
			} else {
				break;
			}
		}
		expect(']');
		factors ~= f;
		skipWs();
		if (i < expr.length && expr[i] == '*') {
			i++;
		} else {
			break;
		}
	}
	assert(i == expr.length, "einsum: unexpected trailing input in \"" ~ expr ~ "\"");
	assert(factors.length == 2, "einsum: exactly two tensors are required");

	foreach (f; factors) {
		foreach (x, s; f.idx) {
			foreach (y; 0 .. x) {
				assert(f.idx[y] != s, "einsum: repeated index within one tensor (trace) is not supported");
			}
		}
	}
	string la, lb;
	foreach (ka, sa; factors[0].idx) {
		foreach (kb, sb; factors[1].idx) {
			if (sa == sb) {
				la ~= (la.length ? ", " : "") ~ ka.to!string;
				lb ~= (lb.length ? ", " : "") ~ kb.to!string;
			}
		}
	}
	return "tensor.contract!([" ~ la ~ "], [" ~ lb ~ "])(" ~ factors[0].name ~ ", " ~ factors[1].name ~ ")";
}

/// `mixin(einsum!"a[i,j] * b[j,k]")` == `contract!([1], [0])(a, b)`; indices shared by both tensors are summed.
enum einsum(string expr) = einsumCode(expr);

unittest {
	static assert(einsum!"a[i,j] * b[j,k]" == "tensor.contract!([1], [0])(a, b)");
	static assert(einsum!"x[i,j,k]*y[k,j]" == "tensor.contract!([1, 2], [1, 0])(x, y)");
	static assert(einsum!"a[i] * b[j]" == "tensor.contract!([], [])(a, b)");
	auto a = Tensor!(double, 2, 3)(1.0, 2, 3, 4, 5, 6);
	auto b = Tensor!(double, 3, 2)(7.0, 8, 9, 10, 11, 12);
	auto c = mixin(einsum!"a[i,j] * b[j,k]");
	auto d = mixin(einsum!q{
	a[i,j] * b[j,k]
	});
	assert(c.data == [58, 64, 139, 154]);
}
