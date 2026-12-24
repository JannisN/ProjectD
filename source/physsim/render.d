module physsim.render;

// Draws the world: shadow map, scene into a multisampled hdr target, water in screen space, tone mapping.

import object;
import wasm.gl;
import physsim.math;
import physsim.shapes;
import physsim.world;
import physsim.game;
import physsim.soft;
import physsim.water : DropPoint, collectDrops, drops, h, particlesPerCell;
import physsim.platform;

enum int shadowSize = 2048;
enum BlendMode { off, alpha, add }
enum float near = 0.1f, far = 200;

// program that remembers the locations of its uniforms
struct Program {
	ShaderProgram program;
	private string[40] names;
	private int[40] locations;
	private int count;

	this(string vertex, string fragment) { program = ShaderProgram(vertex, fragment); }
	void use() { program.use(); }
	int location(string name) {
		foreach (i; 0 .. count) {
			if (names[i].ptr is name.ptr) return locations[i]; // the names are literals
		}
		names[count] = name;
		locations[count] = program.uniform(name);
		return locations[count++];
	}
	void set(string name, int v) { glUniform1i(location(name), v); }
	void set(string name, float v) { glUniform1f(location(name), v); }
	void set(string name, float x, float y) { glUniform2f(location(name), x, y); }
	void set(string name, Vec3 v) { glUniform3f(location(name), v.x, v.y, v.z); }
	void set(string name, ref const Mat4 m) { glUniformMatrix4fv(location(name), cast(float[])m.m[]); }
	void texture(string name, int unit, int texture) {
		glBindTexture(unit, texture);
		glUniform1i(location(name), unit);
	}
}

private enum string common = import("common.glsl");
private enum string screenVertex = import("screen.vert");

struct MeshRange { int first, count; }

struct Renderer {
	private Program background, object, softObject, shadow, softShadow, line, output;
	private Program waterDepth, waterThickness, waterSmooth, waterNormal, water, particle;
	private int waterArray, waterBuffer;
	private int depthTarget, smoothTarget, normalTarget, thicknessTarget, finalTarget;
	private int waterWidth, waterHeight;
	private List!DropPoint points;
	private int emptyArray, objectArray, lineArray, softArray;
	private int softBuffer, softIndices, softIndexCount, shownVersion = -1;
	private List!float softVertices;
	private List!Vec3 softNormals;
	private int meshBuffer, instanceBuffer;
	private MeshRange[shapeKinds] meshes;
	private int shadowTarget, shadowTexture;
	private int sceneTarget, resolvedTarget;
	private int width, height;
	private Mat4 viewProjection, shadowMatrix;
	private float time = 0;
	private List!float[shapeKinds] instances;

	void initialize() {
		background = Program(screenVertex, common ~ import("background.frag"));
		object = Program(import("object.vert"), common ~ import("object.frag"));
		shadow = Program(import("object.vert"), import("shadow.frag"));
		softObject = Program(import("soft.vert"), common ~ import("soft.frag"));
		softShadow = Program(import("soft.vert"), import("shadow.frag"));
		line = Program(import("line.vert"), common ~ import("line.frag"));
		output = Program(screenVertex, import("output.frag"));
		enum string ray = import("water_ray.glsl");
		waterDepth = Program(import("water.vert"), ray ~ import("water_depth.frag"));
		waterThickness = Program(import("water.vert"), ray ~ import("water_thickness.frag"));
		waterSmooth = Program(screenVertex, ray ~ import("water_smooth.frag"));
		waterNormal = Program(screenVertex, ray ~ import("water_normal.frag"));
		water = Program(screenVertex, common ~ import("water.frag"));
		particle = Program(common ~ import("particle.vert"), common ~ import("particle.frag"));
		emptyArray = glCreateVertexArray();
		buildMeshes();
		shadowTarget = glCreateShadowTarget(shadowSize);
		shadowTexture = glTargetTexture(shadowTarget, 1);
	}

	// ---- meshes -------------------------------------------------------------------------

	private void buildMeshes() {
		List!float v;
		void put(Vec3 p, Vec3 n) {
			foreach (f; [p.x, p.y, p.z, n.x, n.y, n.z].staticArray) v.put(f);
		}
		// ball
		enum int columns = 32, rows = 18;
		Vec3 point(int c, int r) {
			float a = 2 * pi * c / columns, b = pi * r / rows;
			return Vec3(cosf(a) * sinf(b), cosf(b), -sinf(a) * sinf(b));
		}
		foreach (r; 0 .. rows) foreach (c; 0 .. columns) {
			Vec3 p00 = point(c, r), p10 = point(c + 1, r), p01 = point(c, r + 1), p11 = point(c + 1, r + 1);
			put(p00, p00); put(p01, p01); put(p11, p11);
			put(p00, p00); put(p11, p11); put(p10, p10);
		}
		meshes[ShapeKind.ball] = MeshRange(0, v.length / 6);
		foreach (kind; ShapeKind.box .. ShapeKind.icosahedron + 1) {
			int first = v.length / 6;
			Hull* h = getShape(cast(ShapeKind)kind, Vec3(1, 1, 1)).hull;
			foreach (f; 0 .. h.faceCount) {
				bool smooth = kind == ShapeKind.cylinder && abs(h.normals[f].y) < 0.5f;
				Vec3 normal(Vec3 p) { return smooth ? Vec3(p.x, 0, p.z) : h.normals[f]; }
				foreach (m; 1 .. h.faceSizes[f] - 1) {
					foreach (i; [0, m, m + 1].staticArray) {
						Vec3 p = h.vertices[h.faces[f][i]];
						put(p, normal(p));
					}
				}
			}
			meshes[kind] = MeshRange(first, v.length / 6 - first);
		}
		meshBuffer = glCreateBuffer();
		glBindBuffer(meshBuffer);
		glBufferData(v[]);
		v.free();
		instanceBuffer = glCreateBuffer();

		foreach (array; [&objectArray, &lineArray].staticArray) {
			*array = glCreateVertexArray();
			glBindVertexArray(*array);
			glBindBuffer(meshBuffer);
			foreach (i; 0 .. 2) {
				glEnableVertexAttribArray(i);
				glVertexAttribPointerInterleaved(i, 3, 6, i * 3);
			}
		}
		softBuffer = glCreateBuffer();
		softIndices = glCreateBuffer();
		softArray = glCreateVertexArray();
		glBindVertexArray(softArray);
		glBindBuffer(softBuffer);
		glBindIndexBuffer(softIndices);
		foreach (i; 0 .. 3) {
			glEnableVertexAttribArray(i);
			glVertexAttribPointerInterleaved(i, 3, 9, i * 3);
		}
		glBindVertexArray(objectArray);
		foreach (i; 0 .. 4) {
			glEnableVertexAttribArray(2 + i);
			glVertexAttribDivisor(2 + i, 1);
		}
	}

	// ---- frame ----------------------------------------------------------------------------

	// part: how much of the next step is over, the last step is drawn with a delay of one step
	void draw(ref Game game, float part, float dt) {
		resize();
		time += dt;
		if (time > 3600) time = 0;
		Camera* camera = &game.camera;
		viewProjection = Mat4.perspective(camera.tanHalfFov, camera.aspect, near, far)
			* Mat4.view(camera.position, camera.right, camera.up, camera.back);
		collectInstances(part);
		collectSofts(part);

		glBlend(BlendMode.off);
		glDepthMode(DepthMode.greaterEqual);
		glClearDepth(0);
		glClearColor(0, 0, 0, 0);
		drawShadowMap();

		glBindTarget(sceneTarget);
		glViewport(0, 0, width, height);
		glClear();
		drawBackground(camera);
		drawObjects(object, viewProjection);
		setCommon(softObject, cameraPosition);
		drawSofts(softObject, viewProjection);
		drawFrame();
		glResolveTarget(sceneTarget, resolvedTarget, width, height);

		int image = resolvedTarget;
		if (drops.length > 0) {
			int first = uploadDrops(part);
			if (game.showParticles) drawParticles(camera);
			else {
				drawWater(camera, first);
				image = finalTarget;
			}
		}

		glDepthMode(DepthMode.off);
		glBindTarget(0);
		glViewport(0, 0, width, height);
		glBindVertexArray(emptyArray);
		output.use();
		output.texture("image", 0, glTargetTexture(image, 0));
		glDrawTriangles(0, 3);
	}

	private void resize() {
		int w = max(glGetWidth(), 1), h = max(glGetHeight(), 1);
		if (w == width && h == height) return;
		width = w;
		height = h;
		if (sceneTarget != 0) {
			glDeleteTarget(sceneTarget);
			glDeleteTarget(resolvedTarget);
			foreach (t; [depthTarget, smoothTarget, normalTarget, thicknessTarget, finalTarget].staticArray) glDeleteTarget(t);
		}
		sceneTarget = glCreateTarget(w, h, Format.rgba16f, 1, 4);
		resolvedTarget = glCreateTarget(w, h, Format.rgba16f, 1, 1);
		finalTarget = glCreateTarget(w, h, Format.rgba16f, 0, 1);
		// the surface is smooth, 800 lines are enough
		float scale = min(1, 800.0f / h);
		waterWidth = max(cast(int)(w * scale), 2);
		waterHeight = max(cast(int)(h * scale), 2);
		depthTarget = glCreateTarget(waterWidth, waterHeight, Format.r32f, 1, 1);
		smoothTarget = glCreateTarget(waterWidth, waterHeight, Format.r32f, 0, 1);
		normalTarget = glCreateTarget(waterWidth, waterHeight, Format.rgba16f, 0, 1);
		thicknessTarget = glCreateTarget(waterWidth / 2, waterHeight / 2, Format.rgba16f, 0, 1);
	}

	// ---- water ------------------------------------------------------------------------------

	private void setRays(ref Program p, Camera* camera, int w, int h) {
		p.use();
		p.set("cameraRight", camera.right);
		p.set("cameraUp", camera.up);
		p.set("cameraBack", camera.back);
		p.set("tanHalfFov", camera.tanHalfFov * camera.aspect, camera.tanHalfFov);
		p.set("size", w, h);
		p.set("focal", h * 0.5f / camera.tanHalfFov);
	}

	// returns how many of the points can be at the surface, they come first
	private int uploadDrops(float part) {
		int first = collectDrops(points, part, stepTime);
		if (waterArray == 0) {
			waterArray = glCreateVertexArray();
			waterBuffer = glCreateBuffer();
			glBindVertexArray(waterArray);
			glBindBuffer(waterBuffer);
			foreach (i; 0 .. 3) glEnableVertexAttribArray(i);
			glVertexAttribPointerInterleaved(0, 4, 6, 0);
			glVertexAttribPointerInterleaved(1, 1, 6, 4);
			glVertexAttribPointerInterleaved(2, 1, 6, 5);
		}
		glBindVertexArray(waterArray);
		glBindBuffer(waterBuffer);
		glBufferData((cast(float*)points.data)[0 .. points.length * 6]);
		return first;
	}

	// the particles of the simulation as balls, drawn into the finished image of the scene
	private void drawParticles(Camera* camera) {
		glBindTarget(resolvedTarget);
		glViewport(0, 0, width, height);
		glDepthMode(DepthMode.greaterEqual);
		setCommon(particle, camera.position);
		setRays(particle, camera, width, height);
		particle.set("radius", 0.045f); // the distance between resting particles is about 0.11 m
		glDrawPoints(points.length);
	}

	// Screen space fluid (van der Laan et al. 2009): distance of the closest spheres, smoothed, then normals from
	// it. The way through the water is the sum over all spheres.
	private void drawWater(Camera* camera, int first) {
		void prepare(ref Program p, int target, int w, int h) {
			glBindTarget(target);
			glViewport(0, 0, w, h);
			setRays(p, camera, w, h);
		}
		glDepthMode(DepthMode.greaterEqual);
		prepare(waterDepth, depthTarget, waterWidth, waterHeight);
		glClear();
		waterDepth.set("viewProjection", viewProjection);
		waterDepth.set("cameraPosition", camera.position);
		waterDepth.set("grow", 1.0f);
		glDrawPoints(first);

		glDepthMode(DepthMode.off);
		glBlend(BlendMode.add);
		prepare(waterThickness, thicknessTarget, waterWidth / 2, waterHeight / 2);
		glClear();
		waterThickness.set("viewProjection", viewProjection);
		waterThickness.set("cameraPosition", camera.position);
		waterThickness.set("grow", 1.4f);
		waterThickness.set("volume", h * h * h / particlesPerCell);
		glDrawPoints(points.length);
		glBlend(BlendMode.off);

		glBindVertexArray(emptyArray);
		foreach (pass; 0 .. 4) {
			prepare(waterSmooth, pass & 1 ? depthTarget : smoothTarget, waterWidth, waterHeight);
			waterSmooth.texture("image", 0, glTargetTexture(pass & 1 ? smoothTarget : depthTarget, 0));
			waterSmooth.set("direction", pass & 1 ? 0.0f : 1.0f, pass & 1 ? 1.0f : 0.0f);
			waterSmooth.set("sigma", pass < 2 ? 0.11f : 0.05f);
			glDrawTriangles(0, 3);
		}
		prepare(waterNormal, normalTarget, waterWidth, waterHeight);
		waterNormal.texture("image", 0, glTargetTexture(depthTarget, 0));
		glDrawTriangles(0, 3);

		glBindTarget(finalTarget);
		glViewport(0, 0, width, height);
		setCommon(water, camera.position);
		setRays(water, camera, width, height);
		water.set("time", time);
		water.texture("scene", 0, glTargetTexture(resolvedTarget, 0));
		water.texture("sceneDepth", 1, glTargetTexture(resolvedTarget, 1));
		water.texture("surface", 2, glTargetTexture(normalTarget, 0));
		water.texture("thickness", 3, glTargetTexture(thicknessTarget, 0));
		glDrawTriangles(0, 3);
	}

	private void setCommon(ref Program p, Vec3 camera) {
		p.use();
		p.set("cameraPosition", camera);
		p.set("shadowMatrix", shadowMatrix);
		p.set("viewProjection", viewProjection);
		p.texture("shadowMap", 7, shadowTexture);
	}

	private Vec3 cameraPosition;

	private void collectInstances(float part) {
		foreach (ref list; instances) list.clear();
		foreach (ref b; bodies[]) {
			if (b.shape.kind == ShapeKind.halfSpace) continue;
			Vec3 p = b.position;
			Quaternion q = b.rotation;
			if (part < 1 && !b.fixed) {
				p = mix(b.startPosition, p, part);
				q = approach(b.startRotation, q, part);
			}
			Vec3 x = q.rotate(Vec3(b.shape.size.x, 0, 0)), y = q.rotate(Vec3(0, b.shape.size.y, 0)), z = q.rotate(Vec3(0, 0, b.shape.size.z));
			float[16] values = [x.x, y.x, z.x, p.x, x.y, y.y, z.y, p.y, x.z, y.z, z.z, p.z, b.color.x, b.color.y, b.color.z, b.shape.kind];
			List!float* list = &instances[b.shape.kind];
			int n = list.length;
			list.resize(n + 16);
			list.data[n .. n + 16] = values[];
		}
	}

	// Surface of the soft bodies with every triangle cut into four. The new points are on curves that follow the
	// normals of the corners (PN triangles, Vlachos et al. 2001).
	private void collectSofts(float part) {
		softVertices.clear();
		void put(Vec3 p, Vec3 n, Vec3 c) {
			int i = softVertices.length;
			softVertices.resize(i + 9);
			float[9] values = [p.x, p.y, p.z, n.x, n.y, n.z, c.x, c.y, c.z];
			softVertices.data[i .. i + 9] = values[];
		}
		Vec3 at(int i) { return mix(particles[i].start, particles[i].position, part); }
		foreach (i; 0 .. particles.length) put(at(i), normals[i], softs[particles[i].soft].color);
		foreach (e; edges[]) {
			Vec3 a = at(e[0]), b = at(e[1]), na = normals[e[0]], nb = normals[e[1]];
			Vec3 p = (a + b) * 0.5f - (na * dot(b - a, na) + nb * dot(a - b, nb)) * 0.125f;
			put(p, normalize(na + nb), softs[particles[e[0]].soft].color);
		}
		if (shownVersion != softVersion) {
			shownVersion = softVersion;
			updateSoftIndices();
		}
		if (softVertices.length > 0) {
			glBindBuffer(softBuffer);
			glBufferData(softVertices[]);
		}
	}
	private void updateSoftIndices() {
		List!uint indices;
		foreach (ref s; softs[]) {
			// middle of an edge: found by its lower corner
			int middle(int a, int b) {
				if (a > b) { int t = a; a = b; b = t; }
				foreach (i; s.firstEdge .. s.firstEdge + s.edgeCount) if (edges[i][0] == a && edges[i][1] == b) return particles.length + i;
				return a;
			}
			foreach (ref t; triangles.data[s.firstTriangle .. s.firstTriangle + s.triangleCount]) {
				int ab = middle(t[0], t[1]), bc = middle(t[1], t[2]), ca = middle(t[2], t[0]);
				int[12] list = [t[0], ab, ca, ab, t[1], bc, ca, bc, t[2], ab, bc, ca];
				foreach (i; list) indices.put(i);
			}
		}
		softIndexCount = indices.length;
		glBindVertexArray(softArray);
		glBindIndexBuffer(softIndices);
		if (softIndexCount > 0) glIndexBufferData(indices[]);
		indices.free();
	}
	private void drawSofts(ref Program p, ref const Mat4 matrix) {
		if (softIndexCount == 0) return;
		p.use();
		p.set("viewProjection", matrix);
		glBindVertexArray(softArray);
		glDrawIndexed(softIndexCount);
	}

	private void drawObjects(ref Program p, ref const Mat4 matrix) {
		p.use();
		p.set("viewProjection", matrix);
		glBindVertexArray(objectArray);
		glBindBuffer(instanceBuffer);
		foreach (kind, ref list; instances) {
			if (list.length == 0) continue;
			glBufferData(list[]);
			foreach (i; 0 .. 4) glVertexAttribPointerInterleaved(2 + i, 4, 16, i * 4);
			glDrawInstanced(meshes[kind].first, meshes[kind].count, list.length / 16);
		}
	}

	private void drawShadowMap() {
		Vec3 back = normalize(Vec3(0.3939, 0.8363, 0.3813)); // sunDirection in common.glsl
		Vec3 right = anyPerpendicular(back);
		Vec3 up = cross(back, right);
		shadowMatrix = Mat4.orthographic(7.2, 30) * Mat4.view(Vec3(0, 2, 0), right, up, back);
		glBindTarget(shadowTarget);
		glViewport(0, 0, shadowSize, shadowSize);
		glClear();
		drawObjects(shadow, shadowMatrix);
		drawSofts(softShadow, shadowMatrix);
	}

	private void drawBackground(Camera* camera) {
		cameraPosition = camera.position;
		setCommon(background, camera.position);
		background.set("cameraRight", camera.right);
		background.set("cameraUp", camera.up);
		background.set("cameraBack", camera.back);
		background.set("tanHalfFov", camera.tanHalfFov * camera.aspect, camera.tanHalfFov);
		glBindVertexArray(emptyArray);
		glDrawTriangles(0, 3);
		setCommon(object, camera.position);
	}

	private void drawFrame() {
		setCommon(line, cameraPosition);
		glBindVertexArray(lineArray);
		line.set("color", Vec3(0.16, 0.18, 0.2));
		enum float w = 0.025f;
		void bar(Vec3 center, Vec3 size) {
			line.set("center", center);
			line.set("size", size);
			glDrawTriangles(meshes[ShapeKind.box].first, meshes[ShapeKind.box].count);
		}
		foreach (sx; [-1, 1].staticArray) {
			foreach (sz; [-1, 1].staticArray) bar(Vec3(sx * (tankX + w), tankY / 2, sz * (tankZ + w)), Vec3(w, tankY / 2, w));
			foreach (y; [w, tankY].staticArray) bar(Vec3(sx * (tankX + w), y, 0), Vec3(w, w, tankZ));
		}
		foreach (sz; [-1, 1].staticArray) {
			foreach (y; [w, tankY].staticArray) bar(Vec3(0, y, sz * (tankZ + w)), Vec3(tankX, w, w));
		}
	}
}

private T[n] staticArray(T, size_t n)(return scope T[n] values) { return values; }
