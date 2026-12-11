# 2026-12-10, multiline fields, time to the first rows

Setting 65,520 bytes in 819 paragraphs took 32 ms to lay out before
slicing. For an 80-unit viewport at the top, binding the field and
laying out the first view now took 358–377 µs. That includes finding
all the line feeds, shaping seven paragraphs (553 text bytes), wrapping
the visible rows and overscan, and estimating the height of the rest.
It excludes drawing the rows. Sixteen later frames finished the layout.

Three alternating pairs of incognito boots on the M1 Max
(MacBookPro18,4, 10 CPUs, 32 GiB, macOS 27.0 build 26A428, 16 KiB
pages). Linux 7.3.3, 4 KiB pages, four vCPUs, 2 GiB, EL0 cells, no
nesting. The full-layout binary is the one used for the [T1
baseline](ui-text.md). Both ran on the same image, built from
`a5c6531c` with the kit change. Before each boot the machine had at
least two seconds at 85% idle, with no other VM, build, compiler or
headless Chrome. At the six gates the observed idle was 95.49–97.70%,
the one-minute load 1.81–1.99 and the time since the last input
699,574–699,591 seconds.

| Round | Before, full layout (ms) | After, first view (µs) | After, full-layout check (µs) | Deferred frames |
|---|---:|---:|---:|---:|
| 1 | 32 | 367 | 31,624 | 16 |
| 2 | 32 | 377 | 31,636 | 16 |
| 3 | 32 | 358 | 31,628 | 16 |

`tests.uiedit.costs` uses the [field timing workload](ui-fields.md#a-key-in-the-engine)
at a width of 400 units, with 79 text bytes and one line feed per
paragraph. It checks the first view against synchronous layout, then
checks all 1,639 row boundaries after the queue empties. The earlier
field entry used a busy M5 Max. The comparison above uses only the M1
runs from this sitting.

A letter still took 39 µs in the last paragraph and 65 µs in the
middle one in the sliced builds. Joining all the bytes into one
paragraph still cost 32 ms for a key. A paragraph is the smallest unit
of layout work. An ambiguous boundary at the 4,096-row cap can also
require synchronous layout to find where the final row starts. A fifth
visible multiline field shares the scratch table and wraps synchronously.

For the pixel comparison, build a second `sys.ui_gallery.main` from a
scratch copy of the same sources with `startrows` calling `wraps t` for
every field. Give its binary (named `ui_gallery.g.bin`) to
`python3 tests/ui-gallery.py --whole-layout PATH`. The script fills the
64 KiB note, compares its first populated frame with the frame at rest,
and compares the resting pixels across the two builds.
