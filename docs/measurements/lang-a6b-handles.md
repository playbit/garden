# 2026-11-07, lang A6b, handles, stacks per coroutine, any value over a channel

The compiler's channels have two handles, `wchan T` and `rchan T`, whose holders
the generated runtime counts; a coroutine `go` starts owns its data
stacks, taken from the free list above the static count and reached as
its frame's base plus a number; and a value of any size crosses a channel
(docs/lang_plan.md A6b). Nothing under `cell/` or `sv/` changed, so every
C app is the same image as before. Same machine and image as A6: Apple
M5 Max, macOS 27.2, the Garden image under Virtualization.framework with
nested virtualization, our kernel with 4 KiB pages as of M4 step 8 (with
`CONFIG_HIGH_RES_TIMERS`, before M5 step 1 added USB; the step was
rebased onto it after these runs) and `thp_anon=2M:always` from
`run.sh`; `CNTFRQ_EL0` is 24 MHz, so one tick is 41.7 ns and a
per-round-trip number is an average. A6's `apps/pingpong.g` image, built
from the C the A6 compiler emitted, and A6b's were booted alternately in
the same minutes, since the day's boots of the A6 image alone ranged from
17.0 to 20.7 ns against the 16.3 recorded at A6; each image alone in its
boot.

| Measurement | Result, three boots |
|---|---|
| A6's `apps/pingpong.g`, 1,000,000 round trips over two unbuffered channels | 404,024, 400,471 and 412,945 ticks: 16.83, 16.68 and 17.20 ns per round trip |
| A6b's, alternated with it | 421,620, 416,919 and 412,553 ticks: 17.56, 17.37 and 17.18 ns per round trip; 16 exits, 0 `WAIT`s, exit 0 |
| the same with the runtime's park left out of line by the compiler (the first A6b build) | 19.5 to 21.4 ns on eight boots against 16.1 to 17.3 for A6 in between: a fifth of the round trip |
| `apps/cogrow.g`, 1,048,576 pushes of a byte on a `vec byte` inside a coroutine `go` started, on stacks it took at its start, the addresses its base plus a number | fresh RAM 51,173, 54,292 and 51,209 ticks: 2.03, 2.15 and 2.03 ns per push; after a `trim` 29,086, 31,401 and 29,086 ticks: 1.15, 1.24 and 1.15; with the pages mapped 28,667, 29,533 and 28,671 ticks: 1.13, 1.17 and 1.13 |
| `apps/grow.g` the same day, main's constant addresses, its C unchanged from A5 | fresh RAM 2.01, 2.05 and 2.03 ns per push; after a `trim` 1.15, 1.16 and 1.15; with the pages mapped 1.13, 1.13 and 1.13 (A5: 1.43, 1.15 and 1.15) |
| `apps/fetch.g`, 68,848 bytes: two fetches of an `arr byte` of 100 and 200 bytes over a reply channel each, awaited together | `fetch: 100 200`, `fetch: aaaa bbbb`, `fetch: ok`; 14 exits, 0 `WAIT`s; three boots the same |
| `apps/actors.g`, 64,608 bytes: two workers on cloned handles, `drop jobs` ending both | `actors: 10 20 30`, `actors: the workers ended`; 12 exits; three boots the same |
| `apps/closed.g`, 60,104 bytes | `closed: sending on a closed channel`, `main:4 send on a closed channel`, then the BRK fault record; three boots the same |
| `apps/stacksout.g`, 60,064 bytes: a `go` loop of coroutines needing one stack each | `stacksout: 64 stacks, 1 static`, then on the 64th `go` `stacks: go hold needs 1, none left` and the BRK record; three boots the same |
| `lang/test/build_co.g`, `build_chan.g`, `build_select.g`, `build_vchan.g`, `build_drops.g`, linked by hand | their `-- run:` lines; `build_vchan.g`, an `arr byte` at a rendezvous, two in a byte queue drained after the `wchan` dropped, a root with a variable-size parameter and result, three boots the same |
| `apps/hello.g`, 59,936 bytes | 28,574 ns per sync round trip, 31 ns batched, 1,001,035 exits; its C, `apps/grow.g`'s, `apps/tree.g`'s and `apps/panic.g`'s unchanged from A6 but for the header |
| `apps/hello` and every other C app | unchanged images: nothing under `cell/`, `sv/` or `build.sh`'s C path changed |
| after the rebase onto M5 step 1, its kernel with USB: A6's `apps/pingpong.g` and A6b's alternated | A6 16.48, 16.30 and 16.21 ns; A6b 16.73, 17.26 and 16.80 ns per round trip; `apps/cogrow.g` 1.11 ns per push with the pages mapped; every language app, the five build tests and `apps/tree.g`, `apps/memory.g`, `apps/panic.g` their lines; `apps/hello.g` 31,682 ns sync and 33 batched, `apps/hello` 31,092 and 33 (M5 step 1: 31,210 and 33) |

The round trip is within noise of A6's: 17.4 against 16.9 ns on the same
boots, with every send carrying its value's size and every channel
operation reading a count where it read a flag. The first A6b build cost
20.5 ns: the receive path had grown by the byte queue of buffered values,
and the compiler stopped inlining the park, the function that puts a
coroutine's case on a channel's queue, into `g_send` and `g_recv`. The
byte queue's functions are out of line now and the park is `always_inline`
(`lang/crt.c`), and the number is back; the base add of a coroutine's
stacks is not on this path, since `pingpong` holds no variable-size value,
and it costs nothing measurable where it is: `cogrow`'s fill inside a
coroutine matches `grow`'s in `main` to the tick with the pages mapped,
1.13 ns per push, so the add of `co->sbase` is folded into the address the
loop already computes. The day's grow numbers on fresh RAM are 2.0 ns
where A5 measured 1.4: the kernel's timers changed since (M4 step 8), and
the number is the host's first touch, not the language's.
