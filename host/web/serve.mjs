// host/web/serve.mjs <port> <directory>...: the web host's page over HTTP on
// this machine only. A path is looked for in each directory in turn:
//
//   node host/web/serve.mjs 8099 host/web _build/web/site _build/web
//
// finds index.html in the first, the kernel and unkernel's SDK in the second
// (build.sh) and garden.cpio in the third (mkcpio.sh).
import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, join, normalize, resolve } from "node:path";

const port = Number(process.argv[2]);
const roots = process.argv.slice(3).map((d) => resolve(d));
if (!port || roots.length === 0) {
	console.error("usage: serve.mjs <port> <directory>...");
	process.exit(2);
}
const types = {
	".html": "text/html; charset=utf-8",
	".js": "text/javascript; charset=utf-8",
	".mjs": "text/javascript; charset=utf-8",
	".wasm": "application/wasm",
};
createServer(async (req, res) => {
	let path;
	try {
		path = normalize(decodeURIComponent(new URL(req.url, "http://x").pathname));
	} catch {
		res.writeHead(400).end("not a path"); // a URL that does not parse, or a percent that is no escape
		return;
	}
	for (const root of roots) {
		const file = join(root, path === "/" ? "index.html" : path);
		if (!file.startsWith(root)) {
			break;
		}
		try {
			const body = await readFile(file);
			res.writeHead(200, {
				"content-type": types[extname(file)] || "application/octet-stream",
				"cache-control": "no-store",
			}).end(body);
			return;
		} catch {}
	}
	res.writeHead(404).end("not found");
}).listen(port, "127.0.0.1", () => console.log(`serving ${roots.join(", ")} on http://localhost:${port}/`));
