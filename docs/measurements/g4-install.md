# 2026-12-14, G4 offline catalog and independent start

On three cold boots the first cell uploaded each staged executable once.
The catalog and independent start held **one root Memory object**. Eight
refused starts on each boot left the first cell's capability count and
share charge unchanged.

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages.
Virtualization.framework with four vCPUs, 2 GiB RAM and no nesting.
Linux 7.3.3, 4 KiB guest pages, EL0 cells. Base `8a053ffb`.
The inline G test first cell, including the probes, used 96,772 bytes of
the 1 MiB region.

Run `python3 tests/bootstrap.py` after `gmake`. It stages one source
closure on a disposable 512 MiB disk and boots trial with networking
and the build port off. The three runs gave the same counts and sizes.

| Staged image | Bytes written to Memory | Memory bytes retained by the catalog |
|---|---:|---:|
| C content leaf (Source) | 948,064 | 0 |
| G child | 64,748 | 65,536 |
| G root | 73,948 | 77,824 |
| Total | 1,086,760 | 143,360 |

The [test-only wrapper](../../tests/fixtures/bootstrap/copies.c) records
successful writes through `cell_mem_copy`, grouping chunks at each offset
zero. This measures uploads of executable bytes, including any extra copy
through init's `object_copy` path. It excludes hashing, copying into the
call buffer, and the cell's private RAM. The G path released the C leaf
after checking it. The public font came from the existing system catalog.

The [test first cell](../../tests/fixtures/bootstrap/first.g) sampled
`INSTANCE_INSPECT` before and after installing the closure. The table
uses the cache reader's 4 KiB page rounding. Bedrock charges the two
allocations in 64 KiB mapping units, 196,608 bytes together. The observed
increase in the first cell's share was 197,490 bytes including the object
entries. The C upload was temporary and outside that retained total.

After publication the first cell held one image handle with READ and
DUPLICATE. Its object had two holds, the handle and the catalog.
After eight refusals with a one-byte budget the same object still had
two. With a 64 MiB budget, while the root waited for its first message,
the object had three holds. The first cell dropped its handle before
letting the root read the font and spawn the child. This measures the
fixed offline closure. Managed init still keeps its own eviction pool.
