module mc.chat;

// Chat: the received lines and the line that is being typed. No graphics or network in here.

import functions;
import utils;

enum int chatLines = 32; // how many lines are remembered
enum int maxChatLength = 200; // of a typed message
private enum int storedLength = 255; // longest string of the protocol

struct ChatLine {
	char[storedLength] text;
	ubyte length;
	double time; // when it arrived
}

struct ChatLog {
	ChatLine[chatLines] lines; // ring buffer
	uint total; // lines ever added

	void add(const(char)[] text, double time) {
		ChatLine* l = &lines[total % chatLines];
		size_t n = text.length > storedLength ? storedLength : text.length;
		// the font only has printable ascii
		foreach (i; 0 .. n) l.text[i] = (text[i] >= 32 && text[i] < 127) ? text[i] : '?';
		l.length = cast(ubyte) n;
		l.time = time;
		total++;
	}
	int count() {
		return total < chatLines ? cast(int) total : chatLines;
	}
	// back = 0 is the newest line
	const(char)[] get(int back, ref double time) {
		ChatLine* l = &lines[(total - 1 - back) % chatLines];
		time = l.time;
		return l.text[0 .. l.length];
	}
	void clear() {
		total = 0;
	}
}

struct ChatInput {
	bool open;
	char[maxChatLength] text;
	int length;
	// earlier messages, up and down go through them
	private char[maxChatLength][16] history;
	private int[16] historyLength;
	private int historyCount;
	private int historyBack; // 0: the new line

	void start(const(char)[] initial) {
		open = true;
		length = 0;
		historyBack = 0;
		foreach (c; initial) type(c);
	}
	void type(uint c) {
		if (c >= 32 && c < 127 && length < maxChatLength) text[length++] = cast(char) c;
	}
	void backspace() {
		if (length > 0) length--;
	}
	const(char)[] current() {
		return text[0 .. length];
	}
	void cancel() {
		open = false;
		length = 0;
	}
	// closes the input, the result is valid until the next call of submit
	const(char)[] submit() {
		open = false;
		if (length == 0) return null;
		int slot = historyCount % 16;
		history[slot][0 .. length] = text[0 .. length];
		historyLength[slot] = length;
		historyCount++;
		return history[slot][0 .. length];
	}
	// direction +1: older, -1: newer
	void browse(int direction) {
		int available = historyCount < 16 ? historyCount : 16;
		int back = historyBack + direction;
		if (back < 0 || back > available) return;
		historyBack = back;
		if (back == 0) {
			length = 0;
			return;
		}
		int slot = (historyCount - back) % 16;
		length = historyLength[slot];
		text[0 .. length] = history[slot][0 .. length];
	}
}
