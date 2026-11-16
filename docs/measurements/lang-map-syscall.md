# 2026-11-16, the language's map a call to sv every time and the compositor keeping its views: tests/scenebench beside apps.compositor, and tests.mapbench

Before this change, a `map` in the language looked a handle up in lang's
table of the views it had mapped (`g_maps`, docs/measurements/lang-map-cache.md),
and the compositor took a client's ring out of its table and mapped it at
every present, the tree object at every frame and a resource's object
twice, each found in that table. After it, `map` asks `sv` every time,
and the compositor maps each object once, where it arrives, and keeps the
view with its handle in a record (docs/lang.md 2, "Binding and
references", `in`). The usual machine (docs/measurements/README.md):
Apple M5 Max, macOS 27.2, the Garden image (Linux 7.3.3, 4 KiB host
pages) under Virtualization.framework with nested virtualization,
4 CPUs and 2,048 MiB, the memory display, every boot `incognito=1`.
`tests/hello` in the same sitting: 29,635 ns per synchronous round trip,
32 ns per batched op. Load averages 4.3 to 4.8 throughout.

## The compositor beside `tests/scenebench`

`./run.sh incognito=1 compositor=0 gpu=2 <compositor> _build/tests/scenebench.bin _build/apps/gpu.bin`,
main's compositor (65994f3, `_build/apps/compositor.g.bin` built from its
C, which main's compiler and this one emit byte for byte the same) and
this change's, booted turn and turn about, six boots each, from images
frozen aside. Each cell is the range of the six boots' means, in µs;
the exits are `sv`'s count at each cell's exit.

| | main, with the table | this change, views kept |
|---|---|---|
| an empty frame, composite | 2,685 to 3,403 | 2,621 to 3,534 |
| 100 rects, composite | 2,674 to 3,548 | 1,904 to 3,961 |
| 1,000 rects, composite | 2,393 to 4,378 | 2,438 to 3,875 |
| a full-tile image, composite | 2,290 to 3,042 | 2,281 to 3,085 |
| 50 lines of 48 glyphs, composite | 2,814 to 4,137 | 3,135 to 4,145 |
| every composite of the run, the compositor's mean | 2,680 to 3,725 | 2,655 to 3,662 |
| its turns after a vblank, mean | 746 to 891 | 813 to 882 |
| a present to its frame shown, by scene | 15,330 to 16,568 | 15,294 to 16,629 |
| the compositor's exits | 1,544 in every boot | 1,544 in every boot |
| scenebench's exits | 441 in every boot | 441 in every boot |
| the `gpu` cell's exits | 1,104 to 1,153 | 1,104 to 1,156 |

Nothing moved: the two ranges overlap in every row, and the exits are
the same to the one. The table answered every map but the first of each
object without a call, and the kept views do the same with no call at
all, so the compositor makes as many calls as it did. A composite here
is the offscreen path's, drawn by the GPU into a texture read back to
the Display's frame buffer, whose cost hides the scene's (docs/m7.md 7),
and a present waits for the memory display's next 60 Hz frame. The
image is 4,680 bytes smaller, 427,656 against 432,336, and the 256
entries of 24 bytes `g_maps` held, 6,144 bytes of `.bss`, are gone with
it.

## A map, `tests.mapbench`

For each size, the first map of a new handle, then 10,000 maps of the
same handle, timed with the counter; three boots, this change's build.

| Object | the first map | a map again |
|---|---|---|
| 4 KiB | 47.1 to 63.8 µs | 30.06 to 30.35 µs |
| 64 KiB | 45.4 to 54.0 µs | 31.70 to 32.06 µs |
| 1 MiB, a client's ring | 75.7 to 82.9 µs | 61.63 to 62.30 µs |
| 4 MiB | 167.9 to 181.3 µs | 152.44 to 155.56 µs |
| `sv`'s count of the cell's exits | 40,022 in every boot | |

A map again is a call to `sv` again, as it was before the table
existed (docs/measurements/lang-map-cache.md has 29.8 to 30.0 µs for a
page and 152.4 to 152.5 for 4 MiB then): a doorbell, and the runtime
writing every page's descriptor with a TLB invalidation a page. This is
what a program that maps an object again pays at each use, and why the
compositor keeps its views: a client's ring is the 1 MiB row at every
present. The tree object, 20 MiB, is past the sizes timed here.

Not measured: the compositor on the window's surface, where nothing
here changes what a frame does; a Raspberry Pi 5.
