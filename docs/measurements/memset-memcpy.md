# 2026-11-12, the runtime's memset and memcpy 16 bytes at a time: apps/membench and apps/hello before and after

Every cell links `cell/mem.c`, and the key-value store, the scene
protocol and the compositor copy and clear through it. Its `memset` and
`memcpy` were loops of bytes. The runtime is compiled with
`-mgeneral-regs-only -fno-builtin`, so the compiler neither vectorises
them nor replaces them: `memset` came out as four `strb` a round and
`memcpy` as one 4-byte `ldur` and `stur` a round. A trial that ran the
app language's compiler in a cell found clearing its 4.6 MiB `struct
emitter` took 524 to 552 us of a 1.56 ms build. Now both move a pair of
64-bit words at a time, one `stp` (and one `ldp`), with the call's first
and last 16 bytes stored as one pair each at whatever alignment they
have, and the pairs between them on 16 bytes (cell/mem.c). Below 16
bytes a call is still a loop of bytes.

The usual machine (Mac17,7, Apple M5 Max, macOS 27.2); the Garden image,
Linux 7.3.3, 4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework; every boot with `incognito=1`. Other sessions'
VMs on the Mac throughout, the load average 5.7 to 6.3. Before is
`apps/membench` and `apps/hello` built at the commit that adds the app,
on the byte loops; after is the same with this change. The two builds'
images were booted turn and turn about in one sitting of three and a
half minutes: three boots a side of `apps/membench`, then three a side
of `apps/hello`.

## apps/membench

A row is five passes of a number of calls (200,000 of 64 bytes, 20,000
of 4 KiB, 100 of 1 MiB, 20 of 4.6 MiB) in one loop, timed with
`CNTVCT_EL0`; the boot's number is its best pass divided by the calls,
and the table gives the three boots' numbers as a range. `+0` is a
destination and a source on 16 bytes, `+1 from +3` a destination one
byte past and a source three, so that the source stays off 16 bytes
once the destination is on them. `memset` stores 0. The buffers are
4.6 MiB and 64 bytes each in `.bss`, touched once before the first
pass. Every boot also passed the check that precedes the times: every
length 0 to 300 at every alignment 0 to 15, of the source too for
`memcpy`, with 32 guard bytes either side.

| Call | Before | After | After, bytes a ns |
|---|---|---|---|
| `memset` 64 B at +0 | 7.5 to 7.7 ns | 1.3 to 1.6 ns | 39 to 46 |
| `memset` 64 B at +1 | 7.5 to 7.7 ns | 1.1 to 1.3 ns | 46 to 55 |
| `memcpy` 64 B at +0 | 5.1 to 5.4 ns | 1.8 to 2.1 ns | 30 to 34 |
| `memcpy` 64 B at +1 from +3 | 5.1 ns | 1.5 to 1.8 ns | 34 to 42 |
| `memset` 4 KiB at +0 | 491 to 501 ns | 31.0 to 31.7 ns | 129 to 132 |
| `memset` 4 KiB at +1 | 495 to 499 ns | 31.3 to 32.0 ns | 128 to 131 |
| `memcpy` 4 KiB at +0 | 251 to 258 ns | 31.5 to 31.7 ns | 129 to 130 |
| `memcpy` 4 KiB at +1 from +3 | 255 to 267 ns | 43.6 to 43.9 ns | 93 to 94 |
| `memset` 1 MiB at +0 | 126 to 130 us | 12.9 to 13.2 us | 80 to 81 |
| `memset` 1 MiB at +1 | 126 to 127 us | 12.8 to 13.0 us | 81 to 82 |
| `memcpy` 1 MiB at +0 | 63.8 to 65.5 us | 12.1 to 16.6 us | 63 to 87 |
| `memcpy` 1 MiB at +1 from +3 | 65.0 to 65.5 us | 12.6 to 15.7 us | 67 to 83 |
| `memset` 4.6 MiB at +0 | 589 to 597 us | 61.9 to 65.6 us | 73 to 78 |
| `memset` 4.6 MiB at +1 | 582 to 589 us | 61.4 to 64.4 us | 75 to 79 |
| `memcpy` 4.6 MiB at +0 | 300 to 304 us | 74.5 to 82.6 us | 58 to 65 |
| `memcpy` 4.6 MiB at +1 from +3 | 299 to 302 us | 75.1 to 80.5 us | 60 to 64 |

What to take from it:

- Before, `memset` moved 8 bytes a ns at every size and `memcpy` 16,
  the two loops' one store a byte and one store four bytes, whatever
  the cache. After, 4 KiB, which stays in the first-level cache, moves
  at 130 bytes a ns, 16 times the old `memset` and 8 times the old
  `memcpy`; 1 MiB and 4.6 MiB move at 58 to 87, where the caches past
  the first set the pace: about 10 times the old `memset` and 4 times
  the old `memcpy` (3.6 to 5.4 by boot).
- The 4.6 MiB clear of the compiler's trial goes from 582 to 597 us to
  62 to 66. The trial's build was not run again here: its branch is not
  merged, so what the build gains is that difference expected, not
  measured.
- A source off 16 bytes costs `memcpy` 38% more at 4 KiB, 43.7 ns
  against 31.6, the cost of the unaligned loads, not taken apart
  further; at the sizes past the first-level cache it is lost in the
  spread.
- A 64-byte call is 1.1 to 2.1 ns at every alignment: `memset` 0.14 to
  0.21 of before, `memcpy` 0.29 to 0.41.

## The head and the tail as bytes

The first version stored the bytes before the first address on 16 bytes
and those after the last whole pair one at a time. It was booted against
this one turn and turn about in the same sitting, two boots each:
everything from 4 KiB on within the spread, and the 64-byte calls:

| Call | Bytes at the ends | A pair at each end |
|---|---|---|
| `memset` 64 B at +0 | 1.1, 1.1 ns | 1.4, 1.5 ns |
| `memset` 64 B at +1 | 5.3, 5.5 ns | 1.1, 1.4 ns |
| `memcpy` 64 B at +0 | 1.8, 1.8 ns | 1.8, 1.8 ns |
| `memcpy` 64 B at +1 from +3 | 5.2, 5.3 ns | 1.4, 1.5 ns |

At +1 the bytes are 15 at the head and one at the tail, and a 64-byte
`memcpy` there was slower than the old loop of bytes, 5.1 ns. With a pair
at each end no call of 16 bytes or more stores a single byte. The aligned
64-byte `memset` is 0.3 ns slower with the pairs at the ends, the same
four stores either way.

## apps/hello

| Boot | Before: synchronous, batched | After: synchronous, batched |
|---|---|---|
| 1 | 31,932 ns, 34 ns | 32,751 ns, 34 ns |
| 2 | 33,656 ns, 34 ns | 32,326 ns, 34 ns |
| 3 | 32,749 ns, 36 ns | 32,449 ns, 34 ns |

No change, as expected: the ring path calls neither function.
`cell_write` copies through `memcpy` only from the high half, and
`apps/hello` writes from RAM.

## Not measured

Calls below 64 bytes; below 16 they are the loop of bytes they were.
`memcmp`, which is unchanged. `DC ZVA`, which zeroes a block a store and
which C cannot write, for the large clears. The Raspberry Pi 5. The
compiler's build in a cell, as above.
