module mc.list;

import utils;
import core.stdc.string : memcpy;

// a list that keeps its memory
struct List(T) {
	Vector!T items;
	size_t count;

	void clear() {
		count = 0;
	}
	void add(T t) {
		if (count >= items.length) items.resize(count * 2 + 64);
		items[count++] = t;
	}
	void set(const(T)[] from) {
		if (items.length < from.length) items.resize(from.length + from.length / 2);
		if (from.length > 0) memcpy(items.ptr, from.ptr, from.length * T.sizeof);
		count = from.length;
	}
	const(T)[] slice() const {
		return count == 0 ? null : items.t[0 .. count];
	}
}
