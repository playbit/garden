# 2027-01-01, native G without limits on tasks and Channels, exchange time and memory

A cell built by the native compiler had room for 128 tasks and 152 Channels.
It now has as many as its memory holds. This measures the [four
changes](../cells_plan.md#four-changes) and [waits for room that take no
pending send](room-in-the-handle.md) together, except for the [tables that
grow](native-record-tables.md). Main already had those, and they added 2 ns to
an exchange in one cell.

Mac mini with an Apple M4 Pro, 14 logical CPUs, macOS 27.0.1 and 16 KiB Mac
pages. Otherwise the [usual Garden VM](README.md#november-2026-mac-setups),
EL0 without nesting, one VM at a time with a disposable store. The change is
`63f79c6b1` and main is `a4fd196e3`. Commits since then touch the scheduler
only where a record's send [is refused or waits again](../../lang/native/coro.c).

## Against main

Twelve rounds of each program. Main and the change alternated, and so did
which came first. Medians with full ranges, at a load of 4 to 7. No samples
were discarded.

| ns | Main | Now |
|---|---:|---:|
| `tests/hello` synchronous NOP | 1,237.5 (1,143–1,264) | 1,247 (1,146–1,263) |
| `tests/hello` batched NOP | 6 (5–6) | 6 (5–6) |
| `tests.ping`, two cells | 3,124 (2,897–3,255) | 3,124 (2,862–22,587) |
| `tests.ping_pong`, two tasks in one cell | 61.3 (55.2–77.6) | 71.6 (65.1–73.1) |

An exchange in one cell with nothing beside it takes about 10 ns more. [Lists of
waits](native-resource-waits.md#time) alone added 7 to 8 ns. One boot
of `tests.ping` took 22.6 µs an exchange, as one did in the
[entry before](room-in-the-handle.md). I did not find out why.

`tests.ping_pong` is 95,252 bytes, from 94,556.

## Beside many

[`tests.many_tasks`](../../src/tests/many_tasks.g) passes an int to a task and
back. Five boots, medians with full ranges. Before the lists of waits this
took [62 to 66 µs beside 1,000 tasks](native-record-tables.md#what-still-grows-with-the-population)
and 12 to 14 µs beside 10,000 Channels.

| Beside | ns |
|---|---:|
| nothing | 66.8 (66.4–68.3) |
| 1,000 waiting tasks | 67.0 (66.7–68.9) |
| nothing, after they ended | 66.5 (66.1–67.0) |
| 1,000 idle Channels | 66.0 (64.5–67.3) |
| 10,000 idle Channels | 66.0 (65.4–68.0) |
| nothing, after they closed | 66.9 (66.3–71.2) |

[`tests.waits`](../../src/tests/waits.g) does the same within a cell and
between two. Medians of five boots.

| Beside 1,000 of | One cell, ns | Two cells, µs |
|---|---:|---:|
| nothing | 66.2 | 24.0 |
| idle Channels | 66.9 | 23.9 |
| tasks on one Channel | 65.9 | 24.3 |
| Channels with a task parked on each | 65.6 | 55.2 |
| selects of two with a deadline | 107.5 | 24.3 |
| sleeping tasks | 108.3 | 24.1 |

Two rows still depend on the population.

- While any task has a deadline the scheduler reads the clock every 64 turns.
  That is the 40 ns. It does not grow from 500 tasks to 1,000.
- Between cells an exchange takes 38.6 µs beside 500 Channels with a parked
  reader and 55.2 µs beside 1,000. The scheduler's own work
  [did not change beside 80](native-resource-waits.md#what-the-scheduler-reads-for-one-round-trip).
  The likely cause is Bedrock, which walks the cell's outstanding receives to
  find what it can deliver (`oldest_takeable` in [mailbox.c](../../bedrock/mailbox.c)).
  I did not measure that walk by itself.

## Live and retained memory

The same program with its tables counted, one boot. A task record is 560
bytes and a Channel record 240. A plain send or receive has its 48 bytes
in the frame of the operation. Live is the records in use, retained what the
cell keeps in blocks for reuse, and touched the part that ever held a record.

| State | Live | Retained | Touched |
|---|---:|---:|---:|
| 1,000 waiting tasks | 547 KiB | 568 KiB | 560 KiB |
| after they ended | 0.5 KiB | 568 KiB | 560 KiB |
| 1,000 idle Channels | 234 KiB | 468 KiB | 232 KiB |
| 10,000 idle Channels | 2,344 KiB | 3,828 KiB | 2,340 KiB |
| after they closed | 0 | 3,828 KiB | 2,340 KiB |

The program itself has room for 3 tasks and 31 Channels. Retained and touched
leave those out, live does not. The 1,000 tasks have a machine stack of 28 KiB
each, 27 MiB in all, which the cell keeps for the next ones. So a task costs
its stack, and its record is 2% of that.

The cell gives no block back before it ends. A drained peak of 10,000
Channels therefore holds 3.7 MiB.

## Larger programs

| Workload | Result |
|---|---|
| 1,000 tasks, then 10,000 Channels | Passes, as above |
| 1,000 tasks that send to another cell | Passes with one Channel or 1,000, whether the reader takes them in order, in reverse or only polls. Bedrock holds 128 of the sends, the others wait in the cell |
| Home with saved settings, six drawings and eight projects | Passes. |
| The filesystem service with more sessions than it serves | Answers `Full` and keeps running |
| QUIC streams beyond the guard of 32 | See below |

When Bedrock has room for one more pending send, every task that waits for it
tries again. The 1,000 senders took 5 ms to one Channel, and 61 ms with a
Channel each, making the Channels included. One boot each.

## QUIC

`gmake quic-echo QUIC_CASE=capacity` with `ENDPOINTS` of
[the provider](../../src/sys/quic.g) moved for the trial. Each stream is
opened, echoes and closes, with all four connections up. One boot each.

| Issued streams | |
|---|---|
| 32, 44, 48, 52, 56 | Pass |
| 60 | The provider ends. It has no [data stack](../lang.md#data-stacks) left of 64 |

The reader of each stream holds a data stack. Neither tasks nor Channels
bound it. The guard stays at 32, since a provider that runs out of data
stacks ends instead of refusing the stream.

## Repeat

```sh
gmake full
./run.sh incognito=1 _build/native/suite/src.tests.many_tasks.main.bin
./run.sh incognito=1 _build/native/suite/src.tests.waits.main.bin
```

[`program.py`](../../tests/compiler/program.py) builds the two binaries.
