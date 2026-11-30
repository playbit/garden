# 2026-11-09, M6 step 5, the window by default

`garden boot` with a window in the front by default, `background=1` and
`offscreen=1`, and `vzrun` launched through `open` as an app bundle so
that macOS lets it take the front.
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), other work
running on the Mac.

| Measure | Result |
|---|---|
| `vzrun` spawned by `garden`, `display=1`, with iTerm2 in front | `activate(ignoringOtherApps:)` refused: iTerm2 stayed in front on two boots; the window was behind it. macOS 14 and later let a process take the front only when the user launched it or the application in front yields |
| the same through `open -a _build/vzrun.app` | "Garden" in front 2 s after the launch; the application that had been in front was back in front after the halt, on three boots |
| `garden boot` by default, the window in front | up in 355 and 503 ms, the pong in 184 and 244 µs; the display link ran 150 ticks at 120 Hz during the boot and the halt |
| `garden boot background=1` | up in 363 and 415 ms; the application in front unchanged; the window there, 146 ticks at 120 Hz |
| `garden boot offscreen=1` | up in 279 and 318 ms; `sv: display: memory` |
| `garden_boot` through the server, the parameters | a missing `gateway` and a negative one refused as invalid params in under 120 µs; `offscreen` with `background` an `isError` result; `{compositor: 0, gateway: 1, offscreen: true}` up in 350 ms, `apps/inputbench` loaded with its first frame 14.7 ms after, a click, the tree with the pointer and the focus on `cell/2/node/101`, the halt in 56 ms |
| headless runs | `apps/hello` 34,661 ns per sync round trip, 36 ns per batched op (nothing in `sv` or the cell runtime changed; the host was busy); `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/rects` `a595d1d4f6dd2afa`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/fault` its record and the run's end; `garden test`'s three refusals and a pong in 134 µs |
