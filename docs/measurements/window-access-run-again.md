# 2026-11-10, a decoded access to a space window, run again

docs/m3.md 4: `sv` completes no load or store itself. It gives the
window that faulted its memory and the instruction runs again in the
cell, also when the host decoded the access (`KVM_EXIT_MMIO`), for which
`vm_access_again` (`sv/vm_kvm.c`) has the host complete the access by a
`KVM_RUN` with `immediate_exit` set and writes the registers back. The
doorbell and the ring are untouched; what changed on the exit path is
what follows a decoded access to a space window. Apple M5 Max, macOS
27.2, the Garden image (Linux 7.3.3) under Virtualization.framework with
nested virtualization, a 4 KiB host page, four CPUs, every boot on a
clone of the store (`incognito=1`). Before: `main` at e819168; after:
this change. The boots alternate between the two initramfs images,
before first in hello's turns 1 to 3, after first in turns 4 and 5.

| Measure | Before | After |
|---|---|---|
| `apps/hello`, sync, ns per round trip, five turns | 32,482 / 31,878 / 29,986 / 28,723 / 28,840 | 31,248 / 31,980 / 29,617 / 29,273 / 28,673 |
| the same, batched, ns per op | 38 / 33 / 31 / 31 / 31 | 33 / 32 / 33 / 31 / 31 |
| the same, exits | 1,001,035 | 1,001,035 |
| `apps/race` with `apps/writer`, three boots: the writer's rounds of 64 MiB per second, its exits | 55 / 57 / 55, and 620 / 559 / 624 | 54 / 56 / 55, and 625 / 596 / 633 |
| the first store to each of 32 blocks after a commit, one register's store (decoded), µs, the mean of 20 rounds, six boots | 5,999 / 6,029 / 6,087 / 6,304 / 6,194 / 6,284 | 8,649 / 8,739 / 8,772 / 8,436 / 8,775 / 8,741 |
| the same by a pair's store (not decoded: it ran again before too) | 8,249 / 8,247 / 8,381 / 8,427 / 8,461 / 8,486 | 8,276 / 8,429 / 8,230 / 8,040 / 8,421 / 8,452 |
| the same by one register's store and a second store to the block, three boots | 8,491 / 8,445 / 8,428 | 8,350 / 9,564 / 8,768 |
| inside `vm_access_again`, by the counter, one boot | | 13.3 µs a store, the mean of 6,000; 21.6 µs a load, of 1,779 |

The three first-store rows are a scratch cell's, not committed, that
times what `apps/bench` times, 20 times over: `apps/bench` itself stops
at "a Memory object of the whole pool" on `main` and on this change (it
asks for the whole 512 MiB pool where the pool was 64 MiB when it was
written), so its line is not here.

The bytes, with scratch cells that were not committed (the review's three
of PR 44, one of them extended, and a pair for loads): a single
register's store of 8 bytes at four bytes below the boundary of two
windows, with both windows closed, only the first and only the second;
of 8 bytes at one below it and of 4 at two below it, with only the
second closed; the first three again with the two windows apart in IPA
(another space mapped between them); the cell runtime's `memcpy` of 64
bytes to 32, 33, 34 and 35 bytes below the boundary right after a
commit; and a reader on another core that keeps both of its windows
open, or one of them, and loads constants around the boundary while the
other cell commits 6,000 times, by loads whose register is also their
base or their index, with a sign extension, of 1, 4 and 8 bytes.

| `sv` | Stores across the boundary | `memcpy` across it | Loads across it under a commit's remap |
|---|---|---|---|
| before | right with both windows closed and with only the first closed, neighbours in IPA; with only the second closed, all three: the register at the second window's first byte, the first window's tail unwritten; apart in IPA, all three: the store's tail in the other space's block, or the register at the second window's first byte | 4 bytes differ at 33, 34 and 35 below | 17 wrong in one boot and 14 in another, each the bytes at the second window's start |
| after | as stored, the neighbours and the other space untouched, in all eight | 0 bytes differ | 0 wrong in six boots; 2,979 to 4,102 decoded loads run again a boot, up to 100 of them 8 bytes at the second window's first byte |

`apps/boundary` is the stores and the copies of that table as a test
that checks itself: ok on this change; on `main`'s `sv` 11 of its 14
cases are wrong and the space mapped between the two blocks is written.

The torn word of window-access-completed.md, on this change, its writer
and reader unchanged: nothing torn in five boots, 0 of 2.5e9 to 2.6e9
loads on the store path and 0 of 0.7e9 to 1.4e9 on the load path, two of
the boots with the pause before a cell's thread takes the lock after a
decoded load (2,000,000 turns), with 1,401 to 1,780 decoded loads and
5,559 to 6,002 decoded stores run again a boot, and no constant wrong at
any width. There is no access left in `sv` to pause in.

What to take from it: hello is where it was, since the doorbell is
completed by the host as before. A first store to a closed window by one
register costs 264 to 274 µs a block where it cost 188 to 197. Of the
difference 70 µs is not new work: it is the host's stage-2 fault that
maps the block again, which a store completed by `sv` left to the cell's
next access to the block (before, a second store brought the pair of
them to 263 to 265 µs, and a store the host did not decode, which always
ran again, cost 258 to 265). What is new is the entry that completes the
access, 13 µs, which under nested virtualization is the price of loading
and putting the vCPU once more; a cell that stores to a block once per
commit and never touches it again pays the 70 as well. A load that runs
again costs 22 µs, 62 register ioctls of 134 ns among it, once per
commit that remaps a window under a reader. `apps/writer` beside
`apps/race` is where it was. Not measured: the Pi, where the entry is
not nested.

A store that runs again can lose its window to the next commit before it
lands (docs/m3.md 4), which the review of this change found. A scratch
pair, not committed: one cell commits a space of one block 3,000 times
as fast as it can, with no store of its own, while another stores to a
word of it and times every store that left the cell; then the same with
a pair's store. Three boots each, the reviewer's two and one more.

| A store beside a cell that commits the space in a loop | Before | After |
|---|---|---|
| one register (decoded): stores that left the cell and landed, of 3,000 commits | 1,501 / 1,500 / 1,527 | 152 / 64 / 104 |
| the same, the mean time of such a store | 201 / 205 / 235 µs | 25,705 / 63,419 / 36,582 µs |
| the same, the longest | 14.3 / 16.6 / 8.9 ms | 189 / 494 / 211 ms |
| a pair (not decoded): the mean | 83,052 / 60,148 / 66,869 µs | 24,789 / 147,373 / 51,561 µs |
| the same, the longest | 349 / 276 / 490 ms | 402 / 567 / 557 ms |
| commits that found the block dirty, and pages they wrote | 4,460 and 1,550 / 4,476 and 1,565 (two boots) | 5,326 and 315 / 5,854 and 81 / 5,336 and 150 |
| `apps/share`, two cells, the last cell's wall, ms, three boots | 785 / 694 / 603 | 455 / 361 / 640 |
| `apps/share`, eight cells, the same | 1,657 / 1,374 / 2,425 | 1,672 / 1,433 / 2,970 |

A decoded store now waits as a store the host does not decode always
did: 17 to 72 commits found the block dirty for each that had a page to
write, where 3 did before, the rest empty revisions after an opening
that came to nothing. `apps/share` does not show it, with two cells or
eight (the third boot of each was slow on both).
