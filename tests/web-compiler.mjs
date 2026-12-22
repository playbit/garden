// Run against the local web host after gmake TARGET=web web-compiler.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { randomUUID } from "node:crypto";
import { readFileSync, unlinkSync, writeFileSync } from "node:fs";

// These functions run in the browser, using the gateway's existing agent port.
async function compileHello(conn, report, files) {
	const AGENT_HALT = 8, AGENT_START = 11, AGENT_SOURCE = 22;
	const AGENT_COMPLETED = 129, AGENT_DONE = 107, AGENT_ERROR = 108;
	const AGENT_SOURCE_OUT = 115, AGENT_SOURCE_ERR = 116, AGENT_STARTED = 126;
	const SOURCE_OPEN = 1, SOURCE_IMPORT = 9, SOURCE_COMMIT = 10;
	const SOURCE_HASH = 17, SOURCE_BUILD = 30;
	const input = conn.readable.getReader();
	const output = conn.writable.getWriter();
	const encode = new TextEncoder();
	const decode = new TextDecoder();
	const program = "tests.hello.main";
	const session = "hello";
	let pending = new Uint8Array();

	async function read(size) {
		const data = new Uint8Array(size);
		for (let offset = 0; offset < size;) {
			if (!pending.length) {
				const { done, value } = await input.read();
				if (done) throw new Error("Agent port closed");
				pending = value;
			}
			const count = Math.min(size - offset, pending.length);
			data.set(pending.subarray(0, count), offset);
			pending = pending.subarray(count);
			offset += count;
		}
		return data;
	}

	async function exchange(type, payload = new Uint8Array()) {
		const frame = new Uint8Array(8 + payload.length);
		const header = new DataView(frame.buffer);
		header.setUint32(0, type, true);
		header.setUint32(4, payload.length, true);
		frame.set(payload, 8);
		await output.write(frame);
		let out = new Uint8Array(), error = "", started;
		for (;;) {
			const { kind, body } = await receive();
			const view = new DataView(body.buffer);
			if (kind === AGENT_SOURCE_OUT) {
				const joined = new Uint8Array(out.length + body.length);
				joined.set(out);
				joined.set(body, out.length);
				out = joined;
			}
			if (kind === AGENT_SOURCE_ERR) error += decode.decode(body);
			if (kind === AGENT_STARTED) started = view;
			if (kind === AGENT_COMPLETED) throw new Error("Completion before DONE");
			if (kind === AGENT_ERROR) throw new Error(`Agent rejected request ${type}`);
			if (kind === AGENT_DONE && view.getUint32(0, true) === type) {
				const result = view.getBigInt64(8, true);
				if (result < 0n || (type === AGENT_SOURCE && result !== 0n))
					throw new Error(`Request ${type} failed (${result}): ${error.trim()}`);
				return { out, started };
			}
		}
	}

	async function receive() {
		const head = new DataView((await read(8)).buffer);
		return { kind: head.getUint32(0, true), body: await read(head.getUint32(4, true)) };
	}

	async function source(kind, { draft = "", where = "", name = "", author = "", text = new Uint8Array() } = {}) {
		const message = new Uint8Array(1376 + text.length);
		const header = new DataView(message.buffer);
		header.setUint32(0, kind, true);
		header.setUint32(8, text.length, true);
		message.set(encode.encode(draft), 48);
		message.set(encode.encode(where), 120);
		message.set(encode.encode(name), 192);
		message.set(encode.encode(author), 784);
		message.set(text, 1376);
		return (await exchange(AGENT_SOURCE, message)).out;
	}

	await source(SOURCE_OPEN, { draft: session, where: "main" });
	await source(SOURCE_IMPORT, { draft: session, text: files });
	await source(SOURCE_COMMIT, { draft: session, author: "Chromium test", text: encode.encode("Import Hello") });
	const hashes = decode.decode(await source(SOURCE_HASH, { where: "main", name: program }));
	const code = hashes.split(/\s+/)[1];
	if (!/^[0-9a-f]{64}$/.test(code)) throw new Error(`Missing program hash: ${hashes}`);

	const begin = performance.now();
	const binary = await source(SOURCE_BUILD, { where: "main", name: program });
	const elapsed = performance.now() - begin;
	// SYS_BINARY_ISA at byte 20 must name the browser target's ARM features.
	if (new DataView(binary.buffer).getUint32(20, true) !== 0x1fb)
		throw new Error("Hello binary has the wrong ISA");
	report(`Built ${program} in ${elapsed.toFixed(1)} ms (${binary.length} bytes)`, false);

	const start = new Uint8Array(272);
	start.set(Uint8Array.from(code.match(/../g), byte => parseInt(byte, 16)));
	start[32] = 64; // AGENT_START_WATCH
	start.set(encode.encode("hello-from-source"), 40);
	const launch = performance.now();
	const { started } = await exchange(AGENT_START, start);
	if (!started) throw new Error("No start result");
	const cell = started.getUint32(0, true);
	const incarnation = started.getBigUint64(8, true);
	report(`Started hello-from-source by program hash in ${(performance.now() - launch).toFixed(1)} ms`, false);
	const { kind, body } = await receive();
	const ended = new DataView(body.buffer);
	if (kind !== AGENT_COMPLETED || body.length !== 32 || ended.getUint32(0, true) !== cell
		|| ended.getBigUint64(8, true) !== incarnation || ended.getBigUint64(24, true) !== 1n)
		throw new Error("Expected the launched Hello's completion");
	const codeOut = ended.getBigInt64(16, true);
	report(`hello-from-source exited with ${codeOut}`, false);
	await exchange(AGENT_HALT);
}

// With --native, first run python3 tests/compiler/source.py browser.
const native = process.argv[2] === "--native";
const [chromium, base = "http://127.0.0.1:8099/"] = process.argv.slice(native ? 3 : 2);
assert.ok(chromium, "usage: node tests/web-compiler.mjs [--native] <Chromium binary> [local web host URL]");
const files = Buffer.concat(["prelude.g", "std.g", "std/scene.g", "std/start.g", "tests/hello.g"].map(name => {
	const path = Buffer.from(name);
	const text = readFileSync(`src/${name}`);
	const bytes = Buffer.alloc(8 + Math.ceil((path.length + text.length) / 8) * 8);
	bytes.writeUInt32LE(path.length, 0);
	bytes.writeUInt32LE(text.length, 4);
	path.copy(bytes, 8);
	text.copy(bytes, 8 + path.length);
	return bytes;
}));

const port = "vsock.listen(PORT_VSOCK + 1, (conn) => conn.readable.pipeTo(new WritableStream()).catch(() => {}));";
let page = readFileSync("host/web/index.html", "utf8");
if (native) {
	page = page.replace("garden-compiler.cpio", "native/guest/browser.cpio")
		.replace("resource-programs-compiler", "native/guest/resource-programs");
}
assert.ok(page.includes(port), "agent listener changed");
const test = `
	const files = Uint8Array.from(atob(${JSON.stringify(files.toString("base64"))}), c => c.charCodeAt(0));
	vsock.listen(PORT_VSOCK + 1, conn => (${compileHello})(conn, line, files).catch(error => {
		line("Compiler test failed: " + error, false);
		document.title = "failed";
	}));`;
const filename = `compiler-test-${randomUUID()}.html`;
const path = `_build/web/${filename}`;
const url = new URL(filename, base);
url.search = new URLSearchParams({ compiler: "1", run: "apps/gateway.g,apps/source", words: "gateway=0 source=1" });
writeFileSync(path, page.replace(port, test), { flag: "wx" });
try {
	const run = spawnSync(process.execPath, ["host/web/cdp-run.mjs", chromium, url.href, "120"],
		{ encoding: "utf8", timeout: 150000 });
	process.stdout.write(run.stdout ?? "");
	process.stderr.write(run.stderr ?? "");
	if (run.error) throw run.error;
	assert.equal(run.status, 0);
	assert.doesNotMatch(run.stdout, /Compiler test failed:/);
	assert.match(run.stdout, /^done: halt 0$/m);
	if (native) {
		assert.match(run.stdout, /native: checking frozen application/);
		assert.equal((run.stdout.match(/native: build /g) || []).length, 1, "expected one native compiler job");
		assert.doesNotMatch(run.stdout, /cc-service: build /);
	} else {
		assert.equal((run.stdout.match(/cc-service: build \d+/g) || []).length, 1, "expected one cold compiler job");
		assert.match(run.stdout, /cc-service: cc pid=\d+ status=0/);
		assert.match(run.stdout, /cc-service: link pid=\d+ status=0/);
	}
	assert.match(run.stdout, /hello from cell/);
	assert.match(run.stdout, /hello-from-source exited with 0/);
} finally {
	unlinkSync(path);
}
