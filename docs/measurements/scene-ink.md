# 2026-12-18, M4 hover and press ink, bytes and compositor cost

**Keep the production ring until the raster caller moves and retained
clients have a compatible host.** After that, use two optional inks per
node. Store the two presence bits where the scene already asks whether
a node has any states. Keep the two straight RGBA16Float values in a
flat array. This saves 1,344 KiB in the store and halves the ring bytes
for a state. It needs no special case for an icon.

This is the interaction experiment from [#480](https://github.com/playbit/garden/pull/480).
The [patch](../../tools/scene-ink/ink.patch) is outside the build.
It substitutes the existing magnifier on the Gallery's States page. It
uses one ordinary [outline](../../src/std/ui/vector.g), sent once when
that page opens. Other raster icons keep their normal crops. No artwork,
collection, batching or atlas retirement decision follows from this test.

## Who writes a source override?

At `91fd235f`, the only producer outside tests is
[`std.ui.lookfor`](../../src/std/ui.g). Its only source case starts with
an IconElement followed by `ui.states`. [Gallery](../../src/sys/ui_gallery.g)
does that on “A row”. Its `0 1` requests the opposite tile on press.
The next call requests white ink on the text. Box looks always use colour.

I checked the state constructors, numeric record tags, ring writers and
direct store calls, including the generated icon asset and raw test writers.

- The kit diffs looks in `restyle`. Remote windows and the Sketch test
  viewer write the resulting records with `trystate`. [Home](../../src/sys/desktop.g)
  applies the same array directly. The [host](../../src/std/scene/host.g)
  reads the ring for local and standalone compositors.
- [Native clients](../../tests/scene_client.h) write puts, deletes and
  padding. [Their declarations](../../tests/scene.h) have no state
  record. [badring](../../tests/badring.c) writes a put. The G list
  fixture writes lists and padding. No native state layout needs resizing.
- `tests.scene_states` constructs source records, `scene_backdrop`
  checks refusal and `ui_library` expects an atlas swap. The patch
  replaces those cases. It leaves ordinary `Node.source` and the
  put-time crop check intact. This audit covers the checkout, not
  independently retained programs.

## One row

```mermaid
flowchart LR
    K[Kit describes row] -->|Changed inks| R[Ring or local store]
    R -->|Two slots per node| S[Retained scene]
    P[Pointer down on quiet box] -->|Group owner| S
    S -->|Press then hover then base| C[Node curve]
    C -->|Dark| B[Box]
    C -->|White| O[Magnifier outline]
    C -->|White| T[Label]
```

The scene resolves the closest state group as before. Press wins only
when its override exists. Clearing press while held reveals hover.
The record changes the target, so an interrupted motion still starts
from its displayed colour. An image fill cannot receive ink. A box
can change paint without changing kind, so the drawing and motion paths
still check eligibility. Its old override can be cleared while it
shows an image.

The kit keeps zero for “as described”. Transparent white
(`ui.TRANSPARENT`, alpha zero) requests invisible ink there. The wire
and store can also represent transparent **black**, all bits zero.
They use explicit presence. A plain zero sentinel in the scene would
lose that distinction. A separate aligned tag beside every stored
`u64` would double the slot. No spare colour encoding is needed.

## Ring and retained programs

The experiment uses kind 7 with exactly 16 body bytes. Offsets 0, 4,
6 and 8 hold `id u32`, `state u16` (1 hover or 2 press), `present u16`
(0 or 1) and `color u64`. Removal requires zero colour. The 16-byte
header, sequence, publication and 16-byte alignment stay unchanged.
The old body has 40 bytes and eight padding bytes. The 1 MiB ring
with its 64-byte header holds 16,383 → 32,766 all-state records.
At 8,192 updates that is 524,288 → 262,144 bytes. The ring allocation
stays fixed. Hovering a quiet control submits nothing. A button event still reaches the client.

Do not simply shorten kind 4. Today’s reader checks a minimum size.
A similarly permissive new reader could accept 48 old body bytes and
mistake mask and reserved for colour. A distinct kind lets either
host reject an unknown record. Refusal is observable breakage. The
kit treats it as fatal, and earlier puts in the batch can already have
taken effect.

[Home opens saved revisions](../home.md#opening-work-and-programs)
by hash. The checked OpenFile declaration does not negotiate scene
record kinds. Even recompiling the same pinned closure can reproduce
the old writer. A [retained selection](../system.md#retaining-a-selection)
binds exact
executables and assets. Changing the source, a build cache or the next
boot cannot rewrite those bindings. Keep a matched saved system runnable.
Before changing production, inventory independent starts and gate mixed
versions before submission, or defer the cut until all supported pairs
match. A ring-wide magic change would also exclude unaffected native
clients. Do not silently reinterpret a saved request or discard its
atlas. No Bedrock ABI or stored format changes here.

## Storage

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages.
Virtualization.framework, four vCPUs, 2 GiB, Garden Linux 7.3.3,
4 KiB pages, EL0 cells, nesting off. Both builds use the same G
compiler and Makefile flags. Values below use generated C layout
and AArch64 ELF symbol sizes (`llvm-nm -S -t d`).

| Storage | Count | Bytes each, current → experiment | Bytes saved |
|---|---:|---:|---:|
| Store Style → ink | 57,344 | 32 → 8 | 1,376,256 |
| Kit Look → ink | 8,194 | 32 → 8 | 196,656 |
| Kit outgoing State | 8,192 | 40 → 16 | 196,608 |
| Kit Out | 4,096 | 256 → 248 | 32,768 |
| Kit El | 4,096 | 752 → 744 | 32,768 |
| Kept El when reachable | 8,192 | 752 → 744 | 65,536 |
| Store Node | 28,672 | 920 → 920 | 0 |

The rectangles alone total 917,504 and 262,176 bytes in store and kit.
Removing the masks and alignment gaps saves another eight bytes per
entry in the first three rows. Removing `flip` and `flipy` also shrinks
the output and element buffers. Buffer length words do not change. The kit saves 458,800 bytes, or 524,336 with kept blocks.
The standalone compositor reaches kit storage too.

The linker puts those globals in `.bss`. They contribute to the cell's
initial RAM grant in 2 MiB blocks, with 512 KiB minimum pool space
([link script](../../cell/cell.ld)). I read the grant at byte 8 of
each binary. An array need not be resident just because it is in
`.bss`. Here [G emits](../../lang/emit.c) explicit clears for the
array initializers. I checked the calls to `memset` in AArch64
`cell_main` with `llvm-objdump -dr`. The last column counts distinct
4 KiB guest pages those writes cover, by linked address, for the
changed arrays only. Boundary pages may also hold other objects.

| Program | Whole .bss bytes | Initial MiB | Pages written by these clears |
|---|---:|---:|---:|
| Compositor | 95,815,856 → 93,980,784 | 94 → 92 | 1,605 → 1,157 |
| Home | 106,935,696 → 105,035,152 | 106 → 104 | 3,109 → 2,645 |
| Gallery | 20,175,744 → 19,651,456 | 22 → 20 | 2,660 → 2,532 |
| Benchmark | 82,974,768 → 81,139,712 | 80 → 80 | 1,603 → 1,155 |

The four library files lose 65 lines net (56 added, 121 removed).
Linked `.text` in bytes went from 243,892 to 241,840 in the benchmark,
1,945,352 to 1,941,996 in Home and 798,196 to 800,648 in the compositor.
Gallery went from 570,692 to 573,812 including the changed artwork path.
Fewer source lines do not guarantee smaller code.

I also counted actual resident guest pages on three separate boots
of each benchmark binary. A diagnostic image called
[`room_shared_absent`](../../bedrock/room.c) in `cell_ended`, under
the lock just before `ram_release`, over the start grant after block
zero. This uses Linux `mincore` on the shared backing. All nine runs
had 40 start blocks. The count covers the whole 78 MiB range,
excluding the first block, other Memory objects such as the ring,
and the boot block. It is neither peak RSS nor macOS footprint.

| Benchmark | Resident 4 KiB pages, identical across three boots |
|---|---:|
| Current | 8,989 |
| Ink patch | 8,541 |
| Ink patch without the three state array initializers | 8,400 |

The patch saved 448 resident pages (1,792 KiB) even where the grant
did not change. In the last variant I removed only the `= arr …` on
`inks`, `looks` and `stateouts`. These globals have valid zero values
and no earlier writer. [Implicit zeros](../lang.md) leave the pages
untouched until use. That saved another 141 pages (564 KiB) here.
Use that spelling in production. A workload using all slots will
eventually touch them. Timing runs kept the explicit clears on both
sides and used the ordinary image.

## Submission and frames

The [benchmark](../../tools/scene-ink/scene_ink.g) puts a grid of
40 × 25 boxes under one quiet press. It alternates the two colours,
reconciles the kit, writes 2,000 state records into an empty ring,
then decodes and applies them in the same cell. It checks a repeat
description emits no puts or states. Each cycle enters, presses,
releases and leaves, composing a frame after each change and checking
the colour and an identical pointer sample. This isolates CPU work.
There is no client transport, GPU submission or readback in that loop.

Five alternating pairs of boots, five warm-up cycles then 100 timed
cycles per boot. Times in µs, median (minimum–maximum) of boot means.
The first three rows are per batch and the last two per pointer step.

| Work | Current | Ink |
|---|---:|---:|
| Describe, lay out and diff | 413.2 (392.9–488.2) | 389.3 (372.9–444.9) |
| Write 128,000 → 64,000 bytes | 38.4 (36.9–43.8) | 34.5 (32.9–38.8) |
| Decode and apply | 172.1 (160.7–203.4) | 156.8 (139.0–182.2) |
| Change pointer | 108.4 (100.1–135.8) | 113.0 (98.1–129.7) |
| Compose snapshot | 73.1 (67.4–86.3) | 70.6 (66.1–82.1) |

Alongside each model boot I ran [native scenebench](../../tests/scenebench.c)
with the corresponding standalone compositor, GPU and 1280 × 800
60 Hz memory display. This control has no state records. Same
statistic across five boots, 20 frames per scene.

| Work | Current | Ink |
|---|---:|---:|
| Warm node put, ns/node | 40 (32–55) | 36 (35–40) |
| 1,000 rectangles including readback, µs | 2,253 (2,101–3,991) | 2,179 (2,063–2,392) |
| Present to shown, µs | 15,819 (15,764–15,980) | 15,893 (15,805–16,076) |

Both median composite times are within the 4 ms budget. Individual
frames exceeded it on both sides. All pairs completed. Timing ranges
overlap, including the pointer step whose median went up. Choose
this for the smaller records and simpler logic. These runs do not
establish a frame speedup or compare raster and outline rendering costs.

One `tests/hello` boot on either side of the functional checks, same
Garden image, gave 1,194 → 1,192 ns synchronous and 5 → 5 ns batched,
one million NOPs each. No Bedrock ring change.

## Repeating the comparison

Start with this PR in a disposable checkout. Build both variants with
the same compiler. The benchmark lives outside the source graph.

```sh
cp tools/scene-ink/scene_ink.g src/tests/
gmake -j8
mkdir -p _build/before
cp _build/tests/scene_ink.g.bin _build/apps/compositor.g.bin _build/before/
cp _build/programs/sys/ui_gallery.g.bin _build/before/
git apply tools/scene-ink/ink.patch
gmake -j8
./run.sh incognito=1 _build/before/scene_ink.g.bin
./run.sh incognito=1 _build/tests/scene_ink.g.bin
./run.sh incognito=1 _build/tests/scene_states.g.bin
./run.sh incognito=1 _build/tests/ui_library.g.bin
./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin \
  _build/tests/scenebench.bin _build/apps/gpu.g.bin
```

For the control, substitute `_build/before/compositor.g.bin` in the last
command. For end-to-end input, run the States steps in
[`ui-gallery.py`](../../tests/ui-gallery.py) with each matched pair.
