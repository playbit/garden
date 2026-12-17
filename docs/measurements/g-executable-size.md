# 2026-12-17, G4 and A9, executable size

The [desktop staging test](../../tests/desktop-start.py) needs the guest
compiler to build a replacement Home that fits a published program slot.
On `23b82c8a` (#389), all seven guest compiler and linker pairs completed
successfully. Init refused the closure. Its [limit](../../cell/sys.h) is
one 2,097,152-byte block per program. The test adds key handling, faults
and persistent state to the real desktop and starts `sys.home.session`.
Even the unmodified session was over budget.

**Favor size in generated coroutine state machines.** A suspending call
is expanded into its caller so execution can return to the scheduler
and resume in the same switch. This makes a few functions very large.
In the fixture, `co_own` alone went from 664,000 to 438,156 bytes,
`co_desktop` from 201,168 to 146,368. The [emitter](../../lang/cco.c)
marks these functions with Clang's `minsize` at their declarations.
Ordinary functions keep the SDK's usual optimization. The guest and
host no longer have to identify a particular program by name.

## What fits

Apple M5 Max, Mac17,7, macOS 27.2, 16 KiB host pages. Garden Linux
7.3.3, EL0, 4 KiB pages, 2 GiB, four vCPUs, no nesting. The first table
uses development Clang and LLD 23.1.5. Each number counts the flat binary
including its startup code, immutable tables and program trailer.
Only the generated C translation unit varies. Identical cell objects,
link script and section GC throughout. The old build used `-O2` except
that it also marked **every** function in `sys.home.main` with
`minsize`. In these 13 cases that whole-unit attribute at `-O2` and
`-Oz` gave byte-identical results. Other inputs or
toolchains may differ.

| Program | Old build | Plain -O2 | -Os | -Oz | Coroutine only |
|---|---:|---:|---:|---:|---:|
| Desktop fixture | 2,148,892 | 2,148,892 | 1,859,684 | 1,458,148 | 1,860,364 |
| Home session | 2,137,484 | 2,137,484 | 1,848,300 | 1,449,900 | 1,849,908 |
| Home main | 1,453,212 | 2,142,732 | 1,852,964 | 1,453,212 | 1,857,436 |
| Sketch | 441,116 | 441,116 | 411,572 | 370,052 | 426,988 |
| Filesystem | 1,199,500 | 1,199,500 | 1,061,028 | 859,300 | 975,596 |
| Gateway | 517,652 | 517,652 | 500,604 | 382,596 | 399,196 |
| Compositor | 1,022,900 | 1,022,900 | 890,500 | 753,404 | 837,324 |
| Hello (G) | 62,126 | 62,126 | 58,388 | 56,940 | 61,822 |
| Text | 163,300 | 163,300 | 150,588 | 142,068 | 160,932 |
| UI canvas | 347,908 | 347,908 | 312,084 | 264,044 | 341,132 |
| Slice bench | 67,234 | 67,234 | 62,410 | 60,754 | 67,106 |
| QUIC bench | 224,428 | 224,428 | 187,796 | 172,836 | 224,428 |
| Network bench | 93,452 | 93,452 | 82,332 | 79,564 | 93,452 |

Home main grows 404,224 bytes compared with its special build. It still
fits with 239,716 bytes to spare. Treat main and session as alternative
roots. Adding both overstates the cost of either desktop.

## Where the bytes went

The fixture's link map separates the following byte counts. Alignment
inside the output sections is already included in their sizes.

| Section or bound | Old | Coroutine only |
|---|---:|---:|
| .text including entry and header | 1,902,484 | 1,613,572 |
| .rodata | 245,845 | 246,229 |
| .data, initialized writable state | 8 | 8 |
| .assets, blob references | 400 | 400 |
| .program | 140 | 140 |
| Gaps between those sections | 15 | 15 |
| .bss, zero-filled, absent from file | 106,738,464 | 106,738,336 |
| Complete 4 KiB pages through .rodata | 524 | 454 |

The [linker](../../cell/cell.ld) counts only the prefix through
`.rodata` for sharing. The remaining partial page, writable state and
trailers go into private RAM. Neither BSS nor the blob payloads consume
slot bytes. The fixture still asks for 53 initial 2 MiB blocks. Gateway
goes from 23 to 22. Compositor goes from 46 to 47 because the new code
keeps [the 1 MiB placement buffer](../../src/std/ui/latin.g) that plain
`-O2` eliminated. These are reservations. A flat binary or a BSS extent
cannot tell us which pages became resident.

* **Reachability.** [Session](../../src/sys/home.g) takes the local path
  into both `sys.desktop.own` and Home's UI. The display implementation
  is required. Removing the fixture's separate seed function left the
  emitted C identical. Five calls from `sys.home.data` really can reach
  the sample browser. Replacing the five sample operations with empty
  bodies on a copy reduced the old fixture to 2,128,980 bytes. That
  loses isolated Home behavior and still fails.
* **Duplication.** Of 963 nonempty named text input sections in the old
  fixture only 96 bytes repeated exactly after linking. Relinking the
  same objects with LLD `--icf=all` saved 464 bytes. That diagnostic can
  change address identity. The larger repetition is within functions.
  There were 13,275 uses of `G_FAIL` in the generated C, including 262
  copies of the same `tell` conversion check. Some disappear under
  optimization. Moving the write and trap into a single cold, non-inlined
  helper gave 2,022,884 bytes, only 74,268 bytes spare, with a different
  trap site. Marking only the write routine cold and non-inlined gave
  2,156,084 bytes.
* **Alignment.** Subtracting all mapped input section lengths from the
  flat length leaves 383 bytes before and 378 after, including the
  inter-section gaps above. Padding before BSS isn't in the file.
  The [earlier page census](executable-pages.md) found zero duplicate
  resident pages across 16 different programs. Even perfect physical
  sharing would leave each program's staging length unchanged.

## Repeat the sharing check

The [same census](executable-pages.md#reproduce) on this build also
found **zero duplicate pages across 16 different programs**. In three
mixed boots all 2,161 immutable backing pages were resident, and 1,879
were present in task page tables. Two starts of the same Sketch shared
one 104-page prefix and had 96 common pages present. Three different
Sketch revisions could save at most 50 pages, 42 present in task page
tables. Grouping constants still produced 40 duplicate data pages on
the mixed desktop. These are fresh results for the new binaries. The
earlier study used a different source revision as well as different
compiler settings.

## Workload cost

Six fresh incognito boots per build and benchmark, with all six orders
of old, whole-unit `minsize` and coroutine-only. Medians with min–max.
Concurrent work on the Mac affected timings. Small differences inside
these ranges are inconclusive. Identical linked bytes in the two network
tests provide a stronger check than timing them.

| In-cell measure | Old | Whole unit | Coroutine only |
|---|---:|---:|---:|
| Protected QUIC, 8 MiB, batch 1, ms | 117.8 (101–122) | 201.9 (173–210) | 119.1 (104–124) |
| Same, batch 8, ms | 107.7 (92–113) | 184.0 (161–192) | 107.3 (94–112) |
| AES-CTR, 128 × 4,000 bytes, µs | 372.5 (357–427) | 594.5 (570–689) | 356.5 (338–384) |
| Copy 10,000 long-name records, µs | 79.6 (72–82) | 111.1 (109–113) | 78.4 (67–83) |
| Shape 64 KiB of marks, ms | 18 (13–20) | 28.5 (24–31) | 18.5 (16–19) |
| 1,000 canvas marks, new data, µs | 131 (126–139) | 265 (253–270) | 131.5 (124–170) |
| 1,000 elements, new data, µs | 3,892.5 (3,569–4,088) | 4,992.5 (4,439–5,690) | 3,889 (3,531–4,202) |

Rendering has a cost even with the narrower rule. In six alternating
pairs with each build's GPU cell, [scene_list](../../src/tests/scene_list.g)
placed and submitted 1,000 boxes from one canvas in 142 µs (137–174)
before and 157.5 (153–164) after. As separate nodes, 177 (164–182)
became 196 (173–236). These are best-of-eight CPU intervals inside each
boot. Pixel readback checks the result separately. It does not measure
end-to-end display latency.

A second series compared `-Os` against its own interleaved baseline.
Six pairs gave 96.4 (92–99) vs 136.8 (126–145) ms for batch 1 QUIC
and 127 (123–129) vs 235.5 (213–247) µs for the canvas data update.
Keeping the original GPU cell fixed, six runs per scene client gave
132 (127–139), 150.5 (143–166), 174.5 (170–188) and 150.5 (145–160)
µs for the single-list submission at `-O2`, `-Os`, `-Oz` and coroutine
only, respectively. Code in the state machine can itself be hot.

## Build cost

Development Clang process CPU seconds, one compilation per entry and
setting, excluding G emission and linking. User plus system CPU time
limits the effect of other builds on elapsed time. Use these for scale,
especially on the larger translation units.

| Entry | Plain -O2 | -Os | -Oz | Coroutine only |
|---|---:|---:|---:|---:|
| Fixture | 52.51 | 23.93 | 26.56 | 25.77 |
| Compositor | 36.15 | 18.24 | 16.36 | 20.66 |
| Filesystem | 14.92 | 12.44 | 10.25 | 10.42 |
| Gateway | 5.48 | 6.19 | 4.51 | 4.34 |
| Sketch | 1.92 | 1.68 | 1.55 | 1.90 |
| UI canvas | 1.73 | 1.34 | 1.41 | 1.82 |
| Text | 0.72 | 0.56 | 0.54 | 0.77 |
| QUIC | 1.25 | 0.92 | 1.02 | 1.34 |

## Guest and release compiler

Cold `garden src build` exports on private disks, one worker job per
program, timed through the CLI. Each binary matched its corresponding
pinned Mac `garden-llvm` reference byte for byte (LLVM 23.1.6). This
includes the fixture and non-main entry. The packaged Home and Gateway
outputs of `gmake release-sdk` matched too. The development LLVM differs
even where file lengths agree. Compare like toolchains.

| Entry | Guest bytes before → after | Elapsed seconds before → after |
|---|---:|---:|
| Fixture | 2,148,892 → 1,860,364 | 84.84 → 71.76 |
| Session | 2,137,500 → 1,849,924 | 90.70 → 46.00 |
| Home main | 1,453,212 → 1,857,436 | 67.31 → 51.24 |
| Sketch | 441,132 → 426,988 | 14.41 → 7.54 |
| Filesystem | 1,199,500 → 975,596 | 72.93 → 26.17 |
| Gateway | 517,652 → 399,196 | 25.46 → 11.96 |
| Compositor | 1,022,916 → 837,340 | 98.70 → 35.64 |
| Hello | 62,126 → 61,822 | 2.43 → 1.10 |
| Text | 163,300 → 160,932 | 6.99 → 3.84 |
| UI canvas | 347,908 → 341,132 | 14.93 → 8.53 |
| Slice bench | 67,234 → 67,106 | 2.44 → 1.34 |

One sample each, with more concurrent builds during the baseline.
Do not infer a guest speedup. For example, another cold Home main
took 66.09 s with the new compiler. The worker limit was 120 s.
Replaying the `6c8a9330` source and fixture edits on the same two SDK
builds gave 2,107,572 → 1,836,316 bytes (65.65 → 40.97 s). This
reproduces the overflow within 16 bytes of the reported 2,107,556.
An earlier overloaded attempt at the older export hit the worker
deadline. Only successful exports are timed here.

## Decision

Use the coroutine attribute. It gives the staged desktop 236,788 bytes
(11.3%) of headroom without a toolchain package change. The [fixed
compiler flags](../../deps/llvm/cc1.py) mean a Makefile-only optimization
would miss guest compilation. Retain the staging test and watch both
the largest roots and the cost of drawing. Doing nothing leaves a broken
desktop. Extending the Home name check would leave independently named
programs exposed to the same problem.

Across the 23 non-test G programs in the development image, flat bytes
fell from 16,777,806 to 14,744,966. Only Home main grew. The largest
remaining program, `sys.home.drawings.main`, is 2,013,676 bytes, only
83,476 below the limit. The sum of initial RAM block counts is 324
both ways. Across all 311 G binaries including tests, 111,022,884
became 94,067,764 bytes. Most of that saving would never ship to a
[single-purpose machine](../machines_plan.md#single-purpose-hardware).
A small root should pay for its reachable functions and required cells.
Keep one compiler policy and independently editable source. Measure the
selected root's image, live mappings, device costs and power on the
target before claiming a hardware saving. No Pi measurements here.

## Reproduce

Use separate clean builds of `23b82c8a` and this change. Run these commands in each checkout.

```sh
gmake -j12
./run.sh incognito=1 _build/tests/hello.bin
gmake test-compiler-parity release-sdk
python3 tests/desktop-start.py
python3 tests/scene-modes.py
```

For the first table use the baseline emitter without the old shell
wrapper. For the last column run the same commands on the revised
checkout with `-O2`. This example uses a POSIX shell at the repository root.

```sh
. _build/app.env
d=_build/sizes
mkdir -p "$d"
"$APP_LANG" build src sys.home.session > "$d/session.c"
for opt in O2 Os Oz; do
    time $APP_CC -"$opt" -c "$d/session.c" -o "$d/$opt.o"
    $APP_LD $APP_OBJS "$d/$opt.o" -Wl,-Map,"$d/$opt.map" -o "$d/$opt.elf"
    $APP_OBJCOPY -O binary "$d/$opt.elf" "$d/$opt.bin"
    wc -c "$d/$opt.bin"
done
```

Use `sys.{home,fs,gateway,compositor}.main`, `sketch.main` and
`tests.{hello,text,ui_canvas,slice_bench,scene_list}.main` in turn.
For the extra fixture trees use the generated
`_build/obj/tests/{quic_bench,network_bench}.g.c` directly. Sum flat
lengths from the `*.g.bin` members of each `_build/initramfs.cpio`.
Exclude `tests/` for the non-test sum. Read the initial block count
and immutable endpoint as little-endian uint64 at offsets 8 and 56.
Use the map input rows containing `:(` within the flat span for gaps.
For duplicate functions compare their final `.text.*` byte slices
at map address minus 0x40000000. Count copies beyond the first.

For the fixture copy the temporary tree in [desktop-start.py](../../tests/desktop-start.py)
just before its first import. Use it instead of `src` with the same
entry. For the older sample apply its desktop and Home edits to
`git archive 6c8a9330 src`. For guest comparisons use
[compiler-parity.py](../../tests/compiler-parity.py) with the desired
entries added to `CASES`. Keep Hello for the cache checks. For each
fixture use a separate copy with the tests directory restored for Hello
and the same tree on the Mac side.
Compare the exported files to the helper outputs with `cmp`.
For timings use `./run.sh incognito=1` with each flat benchmark binary,
adding `gpu=0 _build/apps/gpu.g.bin` before the scene list binary.
Check the guest's own timings, completed assertions and exit status.
