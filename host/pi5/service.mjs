// Pi 5 GPU service. FD 3 carries wakeups, FD 4 maps only the GPU ring.
// The KMS helper supplies two DMA buffers and a flip socket on fds 5–7.
import { createRequire } from "node:module";
import { existsSync } from "node:fs";
import { Socket } from "node:net";
import { GpuHost } from "./gpu.js";

const require = createRequire(import.meta.url);
const ring = require("./ring.node");
const { create, globals } = require("./dawn.node");
Object.assign(globalThis, globals);
const backend = create(["backend=opengles"]);
const gpu = {
    async requestAdapter(options) {
        const adapter = await backend.requestAdapter({ ...options, featureLevel: "compatibility" });
        if (!adapter || !adapter.info.device.startsWith("v3d-"))
            throw new Error("the V3D WebGPU adapter is unavailable");
        console.log("gpu: Dawn OpenGL ES on", adapter.info.device);
        return adapter;
    },
};
Object.defineProperty(navigator, "gpu", { value: gpu });

// Match the sequentially consistent queue indices and sleep handshake
// in cell/gpu.h. Only the current producer writes the payload bytes.
const words = new Uint32Array(ring);
const file = {
    size: ring.byteLength,
    writable: true,
    views: (offset, n) => [new Uint8Array(ring, offset, n)],
    header: {
        getUint32: (offset) => Atomics.load(words, offset / 4),
        setUint32: (offset, value) => Atomics.store(words, offset / 4, value),
        exchange: (offset) => Atomics.exchange(words, offset / 4, 0),
    },
};
const socket = new Socket({ fd: 3, readable: true, writable: true });
const panel = process.argv[2] === "kms" ? new (await import("./panel.mjs")).Panel() : null;
if (panel && existsSync("/gpu/inspect.mjs")) (await import("./inspect.mjs")).inspect(panel);
const host = new GpuHost({ log: console.log, file, panel, knock: {
    async write(bytes) { socket.write(bytes); },
} });
socket.on("data", () => host.knocked());
socket.on("end", () => process.exit(0));
