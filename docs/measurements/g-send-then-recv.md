# 2026-12-07, a G send that rides with its recv's WAIT, round trip between two cells

docs/lang.md 4, "Channels across cells": a send whose next step is a
`recv` (lang/cco.c `send_then`) goes to `sv` with that receive's credit
and a `WAIT` in one doorbell (lang/crtsv/send.c `g_sv_then`,
`cell_msg_send_pull_wait`, the pull made by `sv` when the send completes,
`SYS_RECV_IF_SENT`), where it was a doorbell of its own and the
park's `WAIT` a second. The doorbell that wakes the peer now ends in a
`WAIT`, which is what `sv`'s hand-off asks (docs/m3.md 2).
[EL0 on the M5 Max](README.md#november-2026-mac-setups), `incognito=1`,
headless, one VM at a time, the builds taken in turn each round, three
rounds; load average 3.3 to 5.8 (1-minute) with other sessions on the
Mac. Before: `main` at 0f0d54d. After: this change at 2722a7e6 (the
runtime as merged but for one guard on a second ride, which `tests.ping`
never meets, and `sv` as merged). With PR 76 (`sv` answers a doorbell on
the cell's CPU, branch claude/project-thread-e55eva at adda440f, its own
kernel) and this change merged in. The PR 76 column alone is from the
same branch at e056d9f an hour before, load 4.1 to 5.4.

| Measure | main | this change | PR 76 | PR 76 + this change |
|---|---|---|---|---|
| `tests.ping` (G), ns per round trip | 87,886 / 110,382 / 95,907 | 46,633 / 50,006 / 47,235 | 23,995 / 19,062 / 19,943 | 2,639 / 2,748 / 2,620 |
| the same, hand-offs taken of 1,000 round trips | 0 | 1,000 | 0 | 1,000 |
| the same, exits of the first cell | 2,058–2,191 | 1,024 | 2,187–2,802 | 1,023 |
| `tests/hello`, sync, ns per round trip | 23,347 / 23,435 / 23,088 | 23,420 / 24,294 / 22,947 | 1,234 / 1,093 / 1,112 | 1,095 / 1,160 / 1,094 |
| `tests/hello`, batched, ns per op | 27 / 28 / 26 | 27 / 30 / 27 | 6 / 5 / 5 | 5 / 5 / 5 |
| `tests/handoff`, round trip, one doorbell a side (3 passes, 3 boots; at 55aaa69e, same `sv`) | 47.3–55.5 k | 44.1–46.4 k | 2,383–2,407 | 2,304–2,345 |

The exits of a G round trip halve, four to two, and every one is a
hand-off: the peer runs on the sender's thread instead of being woken on
another CPU. On `main`'s `sv` that halves the round trip; with PR 76,
where a hand-off keeps the pair on one CPU, the G round trip is the C
test's one-doorbell case, `tests/handoff`, within 0.3 µs. Hello and the C
hand-off test do not use the G runtime and stay where they were.

Why the pull follows the send to its completion: a first version made
the ridden pull only behind a send that completed at once. Under PR 76 a
ping/pong then settles into the other regime, where each side's send is
still pending when `sv` serves the pull (the peer has not yet parked),
so no pull was made and every round trip rang two doorbells: 18.3 to
20.1 µs, no hand-off. With the pull made as the pending send's TAKEN is
owed, the pair converges on the one-doorbell regime within a round trip.

`tests.pingpong`'s coroutines share a cell, where a send is not across
cells: its sends call `g_send_then`, which is `g_send` with one more
argument, and its round trip (one boot each, at 4255058) was 19.53 ns
against `main`'s 18.97.
