# 2026-12-19, scene and kit initialization, resident pages and linked bytes

At Home's third composite the [scene change](../scene.md#node-payloads)
saved 5,964 pages (23.30 MiB) and the [kit](../home.md#5-the-kit-stdui)
saved another 3,196 (12.48 MiB) with G through C. Native G saved 5,963
and 3,196 respectively. The standalone kit client saved 1,691 pages
through C and 1,692 native. No startup grant changed.

## Four builds of each program

[Usual M5 Max Garden VM](README.md#the-usual-machine), macOS 27.2,
16 KiB host pages, Linux 7.3.3, EL0, nesting off. One disposable boot
per cell in each comparison, in order base, both, scene, kit. Base is
`411434ab9`. Scene changes only `std/scene/store.g`, kit only `std/ui.g`.
The fourth build combines them. The client is [tests.ui_assets](../../src/tests/ui_assets.g)
in its own cell beside a separate compositor. Only the client's RAM
counts in its rows.

Each entry gives **resident 4 KiB pages at CELL_READY → later sample**.
The later sample is Home's third composite or the client's first
`ui_assets: on screen` after the outline and icon tests.

| Program | Base | Scene | Kit | Both |
|---|---:|---:|---:|---:|
| Home, C | 10840 → 11652 | 3952 → 5688 | 7544 → 8455 | 656 → 2492 |
| Home, native | 10849 → 11448 | 3962 → 5485 | 7560 → 8253 | 673 → 2289 |
| Client, C | 1814 → 1848 | 1814 → 1848 | 42 → 157 | 42 → 157 |
| Client, native | 1811 → 1847 | 1811 → 1847 | 47 → 155 | 47 → 155 |

The deltas above follow commit order. The kit alone saves one more
page in the C build of Home. Objects can share pages. In use the kit
fills the free ring and the store makes the first scene. A startup
write avoided on a page later used saves nothing at that sample.

Each entry below gives ELF **.text / .bss bytes**. The last column is
the startup grant and the RAM high-water mark through the later sample
in MiB, the same for all four variants. Read the initial 2 MiB block
count at binary offset 8 and the current extent from `ram_next`.

| Program | Base | Scene | Kit | Both | MiB |
|---|---:|---:|---:|---:|---:|
| Home, C | 2057776 / 107728176 | 2057732 / 107728176 | 2057368 / 107728176 | 2057324 / 107728176 | 106 → 114 |
| Home, native | 1864340 / 109293648 | 1864280 / 109293648 | 1863820 / 109293648 | 1863760 / 109293648 | 108 → 116 |
| Client, C | 270616 / 11344208 | 270616 / 11344208 | 270276 / 11340176 | 270276 / 11340176 | 12 → 14 |
| Client, native | 401060 / 11844192 | 401060 / 11844192 | 400628 / 11844192 | 400628 / 11844192 | 14 → 14 |

## What ran before entry

The [scene store](../../src/std/scene/store.g) and [kit](../../src/std/ui.g)
use fixed storage. The [linker](../../cell/cell.ld) leaves .bss in
zero-filled RAM. An explicit empty array or buffer can still write
every byte before the cell signals readiness.

| Removed startup clears | Bytes in Home | Bytes in tests.ui_assets |
|---|---:|---:|
| nodes, styles | 26,378,248 + 1,835,008 | absent |
| els | 3,112,960 | 3,112,960 |
| sent | 1,278,272 | 1,278,272 |
| senttext | 1,048,576 | 1,048,576 |
| outs | 1,048,584 | 1,048,584 |
| looks | 262,208 | 262,208 |
| stateouts | 327,680 | 327,680 |
| keptels, memos, keptlists | 6,239,744 | absent |
| lookers, lists, keyevents, slots, free, leaving, lastorder, nextsame, inputs | 178,473 | 178,473 |
| Removed in `src/std/ui.g` | 13,496,497 | 7,256,753 |

These are the clear lengths on both backends for arrays and buffers of
at least one guest page in `src/std/ui.g` and the two scene globals.
Other modules still write at startup. For example, Home still clears
`tables` and `undone` in [the editor](../../src/std/ui/edit.g).

Each removed clear reached the linked AArch64 code. Before entry,
Home loses 2 scene and 18 kit
calls to `memset`. The client loses 15 kit calls. It never reaches
the scene store or the three memo tables. Clang can now drop its
4,096-byte `lists` symbol, saving 4,032 bytes after alignment.

No other initializer changed order in the generated startup code.
None of the earlier initializers in these programs writes these tables.
A general rule would have to account for an earlier initializer calling
a function that writes a later global.

A counted buffer starts empty. The store appends Group nodes in
`make`, and the kit installs a Group sentinel in `start` and a fresh
record in `claim`. No unused slot has to represent a valid scene node.
Zero is a valid EmptyElement and a look with no fields. The kit still
replaces each described element and queued record, compares text within
the saved length, resets counts and clears both looks on a new node
or kind change. The store still clears styles on deletion and reuse.

## Capacity and frame cost

In [scene_payload](../../tools/scene-payload/scene_payload.g), G through C,
the grant and high-water mark were both 74 MiB. The two changes together
reproduced the [earlier study](scene-payload.md) on this store-only workload.
Pages were cumulative across cases. One boot each, with the probe.

| Case | Base | Both |
|---|---:|---:|
| 32 boxes | 6902 | 941 |
| 4,096 boxes, then half and all glyphs | 8078 | 2117 |
| 28,672 boxes, then 70% glyphs and full text | 15187 | 14746 |

Home's first three composite times in µs, one separate offscreen boot
per build with the probe off. The shared Mac was also compiling.
These samples do not establish a speed change.

| Backend | Base | Scene | Kit | Both |
|---|---:|---:|---:|---:|
| C | 41444 / 19112 / 4739 | 35977 / 19026 / 6406 | 39941 / 19985 / 5491 | 36955 / 19451 / 4598 |
| Native | 26568 / 14672 / 4333 | 25035 / 15835 / 5278 | 31025 / 15806 / 4400 | 27087 / 14094 / 5335 |

With the matching C compositor, [scenebench](../../tests/scenebench.c)
drew 1,000 rectangles on the 1280 × 800 memory Display at 60 Hz.
One boot each, 20 frames. Mean composite was 1,938 µs (1,467–2,740)
on base and 2,119 µs (1,481–5,294) on both. Both means met 4 ms.
Mean present to shown was 15,927 and 15,878 µs respectively.
Warm put and delete took 31 and 12 ns per node on base, 34 and 14 on both.

## Reproducing the comparison

Use the [payload study setup](scene-payload.md#reproduction) on
`411434ab9`. Prepare base and zero, then duplicate each with
`src/std/ui.g` from `b5d63f983` for kit and both. That version predates
the addition of modifiers to `Input`. Build the study makefile targets
`_build/study/$v/sys.home.bin` and `_build/study/$v/tests.ui_assets.bin`.
For native use the [program suite](../../tests/compiler/suite.py) path
with the same source directories and roots. Run `_build/native/export
--program DIR ROOT INPUT`, send INPUT through
[`program.programs`](../../tests/compiler/program.py) (mode 9),
link the returned object with [hello.link](../../tests/compiler/hello.py)
and use llvm-objcopy -O binary. Compare generated `cell_main` and
llvm-objdump disassembly up to `cell_ready` or `app_root_ready`.
Read section sizes with llvm-size -A.

Use the study's [probe](../../tools/scene-payload/pages.patch) in
a separate image. Run the same counting loop also just before
`op_cell_ready` and on writes beginning with `ui_assets:`. It counts
resident pages of cell RAM from block 1 through the current extent,
excluding block zero, the boot block and separate objects. These are
point samples, not peak RSS. Use the study's Home boot and the same
three-second cutoff for the client with `compositor=0 gpu=2`, passing
the compositor, client and GPU in that order. Read cell 0 for Home
and cell 1 for the client. Use the same filename `sys.home.bin` in
separate directories. Home displays that name. An earlier native run
with a longer name changed the label and up to two pages, so I repeated
all four native Home boots with matching names.
