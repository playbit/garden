# 2026-11-11, the inspector in pages, `INSPECT`'s cost and `apps/hello`

`INSPECT` lists the cells and the spaces in pages from an index, and no
record makes `sv` walk the cells: a space's record carries its object and
the count of capabilities naming it in place of a bit per cell, and a
Channel capability's `peer` is the other endpoint's object in place of
the cell holding it (docs/m6.md 6). Nothing on the ring changed;
`op_inspect` is on the doorbell's switch. The usual machine
(docs/measurements/README.md), the memory display, every run on a clone
of the store (`incognito=1`). "Before" is main at 737b874; the two builds
were booted turn and turn about in one sitting, and the Mac was shared
with other sessions.

`apps/hello` alone, `sv` from each build's initramfs, the same image,
three boots each, lowest to highest:

| `apps/hello` | before | after |
|---|---|---|
| a synchronous round trip | 28,627 to 28,876 ns | 28,614 to 28,914 ns |
| a batched op | 31 ns | 31 ns |

`INSPECT` as the gateway pays it, the exit and the return included, from
its halt line: `garden boot gateway=0`, then `apps/spawn`, `apps/wait`
and `apps/memory` loaded, which leaves five cells (the gateway, spawn,
its waiting child, wait and init) in eight slots, about 24 objects and
11 spaces; then one request 30 times, a boot for each kind, two sittings a
build. Each line is min, mean, max in µs over the calls:

| 30 requests of | before | after |
|---|---|---|
| `garden cells` | 29, 30, 35 and 29, 31, 37 over 30 calls | 28, 30, 72 and 28, 29, 37 over 60 calls |
| `garden caps 7`, init's 12 capabilities, 3 of them Channels | 29, 31, 38 and 29, 30, 36 over 30 | 28, 29, 38 and 29, 30, 37 over 30 |
| `garden spaces` | 32, 33, 42 and 31, 32, 40 over 30 | 28, 29, 62 and 28, 30, 63 over 60 |

What to take from it:

- The round trip is the same within a boot's spread, as expected of a
  change that touches no path of it.
- A call is the exit, 29 µs of it here. At eight slots the walks the
  change removed were small: a listing of 11 spaces went from 32 to 33 µs
  a call to 29 to 30, which is the scan of every cell's table for every
  space, gone; the Channels' scan for `caps` is within the noise.
- A listing now ends with a page that is empty, so `cells` and `spaces`
  are two calls where they were one: about 30 µs more for a request
  whose round trip from `garden` is a millisecond.
- The replicator asks more often than it did (docs/kvr.md 3): in a step
  of its turn two calls, the spaces and its own table, and one more for
  every owner when a store it wants has another holder, where it made
  one call for each store wanted. With the gateway and a journal as
  owners that is four calls for a pull through the journal against one,
  90 µs more beside a pull of one entry, 11 to 14 ms from OPEN to the
  last ACK.

Not measured: more than eight slots, which `SYS_CELLS_MAX` does not
allow yet, so the cost the change is for, a call's time under the lock
with thousands of cells, is argued from the code and not timed: before,
a page of spaces was spaces x cells x 255 slot compares and a Channel
capability cells x 255; after, neither has a term in the cells. Nor a
listing longer than one page outside the throwaway build that forced
pages of two cells and three spaces, which timed nothing.
