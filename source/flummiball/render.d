module flummiball.render;

// Draws a game: shadow map, sky, level, items, ball, particles.

import wasm.gl;
import flummiball.math;
import flummiball.level;
import flummiball.levels;
import flummiball.marble : radius;
import flummiball.meshes;
import flummiball.particles;
import flummiball.game;

// additions to wasm.gl
extern(C) int glCreateDepthTexture(int size); // for a sampler2DShadow
extern(C) int glCreateDepthFramebuffer(int texture);
extern(C) void glBindFramebuffer(int framebuffer); // 0 = canvas
extern(C) void glDepthWrite(int on);

enum int shadowSize = 2048;
enum BlendMode { off, alpha, add }

struct ThemeColors {
	Vec3 sunDirection, sunColor;
	Vec3 skyTop, skyHorizon, skyBottom;
	float stars;
	Vec3 tileA, tileB, trim;
}
immutable ThemeColors[Theme.max + 1] themes = [
	Theme.day: ThemeColors(Vec3(0.42, 0.85, 0.3), Vec3(2.3, 2.1, 1.75),
		Vec3(0.09, 0.3, 0.8), Vec3(0.55, 0.78, 0.98), Vec3(0.28, 0.5, 0.78), 0,
		Vec3(0.12, 0.42, 0.5), Vec3(0.5, 0.74, 0.72), Vec3(0.9, 0.88, 0.8)),
	Theme.sunset: ThemeColors(Vec3(-0.5, 0.62, -0.6), Vec3(2.5, 1.55, 0.95),
		Vec3(0.13, 0.12, 0.42), Vec3(0.98, 0.5, 0.32), Vec3(0.3, 0.17, 0.4), 0.15,
		Vec3(0.36, 0.14, 0.32), Vec3(0.74, 0.45, 0.42), Vec3(0.95, 0.8, 0.6)),
	Theme.night: ThemeColors(Vec3(0.35, 0.75, 0.55), Vec3(1.15, 1.3, 1.75),
		Vec3(0.01, 0.015, 0.06), Vec3(0.1, 0.16, 0.36), Vec3(0.03, 0.04, 0.13), 1,
		Vec3(0.09, 0.12, 0.3), Vec3(0.3, 0.36, 0.66), Vec3(0.3, 0.85, 0.95)),
];

private enum string fragmentStart = "#version 300 es\n" ~ import("common.glsl");

struct Renderer {
	private ShaderProgram levelProgram, objectProgram, ballProgram, skyProgram, shadowProgram, particleProgram;
	private int levelBuffer, decalBuffer, meshBuffer, particleBuffer;
	private int shadowTexture, shadowFramebuffer;
	private Mat4 viewProjection, shadowMatrix;
	private float time = 0;
	private float tanHalfFov, aspect;
	private float shownFov = 0;
	// what drawMesh draws into
	private bool shadowPass;
	private float[maxParticles * 6 * 8] particleVertices;

	void initialize() {
		levelProgram = ShaderProgram(import("level.vert"), fragmentStart ~ import("level.frag"));
		objectProgram = ShaderProgram(import("object.vert"), fragmentStart ~ import("object.frag"));
		ballProgram = ShaderProgram(import("object.vert"), fragmentStart ~ import("ball.frag"));
		skyProgram = ShaderProgram(import("sky.vert"), fragmentStart ~ import("sky.frag"));
		shadowProgram = ShaderProgram(import("shadow.vert"), import("shadow.frag"));
		particleProgram = ShaderProgram(import("particle.vert"), import("particle.frag"));
		levelBuffer = glCreateBuffer();
		decalBuffer = glCreateBuffer();
		meshBuffer = glCreateBuffer();
		particleBuffer = glCreateBuffer();
		buildMeshes();
		glBindBuffer(meshBuffer);
		glBufferData(meshVertices[]);
		shadowTexture = glCreateDepthTexture(shadowSize);
		shadowFramebuffer = glCreateDepthFramebuffer(shadowTexture);
	}
	// after a level was loaded
	void uploadLevel() {
		glBindBuffer(levelBuffer);
		glBufferData(level.vertices[]);
		glBindBuffer(decalBuffer);
		glBufferData(level.decals[]);
	}

	void draw(ref Game game, float dt) {
		int width = glGetWidth(), height = glGetHeight();
		time += dt;
		if (time > 3600) time = 0;
		immutable(ThemeColors)* theme = &themes[levels[game.levelIndex].theme];
		bool menu = game.state == State.menu;
		Vec3 ball = game.ballPosition;

		// a bit wider when the ball is fast
		float fov = 62 + clamp((game.marble.velocity.length - 12) * 0.9f, 0, 20);
		shownFov = shownFov == 0 || menu ? 62 : mix(shownFov, fov, min(1, dt * 5));
		tanHalfFov = sinf(radians(shownFov / 2)) / cosf(radians(shownFov / 2));
		aspect = cast(float)width / height;
		Camera* camera = &game.camera;
		Mat4 projection = Mat4.perspective(tanHalfFov, aspect, 0.08, 600);
		viewProjection = projection * Mat4.view(camera.position, camera.right, camera.up, camera.back);

		glBlend(BlendMode.off);
		glDepthMode(DepthMode.greaterEqual);
		glClearDepth(0);
		drawShadowMap(game, theme, ball, menu);

		glBindFramebuffer(0);
		glViewport(0, 0, width, height);
		glClearColor(0, 0, 0, 1);
		glClear();
		drawSky(game, theme, ball);
		drawLevel(game, theme, ball);
		setCommon(objectProgram, camera, theme, ball);
		drawItems(game);
		if (!menu) drawBall(game, theme, ball);
		drawParticles(camera);
	}

	// uniforms of common.glsl and the matrix
	private void setCommon(ref ShaderProgram p, Camera* camera, immutable(ThemeColors)* theme, Vec3 ball) {
		p.use();
		uniform(p, "cameraPosition", camera.position);
		uniform(p, "sunDirection", normalize(theme.sunDirection));
		uniform(p, "sunColor", theme.sunColor);
		uniform(p, "skyTop", theme.skyTop);
		uniform(p, "skyHorizon", theme.skyHorizon);
		uniform(p, "skyBottom", theme.skyBottom);
		glUniform1f(p.uniform("starAmount"), theme.stars);
		glUniform1f(p.uniform("time"), time);
		uniform(p, "ballPosition", ball);
		glUniformMatrix4fv(p.uniform("shadowMatrix"), shadowMatrix.m[]);
		glUniformMatrix4fv(p.uniform("viewProjection"), viewProjection.m[]);
		glBindTexture(0, shadowTexture);
		glUniform1i(p.uniform("shadowMap"), 0);
	}
	private static void uniform(ref ShaderProgram p, string name, Vec3 v) {
		glUniform3f(p.uniform(name), v.x, v.y, v.z);
	}

	private void drawShadowMap(ref Game game, immutable(ThemeColors)* theme, Vec3 ball, bool menu) {
		float halfSize = menu ? min(70, (level.high - level.low).length * 0.5f + 1) : 26;
		Vec3 center = menu ? (level.low + level.high) * 0.5f : ball;
		Vec3 back = normalize(theme.sunDirection);
		Vec3 right = anyPerpendicular(back);
		Vec3 up = cross(back, right);
		// moves in whole pixels, otherwise the borders of the shadows flicker
		float pixel = 2 * halfSize / shadowSize;
		float x = dot(center, right), y = dot(center, up);
		center += right * (floor(x / pixel) * pixel - x) + up * (floor(y / pixel) * pixel - y);
		Mat4 projection = Mat4.orthographic(halfSize, 90);
		shadowMatrix = projection * Mat4.view(center, right, up, back);

		shadowPass = true;
		glBindFramebuffer(shadowFramebuffer);
		glViewport(0, 0, shadowSize, shadowSize);
		glClear();
		shadowProgram.use();
		glBindBuffer(levelBuffer);
		glEnableVertexAttribArray(0);
		glVertexAttribPointerInterleaved(0, 3, floatsPerVertex, 0);
		foreach (ref b; level.bodies[]) {
			Mat4 m = shadowMatrix * Mat4.translation(bodyOffset(game, b));
			glUniformMatrix4fv(shadowProgram.uniform("matrix"), m.m[]);
			glDrawTriangles(b.firstTriangle * 3, b.triangleCount * 3);
		}
		drawItems(game);
		if (!menu) {
			bindMeshes();
			drawMesh(sphere, Mat4.transform(ball, Quaternion.init, Vec3(radius, radius, radius)), Vec3(0, 0, 0));
		}
		shadowPass = false;
	}
	private static Vec3 bodyOffset(ref Game game, ref Body b) {
		return mix(b.lastOffset, b.offset, game.interpolation);
	}

	private void drawSky(ref Game game, immutable(ThemeColors)* theme, Vec3 ball) {
		glDepthMode(DepthMode.off);
		setCommon(skyProgram, &game.camera, theme, ball);
		uniform(skyProgram, "cameraRight", game.camera.right);
		uniform(skyProgram, "cameraUp", game.camera.up);
		uniform(skyProgram, "cameraBack", game.camera.back);
		glUniform2f(skyProgram.uniform("tanHalfFov"), tanHalfFov * aspect, tanHalfFov);
		glDrawTriangles(0, 3);
		glDepthMode(DepthMode.greaterEqual);
	}

	private static void bindLevelVertices(int buffer) {
		glBindBuffer(buffer);
		immutable int[4] sizes = [3, 3, 4, 1];
		int offset = 0;
		foreach (int i, size; sizes) {
			glEnableVertexAttribArray(i);
			glVertexAttribPointerInterleaved(i, size, floatsPerVertex, offset);
			offset += size;
		}
	}
	private void drawLevel(ref Game game, immutable(ThemeColors)* theme, Vec3 ball) {
		setCommon(levelProgram, &game.camera, theme, ball);
		uniform(levelProgram, "tileA", theme.tileA);
		uniform(levelProgram, "tileB", theme.tileB);
		uniform(levelProgram, "trimColor", theme.trim);
		bindLevelVertices(levelBuffer);
		foreach (ref b; level.bodies[]) {
			uniform(levelProgram, "offset", bodyOffset(game, b));
			glDrawTriangles(b.firstTriangle * 3, b.triangleCount * 3);
		}
		bindLevelVertices(decalBuffer);
		uniform(levelProgram, "offset", Vec3(0, 0, 0));
		glDrawTriangles(0, cast(int)(level.decals.length / floatsPerVertex));
	}

	// ---- items -------------------------------------------------------------------

	private void bindMeshes() {
		glBindBuffer(meshBuffer);
		glEnableVertexAttribArray(0);
		glVertexAttribPointerInterleaved(0, 3, meshFloats, 0);
		if (!shadowPass) {
			glEnableVertexAttribArray(1);
			glVertexAttribPointerInterleaved(1, 3, meshFloats, 3);
		}
	}
	private void drawMesh(Mesh mesh, Mat4 model, Vec3 color, float gloss = 1, float glow = 0) {
		if (shadowPass) {
			Mat4 m = shadowMatrix * model;
			glUniformMatrix4fv(shadowProgram.uniform("matrix"), m.m[]);
		} else {
			glUniformMatrix4fv(objectProgram.uniform("model"), model.m[]);
			uniform(objectProgram, "color", color);
			glUniform1f(objectProgram.uniform("gloss"), gloss);
			glUniform1f(objectProgram.uniform("glow"), glow);
		}
		glDrawTriangles(mesh.first, mesh.count);
	}
	// objectProgram or the shadow map has to be active
	private void drawItems(ref Game game) {
		bindMeshes();
		foreach (ref item; level.items[]) {
			if (item.taken) continue;
			// has no effect now, and the camera would pass through it when the gravity turns
			if (item.kind == ItemKind.gravity && dot(item.direction, game.marble.up) > 0.99f) continue;
			drawItem(item);
		}
		drawFinishRing();
	}
	private void drawFinishRing() {
		Quaternion q = Quaternion.between(Vec3(0, 1, 0), level.finishUp, Vec3(1, 0, 0));
		foreach (i; 0 .. 2) {
			float height = 0.7f + 1.3f * i + 0.15f * sinf(time * 2 + i * 2);
			float size = 1.45f - 0.25f * i;
			drawMesh(torus, Mat4.transform(level.finish + level.finishUp * height, q, Vec3(size, 0.35, size)), Vec3(0.2, 1, 0.4), 1, 1.2);
		}
	}
	private void drawItem(ref Item item) {
		Vec3 up = item.direction;
		Quaternion upright = Quaternion.between(Vec3(0, 1, 0), up, Vec3(1, 0, 0));
		Quaternion turning = upright * Quaternion.rotation(Vec3(0, 1, 0), time * 2 + item.position.z);
		Vec3 p = item.position + up * (0.06f * sinf(time * 2.5f + item.position.x + item.position.z));

		// part of an item in its own coordinates
		void part(Mesh mesh, Vec3 position, Vec3 scale, Vec3 color, float glow = 0.15, float gloss = 1) {
			drawMesh(mesh, Mat4.transform(p + turning.rotate(position), turning, scale), color, gloss, glow);
		}
		void turnedPart(Mesh mesh, Vec3 position, Quaternion q, Vec3 scale, Vec3 color, float glow = 0.15) {
			drawMesh(mesh, Mat4.transform(p + turning.rotate(position), turning * q, scale), color, 1, glow);
		}
		// the y axis of the mesh points along x, z
		Quaternion alongX = Quaternion.rotation(Vec3(0, 0, 1), -pi / 2);
		Quaternion alongZ = Quaternion.rotation(Vec3(1, 0, 0), pi / 2);

		switch (item.kind) {
			case ItemKind.gem:
				part(crystal, Vec3(0, 0, 0), Vec3(0.26, 0.3, 0.26), gemColor(item.position), 0.1, 3);
				break;
			case ItemKind.superJump:
				Vec3 green = Vec3(0.1, 0.8, 0.2);
				part(cone, Vec3(0, 0.2, 0), Vec3(0.26, 0.15, 0.26), green);
				part(cone, Vec3(0, -0.05, 0), Vec3(0.26, 0.15, 0.26), green);
				part(cylinder, Vec3(0, -0.25, 0), Vec3(0.09, 0.12, 0.09), Vec3(0.9, 0.95, 0.9));
				break;
			case ItemKind.superSpeed:
				foreach (i; 0 .. 3) {
					turnedPart(cone, Vec3((i - 1) * 0.22f, 0, 0), alongX, Vec3(0.2, 0.13, 0.2), Vec3(1, 0.55 + 0.15 * i, 0.05), 0.3);
				}
				break;
			case ItemKind.superBounce:
				part(sphere, Vec3(0, 0, 0), Vec3(0.2, 0.2, 0.2), Vec3(1, 0.2, 0.6));
				part(torus, Vec3(0, 0, 0), Vec3(0.34, 0.5, 0.34), Vec3(1, 0.85, 0.95));
				break;
			case ItemKind.shockAbsorber:
				foreach (i; 0 .. 4) part(torus, Vec3(0, (i - 1.5f) * 0.15f, 0), Vec3(0.24, 0.35, 0.24), Vec3(1, 0.4, 0.1));
				part(cylinder, Vec3(0, 0, 0), Vec3(0.08, 0.32, 0.08), Vec3(0.7, 0.7, 0.75));
				break;
			case ItemKind.gyrocopter:
				part(sphere, Vec3(0, -0.12, 0), Vec3(0.16, 0.16, 0.16), Vec3(0.2, 0.45, 1));
				part(cylinder, Vec3(0, 0.1, 0), Vec3(0.03, 0.12, 0.03), Vec3(0.8, 0.8, 0.8));
				rotor(p + up * 0.22f, upright, 0.42);
				break;
			case ItemKind.timeTravel:
				turnedPart(torus, Vec3(0, 0, 0), alongZ, Vec3(0.34, 0.5, 0.34), Vec3(0.95, 0.75, 0.2));
				turnedPart(cylinder, Vec3(0, 0, 0), alongZ, Vec3(0.28, 0.03, 0.28), Vec3(0.85, 0.97, 1), 0.3);
				part(cube, Vec3(0, 0.08, 0), Vec3(0.02, 0.1, 0.05), Vec3(0.05, 0.05, 0.1));
				part(cube, Vec3(0.06, 0, 0), Vec3(0.07, 0.02, 0.05), Vec3(0.7, 0.05, 0.05));
				break;
			case ItemKind.gravity:
				Vec3 violet = Vec3(0.6, 0.2, 1);
				part(cylinder, Vec3(0, -0.12, 0), Vec3(0.09, 0.22, 0.09), violet, 0.6);
				part(cone, Vec3(0, 0.25, 0), Vec3(0.24, 0.16, 0.24), violet, 0.6);
				part(torus, Vec3(0, -0.1, 0), Vec3(0.4, 0.4, 0.4), Vec3(0.9, 0.8, 1), 0.4);
				break;
			case ItemKind.bumper:
				float hit = 1 + 0.6f * max(item.timer, 0);
				Vec3 ground = item.position - up * 0.5f;
				drawMesh(cylinder, Mat4.transform(ground + up * 0.25f, upright, Vec3(0.4, 0.25, 0.4)), Vec3(0.85, 0.85, 0.9));
				drawMesh(sphere, Mat4.transform(item.position + up * 0.05f, upright, Vec3(bumperRadius * hit, 0.36, bumperRadius * hit)),
					Vec3(0.95, 0.1, 0.25), 1, item.timer > 0 ? 1.5 : 0.1);
				drawMesh(torus, Mat4.transform(item.position + up * 0.05f, upright, Vec3(0.62 * hit, 0.7, 0.62 * hit)), Vec3(1, 0.95, 0.9));
				break;
			case ItemKind.mine:
				Vec3 dark = Vec3(0.07, 0.07, 0.08);
				drawMesh(sphere, Mat4.transform(item.position, upright, Vec3(0.22, 0.2, 0.22)), dark);
				foreach (i; 0 .. 6) {
					Vec3 d = upright.rotate(i == 5 ? Vec3(0, 1, 0) : normalize(Vec3(cosf(i * 2 * pi / 5), 0.45, sinf(i * 2 * pi / 5))));
					drawMesh(cone, Mat4.transform(item.position + d * 0.24f, Quaternion.between(Vec3(0, 1, 0), d, Vec3(1, 0, 0)),
						Vec3(0.045, 0.07, 0.045)), Vec3(0.6, 0.6, 0.65));
				}
				bool on = time * 2 - floor(time * 2) < 0.3f;
				drawMesh(torus, Mat4.transform(item.position, upright, Vec3(0.24, 0.12, 0.24)), Vec3(1, 0.1, 0.05), 1, on ? 2.5 : 0);
				break;
			case ItemKind.fan:
				Vec3 metal = Vec3(0.55, 0.6, 0.68);
				drawMesh(torus, Mat4.transform(item.position + up * 0.1f, upright, Vec3(1.1, 0.9, 1.1)), metal);
				drawMesh(sphere, Mat4.transform(item.position + up * 0.05f, upright, Vec3(0.2, 0.12, 0.2)), metal);
				foreach (i; 0 .. 4) {
					Quaternion q = upright * Quaternion.rotation(Vec3(0, 1, 0), time * 18 + i * pi / 2);
					drawMesh(cube, Mat4.transform(item.position + up * 0.08f + q.rotate(Vec3(0.5, 0, 0)),
						q * Quaternion.rotation(Vec3(1, 0, 0), 0.35), Vec3(0.4, 0.015, 0.14)), Vec3(0.9, 0.9, 0.95));
				}
				// the air
				foreach (i; 0 .. 4) {
					float h = time * 1.5f + i * 0.25f;
					h -= floor(h);
					if (!shadowPass) drawMesh(torus, Mat4.transform(item.position + up * (0.3f + h * 6), upright,
						Vec3(0.9 + h * 0.6, 0.12 * (1 - h), 0.9 + h * 0.6)), Vec3(0.8, 0.9, 1), 0, 0.5);
				}
				break;
			default: break;
		}
	}
	private void rotor(Vec3 position, Quaternion upright, float size) {
		foreach (i; 0 .. 2) {
			Quaternion q = upright * Quaternion.rotation(Vec3(0, 1, 0), time * 14 + i * pi / 2);
			drawMesh(cube, Mat4.transform(position, q, Vec3(size, 0.012, 0.045)), Vec3(0.95, 0.95, 1), 1, 0.2);
		}
	}

	// ---- ball ----------------------------------------------------------------------

	private void drawBall(ref Game game, immutable(ThemeColors)* theme, Vec3 ball) {
		// what is active, objectProgram is still in use
		Quaternion upright = Quaternion.between(Vec3(0, 1, 0), game.marble.up, Vec3(1, 0, 0));
		if (game.activePowerup == ItemKind.gyrocopter) {
			rotor(ball + game.marble.up * (radius + 0.12f), upright, 0.6);
		} else if (game.activePowerup == ItemKind.superBounce || game.activePowerup == ItemKind.shockAbsorber) {
			Vec3 color = game.activePowerup == ItemKind.superBounce ? Vec3(1, 0.2, 0.6) : Vec3(1, 0.4, 0.1);
			Quaternion q = upright * Quaternion.rotation(Vec3(0, 1, 0), time * 5) * Quaternion.rotation(Vec3(1, 0, 0), 0.5);
			drawMesh(torus, Mat4.transform(ball, q, Vec3(0.46, 0.3, 0.46)), color, 1, 0.8);
		}
		setCommon(ballProgram, &game.camera, theme, ball);
		Mat4 model = Mat4.transform(ball, game.marble.orientation, Vec3(radius, radius, radius));
		glUniformMatrix4fv(ballProgram.uniform("model"), model.m[]);
		bindMeshes();
		glDrawTriangles(sphere.first, sphere.count);
	}

	// ---- particles -------------------------------------------------------------------

	private void drawParticles(Camera* camera) {
		int count = 0;
		immutable float[2][6] corners = [[-1, -1], [1, -1], [1, 1], [-1, -1], [1, 1], [-1, 1]];
		foreach (ref p; particles) {
			if (p.life <= 0) continue;
			float left = p.life / p.duration;
			Vec3 color = p.color * left;
			foreach (c; corners) {
				Vec3 v = p.position + (camera.right * c[0] + camera.up * c[1]) * p.size;
				float[8] vertex = [v.x, v.y, v.z, c[0], c[1], color.x, color.y, color.z];
				particleVertices[count .. count + 8] = vertex[];
				count += 8;
			}
		}
		if (count == 0) return;
		particleProgram.use();
		glUniformMatrix4fv(particleProgram.uniform("viewProjection"), viewProjection.m[]);
		glBindBuffer(particleBuffer);
		glBufferData(particleVertices[0 .. count]);
		immutable int[3] sizes = [3, 2, 3];
		int offset = 0;
		foreach (int i, size; sizes) {
			glEnableVertexAttribArray(i);
			glVertexAttribPointerInterleaved(i, size, 8, offset);
			offset += size;
		}
		glBlend(BlendMode.add);
		glDepthWrite(0);
		glDrawTriangles(0, count / 8);
		glDepthWrite(1);
		glBlend(BlendMode.off);
	}
}
