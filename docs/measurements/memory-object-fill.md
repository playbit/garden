# 2026-11-10, apps/bench runs again, and what a Memory object costs to fill

`apps/bench` (docs/m2.md 7) stopped at "a Memory object of the whole
pool" since lang B2 (`9e51515`), where `cell_image_load` began to take
every cell's image from the pool: a cell's own image is in the pool
before the cell runs, so `MEM_CREATE` of `SYS_MEMORY_POOL_SIZE` is
`SYS_E_FULL` for every cell (`object_create_memory`, `sv/cap.c`),
whatever the pool's size. The app now asks for the 64 MiB it fills.
Nothing in `sv` or the runtime changed. Apple M5 Max, macOS 27.2, the
Garden image (Linux 7.3.3) under Virtualization.framework with nested
virtualization, a 4 KiB host page, `thp_anon=2M:always`, four CPUs,
every boot on a clone of the store (`incognito=1`). Six runs on `main`
at `ff60cee` with the app's change; the column beside them is the last
whole run of the app, K5 steps 2 to 4 (k5-steps-2-4-page-revisions.md,
"After"), and K5 step 1 where that has no row.

| `apps/bench`, µs | K5, the last rows | six runs, lowest to highest |
|---|---|---|
| a flush alone, the table changed | 12,285 | 11,073 to 12,703 |
| fill 64 MiB, a Memory object | 38,283 to 39,255 (the table of 16k-pages.md, 4 KiB columns) | 433,946 to 438,137 |
| `SPACE_MAP` of 32 blocks without revisions | 22,472 | 20,259 to 48,768 |
| fill 64 MiB, a space | 43,849 to 68,336 | 42,905 to 67,321 |
| `COMMIT` of 32 blocks without `SYNC` | 50,356 and 51,177 | 46,191 to 53,863 |
| first store to each of 32 blocks after a commit | 10,479 to 11,234 | 9,477 to 12,928, and 32,255 in the first run |
| `COMMIT` of 32 blocks with `SYNC` | 69,060 and 73,601 | 62,076 to 72,681 |
| `COMMIT` of 1 block without `SYNC` | 388 to 422 | 417 to 502 |
| `COMMIT` of 1 block with `SYNC` | 10,815 (step 1) | 9,244 to 9,830 |
| fill 512 MiB, a space | 246,223 (step 1, before the shadows) | 341,048 to 358,209 |
| `COMMIT` of 256 blocks with `SYNC` | 443,038 to 513,586 | 490,513 to 506,360 |
| `SPACE_MAP` of 32 blocks, read and hashed | 41,105 to 50,760 | 28,241 to 70,192 |
| `SPACE_MAP` of 256 blocks, read and hashed | 410,729 to 560,193 | 491,758 to 553,962 |
| the cell's wall, ms | | 2,373 to 2,412 |

One number moved, and not by the app's change: the fill of 64 MiB
through a Memory object takes 434 to 438 ms where it took 38, which is
the number from before huge pages (438 to 459 ms,
m2-step-8-huge-pages.md): one stage-2 fault per 4 KiB page, 16,384 of
them at about 27 µs. KVM maps a 2 MiB stage-2 block only where the
memslot's host address and its IPA agree modulo 2 MiB. The object's IPA
is the window's start, `0x80000000`, and its host address was the pool's
start, which `vm_alloc_host` aligns to 2 MiB, while the app had the
whole pool. Now the image is in front of it: `apps/bench`'s 108,080
bytes take two units of 64 KiB, and the object is at the pool's start
plus 128 KiB. The check, a scratch build not committed: the same app
with a Memory object of 2 MiB less 128 KiB created first and never
mapped, so that the 64 MiB object starts 2 MiB into the pool: 38,785 and
37,157 µs, two runs.

What to take from it: since lang B2 no Memory object a cell maps is
backed by stage-2 blocks unless its place in the pool and its place in
the window happen to agree modulo 2 MiB. Before it the first object of
a run did, which is what `apps/bench` measured, and a later one only by
the same chance. A cell's first touch of such an object costs a
nested fault per 4 KiB page, 6.8 ms a MiB here: a compositor's client
image, a scene ring, an image loaded through the gateway. `sv` choosing
an object's place in the pool and in the window so that the two agree
is a change of its own, not made here. The space's rows are where K5
left them; the fill of 512 MiB has no row after the shadows to compare
with, and is in proportion to the fill of 64 MiB. `apps/hello` on the
same build: 33,534 ns per synchronous round trip, 37 ns per batched op,
one run; the doorbell path is untouched by this change.
