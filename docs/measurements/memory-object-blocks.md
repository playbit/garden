# 2026-11-10, Memory objects on stage-2 blocks again

memory-object-fill.md found that a cell's first touch of a Memory object
costs a nested fault per 4 KiB page since lang B2. The change: an object
of a block (2 MiB) or more starts on a block of the pool
(`object_create_memory`, `sv/cap.c`), and a mapping of a block or more,
a Memory object's or a frame buffer's, gets the next IPA in the cell's
window region that agrees with its host address modulo the block
(`window_place`, `sv/cell.c`), which is the condition under which KVM
maps a 2 MiB page of the host's as one stage-2 block. Smaller objects
and mappings are placed as before. The doorbell and the ring are
untouched; `MEM_MAP` and `DISPLAY_MAP` return other IPAs than they did.
Apple M5 Max, macOS 27.2, the Garden image (Linux 7.3.3) under
Virtualization.framework with nested virtualization, a 4 KiB host page,
`thp_anon=2M:always`, four CPUs, every boot on a clone of the store
(`incognito=1`). Before: `main` at `e42ef4c`; after: the change on it.
Two boots a side unless it says otherwise, the same hour; the machine
ran other work meanwhile, and the afternoon's "before" is slower than
the morning's in memory-object-fill.md.

| Measurement | Before | After |
|---|---|---|
| `apps/bench`: fill 64 MiB, a Memory object, the cell's first | 434 to 438 ms, six boots that morning; 488 ms, one boot | 42.1, 39.0, 39.9 and 40.0 ms, four boots |
| a scratch cell, not committed, that maps an object of 64 KiB first: the IPA of its 64 MiB object | `0x80010000` | `0x80200000` |
| the same: fill 64 MiB | 506.7 and 504.4 ms | 42.1 and 42.3 ms |
| a READ clone of that object mapped beside it, a second memslot on the same memory: every word read | 488.2 and 481.6 ms | 28.8 and 27.8 ms |
| an object of 2 MiB, created and mapped after one of 1 MiB: fill | 15.7 and 15.6 ms | 1.4 and 1.5 ms |
| an object of 6 MiB less 64 KiB: fill | 47.6 and 46.7 ms | 18.4 and 19.6 ms: two blocks, and 496 pages of a tail that is no whole block |
| an object of 1 MiB: fill | 7.6 and 7.3 ms | 8.4 and 8.1 ms: pages, as it holds no block |
| `apps/scenebench` beside the compositor: `RESOURCE` of 4,000 KiB sent, the client's first touch of the image's object | 38,082 µs, one boot | 19,582 and 19,902 µs: one block and 488 pages |
| the compositor's hash of that image, its own first touch of the mapping | 33,038 µs | 14,675 and 14,918 µs |
| `apps/rects` beside the compositor, `frames=3` | `a595d1d4f6dd2afa` | the same |
| two `apps/rects` beside it | `2b81c474e20559c1` | the same |
| `apps/clicker` beside it, `input=apps/clicker.input frames=250`, frame 200 | `dc8f576116b3719d` (lang-b2-mailbox.md) | the same |
| `apps/hello`, ns per synchronous round trip; per batched op | 32,754; 35, one boot | 30,699; 33, one boot |

What it costs: the bytes of the pool between the end of the last object
and the next block, and the IPAs of the window region likewise, in front
of each object or mapping of a block or more, less than a block each
time and never handed out. In `apps/bench` that is 1,920 KiB of the
pool, behind the image's 128 KiB, and none of the window, where the
object is the first mapping; in the scratch cell 1,856 and 1,088 KiB of
the pool and 1,984 and 1,088 KiB of the window for five objects of
73 MiB. The pool and each cell's window
region are 512 MiB and neither is given back, so the worst case, objects
of exactly one block each behind an object of one unit, holds half as
many of them as before. An object whose size is not whole blocks keeps a
tail of pages: `sv` does not round the object up to cover it, which
would cost the pool as much again.

What to take from it: a store's first touch of a Memory object of whole
blocks is 0.6 to 0.75 ms a MiB where it was 6.8 to 7.9, whatever was
created or mapped before it, which is where it stood before lang B2 for
the one object `apps/bench` measured; a load's through a second mapping
of the same memory is 0.43 to 0.45 where it was 7.5 to 7.6. An object
of a block or more that is not whole blocks pays for its tail by the
page as before: 3.1 to 3.3 ms a MiB for the one of 6 MiB less 64 KiB.
`apps/memory` now ends the run if an object of two blocks is not mapped
on a block boundary, so the placement cannot be lost without a test
saying so; the time is `apps/bench`'s to show. Not
measured: a 16 KiB host, whose stage-2 block is 32 MiB and which this
change neither helps nor hurts, and the Pi.
