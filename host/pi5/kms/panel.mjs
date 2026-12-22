// The injected WebGPU surface is a regular linear P3 texture. Keep the
// imported textures private to the host, out of the client's wire table.
import { readFileSync, readSync, writeSync } from "node:fs";

const socket = 7;
const code = readFileSync(new URL("./sdr.wgsl", import.meta.url), "utf8");

export class Panel {
    presents = 0;
    #stride;
    #texture;
    #device;
    #pipeline;
    #bind;
    #views;
    #next = 0;
    #pending = null;

    constructor() {
        const msg = Buffer.alloc(4);
        if (readSync(socket, msg) !== 4) throw Error("missing panel stride");
        this.#stride = msg.readUInt32LE();
    }
    now() {
        return { width: 1280, height: 720, scale: 1, asleep: false, hostCapture: !!this.flipped };
    }
    taken() {}
    get configured() { return !!this.#texture; }
    configure(device, { format, width, height, usage, viewFormats }) {
        if (format !== "rgba16float")
            throw Error("expected the linear P3 panel surface");
        if (device !== this.#device) {
            const module = device.createShaderModule({ code });
            this.#pipeline = device.createRenderPipeline({
                layout: "auto",
                vertex: { module },
                fragment: { module, constants: { clockwise: 1 }, targets: [{ format: "rgba8unorm" }] },
            });
            this.#views = [0, 1].map(i => device.importPanelBuffer(i, this.#stride).createView());
            this.#device = device;
        }
        const texture = device.createTexture({
            size: [width, height], format, viewFormats,
            usage: usage | GPUTextureUsage.TEXTURE_BINDING | (this.flipped ? GPUTextureUsage.COPY_SRC : 0),
        });
        this.#bind = device.createBindGroup({
            layout: this.#pipeline.getBindGroupLayout(0),
            entries: [{ binding: 0, resource: texture.createView() }],
        });
        this.#texture = texture;
    }
    unconfigure() {
        this.flipped?.(null, null);
        this.#texture?.destroy();
        this.#texture = this.#bind = null;
    }
    getCurrentTexture() {
        return { texture: this.#texture, status: this.configured ? 1 : 6 };
    }
    present() {
        // The wire counts commands per stream, including refused presents.
        this.presents = (this.presents + 1) >>> 0;
        const texture = this.#texture;
        if (!this.configured || this.#pending) throw Error("panel has no drawable");
        const encoder = this.#device.createCommandEncoder();
        const pass = encoder.beginRenderPass({
            colorAttachments: [{ view: this.#views[this.#next], loadOp: "clear", storeOp: "store" }],
        });
        pass.setPipeline(this.#pipeline);
        pass.setBindGroup(0, this.#bind);
        pass.draw(3);
        pass.end();
        const q = this.#device.queue;
        q.submit([encoder.finish()]);
        // The renderer finishes writing before the helper flips. The old
        // front buffer is reusable only after the kernel's flip event.
        this.#pending = q.onSubmittedWorkDone().then(() => {
            const msg = Buffer.from([this.#next]);
            if (writeSync(socket, msg) !== 1 || readSync(socket, msg) !== 1 || msg[0] !== this.#next)
                throw Error("panel flip failed");
            this.#next ^= 1;
            this.flipped?.(this.#device, texture === this.#texture ? texture : null);
            this.#pending = null;
        });
    }
    tick(callback) {
        const ready = () => callback(performance.now());
        if (this.#pending) this.#pending.then(ready);
        else setTimeout(() => this.#pending ? this.#pending.then(ready) : ready(), 1000 / 60);
    }
}
