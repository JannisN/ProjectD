module mc.net;

// Non blocking tcp sockets (posix and winsock) and framed connections.

import functions;
import utils;
import mc.protocol;

version (Posix) {
	import core.sys.posix.sys.socket;
	import core.sys.posix.netinet.in_;
	import core.sys.posix.netinet.tcp;
	import core.sys.posix.arpa.inet;
	import core.sys.posix.unistd;
	import core.sys.posix.fcntl;
	import core.sys.posix.signal;
	import core.sys.posix.time : nanosleep, timespec;
	import core.stdc.errno;

	alias Socket = int;
	enum Socket invalidSocket = -1;
} else version (Windows) {
	import core.sys.windows.winsock2;
	import core.sys.windows.windows : Sleep;

	alias Socket = SOCKET;
	enum Socket invalidSocket = INVALID_SOCKET;
} else {
	static assert(false, "no sockets for this platform");
}

bool netInit() {
	version (Posix) {
		// a closed connection must not kill the process
		signal(SIGPIPE, SIG_IGN);
		return true;
	} else {
		WSADATA data;
		return WSAStartup(0x0202, &data) == 0;
	}
}

void sleepMs(uint ms) {
	version (Posix) {
		timespec ts;
		ts.tv_sec = ms / 1000;
		ts.tv_nsec = (ms % 1000) * 1_000_000;
		nanosleep(&ts, null);
	} else {
		Sleep(ms);
	}
}

void closeSocket(Socket s) {
	version (Posix) {
		close(s);
	} else {
		closesocket(s);
	}
}

private bool setNonBlocking(Socket s) {
	version (Posix) {
		int flags = fcntl(s, F_GETFL, 0);
		return flags >= 0 && fcntl(s, F_SETFL, flags | O_NONBLOCK) >= 0;
	} else {
		uint mode = 1;
		return ioctlsocket(s, FIONBIO, &mode) == 0;
	}
}

private bool wouldBlock() {
	version (Posix) {
		return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR;
	} else {
		return WSAGetLastError() == WSAEWOULDBLOCK;
	}
}

// only dotted ipv4 addresses and localhost
private bool parseAddress(const(char)[] host, out uint address) {
	if (host == "localhost") {
		address = 0x7f000001;
		return true;
	}
	uint value = 0;
	int parts = 0;
	uint current = 0;
	bool digits = false;
	foreach (c; host) {
		if (c >= '0' && c <= '9') {
			current = current * 10 + (c - '0');
			digits = true;
			if (current > 255) return false;
		} else if (c == '.' && digits) {
			value = (value << 8) | current;
			parts++;
			current = 0;
			digits = false;
		} else {
			return false;
		}
	}
	if (!digits || parts != 3) return false;
	address = (value << 8) | current;
	return true;
}

Socket netListen(ushort port) {
	Socket s = socket(AF_INET, SOCK_STREAM, 0);
	if (s == invalidSocket) return invalidSocket;
	int one = 1;
	setsockopt(s, SOL_SOCKET, SO_REUSEADDR, cast(const(char)*) &one, one.sizeof);
	sockaddr_in a;
	a.sin_family = AF_INET;
	a.sin_port = htons(port);
	a.sin_addr.s_addr = htonl(INADDR_ANY);
	if (bind(s, cast(sockaddr*) &a, a.sizeof) != 0 || listen(s, 16) != 0 || !setNonBlocking(s)) {
		closeSocket(s);
		return invalidSocket;
	}
	return s;
}

// invalidSocket if nobody is waiting
Socket netAccept(Socket listener) {
	Socket s = accept(listener, null, null);
	if (s == invalidSocket) return invalidSocket;
	setNonBlocking(s);
	int one = 1;
	setsockopt(s, IPPROTO_TCP, TCP_NODELAY, cast(const(char)*) &one, one.sizeof);
	return s;
}

// blocks until connected
Socket netConnect(const(char)[] host, ushort port) {
	uint address;
	if (!parseAddress(host, address)) return invalidSocket;
	Socket s = socket(AF_INET, SOCK_STREAM, 0);
	if (s == invalidSocket) return invalidSocket;
	sockaddr_in a;
	a.sin_family = AF_INET;
	a.sin_port = htons(port);
	a.sin_addr.s_addr = htonl(address);
	if (connect(s, cast(sockaddr*) &a, a.sizeof) != 0) {
		closeSocket(s);
		return invalidSocket;
	}
	setNonBlocking(s);
	int one = 1;
	setsockopt(s, IPPROTO_TCP, TCP_NODELAY, cast(const(char)*) &one, one.sizeof);
	return s;
}

// a socket with message framing and buffers for both directions
struct Connection {
	Socket socket = invalidSocket;
	bool closed = true;
	ByteBuffer inBuffer;
	ByteBuffer outBuffer;
	private size_t consumeNext;

	@disable this(ref return scope Connection rhs);
	~this() {
		close();
	}
	void open(Socket s) {
		socket = s;
		closed = s == invalidSocket;
	}
	void close() {
		if (socket != invalidSocket) {
			closeSocket(socket);
			socket = invalidSocket;
		}
		closed = true;
	}
	// builds a message with the writer function, it is sent with the next flush
	void send(Fill)(MsgType type, Fill fill) {
		size_t start = outBuffer.length;
		Writer w = Writer(&outBuffer);
		w.u32(0); // length, set below
		w.u8(type);
		fill(w);
		uint length = cast(uint) (outBuffer.length - start - 4);
		outBuffer.data[start] = cast(ubyte) length;
		outBuffer.data[start + 1] = cast(ubyte) (length >> 8);
		outBuffer.data[start + 2] = cast(ubyte) (length >> 16);
		outBuffer.data[start + 3] = cast(ubyte) (length >> 24);
	}
	void sendEmpty(MsgType type) {
		send(type, (ref Writer w) {});
	}
	void flush() {
		while (!closed && outBuffer.length > 0) {
			version (linux) {
				auto n = .send(socket, outBuffer.data, outBuffer.length, MSG_NOSIGNAL);
			} else {
				auto n = .send(socket, cast(const(char)*) outBuffer.data, cast(int) outBuffer.length, 0);
			}
			if (n > 0) {
				outBuffer.consume(n);
			} else if (n < 0 && wouldBlock()) {
				return;
			} else {
				close();
				return;
			}
		}
	}
	// reads everything that is available
	void receive() {
		ubyte[4096] tmp;
		while (!closed) {
			version (Posix) {
				auto n = recv(socket, tmp.ptr, tmp.length, 0);
			} else {
				auto n = recv(socket, cast(char*) tmp.ptr, cast(int) tmp.length, 0);
			}
			if (n > 0) {
				inBuffer.append(tmp.ptr, n);
				if (inBuffer.length > 4 * maxMessageSize) {
					close();
				}
			} else if (n < 0 && wouldBlock()) {
				return;
			} else {
				close(); // 0 = closed by the other side
				return;
			}
		}
	}
	// the payload is valid until the next call
	bool next(out MsgType type, out const(ubyte)[] payload) {
		if (consumeNext > 0) {
			inBuffer.consume(consumeNext);
			consumeNext = 0;
		}
		if (inBuffer.length < 5) return false;
		uint length = inBuffer.data[0] | (inBuffer.data[1] << 8) | (inBuffer.data[2] << 16) | (cast(uint) inBuffer.data[3] << 24);
		if (length < 1 || length > maxMessageSize) {
			close();
			return false;
		}
		if (inBuffer.length < 4 + length) return false;
		type = cast(MsgType) inBuffer.data[4];
		payload = inBuffer.data[5 .. 4 + length];
		consumeNext = 4 + length;
		return true;
	}
}
