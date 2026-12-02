// The page exposes only immutable keys at its configured public origin.
// Each NEXT asks for at most 2048 bytes. No object is buffered in full.
const HELLO = 0, GET = 1, NEXT = 2;
const UNAVAILABLE = 65535, INVALID = 65534;
const decoder = new TextDecoder();

export function readBase(value) {
    const url = new URL(value);
    if (!value.startsWith("https://") || url.username || url.password ||
        !/^[\x21-\x7e]+$/.test(value) || /[%?#\\]/.test(value) ||
        /(?:^|\/)\.{1,2}(?:\/|$)/.test(value)) throw new Error("Invalid blob read base");
    const base = url.href.replace(/\/+$/, "");
    if (base.length > 1024) throw new Error("Blob read base exceeds 1024 bytes");
    return base;
}

export async function serveBlobs(conn, base) {
    const input = conn.readable.getReader();
    const output = conn.writable.getWriter();
    const request = new Uint8Array(72);
    let used = 0, body = null, pending = null, remaining = 0;
    let active = null, timer = null;
    async function closeBody(abort = true) {
        clearTimeout(timer);
        if (abort) active?.abort();
        active = null;
        if (body) await body.cancel().catch(() => {});
        body = pending = null;
    }
    function deadline() {
        clearTimeout(timer);
        timer = setTimeout(() => active?.abort(), 120000);
    }
    async function respond(size, bytes) {
        const frame = new Uint8Array(18 + (bytes?.length || 0));
        frame.set(request.subarray(0, 16));
        new DataView(frame.buffer).setUint16(16, size);
        if (bytes) frame.set(bytes, 18);
        await output.write(frame);
    }
    async function handle() {
        if (request[16] === HELLO) {
            await closeBody();
            const bytes = new TextEncoder().encode(base);
            return respond(bytes.length, bytes);
        }
        if (request[16] === GET) {
            await closeBody();
            const key = decoder.decode(request.subarray(18, 18 + request[17]));
            const size = new DataView(request.buffer).getBigUint64(64, true);
            if (!/^[1-9A-HJ-NP-Za-km-z]{32,44}$/.test(key) || size > BigInt(Number.MAX_SAFE_INTEGER))
                return respond(INVALID);
            active = new AbortController();
            deadline();
            const response = await fetch(base + "/" + key, {
                credentials: "omit", mode: "cors", redirect: "error", referrerPolicy: "no-referrer",
                signal: active.signal,
            });
            if (response.status !== 200 || !response.body) {
                await closeBody();
                return respond(UNAVAILABLE);
            }
            const length = response.headers.get("content-length");
            const encoding = response.headers.get("content-encoding");
            if ((encoding && encoding.toLowerCase() !== "identity") ||
                (length !== null && (!/^\d+$/.test(length) || BigInt(length) !== size))) {
                await closeBody();
                return respond(INVALID);
            }
            body = response.body.getReader();
            remaining = Number(size);
            return respond(0);
        }
        if (request[16] !== NEXT || !body) return respond(UNAVAILABLE);
        deadline();
        while (!pending?.length) {
            const {done, value} = await body.read();
            if (done) {
                await closeBody(false);
                return respond(remaining === 0 ? 0 : INVALID);
            }
            if (value.length > remaining) {
                await closeBody();
                return respond(INVALID);
            }
            pending = value;
            remaining -= value.length;
        }
        const bytes = pending.subarray(0, 2048);
        pending = pending.subarray(bytes.length);
        return respond(bytes.length, bytes);
    }
    try {
        for (;;) {
            const {done, value} = await input.read();
            if (done) return;
            for (let pos = 0; pos < value.length;) {
                const count = Math.min(request.length - used, value.length - pos);
                request.set(value.subarray(pos, pos + count), used);
                used += count;
                pos += count;
                if (used === request.length) {
                    used = 0;
                    try {
                        await handle();
                    } catch {
                        await closeBody();
                        await respond(UNAVAILABLE);
                    }
                }
            }
        }
    } finally {
        await closeBody();
        input.releaseLock();
        output.releaseLock();
    }
}
