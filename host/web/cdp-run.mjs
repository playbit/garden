// node host/web/cdp-run.mjs <chrome binary> <url> [timeout s] [png] [png after ms]:
// open the web host's page in a headless Chromium, wait until its title says
// done or failed, and print the status, the lines that are not the kernel's
// and what the page said on its console. A hidden tab's timers are
// throttled and it has no frames, so a page in a browser's background
// measures nothing and draws nothing; this one is not hidden.
//
// With a png, a screenshot of the page: at the end, or the given time after
// the page began, as for a canvas that a cell is drawing on. DSF=2 in the
// environment gives the screen two pixels to a CSS pixel.
//
// Playwright's cache has the binaries: the headless shell,
//   ~/Library/Caches/ms-playwright/chromium_headless_shell-*/*/chrome-headless-shell
// and a whole Chrome,
//   ~/Library/Caches/ms-playwright/chromium-*/chrome-mac-arm64/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing
// The shell is the one for a run nobody watches: its frames come from a
// timer of its own (120 a second here). A whole Chrome's follow the Mac's
// display, 60 a second, and stop when the display sleeps: a cell that
// waits for a tick then waits until someone wakes the Mac, and this
// driver says "not done", with the page visible.
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [chrome, url, limit = "120", png = "", pngAfter = ""] = process.argv.slice(2);
const profile = mkdtempSync(join(tmpdir(), "garden-unkernel-"));
const port = 9333 + Math.floor(Math.random() * 500);
// WebGPU: the headless shell has it on Metal with these flags, a whole
// Chrome in its new headless mode by itself.
const headless = chrome.includes("headless-shell")
	? ["--headless", "--enable-unsafe-webgpu", "--use-angle=metal", "--enable-gpu"]
	: ["--headless=new"];
const child = spawn(chrome, [
	...headless, `--remote-debugging-port=${port}`, `--user-data-dir=${profile}`,
	"--no-first-run", "--disable-extensions", "--window-size=1320,1100",
	`--force-device-scale-factor=${process.env.DSF || 1}`, "about:blank",
], { stdio: "ignore" });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
try {
	let target;
	for (let i = 0; i < 100 && !target; i++) {
		await sleep(100);
		try {
			const r = await fetch(`http://127.0.0.1:${port}/json/new?${encodeURIComponent(url)}`, { method: "PUT" });
			target = await r.json();
		} catch {}
	}
	if (!target) throw new Error("no debugging port");
	const began = Date.now();
	const version = await (await fetch(`http://127.0.0.1:${port}/json/version`)).json();
	console.log(version.Browser);
	const ws = new WebSocket(target.webSocketDebuggerUrl);
	await new Promise((ok, bad) => { ws.onopen = ok; ws.onerror = bad; });
	let id = 0;
	const waiting = new Map();
	const said = []; // the page's console and its uncaught exceptions
	ws.onmessage = (m) => {
		const msg = JSON.parse(m.data);
		if (msg.id && waiting.has(msg.id)) {
			waiting.get(msg.id)(msg.result);
			waiting.delete(msg.id);
		} else if (msg.method === "Runtime.consoleAPICalled") {
			said.push(`${msg.params.type}: ${msg.params.args.map((a) => a.value ?? a.description ?? a.type).join(" ")}`);
		} else if (msg.method === "Runtime.exceptionThrown") {
			const d = msg.params.exceptionDetails;
			said.push(`exception: ${d.exception?.description ?? d.text} (${d.url ?? ""}:${d.lineNumber})`);
		}
	};
	const call = (method, params = {}) => new Promise((ok) => {
		waiting.set(++id, ok);
		ws.send(JSON.stringify({ id, method, params }));
	});
	const evaluate = async (expression) => (await call("Runtime.evaluate", { expression, returnByValue: true }))?.result?.value;
	const shoot = async () => {
		await evaluate("window.scrollTo(0, 0); 1");
		const shot = await call("Page.captureScreenshot", { format: "png" });
		writeFileSync(png, Buffer.from(shot.data, "base64"));
	};
	await call("Runtime.enable"); // the console's lines so far come with it
	// CLICK="x,y,ms;...": a click of the left button at that place of the
	// canvas, in CSS pixels, that long after the page began. KEYS="text,ms"
	// types the text then, a key a character.
	const clicks = (process.env.CLICK || "").split(";").filter(Boolean).map((c) => c.split(",").map(Number));
	const [typed, typedAt] = (process.env.KEYS || ",").split(",");
	let typedDone = !typed;
	let shot = !png;
	const end = began + Number(limit) * 1000;
	for (;;) {
		while (clicks.length !== 0 && Date.now() - began >= clicks[0][2]) {
			const [cx, cy] = clicks.shift();
			const [left, top] = JSON.parse(await evaluate(
				"JSON.stringify((({left, top}) => [left, top])(document.getElementById('screen').getBoundingClientRect()))"));
			const [x, y] = [left + cx, top + cy];
			console.log(`click at ${x},${y} of the page, on ${await evaluate(`document.elementFromPoint(${x}, ${y})?.id ?? "nothing"`)}, ${Date.now() - began} ms in`);
			await call("Input.dispatchMouseEvent", { type: "mouseMoved", x, y });
			await call("Input.dispatchMouseEvent", { type: "mousePressed", x, y, button: "left", buttons: 1, clickCount: 1 });
			await call("Input.dispatchMouseEvent", { type: "mouseReleased", x, y, button: "left", clickCount: 1 });
		}
		if (!typedDone && Date.now() - began >= Number(typedAt)) {
			typedDone = true;
			for (const ch of typed) {
				const key = { key: ch, code: ch === " " ? "Space" : `Key${ch.toUpperCase()}`, text: ch };
				await call("Input.dispatchKeyEvent", { type: "keyDown", ...key });
				await call("Input.dispatchKeyEvent", { type: "keyUp", ...key });
			}
		}
		if (!shot && pngAfter && Date.now() - began >= Number(pngAfter)) {
			await shoot();
			shot = true;
		}
		const title = await evaluate("document.title");
		if (/^(done|failed)/.test(title || "")) break;
		if (Date.now() >= end) {
			console.log(`not done after ${limit} s; the page is ${await evaluate("document.visibilityState")}`);
			break;
		}
		await sleep(100);
	}
	console.log(await evaluate(
		"document.title + '\\n' + document.getElementById('status').textContent.split('\\n').slice(1).join('\\n') + '\\n' +"
		+ " [...document.querySelectorAll('#out div:not(.host)')].map(d => d.textContent).join('\\n')"));
	for (const line of said.slice(0, 80)) {
		console.log(`console ${line}`);
	}
	if (!shot) {
		await evaluate("for (const d of document.querySelectorAll('#out div.host')) d.remove(); window.scrollTo(0, 0); 1");
		await sleep(200);
		await shoot();
	}
	ws.close();
} finally {
	child.kill();
	await sleep(300);
	rmSync(profile, { recursive: true, force: true });
}
