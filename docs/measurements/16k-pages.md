# 2026-11-09, 16 KiB pages: the host page, the storage page and the block

An exploration of what "16 KiB blocks and pages" can mean and what each
meaning costs, on the branch `claude/block-page-size-optimization-1958c8`
(its write-up, docs/pages.md, is in that branch's history at 53e9c85 and
not on main; the prototype is its commit 3e41fc7). Apple M5 Max, macOS
27.2, `_build/vzrun` with nested virtualization, 4 vCPUs, 2 GiB; Linux
7.3.3 from linux/garden.config, `thp_anon=2M:always`; a fresh sparse
store image per column, the suite run in this order on it: `apps/hello`,
`apps/bench` twice, `apps/counter` twice, `apps/kvbench`, `apps/board`
twice, `apps/grow.g`, `apps/stack`, `apps/space` twice, `apps/race` with
`apps/writer` then alone, `snapshot=0 apps/counter` twice, `apps/kvt`,
`apps/memory`. Two values are the two runs. The columns:

- **4 KiB, today**: commit 6520185, unchanged.
- **4 KiB, format**: store format version 2 (docs/store.md: a revision is
  a map of 128 pages of 16 KiB) with every page of a dirty block still
  written, the first change on the branch.
- **4 KiB, prototype**: the branch: format version 2, dirt per 16 KiB
  page from the host's dirty log on open windows, the log read after the
  window's memslot is moved to `SYS_SPACE_PARK_IPA`.
- **16 KiB, today** and **16 KiB, prototype**: the same two binaries on
  the kernel with `CONFIG_ARM64_16K_PAGES=y` in place of
  `CONFIG_ARM64_4K_PAGES=y`, nothing else changed.

| measurement | 4 KiB, today | 4 KiB, format | 4 KiB, prototype | 16 KiB, today | 16 KiB, prototype |
|---|---|---|---|---|---|
| `apps/hello`, sync ns per round trip; batched ns per op | 30,307; 33 | 30,779; 33 | 30,080; 34 | 30,481; 33 | 29,648; 32 |
| `apps/bench`, a flush alone, the table changed, µs | 11,194 / 11,608 | 10,863 / 12,178 | 11,691 / 12,263 | 9,370 / 10,138 | 8,070 / 9,876 |
| fill 64 MiB, a Memory object, µs | 38,450 / 38,283 | 38,331 / 38,303 | 39,255 / 38,655 | 145,637 / 143,394 | 138,803 / 137,196 |
| `SPACE_MAP` of 32 blocks without revisions, µs | 32,857 / 36,690 | 38,139 / 36,741 | 37,667 / 33,404 | 37,647 / 20,787 | 20,561 / 37,518 |
| fill 64 MiB, a space, windows closed, µs | 28,060 / 27,735 | 25,296 / 28,115 | 460,981 / 454,919 | 134,650 / 133,708 | 131,653 / 128,728 |
| `COMMIT` of 32 blocks without `SYNC`, µs | 49,144 / 49,564 | 46,650 / 50,807 | 126,972 / 127,330 | 72,144 / 71,532 | 68,783 / 80,318 |
| its event, the flush, µs | 17,509 / 18,308 | 20,726 / 19,531 | 23,496 / 19,406 | 18,042 / 22,369 | 23,643 / 21,648 |
| first store to each of 32 blocks after a commit, µs | 8,831 / 8,927 | 6,392 / 9,069 | 10,357 / 10,299 | 6,377 / 6,251 | 8,177 / 7,790 |
| `COMMIT` of 32 blocks with `SYNC`, µs | 64,891 / 68,273 | 70,086 / 70,680 | 150,199 / 149,763 | 92,751 / 91,955 | 95,500 / 90,861 |
| `COMMIT` of 1 block without `SYNC`, µs | 1,622 / 1,602 | 1,744 / 1,800 | 581 / 534 | 1,626 / 1,643 | 550 / 483 |
| `COMMIT` of 1 block with `SYNC`, µs | 10,361 / 10,502 | 10,404 / 10,511 | 8,295 / 8,519 | 10,456 / 10,483 | 8,536 / 8,785 |
| fill 512 MiB, a space, µs | 228,483 / 207,951 | 241,878 / 246,691 | 3,701,009 / 3,665,902 | 1,058,290 / 1,068,673 | 1,053,982 / 1,037,304 |
| `COMMIT` of 256 blocks with `SYNC`, µs | 443,722 / 439,059 | 423,529 / 459,275 | 1,077,933 / 1,077,351 | 583,039 / 611,779 | 602,201 / 559,717 |
| `SPACE_MAP` of 32 blocks, read and hashed, µs | 51,761 / 53,425 | 57,481 / 57,209 | 79,236 / 41,320 | 55,807 / 67,595 | 40,367 / 40,703 |
| `SPACE_MAP` of 256 blocks, read and hashed, µs | 539,783 / 561,627 | 552,036 / 559,315 | 495,973 / 490,676 | 505,847 / 486,066 | 602,068 / 589,645 |
| the pages the two 1-block commits wrote | a revision of 2 MiB each | 128 and a map, each | 1 and a map, each | a revision of 2 MiB each | 1 and a map, each |
| `apps/bench`, wall, ms | 1,822 / 1,863 | 1,855 / 1,915 | 6,985 / 6,914 | 3,188 / 3,211 | 3,216 / 3,122 |
| `apps/counter`, a boot, wall, ms | 17 / 19 | 15 / 19 | 13 / 17 | 19 / 23 | 16 / 18 |
| `apps/kvbench`, 10,000 small entries put and `kv_commit`, µs | 1,784 | 1,912 | 9,494 | 3,646 | 3,728 |
| one small put and `kv_commit`, ns | 401,875 | 391,333 | 736,208 | 482,041 | 615,416 |
| `cell_commit` after one small transaction, without `SYNC`, µs | 1,624 | 1,654 | 878 | 1,692 | 607 |
| the same with `SYNC`, ms | 10 | 11 | 9 | 10 | 8 |
| 1,000 small transactions, each one put and `kv_commit`, µs | 10,241 | 10,021 | 99,778 | 42,101 | 46,722 |
| `cell_commit` after the 1,000, with `SYNC`, ms | 20 | 21 | 39 | 29 | 26 |
| `kv_get` of a present key, ns | 166 | 166 | 166 | 166 | 166 |
| a scan of 11,002 entries, µs | 461 | 445 | 506 | 865 | 861 |
| 100 MiB of 4,080-byte values put and `kv_commit`, ms | 85 | 86 | 971 | 279 | 316 |
| the big load's `cell_commit` with `SYNC`, ms | 108 | 105 | 271 | 142 | 137 |
| half of them deleted and `kv_commit`, ms | 15 | 15 | 22 | 24 | 24 |
| `kv_compact`, ms | 62 | 62 | 423 | 318 | 496 |
| the compaction's `cell_commit` with `SYNC`, ms | 57 | 59 | 146 | 82 | 78 |
| `cell_space_open` and `cell_kv_open` of the store, ms | 149 | 127 | 185 | 122 | 127 |
| `kv_verify`, ms | 16 | 17 | 17 | 102 | 105 |
| `apps/board`, one boot, wall, ms | 132 / 138 | 131 / 147 | 639 / 652 | 255 / 263 | 297 / 279 |
| `apps/grow.g`, 1 MiB of pushes on fresh RAM, ns each | 1.38 | 1.40 | 1.33 | 2.89 | 3.23 |
| `apps/stack`, fresh RAM, the host's faults too, ns per 4 KiB page | 2,317 | 2,406 | 2,329 | 8,637 | 9,850 |
| `apps/stack`, the page-in alone, ns per page | 133 | 363 | 153 | 150 | 173 |
| `apps/space`, `COMMIT` with `SYNC`, 3 blocks and the flush, µs | 15,701 | 17,039 | 20,094 | 16,025 | 18,309 |
| `apps/space`, `COMMIT` of 2 blocks without `SYNC`, µs | 2,921 / 3,202 | 3,298 / 3,372 | 781 / 938 | 3,019 / 3,231 | 547 / 756 |
| `apps/race`, 20 commits with `SYNC` under the writer, ms | 8 to 75 | 20 to 77 | 13 to 19 | 9 to 34 | 12 to 51 |
| the writer's rounds per second meanwhile | 54 | 51 | 69 | 79 | 79 |
| `apps/race` alone, the check | 32 verify, 32 hold one round | 32, 32 | 32, 31 | 32, 32 | 32, 32 |
| the snapshot of 32 RAM blocks at exit, ms | 57 / 58 | 58 / 61 | 88 / 64 | 58 / 58 | 61 / 59 |
| `apps/kvt`, wall, ms | 30 | 31 | 33 | 37 | 34 |

Two runs of `apps/bench` with transparent huge pages off
(`thp_anon=2M:never`), today's `sv`, one per kernel, so that a page is
measured against a page: fill 64 MiB through a Memory object 472,314 µs
on the 4 KiB kernel and 146,470 on the 16 KiB; through a space 522,285
and 135,948; 512 MiB through a space 3,694,644 and 1,110,230; the first
store to each of 32 blocks 7,476 and 6,559; `COMMIT` of 1 block without
`SYNC` 1,673 and 1,680. The 4 KiB column above is the 2 MiB huge page,
not the 4 KiB page.

Two more runs on the 16 KiB kernel with today's `sv` changed in one
line, `vm_alloc_host` aligning every host allocation to 32 MiB, and
`thp_anon=32M:always`: fill 64 MiB through a Memory object 42,456 µs
(145,637 above), through a space 141,358 µs (unchanged); `apps/grow.g`
1.35 ns a push on fresh RAM; `apps/stack` 1,183 ns per fresh page;
`apps/kvbench` unchanged (its pages are in a space). The 16 KiB host
backs RAM and Memory objects with 32 MiB stage-2 blocks then, and never
a 2 MiB window.

The kernel at 16 KiB pages with huge pages off and nothing else changed,
against main in parentheses: fill 64 MiB through a space 134 to 139 ms
(28 to 30); `COMMIT` of 1 block without `SYNC` 1.5 to 2.2 ms (1.6), of
32 blocks 72 to 75 ms (49 to 50); `apps/board`, one boot, 269 to 275 ms
(136 to 174); the compositor's first composite into a buffer 9.3 ms
(about 3); `apps/hello`'s sync round trip 30.5 µs (30.9).

What the numbers say: the small commit is three times cheaper (1.6 ms
to 0.5 ms), the format alone costs 0.15 ms on a whole-block commit and
nothing on reads, and the host's dirty log costs a stage-2 fault per
host page of every open window, which on the 4 KiB host makes a fill
sixteen times slower and on the 16 KiB host nothing more than that host
already costs. What the mechanisms allow, read from Linux 7.3.3 and the
cell's ID registers: a VM has 32,767 memslots, so a memslot per block
cannot be 16 KiB; KVM maps a stage-2 huge page only at the host's PMD
size, 2 MiB on a 4 KiB kernel and 32 MiB on a 16 KiB one, so a 16 KiB
host page-maps every 2 MiB window; the dirty log forces page mappings,
and `KVM_GET_DIRTY_LOG` re-protects the pages it reports, so a log read
before a memslot delete loses pages another core writes in between (the
prototype moves the memslot first); a stage-2 fault costs about 30 µs
under the nested host whatever its size, the cell's own page-in 130 to
150 ns; a cell sees `ID_AA64MMFR1_EL1.HAFDBS` = 0 and `TGran16` = 1. The
`apps/stack` page-in of 363 ns in the format column is one slow run of
a path the store does not touch; the 32-block `SPACE_MAP` of 79 ms in
the prototype column was not repeated. The `apps/race` verifier's 31 is
the block the last commit caught mid-fill, as docs/m3.md 6 describes.
