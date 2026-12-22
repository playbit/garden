// Wired Pi 5 development images only. One TLS connection carries one
// request. Bedrock sees only complete, allowed cell/agent.h records.
import { readFileSync, writeFileSync, writeSync } from "node:fs";
import { isIPv4, Socket } from "node:net";
import { randomBytes } from "node:crypto";
import { createServer, connect } from "node:tls";
import { once } from "node:events";

const keyFile = "_build/kms/debug.key";
const port = 47155;
const identity = "garden-mac";
const tls = { minVersion: "TLSv1.2", maxVersion: "TLSv1.2", ciphers: "PSK-AES256-GCM-SHA384" };
const [cmd, ...args] = process.argv.slice(2);
const PING = 1, INPUT = 2, CELLS = 5, TREE = 7, HALT = 8, SHOT = 20, LOG = 36;
const PONG = 101, CELL = 102, HEADER = 104, NODE = 105, DONE = 107, ERROR = 108;
const LOG_DATA = 127;
const STATS = 0; // Only the bridge handles this request.
const sizes = new Map([[STATS, 0], [PING, 8], [CELLS, 0], [TREE, 0], [HALT, 0], [SHOT, 0], [LOG, 16]]);
const maxRequest = 64 * 240;
const maxReply = 12 << 20;

function addresses(pi, mac) {
    for (const ip of [pi, mac])
        if (!isIPv4(ip) || !ip.startsWith("169.254.")) throw Error("expected two link-local IPv4 addresses");
    if (pi === mac) throw Error("addresses must differ");
}

function readPair(path) {
    const [pi, mac, hex] = readFileSync(path, "ascii").trim().split(" ");
    addresses(pi, mac);
    if (!/^[0-9a-f]{64}$/.test(hex)) throw Error("invalid pairing file");
    return { pi, mac, key: Buffer.from(hex, "hex") };
}

function record(type, payload = Buffer.alloc(0)) {
    const out = Buffer.alloc(8 + payload.length);
    out.writeUInt32LE(type);
    out.writeUInt32LE(payload.length, 4);
    payload.copy(out, 8);
    return out;
}

// One reader per stream. The gateway may split even a header across writes.
async function exact(stream, n) {
    const data = Buffer.alloc(n);
    for (let pos = 0; pos < n;) {
        const part = stream.read(Math.min(n - pos, stream.readableLength || 1));
        if (part) {
            pos += part.copy(data, pos);
        } else {
            if (stream.destroyed || stream.readableEnded) throw Error("connection closed");
            await once(stream, "readable");
        }
    }
    return data;
}

async function exchange(agent, type, payload) {
    agent.write(record(type, payload));
    const records = [];
    let total = 0;
    for (;;) {
        const h = await exact(agent, 8);
        const kind = h.readUInt32LE(), n = h.readUInt32LE(4);
        total += 8 + n;
        if (n > 1048576 || total > maxReply) throw Error("oversized gateway reply");
        records.push(h, await exact(agent, n));
        if (kind === DONE || kind === ERROR || (type === PING && kind === PONG))
            return Buffer.concat(records);
    }
}

// The GPU service owns the surface. No DMA buffer, GPU ring or
// device descriptor crosses into the network process.
async function panelRequest(type, watchdog) {
    const socket = new Socket();
    socket.setTimeout(10000, () => socket.destroy(Error("panel timed out")));
    try {
        socket.connect("/metrics/panel");
        await once(socket, "connect");
        socket.write(Buffer.from([type === SHOT ? 1 : 0]));
        const chunks = [];
        let n = 0;
        const size = 1280 * 720 * 8;
        for await (const bytes of socket) {
            n += bytes.length;
            if (n > (type === SHOT ? size : 1024)) throw Error("oversize panel reply");
            chunks.push(bytes);
        }
        const data = Buffer.concat(chunks);
        if (type === STATS)
            return record(STATS, Buffer.from(JSON.stringify({ ...JSON.parse(data), watchdog, bootLogoMatched: args[1] === "matched" })));
        if (n !== size) throw Error("no complete panel image");
        return record(SHOT, data);
    } finally {
        socket.destroy();
    }
}

function serve({ pi, mac, key }, watchdog) {
    const agent = new Socket({ fd: 3, readable: true, writable: true });
    agent.on("end", () => process.exit(1));
    if (watchdog) setInterval(() => writeSync(4, "K"), 2000);
    // A failed pairing or link must not strand the one-shot image. The
    // first authenticated ping cancels this startup deadline.
    const startup = setTimeout(() => process.exit(1), 180000);
    let busy = false;
    const server = createServer({
        ...tls, handshakeTimeout: 4000,
        pskCallback: (socket, id) => socket.remoteAddress === mac && id === identity ? key : null,
    }, socket => {
        socket.on("error", () => socket.destroy());
        socket.setTimeout(15000, () => socket.destroy());
        async function turn() {
            if (socket.remoteAddress !== mac) throw Error("wrong link");
            const head = await exact(socket, 8);
            const type = head.readUInt32LE(), n = head.readUInt32LE(4);
            if (type === INPUT ? (!n || n > maxRequest || n % 240) : sizes.get(type) !== n)
                throw Error("unsupported request");
            const payload = await exact(socket, n);
            if (type === STATS || type === SHOT) {
                socket.end(await panelRequest(type, watchdog));
                return;
            }
            if (busy) throw Error("gateway busy");
            busy = true;
            // Finish the turn even if the Mac goes away. A later client
            // must never receive bytes left over from an earlier reply.
            // An unresponsive gateway cannot process HALT either. End
            // this trial if it stops draining a paired command.
            const deadline = setTimeout(() => process.exit(1), 30000);
            try {
                const reply = await exchange(agent, type, payload);
                if (type === PING && reply.readUInt32LE() === PONG) clearTimeout(startup);
                if (!socket.destroyed) socket.end(reply);
            } catch {
                // A broken agent record leaves no reliable framing.
                process.exit(1);
            } finally {
                clearTimeout(deadline);
                busy = false;
            }
        }
        turn().catch(() => socket.destroy());
    });
    server.maxConnections = 4;
    server.listen(port, pi, () => console.log("debug: paired link ready, watchdog", watchdog));
}

async function ask(pair, type, payload) {
    // No certificates or DNS names. The single permitted suite requires
    // the shared key on both ends, including the server.
    const socket = connect({
        ...tls, host: pair.pi, port, localAddress: pair.mac,
        pskCallback: () => ({ identity, psk: pair.key }),
        checkServerIdentity: () => undefined,
    });
    socket.setTimeout(15000, () => socket.destroy(Error("debug request timed out")));
    try {
        await once(socket, "secureConnect");
        if (!socket.authorized || socket.getCipher().name !== tls.ciphers) throw Error("unpaired");
        socket.write(record(type, payload));
        const parts = [];
        let total = 0;
        for await (const chunk of socket) {
            total += chunk.length;
            if (total > maxReply) throw Error("reply too large");
            parts.push(chunk);
        }
        const data = Buffer.concat(parts);
        const records = [];
        for (let off = 0; off < data.length;) {
            const kind = data.readUInt32LE(off), n = data.readUInt32LE(off + 4);
            off += 8;
            if (off + n > data.length) throw Error("short response");
            const bytes = data.subarray(off, off + n);
            off += n;
            if (kind === ERROR) throw Error("gateway error " + bytes.readUInt32LE(8));
            if (kind === DONE) {
                const result = bytes.readBigInt64LE(8);
                if (off !== data.length || bytes.readUInt32LE() !== type || result < 0n)
                    throw Error("gateway result " + result);
                return records;
            }
            if (kind === STATS && type === STATS) return JSON.parse(bytes);
            if (kind === SHOT && type === SHOT) return bytes;
            if (kind === PONG && type === PING && bytes.equals(payload)) return true;
            records.push({ kind, bytes });
        }
        throw Error("no complete reply");
    } finally {
        socket.destroy();
    }
}

function number(s, max) {
    const v = Number(s);
    if (!Number.isInteger(v) || v < 0 || v > max) throw Error("out of range");
    return v;
}

function input(kind, code, value, x, y) {
    const bytes = Buffer.alloc(240);
    bytes.writeUInt32LE(kind);
    bytes.writeUInt32LE(code, 4);
    bytes.writeInt32LE(value, 8);
    bytes.writeInt32LE(number(x, 1279), 12);
    bytes.writeInt32LE(number(y, 719), 16);
    return bytes;
}

async function screenshot(bytes, path) {
    const { crc32, deflateSync } = await import("node:zlib");
    const w = 1280, h = 720;
    if (bytes.length !== w * h * 8) throw Error("bad picture size");
    const src = new Float16Array(bytes.buffer, bytes.byteOffset, w * h * 4);
    const out = Buffer.alloc(h * (w * 3 + 1));
    const encode = v => Math.round(255 * Math.min(1, Math.max(0,
        v <= 0.0031308 ? 12.92 * v : 1.055 * Math.pow(v, 1 / 2.4) - 0.055)));
    // The inspector gives linear Display P3. Match std/paint/sdr.wgsl.
    for (let y = 0, i = 0, j = 0; y < h; ++y) {
        j++;
        for (let x = 0; x < w; ++x, i += 4) {
            const r = src[i], g = src[i+1], b = src[i+2];
            out[j++] = encode(1.22494018*r - 0.22494018*g);
            out[j++] = encode(-0.04205695*r + 1.04205695*g);
            out[j++] = encode(-0.01963755*r - 0.07863605*g + 1.09827360*b);
        }
    }
    function chunk(name, data) {
        const b = Buffer.alloc(12 + data.length);
        b.writeUInt32BE(data.length);
        b.write(name, 4);
        data.copy(b, 8);
        b.writeUInt32BE(crc32(b.subarray(4, -4)), b.length - 4);
        return b;
    }
    const ihdr = Buffer.alloc(13);
    ihdr.writeUInt32BE(w);
    ihdr.writeUInt32BE(h, 4);
    ihdr[8] = 8;
    ihdr[9] = 2;
    writeFileSync(path, Buffer.concat([Buffer.from("89504e470d0a1a0a", "hex"),
        chunk("IHDR", ihdr), chunk("IDAT", deflateSync(out)), chunk("IEND", Buffer.alloc(0))]),
        { mode: 0o600, flag: "wx" });
    return { path, width: w, height: h };
}

// A text node ends with its source string after packed glyph placements.
function nodeLabel(s) {
    const n = s.readUInt32LE(172), said = s.readUInt32LE(216);
    return said && said <= n && n <= 256 ? s.toString("utf8", 240 + n - said, 240 + n) : "";
}

async function run(pair) {
    const request = (type, data) => ask(pair, type, data);
    const send = (...events) => request(INPUT, Buffer.concat(events));
    const [a, b, c, d] = args;
    switch (cmd) {
    case "ping": return request(PING, randomBytes(8));
    case "stats": return request(STATS);
    case "reboot": return request(HALT);
    case "cells":
    case "log": {
        const cells = (await request(CELLS)).filter(r => r.kind === CELL).map(({ bytes: s }) => ({
            cell: s.readUInt32LE(), state: s.readUInt32LE(4), incarnation: String(s.readBigUInt64LE(32)),
            name: s.toString("utf8", 40, 232).split("\0")[0],
        }));
        if (cmd === "cells") return cells.filter(cell => cell.name);
        const cell = cells.find(t => t.cell === number(a, 255));
        if (!cell) throw Error("unknown cell");
        const target = Buffer.alloc(16);
        target.writeUInt32LE(cell.cell);
        target.writeBigUInt64LE(BigInt(cell.incarnation), 8);
        const s = Buffer.concat((await request(LOG, target)).filter(r => r.kind === LOG_DATA).map(r => r.bytes));
        const lines = [];
        for (let i = 16; i + 272 <= s.length; i += 272)
            lines.push(s.toString("utf8", i + 12, i + 12 + Math.min(s.readUInt32LE(i + 8), 256)));
        return { cell, lines };
    }
    case "tree": {
        const rows = await request(TREE);
        const h = rows.find(r => r.kind === HEADER).bytes;
        const nodes = rows.filter(r => r.kind === NODE).map(({ bytes: s }) => ({
            cell: s.readUInt32LE(), id: s.readUInt32LE(48), parent: s.readUInt32LE(52),
            kind: s.readUInt32LE(56), rect: [16,20,24,28].map(i => s.readFloatLE(i)),
            label: nodeLabel(s),
        }));
        return { frame: String(h.readBigUInt64LE()), pointer: [h.readFloatLE(32), h.readFloatLE(36)], nodes };
    }
    case "shot": return screenshot(await request(SHOT), a);
    case "move": return send(input(1,0,0,a,b));
    case "tap": return send(input(1,0,0,a,b), input(2,1,1,a,b), input(2,1,0,a,b));
    case "key": {
        const code = number(a, 767);
        return send(input(4,code,1,0,0), input(4,code,0,0,0));
    }
    case "drag": {
        const x = number(a,1279), y = number(b,719), dx = number(c,1279)-x, dy = number(d,719)-y;
        let u = x, v = y;
        try {
            await send(input(1,0,0,x,y), input(2,1,1,x,y));
            for (let k = 1; k <= 16; k++) {
                await new Promise(resolve => setTimeout(resolve, 60));
                u = Math.round(x + dx*k/16);
                v = Math.round(y + dy*k/16);
                await send(input(1,0,0,u,v));
            }
        } finally { await send(input(2,1,0,u,v)); }
        return true;
    }
    default: throw Error("expected ping, stats, cells, log CELL, tree, shot FILE, move X Y, tap X Y, key CODE, drag X Y X Y or reboot");
    }
}

if (cmd === "pair") {
    const [pi, mac] = args;
    addresses(pi, mac);
    writeFileSync(keyFile, [pi, mac, randomBytes(32).toString("hex")].join(" ") + "\n", { mode: 0o600, flag: "wx" });
} else if (cmd === "serve") {
    serve(readPair("/debug.key"), args[0] === "watchdog");
} else {
    console.log(JSON.stringify(await run(readPair(keyFile))));
}
