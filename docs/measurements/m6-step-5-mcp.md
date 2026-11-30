# 2026-11-08, M6 step 5, garden mcp

`garden mcp`, the Model Context Protocol over stdio (docs/m6.md 7 and
9): the subcommands as tools, sent over one connection the server holds
to each instance.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), headless. The
server booted the compositor and gateway and loaded the remaining cells over
the port.
A tool's round trip is from the client's request line to its response
line, measured by a Python client over the two pipes, the server's JSON
and the client's parsing included; "as a process" is the subcommand run
from a shell, its start, connect and request.

| Measure | Result |
|---|---|
| `garden_boot` of the compositor and the gateway | 233 to 274 ms to the first pong, as `garden boot` |
| `garden_load` of `apps/clicker` as a client | 4.9 to 5.5 ms to its DONE; its first frame 7.7 to 11.5 ms after that, frame 1 of the compositor's, found by reading the tree every 2 ms; `apps/list` 10.2 to 13.6 ms to its first frame |
| `garden_cells`, 1,000 calls | min 135, median 173, max 892 µs |
| `garden_input` of one move, 1,000 calls; of a click's three records, 200 | median 181 µs; median 186 µs |
| `garden_caps` of the gateway, 200 calls | median 183 µs |
| `garden_tree`, the clicker's 14 nodes, 200 calls | median 214, max 353 µs; the port's own round trip 168 µs of it |
| `garden_tree`, 116 nodes (`apps/list` beside the clicker), 200 calls | median 817, max 1,284 µs: 48 KiB of records over the port in 620 to 915 µs, then 10 KiB of text to the client |
| `garden_console` of 20 lines, 200 calls | median 404 µs: the console file read whole and split |
| the server's own JSON-RPC `ping`, 1,000 | median 11 µs: the two pipes and Foundation's JSON |
| `tools/list`, 200 | median 83 µs for the eleven tools' schemas |
| `garden cells`, `ping` and `tree` as a process each, 100 of each | 3.5 to 3.6 ms median: the process's start and the connect; the request is the rest |
| `garden ping -c 1000` on the same boot | min 64, mean 74, max 160 µs |
| `garden_halt` | 110 ms to vzrun's end. Before `alive()` reaped the child it ran into its 10 s timeout every time: the VM was off within 0.1 s, and vzrun a zombie of the server's |
| acceptance 7 by hand, 20 JSON-RPC lines | boot; the clicker loaded as a client, its first frame 9.6 ms later; `move 420 220`, `down left`, `up left`; the tree with `cell/2/node/16` in `ff40c080` and the pointer and the focus over it; the clicker's end as a notification; halt. A faulted cell is a notification at `error`, a refused input or stop an `isError` result, a missing instance or a bad instance name the same |
| a Python client reading the pipe unbuffered | 4.3 ms for the 116-node tree and 1.7 ms for `tools/list`: a read syscall per byte, the client's cost, not the server's. Buffered, the numbers above |
| headless runs | `apps/hello` 30,098 ns per sync round trip, 31 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/list`'s 25 scrolled messages ending at -520; `apps/rects` `a595d1d4f6dd2afa`; `apps/slide` `73e2fa96e5793556`; `apps/fault` its record and the run's end; `apps/board` up 181 frames |
