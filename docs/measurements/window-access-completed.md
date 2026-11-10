# 2026-11-09, a decoded access to a space window, completed as one

docs/m3.md 4: `sv` completes a decoded load or store to a space window
with one load or one store of its width when it is naturally aligned,
where it copied a byte at a time under other cells' accesses (`sv/space.c`,
`space_load` and `space_store`). The doorbell and the ring are untouched;
what changed on the exit path is the copy at the end of a decoded
access. Apple M5 Max, macOS 27.2, the Garden image (Linux 7.3.3) under
Virtualization.framework with nested virtualization, a 4 KiB host page,
four CPUs, every boot on a clone of the store (`incognito=1`). Before:
`main` at cac0bed; after: this change. Hello's boots alternate between
the two initramfs images, before first in turns 1 to 3, after first in
turns 4 and 5.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip, five turns | 33,142 / 31,059 / 30,081 / 30,157 / 31,926 | 37,746 / 30,692 / 30,265 / 31,092 / 31,831 |
| the same, batched, ns per op | 35 / 33 / 33 / 33 / 33 | 36 / 34 / 34 / 32 / 33 |
| the same, exits | 1,001,035 | 1,001,035 |
| `apps/race` with `apps/writer`, one boot: the writer's rounds of 64 MiB per second, its exits | 53, and 563 | 53, and 589 |

The torn word, with a scratch pair of cells that was not committed (their
source is in the pull request): a committer that swaps one word of a
shared block between `0x00000000FFFFFFFF` and `0xFFFFFFFF00000000` and a
reader on another core that loads it as fast as it can and counts what is
neither. On the store path every store of the word is the first to a
closed window, 2,000 of them with a commit before each, and the reader
loads natively; on the load path the committer opens its window by a
store to another word, swaps natively for half a millisecond and
commits, 2,000 times, while the reader keeps its own window open so that
the commit remaps it under its loads. The pauses are spins put into `sv`
for the test and removed after: one in the middle of a completed access
(20,000 turns of an empty loop, between the fourth and the fifth byte
before, and before the one access after), one before a cell's thread
takes the lock after a decoded load (2,000,000 turns, a thread slow to
be scheduled, so that the committer has its window open again first).

| `sv` | Store path: torn of the reader's loads | Load path: torn, of the loads `sv` completed |
|---|---|---|
| before, no pause, two boots | 0 of 2.6e9 and 0 of 2.4e9 | 0 and 0 (not counted) |
| before, the pause in the access | 56,796,247 of 6.0e9, the first `0xffffffffffffffff` | 0 of 1,676: the reader holds the lock, the committer waits for it |
| before, both pauses, two boots | 30,246,218 and 37,576,604 | 55 of 1,417 and 35 of 1,131, the first `0xffffffffffffffff` |
| after, both pauses, four boots | 0, of 3.7e9 to 8.6e9 | 0 of 1,189, 1,284, 1,446 and 1,298 |
| after, no pause, two boots | 0 of 2.4e9 and 0 of 2.4e9 | 0 and 0 (not counted) |

In the last of the four boots the reader also loaded two constant words
at every width and at unaligned addresses, and `sv` counted what it
completed: 133, 83, 325 and 652 loads of 1, 2, 4 and 8 bytes as one
load, 55 and 50 loads of 4 and 8 bytes a byte at a time, none of them a
wrong value. A third scratch cell made a first store to a closed window
at every width, aligned, unaligned and across a window boundary (26
stores as one, 7 a byte at a time), and read each back as stored with
its neighbours untouched; its stores across the boundary had both
windows closed and neighbours in IPA, a state in which `sv` completes
such a store at the right bytes, and it does not in every state, before
this change or after it (docs/m3.md 4, the open case, which the review
of this change found: its three scratch cells print the same wrong
bytes on `main`).
With the reader's loads made atomic ones (`ldar`) and the committer's
store of the word an atomic one (`stlr`), a boot gave 1,410 decoded
loads and 5,998 decoded stores, where the boots with plain ones gave
1,131 to 1,676 and 5,427 to 6,002, and nothing torn: the host decodes both, so the cell runtime's load of a heap header
word is among what `sv` completes.

What to take from it: hello is where it was, inside the spread of the
entries before it (the first turn's 37.7 µs has a 33.1 µs before beside
it, both above every later turn), since the doorbell path does not reach
this code; the writer's first store to a block after a commit costs what
it did, an exit and a memslot made again, beside which one store against
eight is not visible. Without a pause the tear was not seen in 7e9 loads
over two boots: it needs the committer to take the lock before the
waiting reader does, and then a store inside eight byte loads. Not
measured: the Pi.
