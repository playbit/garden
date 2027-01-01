# 2027-01-01, native tasks and Channels in tables that grow, exchange time and memory

Native G's scheduler kept its tasks and Channels in arrays as long as their
limits. They now lie in [blocks that grow](../../lang/native/table.h) from
the cell's memory. A is `92a3d4600`, B is the change. Both keep the limits
of 128 coroutines and 96 Channels.

Mac mini with an Apple M4 Pro, 14 logical CPUs, macOS 27.0.1 and 16 KiB Mac
pages. Otherwise the [usual Garden VM](README.md#november-2026-mac-setups),
EL0 without nesting, one VM at a time with a disposable store.

## Exchanges

Twelve rounds of each program. A and B alternated, and so did which came
first. Medians with full ranges. The Mac had just finished other work (load
15 falling to 8 over the minute). No samples were discarded.

| Quantity | A | B |
|---|---:|---:|
| `tests.ping_pong` in one cell, ns | 54.51 (52.68–70.07) | 56.48 (54.69–71.96) |
| `tests.ping` between two cells, ns | 2,968.5 (2,907–3,041) | 2,882.5 (2,703–2,920) |
| `tests/hello` synchronous NOP, ns | 1,162 (1,149–1,182) | 1,157.5 (1,150–1,181) |
| `tests/hello` batched NOP, ns | 6 (5–6) | 6 (5–6) |

An exchange in one cell takes 2 ns more. Finding a record by its number is
a count of leading zeros, a load and a multiplication instead of one index.
`tests/hello` is C and holds none of this code.

## Memory every native program has

| Bytes | A | B |
|---|---:|---:|
| Zero-filled data of the scheduler (`coro.o`) | 429,225 | 234,877 |
| Code of the scheduler | 52,745 | 55,842 |
| `tests.ping_pong` binary | 91,532 | 94,556 |
| Deepest machine stack of the runtime | 45,248 | 41,664 |

The first 3 tasks and 31 Channels are part of the program. A program that
holds no more takes no pages for records.

## Live and retained records

A trial build without either limit, 4,096 MiB for the VM, counted its tables
in one boot. A task record is 1,536 bytes and a Channel record 160. Live is
the records in use. Retained is what the cell keeps in blocks for reuse, and
touched is the part that has ever held a record.

| State | Live | Retained | Touched |
|---|---:|---:|---:|
| 1,000 waiting tasks | 1,502 KiB | 1,524 KiB | 1,500 KiB |
| after they ended | 2 KiB | 1,524 KiB | 1,500 KiB |
| 1,000 idle Channels | 156 KiB | 312 KiB | 156 KiB |
| 10,000 idle Channels | 1,562 KiB | 2,552 KiB | 1,560 KiB |
| after they closed | 0 | 2,552 KiB | 1,560 KiB |

Live includes the few records that are part of the program. Retained and
touched count whole pages from the cell's memory without them. Each block
is as long as all before it and the newest may be part empty.
The machine stacks of the 1,000 tasks are 52 KiB each, 51 MiB in all, and
stay with the cell as before.

## What still grows with the population

The same trial build, two boots on a Mac with other work, one exchange in
one cell. These are not comparable with the table above.

| Beside | ns |
|---|---:|
| nothing | 118, 139 |
| 1,000 waiting tasks | 65,911, 61,885 |
| nothing, after they ended | 58, 61 |
| 1,000 idle Channels | 1,601, 985 |
| 10,000 idle Channels | 14,130, 12,148 |
| nothing, after they closed | 14,105, 17,156 |

The scheduler still looks through every waiting task for a match, and
through every Channel up to the highest it has had for what to ask Bedrock.
[Waits at the resource](../cells_plan.md#four-changes) end both.
