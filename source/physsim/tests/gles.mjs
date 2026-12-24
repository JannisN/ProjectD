// WebGL 2 on top of the OpenGL ES 3 of the system (offscreen, EGL without a window), as far as index.html
// uses it. Needs node 26 with --experimental-ffi, linux and mesa.
import ffi from "node:ffi";

const P = "pointer", I = "int32", U = "uint32", F = "float", V = "void";
const open = (library, table) => ffi.dlopen(library, Object.fromEntries(Object.entries(table).map(([k, [r, ...a]]) => [k, { return: r, arguments: a }]))).functions;
const address = view => view == null ? 0n : ffi.getRawPointer(view);

export function createContext(width, height) {
	const egl = open("libEGL.so.1", {
		eglGetPlatformDisplay: [P, U, P, P], eglInitialize: [I, P, P, P], eglBindAPI: [I, U],
		eglCreateContext: [P, P, P, P, P], eglMakeCurrent: [I, P, P, P, P],
	});
	const display = egl.eglGetPlatformDisplay(0x31DD, 0n, 0n); // EGL_PLATFORM_SURFACELESS_MESA
	if (!egl.eglInitialize(display, 0n, 0n)) throw "no EGL";
	egl.eglBindAPI(0x30A0);
	const context = egl.eglCreateContext(display, 0n, 0n, address(new Int32Array([0x3098, 3, 0x3038])));
	if (!egl.eglMakeCurrent(display, 0n, 0n, context)) throw "no context";

	const f = open("libGLESv2.so.2", {
		glEnable: [V, U], glDisable: [V, U], glDepthFunc: [V, U], glBlendFunc: [V, U, U], glBlendFuncSeparate: [V, U, U, U, U],
		glClearDepthf: [V, F], glClearColor: [V, F, F, F, F], glClear: [V, U], glDepthMask: [V, U], glViewport: [V, I, I, I, I], glFinish: [V],
		glCreateProgram: [U], glCreateShader: [U, U], glShaderSource: [V, U, I, P, P], glCompileShader: [V, U], glGetShaderiv: [V, U, U, P],
		glGetShaderInfoLog: [V, U, I, P, P], glAttachShader: [V, U, U], glLinkProgram: [V, U], glGetProgramiv: [V, U, U, P], glGetProgramInfoLog: [V, U, I, P, P],
		glUseProgram: [V, U], glGetUniformLocation: [I, U, P], glUniform1i: [V, I, I], glUniform1f: [V, I, F], glUniform2f: [V, I, F, F], glUniform3f: [V, I, F, F, F],
		glUniformMatrix4fv: [V, I, I, U, P], glGenBuffers: [V, I, P], glBindBuffer: [V, U, U], glBufferData: [V, U, "int64", P, U],
		glEnableVertexAttribArray: [V, U], glVertexAttribPointer: [V, U, I, U, U, I, P], glVertexAttribDivisor: [V, U, U],
		glActiveTexture: [V, U], glBindTexture: [V, U, U], glGenTextures: [V, I, P], glTexStorage2D: [V, U, I, U, I, I], glTexParameteri: [V, U, U, I],
		glDrawArrays: [V, U, I, I], glDrawElements: [V, U, I, U, P], glDrawArraysInstanced: [V, U, I, I, I],
		glGenVertexArrays: [V, I, P], glBindVertexArray: [V, U], glGenFramebuffers: [V, I, P], glBindFramebuffer: [V, U, U], glGenRenderbuffers: [V, I, P],
		glBindRenderbuffer: [V, U, U], glRenderbufferStorageMultisample: [V, U, I, U, I, I], glFramebufferRenderbuffer: [V, U, U, U, U],
		glFramebufferTexture2D: [V, U, U, U, U, I], glCheckFramebufferStatus: [U, U], glBlitFramebuffer: [V, I, I, I, I, I, I, I, I, U, U],
		glReadPixels: [V, I, I, I, I, U, U, P], glGetError: [U],
	});
	const one = new Uint32Array(1);
	const make = name => { f[name](1, address(one)); return one[0]; };
	const text = s => { const b = Buffer.from(s + "\0"); return [b, address(b)]; };
	const status = (get, log) => ({
		value: (o, what) => { const v = new Int32Array(1); f[get](o, what, address(v)); return v[0]; },
		log: o => { const b = Buffer.alloc(4096); f[log](o, 4096, 0n, address(b)); return b.toString().replace(/\0.*/s, ""); },
	});
	const shader = status("glGetShaderiv", "glGetShaderInfoLog"), program = status("glGetProgramiv", "glGetProgramInfoLog");

	const constants = {
		VERTEX_SHADER: 0x8B31, FRAGMENT_SHADER: 0x8B30, COMPILE_STATUS: 0x8B81, LINK_STATUS: 0x8B82, DEPTH_TEST: 0xB71, BLEND: 0xBE2, GEQUAL: 0x206, LEQUAL: 0x203,
		SRC_ALPHA: 0x302, ONE_MINUS_SRC_ALPHA: 0x303, ONE: 1, COLOR_BUFFER_BIT: 0x4000, DEPTH_BUFFER_BIT: 0x100, ARRAY_BUFFER: 0x8892, ELEMENT_ARRAY_BUFFER: 0x8893,
		DYNAMIC_DRAW: 0x88E8, FLOAT: 0x1406, UNSIGNED_INT: 0x1405, TRIANGLES: 4, POINTS: 0, TEXTURE0: 0x84C0, TEXTURE_2D: 0xDE1, RGBA16F: 0x881A, R32F: 0x822E,
		LINEAR: 0x2601, NEAREST: 0x2600, TEXTURE_MIN_FILTER: 0x2801, TEXTURE_MAG_FILTER: 0x2800, TEXTURE_WRAP_S: 0x2802, TEXTURE_WRAP_T: 0x2803, CLAMP_TO_EDGE: 0x812F,
		TEXTURE_COMPARE_MODE: 0x884C, TEXTURE_COMPARE_FUNC: 0x884D, COMPARE_REF_TO_TEXTURE: 0x884E, FRAMEBUFFER: 0x8D40, READ_FRAMEBUFFER: 0x8CA8, DRAW_FRAMEBUFFER: 0x8CA9,
		RENDERBUFFER: 0x8D41, COLOR_ATTACHMENT0: 0x8CE0, DEPTH_ATTACHMENT: 0x8D00, DEPTH_COMPONENT24: 0x81A6, FRAMEBUFFER_COMPLETE: 0x8CD5,
	};
	const c = constants;
	// takes the place of the canvas
	const canvas = make("glGenFramebuffers");
	f.glBindFramebuffer(c.FRAMEBUFFER, canvas);
	const canvasTexture = make("glGenTextures");
	f.glBindTexture(c.TEXTURE_2D, canvasTexture);
	f.glTexStorage2D(c.TEXTURE_2D, 1, 0x8058, width, height);
	f.glFramebufferTexture2D(c.FRAMEBUFFER, c.COLOR_ATTACHMENT0, c.TEXTURE_2D, canvasTexture, 0);
	f.glEnable(0x8642); // gl_PointSize is always on in es, harmless
	f.glGetError();

	const simple = {};
	for (const name of ["Enable", "Disable", "DepthFunc", "BlendFunc", "BlendFuncSeparate", "ClearColor", "Clear", "Viewport", "CreateProgram", "CreateShader",
		"CompileShader", "AttachShader", "LinkProgram", "UseProgram", "Uniform1i", "Uniform1f", "Uniform2f", "Uniform3f", "EnableVertexAttribArray", "VertexAttribDivisor",
		"ActiveTexture", "TexStorage2D", "TexParameteri", "DrawArrays", "DrawArraysInstanced", "RenderbufferStorageMultisample", "CheckFramebufferStatus", "BlitFramebuffer"]) {
		simple[name[0].toLowerCase() + name.slice(1)] = f["gl" + name];
	}
	for (const name of ["Buffer", "Texture", "Framebuffer", "Renderbuffer"]) {
		simple["create" + name] = () => make("glGen" + name + "s");
		simple["bind" + name] = (target, o) => f["glBind" + name](target, o ?? (name == "Framebuffer" ? canvas : 0));
		simple["delete" + name] = () => {};
	}
	const keep = [];
	return {
		...constants, ...simple,
		getExtension: () => ({}),
		clearDepth: d => f.glClearDepthf(d),
		depthMask: on => f.glDepthMask(on ? 1 : 0),
		shaderSource: (o, code) => { const [b, p] = text(code), list = new BigUint64Array([p]); f.glShaderSource(o, 1, address(list), 0n); keep.push(b); },
		getShaderParameter: shader.value, getShaderInfoLog: shader.log, getProgramParameter: program.value, getProgramInfoLog: program.log,
		getUniformLocation: (o, name) => { const [b, p] = text(name); const l = f.glGetUniformLocation(o, p); keep[0] = b; return l; },
		uniformMatrix4fv: (l, t, m) => f.glUniformMatrix4fv(l, 1, 0, address(m)),
		bufferData: (target, data, usage) => f.glBufferData(target, BigInt(data.byteLength), address(data), usage),
		vertexAttribPointer: (l, size, type, n, stride, offset) => f.glVertexAttribPointer(l, size, type, 0, stride, BigInt(offset)),
		drawElements: (mode, count, type) => f.glDrawElements(mode, count, type, 0n),
		createVertexArray: () => make("glGenVertexArrays"), bindVertexArray: o => f.glBindVertexArray(o ?? 0),
		framebufferRenderbuffer: (a, b, d, o) => f.glFramebufferRenderbuffer(a, b, d, o),
		framebufferTexture2D: (a, b, d, o, level) => f.glFramebufferTexture2D(a, b, d, o, level),
		// not part of webgl
		error: () => f.glGetError(),
		pixels: () => {
			f.glBindFramebuffer(c.FRAMEBUFFER, canvas);
			const b = Buffer.alloc(width * height * 4);
			f.glReadPixels(0, 0, width, height, 0x1908, 0x1401, address(b));
			return b;
		},
	};
}
