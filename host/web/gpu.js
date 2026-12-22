// host/web/gpu.js: the page's side of the GPU ring (docs/m7.md 3 and 6;
// cell/gpu.h), what host/macos/gpuring.c and the streams of
// host/macos/dawn.cc are to vzrun. The ring's memory is the guest's: Bedrock
// exports its pages through unkernel's kwshm (bedrock/gpu.c, GPU_RING_EXPORT)
// and the page reads and writes them in place. The two ports are vsock
// streams (bedrock/port.c): the ring port, on which Bedrock names the export, and
// the GPU port, whose bytes are knocks. A stream's wire server is
// host/web/wire.js over the page's WebGPU, and the window's surface is a
// canvas.
//
// In the browser, one thread: the kernel runs on this one and suspends to let the page
// run, so nothing here races the cell. The page is asleep, in the ring's
// sense, whenever it is not inside service(): every batch of the cell's
// costs it a knock.
import { WireServer } from "./wire.js";

export const PORT_VSOCK = 7000; // bedrock/port.c: port k is the host's vsock port PORT_VSOCK + k
export const PORT_GPU = 3;
const PORT_RING = 5;

// cell/gpu.h
const GPU_MAGIC = 0x55504747;
const GPU_VERSION = 10;
const GPU_DAWN = 7895;
const PIECE = 0x200000;
const QUEUE = PIECE;
const FRAME_MAX = 0x100000;
const STREAMS_MAX = 8;
const [GPU_WIRE, GPU_OPEN, GPU_CLOSE, GPU_VSYNC, GPU_GONE, GPU_SURFACE, GPU_SHARE, GPU_PRESENT] = [1, 2, 3, 4, 5, 6, 7, 8];
const GPU_SHARE_NOBODY = 0xffffffff;
const SHARES_MAX = 4;
const SHARE_SIDE_MAX = 8192;
const [GONE_NO_SERVICE, GONE_PROTOCOL, GONE_WIRE, GONE_NO_STREAM] = [1, 2, 3, 4];
const [RING_RELEASE, RING_RELEASED, RING_EXPORT] = [2, 3, 4];
const GPU_SURFACE_ASLEEP = 1;
const GPU_SURFACE_HOST_CAPTURE = 2;
const GPU_MODE_SDR_SRGB = 1;
const GPU_MODE_EDR_LINEAR_P3 = 2;
const GPU_VSYNC_DRAWABLE = 1;
// struct gpu_ring: the hello, then each queue's head, tail and asleep, a cache line each.
const [HELLO_MAGIC, HELLO_VERSION, HELLO_CLOSED, HELLO_DAWN] = [0, 4, 8, 12];
const [TO_HOST, TO_CELL] = [64, 256];
const [Q_HEAD, Q_TAIL, Q_ASLEEP] = [0, 64, 128];
const RING_HEADER = 448;
const CONTROL = 32; // struct gpu_control
const BAD = -1;
// The bytes of a stream's answers kept while the cell's queue has no room,
// four queues' worth. vzrun's thread waits for room, and its server's
// answers wait with it; here an answer is whole before the cell has taken
// any of it, and those of work under way keep coming. So the bound is two
// of the largest answer a device gives, a mapped buffer of 256 MiB
// (WebGPU's default maxBufferSize, and std.wgpu asks for no other limits),
// for all the streams together: past it the stream with the most kept is
// ended. That is the page's memory bounded, not blame: the gpu cell takes
// nothing from the ring while one client of its has no room (src/sys/gpu.g),
// so the stream that holds the most need not be the one that stalls. What
// would be right is what vzrun has, a server that waits for room.
const OUT_MAX = 2 * 256 * 1024 * 1024;
// The look for room again, as vzrun's (host/macos/gpuring.c): a cell that
// never takes its frames costs the page a hundred wake-ups a second.
const PAUSE_MIN_MS = 1;
const PAUSE_MAX_MS = 10;
const SETTLE_MS = 100; // a size that has not changed for this long has settled
const MEASURE_MS = 500; // the wait for the screen's period, which a page with no frames never gives

// The screen's period in ms from gaps between frames that came one after
// the other. A frame's time is given to a tenth of a millisecond, and a
// page whose frames come from a timer gives them unevenly: the median
// says which gaps are one period, and their mean says it.
function periodOf(gaps) {
	const sorted = [...gaps].sort((a, b) => a - b);
	const median = sorted[sorted.length >> 1];
	const whole = sorted.filter((g) => Math.abs(g - median) < median / 4);
	return whole.reduce((sum, g) => sum + g, 0) / whole.length;
}

const frameBytes = (size) => 8 + ((size + 7) & ~7);

// The window's surface: a canvas. A stream draws on a texture of the
// page's, and a present copies it to the canvas, so that a frame whose
// commands arrive in two tasks of the page does not lose the canvas's
// own texture, which the browser takes back after each of its frames.
class Surface {
	presents = 0;
	#canvas;
	#context;
	#device = null;
	#texture = null;
	#size = null;
	#encode = null; // the pipeline of a present in the linear mode
	constructor(canvas) {
		this.#canvas = canvas;
		this.#context = canvas.getContext("webgpu");
	}
	// The canvas's box in the screen's pixels, and those to a CSS pixel.
	// The ratio need not be whole, 1.5 on some screens: the size is by the
	// ratio as it is, so that a client's texture of that size is shown
	// pixel for pixel, and the record's scale, a whole number
	// (cell/gpu.h, struct gpu_surface), is the nearest.
	now() {
		const ratio = globalThis.devicePixelRatio || 1;
		const box = this.#canvas.getBoundingClientRect();
		return {
			width: Math.max(1, Math.round(box.width * ratio)),
			height: Math.max(1, Math.round(box.height * ratio)),
			scale: Math.max(1, Math.round(ratio)),
			asleep: document.visibilityState !== "visible",
		};
	}
	get configured() {
		return this.#texture !== null;
	}
	// The format says the presentation mode (cell/gpu.h, GPU_MODE_*):
	// BGRA8Unorm is display-encoded sRGB, which a canvas shows as it is;
	// RGBA16Float is extended linear Display P3, and a canvas takes Display
	// P3 encoded, so a present of that mode encodes on its way.
	// A configuration the page refuses throws. The caller has unconfigured
	// the surface first (host/web/wire.js, surfaceConfigure), so a refused
	// one leaves no drawable, as on the Mac.
	configure(device, { format, usage, width, height, alphaMode, viewFormats }) {
		const linear = format === "rgba16float";
		const texture = device.createTexture({
			size: [width, height],
			format,
			usage: usage | GPUTextureUsage.COPY_SRC | GPUTextureUsage.TEXTURE_BINDING,
			viewFormats,
		});
		try {
			this.#context.configure({
				device,
				format,
				alphaMode,
				colorSpace: linear ? "display-p3" : "srgb",
				toneMapping: { mode: linear ? "extended" : "standard" },
				usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_DST,
			});
		} catch (e) {
			texture.destroy();
			throw e;
		}
		this.unconfigure();
		this.#canvas.width = width;
		this.#canvas.height = height;
		this.#texture = texture;
		this.#device = device;
		this.#size = [width, height];
		if (linear) {
			const module = device.createShaderModule({ code: ENCODE_WGSL });
			const pipeline = device.createRenderPipeline({
				layout: "auto",
				vertex: { module },
				fragment: { module, targets: [{ format }] },
			});
			this.#encode = {
				pipeline,
				bind: device.createBindGroup({
					layout: pipeline.getBindGroupLayout(0),
					entries: [{ binding: 0, resource: this.#texture.createView() }],
				}),
			};
		}
	}
	// The canvas keeps its context's configuration, and with it the picture
	// it last showed: what a stream that ended drew last stays on the glass.
	unconfigure() {
		this.#texture?.destroy();
		this.#texture = null;
		this.#device = null;
		this.#encode = null;
	}
	// While a stream has the surface the browser's pointer is hidden over
	// the canvas, as the Mac's is over vzrun's view (host/macos/main.swift,
	// pointerHidden): the cell that draws there draws its own.
	taken(by) {
		this.#canvas.style.cursor = by ? "none" : "";
	}
	// webgpu.h, WGPUSurfaceGetCurrentTextureStatus: 1 SuccessOptimal, 6 Error.
	getCurrentTexture() {
		return this.#texture !== null ? { texture: this.#texture, status: 1 } : { texture: null, status: 6 };
	}
	present() {
		this.presents = (this.presents + 1) >>> 0;
		if (this.#texture === null) {
			return;
		}
		const encoder = this.#device.createCommandEncoder();
		const shown = this.#context.getCurrentTexture();
		if (this.#encode === null) {
			encoder.copyTextureToTexture({ texture: this.#texture }, { texture: shown }, this.#size);
		} else {
			const pass = encoder.beginRenderPass({
				colorAttachments: [{ view: shown.createView(), loadOp: "clear", storeOp: "store" }],
			});
			pass.setPipeline(this.#encode.pipeline);
			pass.setBindGroup(0, this.#encode.bind);
			pass.draw(3);
			pass.end();
		}
		this.#device.queue.submit([encoder.finish()]);
	}
}

// Linear to display-encoded, by the sRGB curve that Display P3 shares,
// mirrored for values below zero and carried on past one: the extended range.
const ENCODE_WGSL = `
@vertex fn vertex(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
	return vec4f(f32((i << 1u) & 2u) * 2.0 - 1.0, f32(i & 2u) * 2.0 - 1.0, 0.0, 1.0);
}
@group(0) @binding(0) var linear: texture_2d<f32>;
@fragment fn fragment(@builtin(position) at: vec4f) -> @location(0) vec4f {
	let c = textureLoad(linear, vec2u(at.xy), 0);
	let a = abs(c.rgb);
	let encoded = select(1.055 * pow(a, vec3f(1.0 / 2.4)) - 0.055, a * 12.92, a <= vec3f(0.0031308));
	return vec4f(sign(c.rgb) * encoded, c.a);
}`;

export class GpuHost {
	#vm;
	#log;
	#surface;
	#file = null; // the ring's export
	#knock = null; // the GPU port's writer
	#control = null; // the ring port's writer
	#closed = false;
	#out = []; // { kind, stream, frame }: frames the queue toward the cell had no room for
	#kept = new Map(); // stream -> the bytes of its answers among them
	#retry = 0; // the timer of the next look for room
	#pause = PAUSE_MIN_MS; // before that look: doubles while the cell takes nothing
	#streams = new Map(); // stream -> { server, tickAfter: the tick it asked after, or null }
	#writers = []; // the textures a stream draws for another (#share)
	#readers = []; // and those that show one
	#surfaceStream = 0;
	#frames = 0;
	#period = 1000 / 60; // ms from tick to tick: measured from the first frames, then kept right by the frame after each tick's
	#gaps = []; // the last gaps from a tick's frame to the page's next, ms
	#lastFrame = 0; // when the frame of the last tick came, 0 before any
	#measured; // resolves when it has been, or cannot be
	#settle = 0; // the timer after which a changed surface is said
	#said = ""; // the surface as its stream was last told it
	#ticking = false;
	#lastTick = 0;

	// vm: unkernel's instance, made with shm. vsock: the page's end of the
	// guest's vsock (index.html). canvas: the window's surface, or null for
	// none. log: a line for the page.
	constructor({ vm, vsock, canvas, log, file, knock, panel }) {
		this.#vm = vm;
		this.#log = log;
		this.#surface = canvas ? new Surface(canvas) : panel ?? null;
		// A native service already holds the export and the connected port.
		if (file) {
			this.#knock = knock;
			this.#serveRing(file, "local");
			return;
		}
		vsock.listen(PORT_VSOCK + PORT_GPU, (conn) => this.#port(conn));
		vsock.listen(PORT_VSOCK + PORT_RING, (conn) => this.#ring(conn));
		if (canvas) {
			new ResizeObserver(() => this.#changed()).observe(canvas);
			document.addEventListener("visibilitychange", () => this.#changed());
		}
		this.#measured = canvas ? this.#measure() : Promise.resolve();
	}

	// ---- the ports ----------------------------------------------------------

	// A port's next bytes, or null at its end: the guest closed it, or the
	// kernel exited, which the stream says with an error.
	static async #next(reader) {
		try {
			const { done, value } = await reader.read();
			return done ? null : value;
		} catch {
			return null;
		}
	}

	// A knock on the GPU port, said by the page inside the kernel's call
	// that sent it (index.html): the ring is looked at before the kernel
	// goes on, so a cell that spins for its answer finds it. A look left to
	// a job of the page's has to run before the kernel's next job, which
	// nothing promises: where it comes second, a round trip of
	// tests/gpu_ring is 20 ms and not 17 us.
	knocked() {
		if (this.#knock !== null) {
			this.#service();
		}
	}

	// The GPU port's stream: its bytes are the knocks knocked() has served
	// already, read so that the guest's credit comes back, and its end is
	// the run's. The look here is for a knock that came before the port's
	// writer was there.
	async #port(conn) {
		this.#knock = conn.writable.getWriter();
		const reader = conn.readable.getReader();
		for (;;) {
			let done;
			try {
				({ done } = await reader.read());
			} catch {
				break; // the kernel exited: the stream says so with an error
			}
			if (done) {
				break;
			}
			this.#service();
		}
		this.#end();
	}

	// The run is over: the streams' devices go with it.
	#end() {
		this.#reset();
		this.#file = null;
	}

	// Nothing of a ring is left: its streams, the frames kept for it, the
	// look for room. Before a ring is served and after one is given back.
	#reset() {
		for (const stream of [...this.#streams.keys()]) {
			this.#close(stream);
		}
		this.#out = [];
		this.#kept.clear();
		clearTimeout(this.#retry);
		this.#retry = 0;
		this.#pause = PAUSE_MIN_MS;
		this.#frames = 0;
	}

	// The ring port: Bedrock's records, struct gpu_control.
	async #ring(conn) {
		this.#control = conn.writable.getWriter();
		const reader = conn.readable.getReader();
		let have = new Uint8Array(0);
		for (;;) {
			const value = await GpuHost.#next(reader);
			if (value === null) {
				return;
			}
			const joined = new Uint8Array(have.length + value.length);
			joined.set(have);
			joined.set(value, have.length);
			have = joined;
			while (have.length >= CONTROL) {
				const record = new DataView(have.buffer, have.byteOffset, CONTROL);
				have = have.subarray(CONTROL);
				if (record.getUint32(0, true) !== GPU_MAGIC) {
					this.#log("gpu: a record on the ring port that is not Bedrock's");
					return;
				}
				const kind = record.getUint32(4, true);
				try {
					if (kind === RING_EXPORT) {
						await this.#setup(Number(record.getBigUint64(8, true)));
					} else if (kind === RING_RELEASE) {
						this.#release();
					} else {
						this.#log(`gpu: a ring record of kind ${kind}, which this host does not serve`);
					}
				} catch (e) {
					this.#log(`gpu: the ring is not served: ${e?.message ?? e}`);
					this.#file = null;
				}
			}
		}
	}

	// A ring to serve: one at a time, so whatever an earlier one left goes
	// first, as when Bedrock sends a second setup without a release between.
	async #setup(id) {
		this.#reset();
		this.#file = null; // no knock serves the earlier ring while the new one's pages are asked for
		// A stream is told the screen's period at its open and counts by it
		// from then on, so no ring is served before the period is known:
		// the cell waits for the hello a moment longer on a page just loaded.
		await this.#measured;
		this.#serveRing(await this.#vm.shm.openId(id), id);
	}

	#serveRing(file, id) {
		if (file.size !== 3 * PIECE || !file.writable) {
			this.#log(`gpu: export ${id} is not a ring: ${file.size} bytes`);
			return;
		}
		this.#file = file;
		this.#closed = false;
		const h = this.#header();
		h.setUint32(HELLO_VERSION, GPU_VERSION, true);
		h.setUint32(HELLO_DAWN, GPU_DAWN, true);
		h.setUint32(HELLO_CLOSED, 0, true);
		h.setUint32(TO_HOST + Q_ASLEEP, 1, true);
		h.setUint32(HELLO_MAGIC, GPU_MAGIC, true); // last: the cell waits for it
		this.#knockCell();
		this.#log(`gpu: serving the ring, export ${id}`);
	}

	// Bedrock takes the ring back before it executes itself.
	#release() {
		this.#reset();
		this.#file = null;
		const answer = new DataView(new ArrayBuffer(CONTROL));
		answer.setUint32(0, GPU_MAGIC, true);
		answer.setUint32(4, RING_RELEASED, true);
		this.#control.write(new Uint8Array(answer.buffer)).catch(() => {});
	}

	#knockCell() {
		this.#knock?.write(new Uint8Array([1])).catch(() => {});
	}

	// ---- the ring's memory --------------------------------------------------

	// Views are good until the page returns to its event loop: taken anew
	// by every call that touches the ring.
	#header() {
		if (this.#file.header) return this.#file.header;
		const [v] = this.#file.views(0, RING_HEADER);
		return new DataView(v.buffer, v.byteOffset, v.byteLength);
	}

	// n bytes of the queue in piece `piece`, from index `at`, into or out of bytes.
	#copy(piece, at, bytes, write) {
		let done = 0;
		while (done < bytes.length) {
			const o = (at + done) & (QUEUE - 1);
			const n = Math.min(QUEUE - o, bytes.length - done);
			const before = done;
			for (const run of this.#file.views(piece * PIECE + o, n)) {
				if (write) {
					run.set(bytes.subarray(done, done + run.length));
				} else {
					bytes.set(run, done);
				}
				done += run.length;
			}
			if (done === before) {
				throw new Error("the ring's export has no pages there");
			}
		}
	}

	// A frame into the queue toward the cell, as gpu_put has it (cell/gpu.h):
	// 1, 0 when the queue has no room for it now, BAD when the cell's index
	// is not one.
	#put(frame) {
		const h = this.#header();
		const head = h.getUint32(TO_CELL + Q_HEAD, true);
		const used = (head - h.getUint32(TO_CELL + Q_TAIL, true)) >>> 0;
		if (used > QUEUE || used % 8 !== 0) {
			return BAD;
		}
		if (QUEUE - used < frame.length) {
			return 0;
		}
		this.#copy(2, head, frame, true);
		this.#header().setUint32(TO_CELL + Q_HEAD, (head + frame.length) >>> 0, true);
		return 1;
	}

	// After a put: a cell that sleeps is knocked (gpu_knock).
	#wake() {
		const h = this.#header();
		if (h.exchange) {
			if (h.exchange(TO_CELL + Q_ASLEEP)) this.#knockCell();
		} else if (h.getUint32(TO_CELL + Q_ASLEEP, true) !== 0) {
			h.setUint32(TO_CELL + Q_ASLEEP, 0, true);
			this.#knockCell();
		}
	}

	static #frame(kind, stream, payload) {
		const frame = new Uint8Array(frameBytes(payload.length));
		const f = new DataView(frame.buffer);
		f.setUint32(0, payload.length, true);
		f.setUint16(4, kind, true);
		f.setUint16(6, stream, true);
		frame.set(payload, 8);
		return frame;
	}

	// A frame toward the cell: kept in order behind those that wait for room.
	// Called by a stream's server too, whenever an answer of its is ready.
	#emit(kind, stream, payload) {
		if (this.#file === null || this.#closed) {
			return;
		}
		try {
			if (payload.length > FRAME_MAX) {
				throw new Error(`a frame of ${payload.length} bytes, which is not one`);
			}
			const frame = GpuHost.#frame(kind, stream, payload);
			// The bound is on what is kept for every stream together, and the
			// stream that ends for it is the one with the most kept, whichever
			// stream's answer crossed the bound (OUT_MAX has what that misses).
			if (kind === GPU_WIRE) {
				this.#kept.set(stream, (this.#kept.get(stream) ?? 0) + frame.length);
				let total = 0;
				let most = stream;
				for (const [s, bytes] of this.#kept) {
					total += bytes;
					if (bytes > this.#kept.get(most)) {
						most = s;
					}
				}
				if (total > OUT_MAX) {
					this.#overrun(most);
					if (most === stream) {
						return;
					}
				}
			}
			this.#out.push({ kind, stream, frame });
			this.#flush();
		} catch (e) {
			this.#closeRing(`the page failed at a frame toward the cell: ${e?.message ?? e}`);
		}
	}

	// A stream whose client does not take its answers: it ends, what was
	// kept for it goes, and it is told so in the frames' order.
	#overrun(stream) {
		this.#log(`gpu: stream ${stream} is over: its client does not take its answers, ${this.#kept.get(stream)} bytes kept for it`);
		this.#out = this.#out.filter((f) => !(f.kind === GPU_WIRE && f.stream === stream));
		this.#kept.delete(stream);
		this.#close(stream);
		const gone = new DataView(new ArrayBuffer(8));
		gone.setUint32(0, GONE_WIRE, true);
		this.#emit(GPU_GONE, stream, new Uint8Array(gone.buffer));
	}

	// Puts what waits, as far as the cell's queue has room, and knocks a cell
	// that sleeps. With frames left it looks again by itself, after a pause
	// that doubles: the cell takes its frames without telling.
	#flush() {
		if (this.#file === null || this.#closed || this.#out.length === 0) {
			return;
		}
		let put = false;
		while (this.#out.length !== 0) {
			const r = this.#put(this.#out[0].frame);
			if (r === BAD) {
				this.#closeRing("an index of the cell's that is not one");
				return;
			}
			if (r === 0) {
				break;
			}
			const { kind, stream, frame } = this.#out.shift();
			if (kind === GPU_WIRE) {
				this.#kept.set(stream, (this.#kept.get(stream) ?? frame.length) - frame.length);
			}
			put = true;
		}
		if (put) {
			this.#pause = PAUSE_MIN_MS;
			this.#wake();
		}
		if (this.#out.length !== 0 && this.#retry === 0) {
			this.#retry = setTimeout(() => {
				this.#retry = 0;
				this.#pause = Math.min(this.#pause * 2, PAUSE_MAX_MS);
				this.#service();
			}, this.#pause);
		}
	}

	// The ring's use ends (cell/gpu.h): the reason into the hello's closed,
	// then a last GPU_GONE for stream 0 if the queue has room for one now,
	// and a knock for a cell that sleeps, which looks at closed when it wakes.
	#closeRing(why) {
		if (this.#closed) {
			return;
		}
		this.#closed = true;
		this.#log(`gpu: ${why}, after ${this.#frames} frames: the ring is closed`);
		this.#reset();
		try {
			this.#header().setUint32(HELLO_CLOSED, GONE_PROTOCOL, true);
			const gone = new DataView(new ArrayBuffer(8));
			gone.setUint32(0, GONE_PROTOCOL, true);
			if (this.#put(GpuHost.#frame(GPU_GONE, 0, new Uint8Array(gone.buffer))) === 1) {
				this.#wake();
			}
		} catch (e) {
			this.#log(`gpu: the ring's memory could not be written: ${e?.message ?? e}`);
		}
	}

	// ---- the frames ---------------------------------------------------------

	// A look at the ring: what waits toward the cell first, then the cell's
	// frames. Whatever fails in it ends the ring's use and says so, as
	// vzrun's thread does: a ring left as it was would have the cell wait
	// for a page that no longer looks.
	#service() {
		if (this.#file === null || this.#closed) {
			return;
		}
		try {
			this.#flush();
			this.#take();
		} catch (e) {
			this.#closeRing(`the page failed while it served the ring: ${e?.message ?? e}`);
		}
	}

	// Takes every frame the cell has put and serves it. Not while frames
	// toward the cell wait for room: the cell's next are then its to wait with.
	#take() {
		if (this.#file === null || this.#closed) {
			return;
		}
		this.#header().setUint32(TO_HOST + Q_ASLEEP, 0, true);
		while (this.#out.length === 0 && !this.#closed && this.#file !== null) {
			const h = this.#header();
			const tail = h.getUint32(TO_HOST + Q_TAIL, true);
			const used = (h.getUint32(TO_HOST + Q_HEAD, true) - tail) >>> 0;
			if (used > QUEUE || used % 8 !== 0) {
				this.#closeRing("an index of the cell's that is not one");
				return;
			}
			if (used === 0) {
				break;
			}
			const head8 = new Uint8Array(8);
			this.#copy(1, tail, head8, false);
			const f = new DataView(head8.buffer);
			const size = f.getUint32(0, true);
			const kind = f.getUint16(4, true);
			const stream = f.getUint16(6, true);
			if (size > FRAME_MAX || frameBytes(size) > used) {
				this.#closeRing("a frame of the cell's that is not one");
				return;
			}
			const payload = new Uint8Array(size);
			this.#copy(1, tail + 8, payload, false);
			this.#header().setUint32(TO_HOST + Q_TAIL, (tail + frameBytes(size)) >>> 0, true);
			this.#frames++;
			const r = this.#serve(kind, stream, payload);
			if (r === BAD) {
				this.#closeRing("a frame of the cell's that is not one");
				return;
			}
			if (r > 0) {
				this.#gone(stream, r, kind);
			}
		}
		// Asleep until the cell's next knock, as gpu_sleep has it: the flag,
		// then one more look, for a frame put as the flag was set.
		if (this.#file !== null && !this.#closed) {
			const h = this.#header();
			h.setUint32(TO_HOST + Q_ASLEEP, 1, true);
			if (this.#out.length === 0 && h.getUint32(TO_HOST + Q_HEAD, true) !== h.getUint32(TO_HOST + Q_TAIL, true)) {
				queueMicrotask(() => this.#service());
			}
		}
	}

	// 0, a GPU_GONE reason for the stream, or BAD for the ring.
	#serve(kind, stream, payload) {
		if (stream === 0) {
			return BAD;
		}
		switch (kind) {
			case GPU_OPEN:
				return payload.length === 16 ? this.#open(stream, new DataView(payload.buffer)) : BAD;
			case GPU_WIRE: {
				const s = this.#streams.get(stream);
				if (s === undefined) {
					return GONE_NO_STREAM;
				}
				s.server.handle(payload);
				return 0;
			}
			case GPU_CLOSE:
				if (payload.length !== 0 || stream > STREAMS_MAX) {
					return BAD;
				}
				this.#close(stream);
				this.#emit(GPU_CLOSE, stream, new Uint8Array(0));
				return 0;
			case GPU_VSYNC: {
				if (payload.length !== 0) {
					return BAD;
				}
				const s = this.#streams.get(stream);
				if (s === undefined) {
					return GONE_NO_STREAM;
				}
				if (this.#surface === null) {
					this.#close(stream);
					return GONE_NO_SERVICE; // it asked for a tick, and there is no screen
				}
				if (s.tickAfter === null) {
					s.tickAfter = this.#lastTick;
					this.#tick();
				}
				return 0;
			}
			case GPU_SHARE: {
				if (payload.length !== 40) {
					return BAD;
				}
				const v = new DataView(payload.buffer, payload.byteOffset, 40);
				const share = {
					texture: { id: v.getUint32(0, true), gen: v.getUint32(4, true) },
					device: { id: v.getUint32(8, true), gen: v.getUint32(12, true) },
					width: v.getUint32(16, true),
					height: v.getUint32(20, true),
					from: v.getUint32(24, true),
					fromTexture: { id: v.getUint32(28, true), gen: v.getUint32(32, true) },
				};
				if (share.from > STREAMS_MAX && share.from !== GPU_SHARE_NOBODY) {
					return BAD; // the gpu cell writes a stream there, or nobody
				}
				const s = this.#streams.get(stream);
				if (s === undefined) {
					return GONE_NO_STREAM;
				}
				// The stream it names is the one of that number now: the share
				// may be done later (inOrder), when another has the number.
				const from = this.#streams.get(share.from);
				s.server.inOrder(() => this.#share(stream, s.server, share, from));
				return 0;
			}
			case GPU_PRESENT: {
				if (payload.length !== 8) {
					return BAD;
				}
				const id = new DataView(payload.buffer, payload.byteOffset, 8).getUint32(0, true);
				const s = this.#streams.get(stream);
				if (s === undefined) {
					return GONE_NO_STREAM;
				}
				s.server.inOrder(() => this.#present(stream, id));
				return 0;
			}
			default:
				return BAD;
		}
	}

	// ---- shared textures (cell/gpu.h, GPU_SHARE; docs/m7.md 6) ---------------
	//
	// One stream shows what another draws. Each has a GPUDevice of its own,
	// and devices share no texture, so each has an ordinary texture of its
	// own device under the handle its client reserved. The picture goes from
	// the one to the other through a canvas that is on no page: a copy into
	// the canvas's texture on the device that draws, at its GPU_PRESENT, and
	// the queue of the device that shows takes the canvas as an external
	// image. The browser orders the two. The canvas is rgba16float in
	// extended Display P3 with premultiplied alpha, and the image is taken
	// as that, so the texels arrive as they were drawn.
	//
	// A picture presented before a texture shows it is passed when one does,
	// as the texture that draws it is then: what the stream drew since its
	// present is in it, until its next present (docs/web.md).
	//
	// Any number of textures show one, each with a copy of its own: a
	// compositor that makes a canvas's texture anew has the one before for a
	// frame more (src/std/scene/store.g, sync), and both name the client's.
	//
	// A texture names a stream by its number, which the next client in that
	// place has too. So it names the stream that is open under the number
	// when its GPU_SHARE comes, and no stream once that one is over
	// (#sharesOver): it keeps the last picture, and what the next stream of
	// the number draws is not its to show.

	// GPU_SHARE in its stream's order: the texture under the client's handle,
	// and what it is to the other streams. from is the stream that had the
	// number share.from when the frame came, if one had.
	#share(stream, server, share, from) {
		const U = GPUTextureUsage;
		const size = [share.width, share.height];
		const sized = share.width >= 1 && share.width <= SHARE_SIDE_MAX && share.height >= 1 && share.height <= SHARE_SIDE_MAX;
		let half = null;
		const made = server.shareTexture(
			share.texture,
			share.device,
			(device) => {
				if (!sized) {
					// Said here and not left to the device, which takes the
					// size when it was asked for larger limits.
					throw new Error("a shared texture's side is 1 to GPU_SHARE_SIDE_MAX pixels");
				}
				return device.createTexture({ size, format: "rgba16float", usage: U.RENDER_ATTACHMENT | U.COPY_SRC | U.COPY_DST | U.TEXTURE_BINDING });
			},
			() => (half?.reads ? this.#endReader(half) : half ? this.#endWriter(half) : undefined),
		);
		if (made === null || made.obj === null) {
			return; // the stream is over, or the texture is an error
		}
		const device = made.device.obj;
		if (share.from === 0) {
			if (this.#writers.filter((w) => w.stream === stream).length >= SHARES_MAX) {
				server.deviceError(made.device, "more textures drawn for another stream than GPU_SHARES_MAX");
				return;
			}
			const canvas = new OffscreenCanvas(share.width, share.height);
			const context = canvas.getContext("webgpu");
			context.configure({
				device,
				format: "rgba16float",
				alphaMode: "premultiplied",
				colorSpace: "display-p3",
				toneMapping: { mode: "extended" },
				usage: U.RENDER_ATTACHMENT | U.COPY_DST,
			});
			half = { reads: false, stream, ...share.texture, width: share.width, height: share.height, device, own: made.obj, canvas, context, presented: false, passed: false, presents: 0, passes: 0 };
			this.#writers.push(half);
			for (const r of this.#readers) {
				if (r.from === stream && r.fromTexture.id === half.id && r.fromTexture.gen === half.gen) {
					this.#attach(half, r); // those that came first
				}
			}
		} else if (share.from !== stream && from !== undefined && this.#streams.get(share.from) === from) {
			// A stream that is open, and the one the frame named: nobody's
			// number (GPU_SHARE_NOBODY) is no stream's.
			if (this.#readers.length >= 2 * STREAMS_MAX * SHARES_MAX) {
				server.deviceError(made.device, "more textures that show another stream's than the service holds");
				return;
			}
			half = { reads: true, stream, from: share.from, fromTexture: share.fromTexture, width: share.width, height: share.height, device, own: made.obj, writer: null };
			this.#readers.push(half);
			for (const w of this.#writers) {
				if (w.stream === half.from && w.id === half.fromTexture.id && w.gen === half.fromTexture.gen) {
					this.#attach(w, half);
				}
			}
		}
	}

	// The two have one size and r shows nothing yet: r shows w from here,
	// beside whatever else does.
	#attach(w, r) {
		if (r.writer !== null || w.width !== r.width || w.height !== r.height) {
			return;
		}
		r.writer = w;
		if (w.presented) {
			this.#pass(w, [r]);
		}
	}

	// GPU_PRESENT in its stream's order: what the stream drew on the texture
	// so far is the picture.
	#present(stream, id) {
		for (const w of this.#writers) {
			if (w.stream === stream && w.id === id) {
				w.presented = true;
				w.passed = false;
				w.presents++;
				this.#pass(
					w,
					this.#readers.filter((r) => r.writer === w),
				);
			}
		}
	}

	// w's picture into the textures that show it, of which readers are
	// some: one copy into the canvas, which each then takes in the same
	// turn, and each one's stream is told. A picture counts as passed
	// once, however many textures have it.
	#pass(w, readers) {
		if (readers.length === 0) {
			return;
		}
		const size = [w.width, w.height];
		const told = new Set();
		try {
			const encoder = w.device.createCommandEncoder();
			encoder.copyTextureToTexture({ texture: w.own }, { texture: w.context.getCurrentTexture() }, size);
			w.device.queue.submit([encoder.finish()]);
			for (const r of readers) {
				r.device.queue.copyExternalImageToTexture({ source: w.canvas }, { texture: r.own, premultipliedAlpha: true, colorSpace: "display-p3" }, size);
				told.add(r.stream);
			}
		} catch (e) {
			this.#log(`gpu: stream ${w.stream}'s shared texture ${w.id}: its picture was not passed: ${e?.message ?? e}`);
		}
		if (told.size !== 0 && !w.passed) {
			w.passed = true;
			w.passes++;
		}
		for (const stream of told) {
			this.#emit(GPU_PRESENT, stream, new Uint8Array(0));
		}
	}

	// A side ends once, at its texture's release or its stream's end,
	// whichever comes first.
	#endReader(r) {
		this.#readers = this.#readers.filter((each) => each !== r);
	}

	// The textures that show it stay, with the last picture.
	#endWriter(w) {
		if (!this.#writers.includes(w)) {
			return;
		}
		for (const r of this.#readers) {
			if (r.writer === w) {
				r.writer = null;
			}
		}
		w.context.unconfigure();
		this.#writers = this.#writers.filter((each) => each !== w);
		this.#log(`gpu: stream ${w.stream}'s shared texture ${w.id}, ${w.width} x ${w.height}: ${w.presents} presents, ${w.passes} pictures passed`);
	}

	// A stream is over: what it drew for others and what it showed. What
	// showed a texture of its own names no stream from here on.
	#sharesOver(stream) {
		for (const w of this.#writers.filter((each) => each.stream === stream)) {
			this.#endWriter(w);
		}
		for (const r of this.#readers.filter((each) => each.stream === stream)) {
			this.#endReader(r);
		}
		for (const r of this.#readers) {
			if (r.from === stream) {
				r.from = GPU_SHARE_NOBODY;
			}
		}
	}

	#gone(stream, reason, kind) {
		if (reason !== GONE_NO_STREAM) {
			const why =
				reason === GONE_WIRE
					? "its wire server refused the client's bytes"
					: reason === GONE_PROTOCOL
						? "opened while open"
						: kind === GPU_VSYNC
							? "it asked for a tick, and there is no screen"
							: "no wire server or no surface to be had";
			this.#log(`gpu: stream ${stream} is over: ${why}`);
		}
		const gone = new DataView(new ArrayBuffer(8));
		gone.setUint32(0, reason, true);
		this.#emit(GPU_GONE, stream, new Uint8Array(gone.buffer));
	}

	// ---- the streams --------------------------------------------------------

	#open(stream, open) {
		if (stream > STREAMS_MAX || !navigator.gpu) {
			return GONE_NO_SERVICE;
		}
		if (this.#streams.has(stream)) {
			this.#close(stream);
			return GONE_PROTOCOL;
		}
		const server = new WireServer({
			gpu: navigator.gpu,
			emit: (bytes) => this.#emit(GPU_WIRE, stream, bytes),
			fail: (what) => {
				if (this.#streams.get(stream)?.server === server) {
					this.#log(`gpu: stream ${stream}: ${what}`);
					this.#close(stream);
					this.#gone(stream, GONE_WIRE, GPU_WIRE);
				}
			},
			log: (line) => this.#log(`gpu: stream ${stream}: ${line}`),
		});
		if (!server.injectInstance(open.getUint32(0, true), open.getUint32(4, true))) {
			server.destroy();
			return GONE_WIRE;
		}
		const answer = new DataView(new ArrayBuffer(28)); // struct gpu_surface, zeros for none
		const surfaceId = open.getUint32(8, true);
		if (surfaceId !== 0 && this.#surface !== null && this.#surfaceStream === 0) {
			if (!server.injectSurface(surfaceId, open.getUint32(12, true), this.#surface)) {
				server.destroy();
				return GONE_WIRE;
			}
			this.#surfaceStream = stream;
			this.#surface.taken(true);
			this.#surface.presents = 0;
			this.#surfaceNow(answer);
			// The period was measured while the page's thread was starting
			// the machine, when its frames were late. It is measured again
			// now that a program has the surface, and said if it is off by
			// a fifth, as a period the frames after ticks correct is (#refine).
			const before = this.#period;
			if (!this.#surface.tick) this.#measure().then(() => {
				if (Math.abs(this.#period - before) <= before / 5) {
					this.#period = before;
				}
				this.#news();
			});
		}
		this.#streams.set(stream, { server, tickAfter: null });
		this.#emit(GPU_OPEN, stream, new Uint8Array(answer.buffer));
		return 0;
	}

	#close(stream) {
		const s = this.#streams.get(stream);
		if (s === undefined) {
			return;
		}
		this.#streams.delete(stream);
		this.#sharesOver(stream);
		try {
			s.server.destroy();
		} catch (e) {
			this.#log(`gpu: stream ${stream}: its server failed as it ended: ${e?.message ?? e}`);
		}
		if (this.#surfaceStream === stream) {
			this.#surface.unconfigure();
			this.#surface.taken(false);
			this.#surfaceStream = 0;
		}
	}

	// ---- the surface and its ticks ------------------------------------------

	// The surface as it is now into a struct gpu_surface, and what was said.
	#surfaceNow(into) {
		const now = this.#surface.now();
		into.setUint32(0, now.width, true);
		into.setUint32(4, now.height, true);
		into.setUint32(8, Math.round(this.#period * 1e6), true);
		into.setUint32(12, (now.asleep ? GPU_SURFACE_ASLEEP : 0) |
			(now.hostCapture ? GPU_SURFACE_HOST_CAPTURE : 0), true);
		into.setUint32(16, now.scale, true);
		into.setUint32(20, this.#surface.tick ? GPU_MODE_EDR_LINEAR_P3 : GPU_MODE_SDR_SRGB | GPU_MODE_EDR_LINEAR_P3, true);
		into.setFloat32(24, 1, true);
		this.#said = this.#saying(now);
	}

	// What a stream is told of the surface, as one string to tell a change by.
	#saying(now) {
		return `${now.width}x${now.height}@${now.scale} ${now.asleep} ${Math.round(this.#period * 1000)}`;
	}

	// The canvas's size, the screen's scale or the page's visibility may
	// have changed: said once it has settled, as vzrun says a window's size
	// when a resize is over and not at each step of it.
	#changed() {
		clearTimeout(this.#settle);
		this.#settle = setTimeout(() => this.#news(), SETTLE_MS);
	}

	// The stream that has the surface is told what it is now, if that is
	// not what it was told last.
	#news() {
		if (this.#surfaceStream === 0 || this.#file === null) {
			return;
		}
		const now = this.#surface.now();
		if (this.#said === this.#saying(now)) {
			return;
		}
		const surface = new DataView(new ArrayBuffer(28));
		this.#surfaceNow(surface);
		this.#emit(GPU_SURFACE, this.#surfaceStream, new Uint8Array(surface.buffer));
		this.#tick();
	}

	// The screen's period, from the gaps between the page's first frames. A
	// hidden page has no frames, as a display that sleeps has no tick: after
	// MEASURE_MS the period stays 60 Hz's until the frames after ticks say
	// another (#refine).
	#measure() {
		return new Promise((done) => {
			const times = [];
			let over = false;
			const giveUp = setTimeout(() => {
				over = true;
				done();
			}, MEASURE_MS);
			const frame = (t) => {
				if (over) {
					return;
				}
				times.push(t);
				if (times.length < 12) {
					requestAnimationFrame(frame);
					return;
				}
				this.#period = periodOf(times.slice(1).map((v, i) => v - times[i]));
				clearTimeout(giveUp);
				done();
			};
			requestAnimationFrame(frame);
		});
	}

	// The period again, from the gap between a tick's frame and the page's
	// next one, which a tick's frame asks for only to time it: two frames
	// one after the other, whatever the ticks' own pace, which follows how
	// often a compositor has something to draw and says nothing of the
	// screen. A page's first frames are late while its thread is busy
	// starting the machine, and say a period whole periods too long; a
	// compositor counts a motion's time by the period, so a wrong one runs
	// every motion fast. One that is off by a fifth, which uneven frames
	// alone do not make it, is told to the surface's stream.
	#refine(gap) {
		if (!(gap > 0 && gap < 100)) {
			return;
		}
		this.#gaps.push(gap);
		if (this.#gaps.length > 24) {
			this.#gaps.shift();
		}
		if (this.#gaps.length < 12) {
			return;
		}
		const period = periodOf(this.#gaps);
		if (Math.abs(period - this.#period) > this.#period / 5) {
			this.#period = period;
			this.#news();
		}
	}

	// A tick for the streams that asked: at the page's next frame, which a
	// hidden page has none of, as a display that sleeps has no tick.
	#tick() {
		if (this.#ticking || ![...this.#streams.values()].some((s) => s.tickAfter !== null)) {
			return;
		}
		this.#ticking = true;
		const frame = (t) => {
			this.#ticking = false;
			// Ticks are counted on from the last by the time since it, so
			// that a period measured anew does not move their numbers.
			const since = this.#lastFrame === 0 ? 0 : t - this.#lastFrame;
			this.#lastTick = this.#lastFrame === 0 ? Math.round(t / this.#period) : this.#lastTick + Math.max(1, Math.round(since / this.#period));
			this.#lastFrame = t;
			if (!this.#surface.tick) requestAnimationFrame((next) => this.#refine(next - t));
			for (const [stream, s] of this.#streams) {
				if (s.tickAfter === null || this.#lastTick <= s.tickAfter) {
					continue;
				}
				s.tickAfter = null;
				const owns = stream === this.#surfaceStream;
				const v = new DataView(new ArrayBuffer(16)); // struct gpu_vsync
				v.setBigUint64(0, BigInt(this.#lastTick), true);
				v.setUint32(8, owns && this.#surface.configured ? GPU_VSYNC_DRAWABLE : 0, true);
				v.setUint32(12, owns ? this.#surface.presents : 0, true);
				this.#emit(GPU_VSYNC, stream, new Uint8Array(v.buffer));
			}
			this.#tick();
		};
		if (this.#surface.tick) this.#surface.tick(frame);
		else requestAnimationFrame(frame);
	}
}
