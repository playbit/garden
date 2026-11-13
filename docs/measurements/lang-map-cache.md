# 2026-11-13, the language's map of a handle mapped before, from the program's table: tests.mapbench and tests/scenebench beside the compositor's twin

A `map` in the language was a `MEM_MAP` every time: a doorbell, `sv`'s
answer with the address it gave the handle before, and the runtime
writing every page's descriptor again with a TLB invalidation a page
(cell/mmu_window.c). The compositor's twin, `apps.compositor`, maps a
client's ring at every present and a resource's object at every image
and text node it draws. Now the program keeps each view it got in a
table indexed by the handle's slot and keyed by the whole handle
(lang/cstack.c `need_map`), and a map again is a lookup. The usual
machine: Apple M5 Max, macOS 27.2, the Garden image (Linux 7.3.3, 4 KiB
host pages) under Virtualization.framework with nested virtualization,
4 CPUs and 2,048 MiB, the memory display, every boot `incognito=1`. On
`claude/m7-b0-twin` (the twin, rsms/garden#158) at 42ede52, its head
before it was rebased onto main with #151, #153 and #156, before and
after the change, the two builds booted turn and turn about in one
sitting. `tests/hello` in the same sitting: 31,615 ns per synchronous
round trip. The Mac carried other sessions' work, load averages 3 to 5.

## A map, `tests.mapbench`

For each size, the first map of a new handle, then 10,000 maps of the
same handle, timed with the counter; three boots of each build in
turn.

| Object | first map, before | again, before | first map, after | again, after |
|---|---|---|---|---|
| 4 KiB | 45.4 to 58.5 µs | 29.8 to 30.0 µs | 46.3 to 51.2 µs | 0.54 to 0.65 ns |
| 64 KiB | 45.7 to 47.0 µs | 31.7 to 31.8 µs | 43.5 to 43.9 µs | 0.43 ns |
| 1 MiB, a client's ring | 74.9 to 75.9 µs | 61.7 to 61.8 µs | 72.2 to 73.4 µs | 0.43 ns |
| 4 MiB, the compositor's tree | 166 to 179 µs | 152.4 to 152.5 µs | 161.3 to 161.5 µs | 0.43 ns |
| `sv`'s count of the cell's exits | 40,029 | | 28 | |

A map again of one page cost one synchronous round trip, and each MiB
more about 30 µs, 120 ns a page: the descriptor's store and a `TLBI
VAAE1IS`, broadcast, under nested virtualization. After, it is a load
and a compare, under a nanosecond in this loop. The first map of a
handle is the same call it was. The program's table
is 256 entries of 24 bytes, `SYS_CAP_SLOTS`, in `.bss`; `g_map` is 196
bytes of code, and the twin's image grew by 32 bytes.

## The twin beside `tests/scenebench`

`./run.sh incognito=1 compositor=0 <compositor> _build/tests/scenebench.bin`,
the twin before, the twin after and the C compositor in turn, six
rounds. In rounds 1, 2 and 6 the Mac was busy enough to double the C
compositor's own 100 rects (311 and 627 µs against 128 to 137), so the
table is rounds 3 to 5. Each cell is the range of scenebench's mean
composite over the three boots, in µs.

| Scene | twin before | twin after | C |
|---|---|---|---|
| an empty frame | 286 to 294 | 290 to 302 | 306 to 318 |
| 100 rects | 449 to 572 | 448 to 487 | 128 to 137 |
| 1,000 rects | 3,488 to 4,031 | 3,629 to 3,646 | 559 to 600 |
| a full-tile image | 2,465 to 2,522 | 2,255 to 2,324 | 852 to 1,187 |
| 50 lines of 48 glyphs | 2,224 to 2,343 | 430 to 443 | 274 to 438 |
| the compositor's composites over the run, mean | 1,782 to 1,944 | 1,410 to 1,435 | 439 to 536 |
| the compositor's exits over the run | 1,663 | 543 | 623 |

Each text node maps the font's object, so 50 lines were 50
maps a frame, 1.5 ms by the table above; the composite lost 1.8 to
1.9 ms, the rest likely the TLB misses of the drawing after each map's
invalidations, which was not measured apart. The twin's text is now 1.6
times the C one's. A full-tile image maps its 4,000 KiB object once a
frame, and lost 140 to 240 µs, the 152 of the 4 MiB row and the same
rest. Rects map nothing in a composite and did not move. The ring's map
at a present is outside the composite's time; it was the 1 MiB row's
62 µs a present, and with the maps of the text and image frames it is
the 1,120 exits the twin no longer makes. What remains
between the twin and the C one in a composite is its pixels, a byte at
a time through a checked view (rsms/garden#158), which B2 replaces with
the GPU's.

Not measured: the time a present takes beside a busy client, where
the ring's map was; a Raspberry Pi 5.
