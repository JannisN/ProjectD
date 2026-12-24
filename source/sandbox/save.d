module sandbox.save;

// Saves the whole world into one file and loads it again. The format is only valid for the version that wrote it.

import object;
import sandbox.math;
import sandbox.shapes;
import sandbox.bodies;
import sandbox.solver;
import sandbox.terrain;
import sandbox.water;
import sandbox.effects;
import sandbox.landslide;
import sandbox.player;
import core.stdc.stdio;

enum const(char)* saveName = "sandbox.save";
private enum uint magic = 0x53424F58 + Part.sizeof * 256 + Span.sizeof;
private enum size_t nodes = cast(size_t)sizeX * sizeY * sizeZ;

private struct Header {
	uint magic;
	int bodyCount, springCount;
	Player player;
}
private struct SavedBody {
	int parts;
	bool fixed, built;
	Vec3 middle, position, velocity, spin;
	Quaternion rotation;
	float fuse;
}

bool saveWorld(const(char)* name, ref const Player player) {
	FILE* f = fopen(name, "wb");
	if (f is null) return false;
	bool ok = true;
	void write(const(void)* data, size_t size) { if (size > 0) ok &= fwrite(data, 1, size, f) == size; }
	Header h;
	h.magic = magic;
	foreach (ref b; bodies[]) h.bodyCount += b.used;
	h.springCount = springs.length;
	h.player = player;
	write(&h, h.sizeof);
	write(field, nodes * float.sizeof);
	write(ground, nodes);
	write(spanCount.ptr, spanCount.length);
	write(spans.ptr, spans.length * Span.sizeof);
	write(springs.data, springs.length * Spring.sizeof);
	foreach (ref b; bodies[]) {
		if (!b.used) continue;
		SavedBody s = SavedBody(b.parts.length, b.fixed, b.built, b.middle, b.position, b.velocity, b.spin, b.rotation, b.fuse);
		write(&s, s.sizeof);
		write(b.parts.data, b.parts.length * Part.sizeof);
	}
	ok &= fclose(f) == 0;
	return ok;
}

bool loadWorld(const(char)* name, ref Player player) {
	FILE* f = fopen(name, "rb");
	if (f is null) return false;
	scope(exit) fclose(f);
	Header h;
	if (fread(&h, h.sizeof, 1, f) != 1 || h.magic != magic) return false;
	bool ok = true;
	void read(void* data, size_t size) { if (size > 0) ok &= fread(data, 1, size, f) == size; }
	foreach (int i, ref b; bodies[]) if (b.used) removeBody(i);
	forgetContacts();
	particles.clear();
	edits.clear();
	grab.index = -1;
	player = h.player;
	player.lastPosition = player.position;
	read(field, nodes * float.sizeof);
	read(ground, nodes);
	initWater(); // the links are made for the loaded terrain
	read(spanCount.ptr, spanCount.length);
	read(spans.ptr, spans.length * Span.sizeof);
	springs.resize(max(h.springCount, 0));
	read(springs.data, springs.length * Spring.sizeof);
	foreach (i; 0 .. h.bodyCount) {
		SavedBody s;
		read(&s, s.sizeof);
		if (!ok || s.parts <= 0 || s.parts > 100_000) return false;
		Body* b = &bodies[newBody()];
		b.fixed = s.fixed;
		b.built = s.built;
		b.middle = s.middle;
		b.position = b.lastPosition = s.position;
		b.rotation = b.lastRotation = s.rotation;
		b.parts.resize(s.parts);
		read(b.parts.data, s.parts * Part.sizeof);
		updateMass(*b);
		b.velocity = s.velocity;
		b.spin = s.spin;
		b.fuse = s.fuse;
	}
	resetErosion();
	resetLandslides();
	// the structures belong to the shape of the columns: everything is linked again, the water stays
	rebuildSpans(Vec3(0, 0, 0), Vec3(worldX, worldY, worldZ));
	chunkDirty[] = true;
	return ok;
}
