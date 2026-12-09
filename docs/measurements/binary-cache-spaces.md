# 2026-12-09, a cached binary in a Space of its own

The binary cache kept each binary as one value of init's store, at most
1 MiB less 16 bytes. An entry now names a private Space that holds the
bytes, a push comes in pieces and commits where it stores, and a cold
start reads the Space a block at a time. This entry times a push, a start
and a root's boot before and after, and a binary of 3 MiB and larger,
which only the new cache takes.
[The cache](../store.md#the-binary-cache) · [Test](../../tests/binary-cache.py)

The [usual machine](README.md#the-usual-machine): M5 Max host, Garden VM
with EL0 cells, four vCPUs, 2,048 MiB. **The Mac was shared and loaded**:
its one-minute load average was 22 to 47 through every run here, on 18
CPUs, so a request now and then waits a scheduler's tick, 4 ms, for a
CPU. Read the least of each range as the cost and the median as what
that load makes of it. The comparisons hold because the two builds ran
turn and turn about.

- **Before**: `main` at f4c0c941: its init, gateway and `garden`.
- **After**: this change on that commit. `sv` is the same file in both
  builds, byte for byte, and so is `tests/hello`.

## A push, and the start that follows it

Seven boots of each build, in turn, each on a fresh clone of one disk,
with a gateway and the GPU's cell. For each binary: a push that stores,
a push the cache already holds, a start, a second start under another
label, and a third push. Nothing waits between them. Times are the
CLI's, a record's send to its `DONE`, in µs, median (least to most).

| | `main` | this change |
|---|---|---|
| `tests/hello`, 10,964 bytes: push, stored | 526 (397–1,410) | 1,785 (989–4,393) |
| push, held already, no cell started from it yet | 297 (255–1,268) | 562 (454–1,144) |
| start, cold | 873 (789–1,076) | 4,227 (1,298–7,891) |
| start, warm | 1,166 (896–19,146) | 851 (647–6,139) |
| push, held already, after a start | 408 (303–19,519) | 564 (494–3,032) |
| Home, 1,031,700 bytes: push, stored | 13,975 (9,362–75,494) | 12,182 (10,554–14,948) |
| push, held already, no cell started from it yet | 9,730 (7,630–42,819) | 9,930 (8,276–13,029) |
| start, cold | 1,971 (1,716–11,871) | 2,709 (2,426–18,895) |
| start, warm | 986 (834–11,647) | 1,037 (842–10,457) |
| push, held already, after a start | 7,244 (5,018–72,636) | 8,676 (5,936–13,195) |

- **A push that stores a small binary costs a commit**, about 0.6 ms at
  the least and 1.3 ms at the median, where it made none. For a megabyte
  the commit is lost in the 10 ms the bytes take over the port.
- **A push the cache holds** writes the bytes into a Space it then drops
  and, until a cell has started from the binary, reads the stored Space
  to compare hashes. It costs what it did for a megabyte.
- **A warm start** takes no part of the change: the pool is as it was.
- **The cold start is the one to look at**, below.

## A cold start, and a start after a commit

The cold start above follows a push by less than a millisecond, and on
this change that push has just committed. Two more runs separate the
start from the commit. Three boots of each build in turn, twelve starts
of a new binary under a new label in each row: the binary is pushed and
pinned, a second passes, and then it is started, or a collection runs
first, which commits on both builds.

| | `main` | this change |
|---|---|---|
| start, cold, a second after its push | 1,110 (666–4,248) | 1,108 (835–7,395) |
| start, cold, directly after a commit | 2,307 (1,016–6,777) | 2,648 (924–14,478) |

- **A cold start a second after its push costs what it did.** Inside
  init, timed by a build with the counter read around each step, the
  whole start is 0.75 to 0.9 ms, of which the read from the Space is
  0.15 to 0.25 ms: the open 4 to 20 µs, the snapshot's map of one block
  90 to 164 µs, the copy and its hash 11 to 71 µs, the unmap 14 to 88 µs.
- **A start directly after any commit is slower on both builds**, and
  that is what the table above shows for this change, where a push is a
  commit. In those runs the gateway waited 1.2 to 7.7 ms for init's
  answer to a start that init spent 0.8 ms on, and the CLI 1.6 to 14 ms:
  the time is in waking init, the gateway and the port while `sv` writes
  the commit out, on a Mac with no idle CPU. A `PING` directly after a
  push is answered in 76 µs.
- So `garden load` of a small binary, a push and a start with nothing
  between, took 1.4 ms and takes about 6 ms here, at the medians. On a
  quiet Mac the difference is the least of the ranges, about 1 ms. It is
  the cost of a push being durable when it returns, decision 3 of the
  plan, and not of where the bytes are kept.

## A root

The same boots, at their end: a root of `sv`, init, the gateway, the
GPU's cell and Home staged, then activated.

| | `main` | this change |
|---|---|---|
| `STAGE`, the request alone, µs | 17,322 (13,733–22,294) | 15,745 (11,233–21,298) |
| `ACTIVATE` to the gateway's answer from the new root, ms | 66 (61–112) | 62 (60–75) |

A stage reads `sv` and init from their Spaces into the slot, and a boot
from a root reads each role's binary from its own Space, three here,
where they were values of one map. Neither moved.

## Larger than a megabyte

On this change alone. `main` refuses each of these.

| binary | push, stored | start, cold | start, warm |
|---|---|---|---|
| 3,155,056 bytes, four pieces, seven boots, µs | 21,224 (17,907–50,228) | 7,410 (3,725–10,866) | 1,536 (1,157–2,896) |
| 50,340,852 bytes, 49 pieces, six binaries in one boot, ms | 279 to 320 | 42 to 49 | |
| 104,857,600 bytes, ms | 557 | | |

- A push runs at about 170 MB a second, which is the port's rate for a
  megabyte record. A cold start of 48 MiB reads, hashes and copies at
  about 1.1 GB a second.
- The six binaries of 48 MiB were started one after another, each
  exiting before the next. Their Memory objects together are more than
  init's share of memory, 220 MiB on this guest, so init dropped the
  oldest for the fifth and the sixth, and the seventh start, of the
  first binary again, filled an object again.
- A binary of 629,145,600 bytes is refused with `SYS_E_FULL` and the
  instance goes on: its 300 blocks are more than a slot may hold dirty
  before a commit (docs/store.md, "The binary cache").

## `tests/hello`

`sv` and the test are the same bytes before and after. Three boots under
the same load read 1,526 to 2,500 ns a synchronous round trip and 7 to
8 ns a batched op, where the Mac at rest reads 1,149 ns and 5 ns
([sync doorbell](sync-doorbell.md)).
