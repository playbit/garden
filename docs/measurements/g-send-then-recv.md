# 2026-12-07, a G send that rides with its recv's WAIT, round trip between two cells

docs/lang.md 4, "Channels across cells": a send whose next step is a
`recv` (lang/cco.c `send_then`) goes to `sv` with that receive's credit
and a `WAIT` in one doorbell (lang/crtsv/send.c `g_sv_then`,
`cell_msg_send_pull_wait`, the pull made by `sv` only behind a send that
completed at once, `SYS_RECV_IF_SENT`), where it was a doorbell of its own and the
park's `WAIT` a second. The doorbell that wakes the peer now ends in a
`WAIT`, which is what `sv`'s hand-off asks (docs/m3.md 2).
[EL0 on the M5 Max](README.md#november-2026-mac-setups), `incognito=1`,
headless, one VM at a time, the builds taken in turn each round, three
boots each; load average 4.1 to 5.4 with another build running at the
start. Before: `main` at 0f0d54d. After: this change. With PR 76 (`sv`
answers a doorbell on the cell's CPU, branch claude/project-thread-e55eva
at e056d9f, its own kernel): that branch alone, and that branch with this
change merged in.

| Measure | main | this change | PR 76 | PR 76 + this change |
|---|---|---|---|---|
| `tests.ping` (G), ns per round trip | 99,650 / 91,654 / 88,526 | 48,591 / 50,968 / 51,188 | 23,995 / 19,062 / 19,943 | 2,866 / 2,621 / 2,643 |
| the same, hand-offs taken of 1,000 round trips | 0 | 1,000 | 0 | 1,000 |
| the same, exits of the first cell | 2,070–2,176 | 1,024 | 2,187–2,802 | 1,023 |
| `tests/hello`, sync, ns per round trip | 25,415 / 25,556 / 24,278 | 24,848 / 23,987 / 23,866 | 1,234 / 1,093 / 1,112 | 1,212 / 1,109 / 1,098 |
| `tests/hello`, batched, ns per op | 31 / 28 / 28 | 29 / 33 / 28 | 6 / 5 / 5 | 5 / 5 / 5 |
| `tests/handoff`, round trip, one doorbell a side | 51,476 / 50,828 / 49,609 | 50,247 / 49,928 / 49,571 | 2,401 / 2,407 / 2,383 | 2,379 / 2,371 / 2,364 |
| `tests.pingpong` (in one cell), ns per round trip, one boot | 18.97 | 19.53 | 19.01 | 19.51 |

The exits of a G round trip halve, four to two, and every one is a
hand-off: the peer runs on the sender's thread instead of being woken on
another CPU. On `main`'s `sv` that halves the round trip; with PR 76,
where a hand-off keeps the pair on one CPU, the G round trip is the C
test's one-doorbell case, `tests/handoff`, within 0.3 µs. Hello and the C
hand-off test do not use the G runtime and stay where they were;
`tests.pingpong`'s coroutines share a cell, where a send is not across
cells: its sends call `g_send_then`, which is `g_send` with one more
argument moved, and its round trip of one boot each sits within half a
nanosecond of `main`'s.
