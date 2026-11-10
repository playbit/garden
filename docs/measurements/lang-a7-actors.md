# 2026-11-09, lang A7, actors across cells

docs/lang_plan.md A7: the language's channels through `sv`, `spawn` and
the `cell` handle, with nothing under `cell/` or `sv/` changed. Apple M5
Max, macOS 27.2, the Garden image (Linux 7.3.3) under
Virtualization.framework with nested virtualization, 4 KiB host pages,
the memory display; each app alone in its boot, on a clone of the store
(`incognito=1`), three boots where there are three numbers. Before:
`main` at ebbc98f. After: this change. The pairs were booted turn and
turn about.

| Measure | Before | After |
|---|---|---|
| `apps/ping` with `apps/pong` (C), standing, ns per round trip | | 117,955 / 110,001 / 108,576 |
| the same, counted | | 102,731 / 103,301 / 103,363 |
| `apps/ping.g`, ping and pong in the language across two cells, two unbuffered channels, ns per round trip | not possible | 103,810 / 106,624 / 104,366 |
| exits per cell for the round trips | C: 4,027 to 4,029 and 4,007 to 4,009 for 2,000 | `.g`: 2,021 and 2,011 for 1,001: two a round trip in each cell, as in C; the pull is pushed and goes with the WAIT |
| `apps/pingpong.g`, a round trip between two coroutines in one cell, ns | 17.62 / 17.08 / 17.24 | 17.98 / 16.68 / 16.89 |
| the same on the first cut, the cross-cell runtime inlined where the compiler chose and its checks in every park, four boots | 17.50 / 17.41 / 17.37 / 17.68 | 20.34 / 20.09 / 19.84 / 20.13 |
| `apps/ping.g` after the review's fixes, against the first cut's image on the same boots, turn and turn about | 102,210 / 100,137 / 100,303 | 101,508 / 101,548 / 99,614 |
| the same with a vector load in the dispatch's prologue, which clang chose once the function's body had changed | 100,463 / 102,822 / 105,301 | 112,271 / 114,061 / 113,652 |
| in the cell, from `WAIT`'s return to the next `MSG_SEND`'s doorbell, counter ticks at 24 MHz, mean of 1,000 | 5 | 140 with the vector load: 5.8 µs |
| `apps/hello` (C) and `apps/hello.g`, sync and batched, one boot | | 29,369 and 33; 32,017 and 34; 1,001,035 and 1,001,011 exits: the ring path is untouched |
| `apps/clicker.g` beside the compositor, `input=apps/clicker.input frames=250` | | the C clicker's 17 lines on the same build but for the `t` times, which shift with the boot; frames 100 and 200 `43f04d93e5f80ec1` and `dc8f576116b3719d` in both; 549 exits, the C clicker 678 on its boot |
| `apps/actors.g`: three cells spawned, three jobs, exits | 9 in one cell (A6e) | 30 in main, 7 or 8 in a worker |
| `apps/ask.g` with `apps/answer.g`: three requests, each with a new channel | | 23 and 15 exits |
| `lang/test/build_cells.g` as an app: ten cells spawned over its cases | | 89 exits in main, 4 to 9 in each spawned cell |

A message between two cells costs what it costs in C: the language's
round trip is within three percent of the C twins' counted one, with the
same two exits per cell, since a `recv` that parks pushes its `MSG_RECV`
and the scheduler's `WAIT` carries it. A message between two coroutines
in one cell costs six thousand times less, so the in-cell path stays
(docs/lang_plan.md A7, "Measured"). What crossing adds to that path is
one load and branch in `send` and `recv`. The first cut cost 2.6 ns of
the 17.5 for other reasons: its park checked every case for a channel
that crosses, worth 1.5 ns, and clang inlined the cross-cell send into
`g_send` and the dispatch into the scheduler, which grew their prologues
on the path that never crosses, worth the rest. With the park of a send
or recv between coroutines compiled as it was (the crossing checks
behind a constant argument) and the cross-cell functions kept out of
line, as the byte queue's are, the round trip is the before's within
the boots' spread. A promoted
channel costs two exits once, `CHANNEL_CREATE` and the `MSG_RECV` that
makes the cell counted on it, and a handle that leaves costs none when
it is the side's last in the cell, one `CAP_CLONE` otherwise.

The first FP or SIMD instruction after a VM entry is not free. The
fixes after the review changed the body of the runtime's dispatch, and
clang then initialized a local of it with a vector register, `ldr q0`
in the prologue: the round trip between two cells went from 101,000 to
113,000 ns with the same two exits per cell, and no single function
swapped back to its earlier body restored it. Timing the cell's own
path, from `WAIT`'s return to the next send's doorbell, found 140 ticks
where the earlier image took 5: the load traps for the lazy restore of
the FP and SIMD state, which KVM leaves for the first use after an
entry, and under nested virtualization that trap is 5.8 µs, more than
the rest of the cell's turn fifty times over. Reads and writes of extra
pages on that path cost nothing measurable, and neither did a scan of
the whole channel table. The generated runtime is compiled without
those registers now (`target("+nofp")` around it, as `cell/` is built
with `-mgeneral-regs-only`), and the round trip is the first cut's. A
program's own code may still use them, and a C app's too: a coroutine
that copies a record with a vector register right after its cell was
woken pays the same 5.8 µs.
