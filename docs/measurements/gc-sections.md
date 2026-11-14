# 2026-11-13, cell images linked with --gc-sections: their sizes, tests/hello and a cell that waits

Every image linked every object of the cell runtime whole, so that
`tests/hello` carried the key-value store, the tree, its sync, the
schema, the scene and the font, none of which it calls. The runtime and
the apps are now compiled with `-ffunction-sections -fdata-sections` and
linked with `--gc-sections` (Makefile, `CELL_FLAGS` and `APP_LD`): an
image holds what `_start` reaches. `sv` copies an image into the cell's
RAM at every start (sv/cell.c, `load_image`), so its size is pages the
host backs for each cell.

The images are main's at 4b3a6ff and this change's on it. The boots
were on the usual machine (README.md): the Garden image, Linux 7.3.3,
4 KiB host pages, 4 CPUs, 2,048 MiB, nested under
Virtualization.framework. They ran main's images at 2f0e4dc, three PRs
earlier, against this change's on that commit, turn and turn about under
one `sv`, since only the images change; this change's `tests/hello` and
`tests/cells` are the same bytes on 4b3a6ff. Other sessions' VMs ran on
the Mac, the load average 2.4 to 4 where it was read.

## The images

The size of the flat image, `_build/<path>.bin`, the bytes `sv` copies.

| image | main | gc-sections | dropped |
|---|---|---|---|
| `tests/hello` | 128,760 | 45,392 | 83,368 |
| `tests.hello`, the language, no roots | 133,112 | 49,728 | 83,384 |
| `tests.user`, the language, two persistent roots | 138,840 | 98,680 | 40,160 |
| `tests/kvsync` | 133,432 | 89,280 | 44,152 |
| `tests/cells` | 129,320 | 72,256 | 57,064 |
| `apps/init` | 164,320 | 111,432 | 52,888 |
| `apps/compositor` | 151,008 | 93,944 | 57,064 |
| `apps.compositor` | 304,496 | 247,416 | 57,080 |
| `apps/gpu` | 137,728 | 80,648 | 57,080 |
| the 104 images of a build | 15,301,774 | 9,110,822 | 6,190,952 |

Every image is smaller, by 36,064 to 83,384 bytes, 59,528 on average:
by the runtime's 83 KB where an image uses no store, by 36 to 44 KB
where it uses the store and the tree. Of the runtime's 124 KB of code
and constants, 32,860 bytes are the translation tables of cell/mmu.S,
which every image keeps whole; they are 72% of `tests/hello` now, the
rest its code, 12 KB with the 2 KiB alignment of the vectors, and its
strings. `tests.user` keeps `lib/schema.c` (17.5 KB), `lib/kv.c`
(11.6 KB), `lib/kvt.c` (6.7 KB) and `lib/sha256.c`, and none of
`lib/kvts.c`, `cell/scene.c` or `cell/font.c`.

Every function an image keeps has the instructions it had: its opcodes,
from `llvm-objdump`, are the same in all 104 images once lld's
relaxation of an `adrp` and an `add` to a `nop` and an `adr`, which it
makes where the target came within 1 MiB, is undone. The rest that
differs is addresses: a variable's by its own symbol, where it was its
object's section and an offset.

## tests/hello

Main's `tests/hello` image at 2f0e4dc, 124,512 bytes, and this
change's, 45,392, booted turn and turn about, three each, from the
share with `incognito=1`.

| | main | gc-sections |
|---|---|---|
| a synchronous round trip | 29.75, 30.88, 29.77 µs | 30.51, 30.31, 29.10 µs |
| a batched op | 31, 33, 31 ns | 33, 33, 31 ns |
| exits | 1,001,036 | 1,001,036 |

No difference beyond the spread of the boots: the ring's code is the
same instructions at other addresses.

## A cell that waits

Three trees of `tests/cells` with `cells=250`, main's image and this
change's booted turn and turn about, seven boots each in two sittings.
A cell that waits is the kernel's free memory at the 25th spawn less
that at the 225th, over 200, all in slots from the eighth on, where a
cell's RAM is on small pages, as docs/measurements/cell-ram-1g.md
counted it. Temporary code in `sv`, in both builds and in no commit,
printed the free memory at every 25th spawn: `sysinfo(2)`'s `freeram`,
and `MemAvailable` of /proc/meminfo, whose differences were the same to
the KiB in every boot of the second sitting, the only one that printed
both.

| | main | gc-sections |
|---|---|---|
| `tests/cells`'s image, main's at 2f0e4dc | 129,152 bytes, 32 pages | 72,256 bytes, 18 pages |
| a cell that waits, of the host's memory | 445 to 525 KiB, median 502 | 408 to 448 KiB, median 438 |

The image's 14 pages fewer are 56 KiB; the medians are 64 KiB apart and
the means 54 (490 and 436). A cell that waits holds about an eighth less
of the host's memory. Main's boots spread wider, two of seven at 445
and 449 KiB, one in each sitting; what moved those was not found.

A start, less surely. A leaf's spawn to its byte, which `tests/cells`
prints at three cells of each tree, was 1.9 to 4.8 ms in these boots
with main's image, one at 44 ms, median 3.02 of 53, and 1.8 to 5.5 ms
with this change's, median 2.71 of 49. The ranges overlap, and the
samples were not taken to compare starts. A cause would be the image's
pages: the cell's first touch of a page in a small-page slot is a
nested fault of about 29 µs (docs/measurements/cell-ram-small-pages.md),
and the code a start runs now lies in fewer pages, ten fewer being
0.3 ms; the pages a start touches were not counted.
