# 2026-11-08, M6 step 2, live input through the port

`SYS_OP_INPUT_WRITE`, the Input with WRITE to the gateway, the `INPUT`
record and `garden input` (docs/m6.md 4 and 9).
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), headless.
`garden boot` started `apps/compositor`, `apps/gateway` and `apps/clicker`.

| Measure | Result |
|---|---|
| `garden input -f apps/clicker.input` | the 14 records over 2,350 ms at the file's times; the clicker's transcript the same 17 lines as the `input=` run's, the `t` fields apart (they are the records' times, which are the replay's), and the same end state, "on: 16" |
| a record to its DONE, Mac to gateway to `sv` to the compositor's queue and back | min 354, mean 422, max 525 µs without frame dumps; with `frames=200`, min 666, mean 9,702, max 20,636 µs, each dump holding the lock about 20 ms (m5-step-2-scripted-input.md saw the same of the script's timer) |
| frame 200 with `frames=200` | `214d26c6e16f8249`, not the scripted run's `dc8f576116b3719d`: `sv` stamps a live record when it takes it (docs/m6.md decision 9), the dumps hold that back by up to 20 ms, and the clicker's line rounds a click's time to 10 ms. Without dumps the frames are the same scene; the check on the records themselves is step 4's |
| `garden input "move 5000 5000"` | refused by `sv` with `SYS_E_INVALID`, said by `garden`; the run goes on |
| `garden boot` to the first pong, with three cells | 218 to 304 ms |
| headless runs | `apps/hello` 30,276 ns per sync round trip, 34 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/typer`'s script 32 keys and "Hello Garden"; `apps/rects` frames 1 and 2 `a595d1d4f6dd2afa` |
