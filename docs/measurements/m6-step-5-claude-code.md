# 2026-11-09, M6 step 5, the run from Claude Code

Acceptance 7 from a Claude Code session with `garden mcp` added, by the
person at the keyboard; then what it found fixed, and the same run again
through the server at an agent's pace. The usual machine.

| Measure | Result |
|---|---|
| Claude Code's own run, headless | `garden_boot` in 271 ms, the pong in 131 µs; `apps/clicker` loaded as a client, and the agent's next call came after the clicker's four seconds: a tree with one tile and no nodes, and the agent read the source to learn why. The instructions now say which apps stay |
| an agent's pace through the server: `apps/inputbench`, five seconds between calls | boot 243 ms; the load's first frame 7.4 ms after it; a click at 20,20; the tree with `cell/2/node/100` in `ff40c080` and the focus on it |
| a display boot through the server, `display: true` | up in 308 ms; the clicker's first frame 7.3 ms after its load; 222 frames presented of 266 ticks at 120 Hz over 2.0 s |
| a client that dies inside a record | before: the gateway waited for the rest and took every later byte for it, `HALT` included, until a reboot; after, with `vzrun` forwarding whole records: `garden cells` and 100 pongs (min 87, mean 115, max 206 µs) answered right after a partial LOAD and an unread PING were left behind, and `garden test` after an oversize record cut short got its three refusals and a pong in 79 µs, the gateway counting the padded one as a fourth |
| a held socket | before: a second `garden` blocked without a word, in a write of a 78 KiB image into a connection vzrun had queued; after: "another garden holds it" in two seconds |
| headless runs | `apps/hello` 31,286 ns per sync round trip, 33 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/fault` its record and the run's end |
