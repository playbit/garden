# 2026-11-09, M6 step 5, the incognito boot

`incognito=1`: the store on an APFS clone of `_build/store.img` that
`vzrun` makes with `clonefile`, attaches, and unlinks once the VM holds
it open, so that a run's commits never reach the image. Apple M5 Max,
macOS 27.2, the Garden image under Virtualization.framework with nested
virtualization, 4 KiB host pages; headless unless said.

| Measure | Result |
|---|---|
| `clonefile` of the store image (17,181,966,336 bytes apparent, 68 MB on disk) | 135, 146 and 231 µs on three clones; the clone 68 MB by `du`, shared with the image, no block copied |
| the clone unlinked right after the attachment is made | refused by the VM's start: "The storage device attachment is invalid"; the start checks the path, so the unlink waits for the start's completion |
| `./run.sh incognito=1 _build/apps/counter.bin` twice | both boots at generation 9, both `counter: 1 at generation 10` (committed to the clone); the image's mtime unchanged, no `_build/store.img.<pid>` left |
| then `./run.sh _build/apps/counter.bin`, then incognito again | the plain run committed generation 10 to the image (its mtime moved); the incognito run after it started at 10 and printed `counter: 2 at generation 11`, the image at 10 still |
| `garden boot incognito=1 offscreen=1` with the desktop, `garden load apps/counter`, halt, twice | up in 284 and 320 ms, pongs in 139 and 95 µs; `counter: 2 at generation 11` on both; the image unchanged (an offscreen boot without the clone was 279 and 318 ms in m6-step-5-window.md: the clone costs nothing a boot can see) |
| two incognito instances side by side, `-n a` and `-n b`, the counter loaded into each | up in 292 and 295 ms; both answer pings (142 and 202 µs mean of 3) while the other runs; both committed `counter: 2 at generation 11` on clones of their own; both halted; the image unchanged |
| `garden_boot` through the server, `{compositor: 0, gateway: 1, offscreen: true, incognito: true}` | up in 291 ms, pong in 145 µs; `garden_load` of `apps/counter` with `wait: 2` ended in 24 ms with its exit 0 and `counter: 2 at generation 11`; the halt in 115 ms; the image unchanged |
| `garden boot incognito=1 background=1`, a window | up in 359 ms, the application in front unchanged, halted after 3 s; no clone left |
| a failure after the clone (`agent=` on a path that cannot be listened on) | `vzrun` ended with its message and the clone was gone with it, as `fail` removes it |
| refusals | `garden boot incognito=0` refused as `incognito=1 or nothing`; `vzrun incognito=1` without `disk=` refused as `incognito=1 needs disk=` |
| headless runs, the real store | `apps/hello` 30,146 ns per sync round trip, 33 ns per batched op (nothing in `sv` or the cell runtime changed); `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/fault` its record and the run's end; `garden test`'s three refusals and a pong in 112 µs |
