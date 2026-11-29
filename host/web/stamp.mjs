// host/web/stamp.mjs: each line of stdin with the milliseconds since this
// process started before it. unkernel's counter (CNTVCT_EL0) counts
// instructions, so a cell's own timings are not wall time there: run.sh and
// native.sh stamp the console instead.
import { createInterface } from "node:readline";
const t0 = performance.now();
const rl = createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on("line", (line) => {
	const ms = (performance.now() - t0).toFixed(0).padStart(7, " ");
	process.stdout.write(`${ms} ${line}\n`);
});
