module mc.threads;

// The few things that two threads need to work together, for posix and windows

version (Windows) {
	private extern (Windows) nothrow @nogc {
		void* CreateThread(void* security, size_t stack, void* start, void* argument, uint flags, uint* id);
		uint WaitForSingleObject(void* handle, uint milliseconds);
		int CloseHandle(void* handle);
		void* CreateEventA(void* security, int manual, int set, const(char)* name);
		int SetEvent(void* event);
		void InitializeCriticalSection(void* section);
		void DeleteCriticalSection(void* section);
		void EnterCriticalSection(void* section);
		void LeaveCriticalSection(void* section);
	}
} else {
	import core.sys.posix.pthread;
	import core.sys.posix.sys.time : gettimeofday, timeval;
	import core.sys.posix.time : timespec;
}

// only one thread at a time gets between lock() and unlock(). Has to stay where it is in memory
struct Mutex {
	@disable this(ref return scope Mutex rhs);
	version (Windows) {
		private align(8) ubyte[64] section; // (a CRITICAL_SECTION has 40 bytes)
		void initialize() { InitializeCriticalSection(section.ptr); }
		void dispose() { DeleteCriticalSection(section.ptr); }
		void lock() { EnterCriticalSection(section.ptr); }
		void unlock() { LeaveCriticalSection(section.ptr); }
	} else {
		private pthread_mutex_t mutex;
		void initialize() { pthread_mutex_init(&mutex, null); }
		void dispose() { pthread_mutex_destroy(&mutex); }
		void lock() { pthread_mutex_lock(&mutex); }
		void unlock() { pthread_mutex_unlock(&mutex); }
	}
}

// One thread waits until another one calls set(). A set() before the wait is not lost, and one wait uses it up
struct Signal {
	@disable this(ref return scope Signal rhs);
	version (Windows) {
		private void* event;
		void initialize() { event = CreateEventA(null, 0, 0, null); }
		void dispose() { CloseHandle(event); }
		void set() { SetEvent(event); }
		// false if nothing happened for that long
		bool wait(double seconds) { return WaitForSingleObject(event, cast(uint) (seconds * 1000 + 0.999)) == 0; }
	} else {
		private pthread_mutex_t mutex;
		private pthread_cond_t condition;
		private bool isSet;
		void initialize() {
			pthread_mutex_init(&mutex, null);
			pthread_cond_init(&condition, null);
		}
		void dispose() {
			pthread_cond_destroy(&condition);
			pthread_mutex_destroy(&mutex);
		}
		void set() {
			pthread_mutex_lock(&mutex);
			isSet = true;
			pthread_cond_signal(&condition);
			pthread_mutex_unlock(&mutex);
		}
		// false if nothing happened for that long
		bool wait(double seconds) {
			timeval now;
			gettimeofday(&now, null);
			timespec until;
			until.tv_sec = now.tv_sec + cast(long) seconds;
			long nanoseconds = now.tv_usec * 1000L + cast(long) ((seconds - cast(long) seconds) * 1e9);
			until.tv_sec += nanoseconds / 1_000_000_000;
			until.tv_nsec = nanoseconds % 1_000_000_000;
			pthread_mutex_lock(&mutex);
			while (!isSet) {
				if (pthread_cond_timedwait(&condition, &mutex, &until) != 0) break;
			}
			bool result = isSet;
			isSet = false;
			pthread_mutex_unlock(&mutex);
			return result;
		}
	}
}

// runs a function with one argument. Has to stay where it is in memory
struct Thread {
	@disable this(ref return scope Thread rhs);
	private void function(void*) run;
	private void* argument;
	bool started;
	version (Windows) {
		private void* handle;
		private static extern (Windows) uint entry(void* self) {
			Thread* t = cast(Thread*) self;
			t.run(t.argument);
			return 0;
		}
	} else {
		private pthread_t handle;
		private static extern (C) void* entry(void* self) {
			Thread* t = cast(Thread*) self;
			t.run(t.argument);
			return null;
		}
	}

	bool start(void function(void*) run, void* argument) {
		this.run = run;
		this.argument = argument;
		version (Windows) {
			handle = CreateThread(null, 0, cast(void*) &entry, &this, 0, null);
			started = handle !is null;
		} else {
			started = pthread_create(&handle, null, &entry, &this) == 0;
		}
		return started;
	}
	// waits until the function has returned
	void join() {
		if (!started) return;
		started = false;
		version (Windows) {
			WaitForSingleObject(handle, uint.max);
			CloseHandle(handle);
		} else {
			pthread_join(handle, null);
		}
	}
}
