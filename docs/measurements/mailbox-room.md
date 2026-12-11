# 2026-12-10, a sender waits for room, the send path before and after

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages. Garden ran Linux
7.3.3 on four vCPUs and 2 GiB of RAM in Virtualization.framework, with
EL0 cells and no nesting. The Mac was shared: its one-minute load average
read 5.3 to 6.8 through the sitting.

The change adds `SYS_MSG_ROOM` to `MSG_SEND` (docs/mailbox.md 3): one more
flag accepted where the op is decoded, one branch where a full queue is
refused, and one call where a message leaves a queue, which returns at
once when no sender waits there. The G runtime's cross-cell `send` sets
the flag. None of the three benchmarks fills a queue, so each measures
what the change costs a send that finds room.

Two builds, `dea738be` and the change on it, each booted from its own
frozen image and binaries, turn and turn about, base first, six rounds.
Every boot was `incognito=1` on a clone of one empty disk.

| Quantity | `dea738be` | The change |
|---|---|---|
| `tests/hello`, one synchronous NOP, six boots | 1,192 ns (1,156–1,277) | 1,194 ns (1,148–1,293) |
| `tests/hello`, one batched NOP, six boots | 6 ns (5–6) | 6 ns (5–6) |
| `tests.ping`, a G round trip, six boots | 2,957 ns (2,741–3,327) | 2,874 ns (2,706–3,193) |
| `tests/handoff`, an exit, 18 passes in six boots | 1,204 ns (1,101–1,323) | 1,194 ns (1,118–1,365) |
| `tests/handoff`, a round trip, one doorbell a side | 2,676 ns (2,367–2,855) | 2,626 ns (2,387–2,862) |
| `tests/handoff`, a round trip, two doorbells a side | 20.95 µs (19.42–33.77) | 21.19 µs (18.84–28.93) |

Each cell is the median with the least and the most. No quantity moved:
every pair of ranges overlaps almost wholly, and the medians differ by less
than the builds' own spread from one round to the next. The README's rows
stand.
