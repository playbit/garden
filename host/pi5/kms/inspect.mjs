// Only installed in the paired image. The containing directory permits
// traversal by the debug helper. Cells have no filesystem access to it.
import { chmodSync, readFileSync } from "node:fs";
import { createServer } from "node:net";

export function inspect(panel) {
    const times = new Float64Array(256);
    const bootMs = () => Math.round(Number(readFileSync("/proc/uptime", "ascii").split(" ")[0]) * 1000);
    const readyMs = bootMs();
    let firstMs, secondMs;
    let flips = 0, count = 0, last = 0, copies = 0, device, texture;
    panel.flipped = (gpu, image) => {
        device = gpu;
        texture = image;
        if (!gpu) return; // Unconfigure clears capture without a flip.
        ++flips;
        const now = performance.now();
        if (flips === 1) firstMs = bootMs();
        if (flips === 2) secondMs = bootMs();
        if (last && now - last < 500) times[count++ % times.length] = now - last;
        last = now;
    };

    function stats() {
        const a = times.slice(0, Math.min(count, times.length)).sort();
        return Buffer.from(JSON.stringify({
            readyMs, firstMs, secondMs, flips, copies, intervals: a.length,
            medianMs: a[Math.floor(a.length / 2)], p90Ms: a[Math.floor(0.9 * a.length)],
        }));
    }

    async function capture() {
        if (!texture) throw Error("no frame yet");
        const { width, height } = texture;
        const pitch = Math.ceil(width / 32) * 256, size = pitch * height;
        const dst = device.createBuffer({ size, usage: GPUBufferUsage.COPY_DST | GPUBufferUsage.MAP_READ });
        try {
            const encoder = device.createCommandEncoder();
            encoder.copyTextureToBuffer({ texture }, { buffer: dst, bytesPerRow: pitch }, [width, height]);
            device.queue.submit([encoder.finish()]);
            ++copies;
            await dst.mapAsync(GPUMapMode.READ);
            // Copy out before destroying the mapping. Subsequent frames
            // can render while the Mac receives the linear P3 pixels.
            const data = dst.getMappedRange();
            if (width === 1280 && height === 720) return Buffer.from(new Uint8Array(data));
            // Match the center samples in the panel conversion before rotation.
            const src = new BigUint64Array(data);
            const out = new BigUint64Array(1280 * 720);
            for (let y = 0; y < 720; ++y) {
                const row = Math.floor((y + 0.5) * height / 720) * (pitch / 8);
                for (let x = 0; x < 1280; ++x)
                    out[y * 1280 + x] = src[row + Math.floor((x + 0.5) * width / 1280)];
            }
            return Buffer.from(out.buffer);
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
