// Only installed in the paired image. The containing directory permits
// traversal by the debug helper. Cells have no filesystem access to it.
import { chmodSync, readFileSync } from "node:fs";
import { createServer } from "node:net";

export function inspect(panel) {
    const times = new Float64Array(256);
    const bootMs = () => Math.round(Number(readFileSync("/proc/uptime", "ascii").split(" ")[0]) * 1000);
    const readyMs = bootMs();
    let firstMs, secondMs;
    let count = 0, last = 0, copies = 0, device, texture;
    panel.flipped = (gpu, image) => {
        const now = performance.now();
        if (panel.presents === 1) firstMs = bootMs();
        if (panel.presents === 2) secondMs = bootMs();
        if (last && now - last < 500) times[count++ % times.length] = now - last;
        last = now;
        device = gpu;
        texture = image;
    };

    function stats() {
        const a = times.slice(0, Math.min(count, times.length)).sort();
        return Buffer.from(JSON.stringify({
            readyMs, firstMs, secondMs, flips: panel.presents, copies, intervals: a.length,
            medianMs: a[Math.floor(a.length / 2)], p90Ms: a[Math.floor(0.9 * a.length)],
        }));
    }

    async function capture() {
        if (!texture) throw Error("no frame yet");
        const pitch = 1280 * 8, size = pitch * 720;
        const dst = device.createBuffer({ size, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ });
        try {
            const encoder = device.createCommandEncoder();
            encoder.copyTextureToBuffer({ texture }, { buffer: dst, bytesPerRow: pitch }, [1280, 720]);
            device.queue.submit([encoder.finish()]);
            ++copies;
            await dst.mapAsync(GPUMapMode.READ);
            // Copy out before destroying the mapping. Subsequent frames
            // can render while the Mac receives the linear P3 pixels.
            return Buffer.from(new Uint8Array(dst.getMappedRange()));
        } finally {
            dst.destroy();
        }
    }

    const path = "/metrics/panel";
    const server = createServer(socket => {
        socket.on("error", () => socket.destroy());
        socket.setTimeout(10000, () => socket.destroy());
        socket.once("data", op => {
            if (op.length !== 1 || op[0] > 1) return socket.destroy();
            if (!op[0]) return socket.end(stats());
            capture().then(data => socket.end(data), () => socket.destroy());
        });
    });
    server.maxConnections = 1;
    server.listen(path, () => chmodSync(path, 0o666));
}
