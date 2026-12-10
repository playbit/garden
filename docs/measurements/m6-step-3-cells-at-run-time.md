# 2026-11-08, M6 step 3, cells at run time

`CELL_SPAWN` and `CELL_STOP`, slots reused, a fault ending its cell, the
`EXITED` events, `garden load` and `stop` (docs/m6.md 5 and 9).
[Nested KVM on the M5 Max](README.md#november-2026-mac-setups), headless.
`garden boot` started the compositor and gateway. Other cells were loaded over
the port.

| Measure | Result |
|---|---|
| `garden load apps/clicker client` into a slot never used | 3,136 to 4,852 µs from the record's send to its DONE: the image over the port, a Memory object made, mapped and filled by the gateway, the slot's VM made, the image copied, the heap found, the client wired, the thread cloned |
| the same into the slot the clicker had just left | 24,274 µs: the slot's 64 MiB of pages dropped with `madvise`, its VM ended and made again (the vCPU re-initialized in place came up with x0 zero, docs/m6.md 9, step 3), the thread woken |
| `garden stop 2` on the running clicker | DONE, then its `EXITED` with `SYS_EXIT_STOPPED`; the compositor's "client cell 2 is gone" |
| `apps/counter` loaded ten times into one slot | each 3,328 to 6,279 µs to its DONE, each counting on in the heap a boot-time run made: 9 to 18; ten `EXITED` with code 0 |
| `apps/fault` loaded beside the compositor and the gateway | its record on the console, `EXITED` with the fault flag, `garden ping` answered in 285 µs after: the run went on |
| `garden input -f apps/clicker.input` against the loaded clicker | the 14 records, a record to its DONE 257 to 938 µs, the same transcript and end state as before |
| headless runs | `apps/hello` 28,896 ns per sync round trip, 31 ns per batched op; `apps/clicker`'s script frame 200 `dc8f576116b3719d`; `apps/typer`'s 32 keys and "Hello Garden"; `apps/rects` frames 1 and 2 `a595d1d4f6dd2afa`; `apps/slide` frames 121 and 122 `73e2fa96e5793556`; `apps/fault` its record and the run's end; `apps/ping` with `apps/pong` 106,143 ns per round trip; `apps/channel` with `apps/wait`, `apps/board` as before |
| `apps/counter` twice in one boot | both print the same value, 21 and 21, on three boots; so did the sv of the commit before this step, built apart and run on the same kernel: since M3 the two cells run at once and both read the count before either commits. M2's "consecutive values" (above) was the one-at-a-time scheduler's, and the app's comment still says so |
