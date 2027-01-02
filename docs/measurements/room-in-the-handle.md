# 2027-01-01, a wait for room in the handle's slot, doorbell and message time

A cell that [waits for room](../mailbox.md#3-sending-depth-pending-sends-taken)
used one of its 128 pending sends for each handle that waited. The wait now
lies in the handle's own slot. A is main at `a4fd196e3`, B is the change at
`37d2dafa8`. The commit after it only takes a test out of `WAIT`.

Mac mini with an Apple M4 Pro, 14 logical CPUs, macOS 27.0.1 and 16 KiB Mac
pages. Otherwise the [usual Garden VM](README.md#november-2026-mac-setups),
EL0 without nesting, one VM at a time with a disposable store.

Sixteen rounds of each program. A and B alternated, and so did which came
first. Medians with full ranges. The Mac had other work throughout, at a
load of 15 to 26. No samples were discarded.

| Quantity | A | B |
|---|---:|---:|
| `tests/hello` synchronous NOP, ns | 1,206 (1,183–1,243) | 1,204.5 (1,185–1,212) |
| `tests/hello` batched NOP, ns | 6 (6–6) | 6 (6–6) |
| `tests.ping` between two cells, ns | 2,970 (2,924–3,125) | 2,980 (2,946–23,019) |
| `tests.ping_pong` in one cell, ns | 67.0 (56.7–74.9) | 59.3 (57.8–74.6) |

None of these programs waits for room. One boot of B took 23 ms for the
1,000 exchanges of `tests.ping`, which other boots do in 3. An exchange in
one cell never enters Bedrock. It falls into one of two times from boot to
boot with either build, so its medians say nothing of the change.

`struct cap` keeps its 64 bytes and a cell's note its 24.

## Many waiters at one queue

Any handle can wait now, so one queue can have more waiters than the 128 of
a cell before. In Bedrock's host test model, built with `-O2` on a busy M5
Max, one cell waited with 65,000 handles at one empty rendezvous. Each wait
took 42 to 53 ns to add, without its doorbell. The pull that told them all
took 0.45 to 0.63 ms of CPU time, work that Bedrock does under its lock. Six
runs. The cell had sent 65,000 times to make them wait.
