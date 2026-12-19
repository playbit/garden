# 2026-12-19, M4 retained payloads by live count, pages and frame costs

**Keep today's layout with implicit zero initialization.** On Home, direct
saved another 245 resident pages (980 KiB). Dense saved just seven more
(28 KiB), increased linked storage and left startup grants unchanged
relative to direct. If the standalone compositor needs the 94 → 92 MiB
grant cut, choose direct. Delete Style, the separate presence flag,
the crop array and value clears. Skip the owner index, counters and move
on removal. Revisit dense for clients that repeatedly scatter a small
live set across many ids. They can save nearly 7 MiB across seven scenes.
One high id alone gives no such benefit.

This follows [#565](https://github.com/playbit/garden/pull/565) and
[M4 criterion 12](../m4.md). The [previous experiment](scene-payload.md)
grew the node table through the highest scene. Here all three builds keep
that table fixed and make the same scenes. Only the payload mapping varies.

## What moves

* **Zero** is `411434ab9` with [implicit zero](../../tools/scene-payload/zero.patch)
  on nodes and styles. It keeps 256 bytes inline and two 32-byte styles.
* **Direct** is [the earlier split](../../tools/scene-payload/split.patch)
  with implicit zero throughout. Each id names its own 256 bytes. Both
  alternatives have two independent inks and two two-bit state tags.
* **Dense** adds [one bounded array per scene](../../tools/scene-payload/dense.patch).
  Only glyphs and boxes with at least one crop own slots. Each scene uses
  the first *count* slots of its 4,096. One slot per node is always
  sufficient, even with both states set. No growth, new refusal or search.

```mermaid
flowchart LR
    G[Glyph 4096] -->|slot 1| P[Packet A]
    P -->|256 bytes| A[Frame A]
    B[Image box 17] -->|slot 2| C[Two crops]
    G -->|delete| H[Hole in slot 1]
    C -->|move last slot including owner 17| H
    H -->|repair index| B
    H -->|resolved source on next walk| F[Frame B]
```

Claim after validation. A same-kind glyph put overwrites the whole packet.
A box keeps both crops through a paint change, including a dormant press
that masks hover. Removing the last crop releases the slot. Clearing an ink
on a glyph leaves the packet alone. Sample the old look before changing
tags. The tag distinguishes a present zero ink from removal. On deletion
or kind change, release the old slot. Clearing a scene resets its count
and node records. A moved packet never needs a frame reference repaired.

Each frame still has inline text. One full walk copies 7,340,032 packet
bytes, two copy 14,680,064, in addition to the rest of each row. The
two standalone Frame records occupy 34,030,816 bytes together, Home's
two snapshots 34,031,232. Canvas lists still have independent storage
(9,175,152 bytes including slack, plus 1,048,576 bytes of packing scratch).

## Linked memory and grants

AArch64 Clang reports 920 bytes per zero node and 664 for both alternatives.
Direct has a byte free at 241 and a u16 at 242. Dense puts four state bits
in byte 241 and a one-based absolute slot number at 242. Neither moves the
i32 at 244. A slot holds 256 bytes followed by a u16 owner at 256, size
258, alignment two. The maximum owner is 28,671. The array grows from
7,340,032 to 7,397,376 bytes. Seven counts add 56 bytes. That is **57,400
bytes more than direct** before linker padding. No frame or list saving.

ELF .text bytes / .bss bytes / initial MiB from the binary's block count
at offset 8. The [linker](../../cell/cell.ld) rounds to 2 MiB. Dense
crossed no grant boundary relative to direct.

| Binary | Zero | Direct | Dense |
|---|---:|---:|---:|
| Compositor | 830068 / 95850416 / 94 | 830068 / 94474160 / 92 | 830912 / 94531568 / 92 |
| Home | 2057732 / 107728176 / 106 | 2058176 / 106351920 / 106 | 2059016 / 106409392 / 106 |
| Sweep | 112256 / 40898608 / 40 | 112216 / 39522352 / 40 | 113124 / 39579760 / 40 |
| Spacing and lists | 139444 / 76524016 / 74 | 139532 / 75147760 / 74 | 140336 / 75205152 / 74 |
| Mixed scenes | 137188 / 74950944 / 74 | 137240 / 73574688 / 72 | 138124 / 73632096 / 72 |
| Grouped ink | 246132 / 84582192 / 82 | 246208 / 83205936 / 82 | 247004 / 83263328 / 82 |

## Occupancy and residency

Apple M5 Max, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3 in
Virtualization.framework, four vCPUs, 2 GiB, EL0, nesting off. Fresh
incognito boots. The [probe image](../../tools/scene-payload/pages.patch)
counts resident 4 KiB pages with mincore on cell RAM after block zero
through the current grant, including growth, excluding the boot block
and separate objects. One boot per layout per table below, cumulative
within a boot. These are whole-cell samples. A separate
[diagnostic build](../../tools/scene-payload/peak.patch) tracks maximum
simultaneously owned slots per scene, highest payload id ever claimed
and checks owner links against live nodes. No counters in the timed or
residency builds.

The [sweep](../../tools/scene-payload/scene_sweep.g) starts at scene 6,
id 4,096. No frames. It then puts and immediately deletes every id in
every scene. Each scene peaks at one slot. Finally scene 0 gets two
crops per box, then loses one state at a time.

| Checkpoint | Live payloads across scenes | Zero | Direct | Dense |
|---|---:|---:|---:|---:|
| Made through scene 6 | 0 | 6440 | 4648 | 4648 |
| Highest id | 1 | 6441 | 4650 | 4651 |
| All 28,672 ids visited | 0 | 6447 | 6448 | 4663 |
| 8,192 crops | 4096 | 6512 | 6448 | 4920 |
| All crops removed | 0 | 6512 | 6448 | 4920 |

A single high id costs direct one slot's pages. Touching every id once
costs it the entire array. Dense saved **1,785 pages (6.97 MiB)** after
the sweep. Its seven peaks occupied only 7 × 258 bytes of slot data in
seven separate scene ranges. Deleting the crops returned slots for
reuse. It returned no pages in this run.

In a fresh [spacing test](../../tools/scene-payload/scene_dense.g) each
of seven scenes has the same distribution. Clear between distributions.
Every glyph has a 256-byte packet. Prime both frames and alternate them.
The two 256 rows have identical live counts, highest id and snapshot
sizes. Consecutive ids are 3,841 through 4,096. Scattered ids are
16, 32, …, 4,096. The last distribution fills four 256 KiB lists in
each scene beside 4,092 glyphs. Replacing one full list fits. A draw
on a fifth canvas gets BadFull. Replacing that canvas with a glyph fits.

| Per scene | Peak slots per scene so far | Zero | Direct | Dense |
|---|---:|---:|---:|---:|
| Made, no nodes in use | 0 | 6448 | 4656 | 4656 |
| Only id 1 | 1 | 6461 | 4676 | 4677 |
| Only id 4,096 | 1 | 6461 | 4677 | 4677 |
| 256 consecutive | 256 | 6977 | 5305 | 5305 |
| 256 scattered | 256 | 6977 | 6978 | 5305 |
| After two-id churn in scene 0 | 256 | 6978 | 6978 | 5305 |
| 4,096 glyphs | 4096 | 14748 | 14748 | 14763 |
| All scenes cleared, both frames held | 4096 | 14748 | 14748 | 14763 |
| 4,092 glyphs and 1 MiB of lists | 4096 | 17111 | 17111 | 17125 |

With scattered ids dense used **1,673 fewer pages (6.54 MiB)**
than direct. The dense prefix is 66,048 bytes per scene either way.
Once all slots have been live, the owner words cost about 14 pages.
The larger high-water mark persists after clearing.

The [existing mixed test](../../tools/scene-payload/scene_payload.g)
uses consecutive ids and measures after deletion. One scene of 32 boxes
took 941 / 686 / 686 pages. Seven full scenes with 20,069 glyphs took
14,746 / 14,290 / 14,303 after earlier cases had already filled one
scene with text. The separate [grouped ink](../../tools/scene-ink/scene_ink.g)
boot took 3,047 / 2,779 / 2,779 pages.

## Mutation and frame costs

Ordinary image, no probes. Median of five boot means (min–max) per test,
serial on a busy shared Mac. Start with zero, direct, dense.
Reverse that, then run direct, zero, dense. Repeat the first two orders.
Some builds were still finishing in the first runs. Costs include loop and
test overhead. Spread matters more here than small differences in medians.

| Store operation, ns | Zero | Direct | Dense |
|---|---:|---:|---:|
| Same-kind replacement | 220 (197–234) | 233 (208–255) | 247 (211–254) |
| Delete and reinsert tail | 221 (170–533) | 193 (179–340) | 195 (190–461) |
| Delete and reinsert alternating ids | 193 (180–899) | 204 (183–234) | 201 (186–235) |
| Set and remove crop | 214 (142–623) | 154 (140–329) | 171 (136–355) |
| Cold sweep put and delete | 214 (203–250) | 278 (248–297) | 238 (200–241) |
| Put, 256 consecutive per scene | 168 (158–329) | 280 (219–295) | 278 (230–316) |
| Put, 256 scattered per scene | 462 (440–502) | 1299 (1212–1554) | 455 (437–526) |
| Put, 4,096 per scene | 215 (176–676) | 205 (168–968) | 274 (226–285) |
| Alternate box and glyph, 28,672 full text case | 160 (155–1368) | 160 (154–197) | 163 (154–379) |

The first four rows use 50,000 operations or pairs each. With two
glyphs, removing id 2 repeatedly drops the tail. Alternating 1 and 2
forces a 258-byte move and owner repair every time in dense, 12,900,000
logical bytes moved. The sibling walks also differ slightly. The last
row uses 10,000 puts from the existing mixed test. Scattered puts touch
previously unused direct pages. Repeating that distribution after
a full scene would lose this first-touch advantage.

Placement in µs, opening and walking into alternating frames after
priming both. The spacing test averages 100 placements for the 256
cases and ten at capacity. The existing test uses ten for seven scenes.
Grouped ink uses its own timed composition. Rendering is separate.

| Placement, µs | Zero | Direct | Dense |
|---|---:|---:|---:|
| 7 × 256 consecutive | 140 (131–155) | 151 (125–158) | 148 (139–157) |
| 7 × 256 scattered | 211 (181–264) | 327 (315–382) | 181 (174–219) |
| 7 × 4,096 full packets | 2995 (2085–9630) | 2904 (2264–4388) | 2536 (2389–2593) |
| 28,672 boxes | 6142 (3963–11104) | 1943 (1653–2591) | 1787 (1731–3442) |
| 28,672 nodes, 20,069 glyphs of 64 bytes | 6972 (2000–7925) | 2420 (1950–5025) | 3140 (2244–5065) |
| 1,000 grouped boxes | 140 (107–146) | 127 (86–181) | 108 (97–183) |

### Home

Three ordinary offscreen boots and three separate residency boots per
layout, first three orders above. Medians (min–max). All three reached
57 RAM blocks by frame three, up from 53 at start. In the separate
occupancy boot, scene 0 went from empty to 133 nodes and 36 glyphs at
frame two, then 166 nodes and 50 glyphs at frame three. No crops.
Highest payload id 174, peak 52 simultaneous slots (13,416 bytes).
Even direct only needs pages within the first 44,544 bytes here.

| Layout | Frame 1 µs | Frame 2 µs | Frame 3 µs | Frame 3 pages |
|---|---:|---:|---:|---:|
| Zero | 35600 (35400–36400) | 20039 (19976–25824) | 4763 (4224–4883) | 5687 (5687–5688) |
| Direct | 41370 (37003–41685) | 19732 (18517–23041) | 5530 (4128–7738) | 5442 (5442–5442) |
| Dense | 40461 (40053–40715) | 18941 (18414–22290) | 4819 (4719–5058) | 5435 (5434–5435) |

### Standalone compositor

[scenebench](../../tests/scenebench.c), all scenes, 20 frames each.
1280 × 800 memory Display at 60 Hz with readback. Median of three boot
means (min–max), µs. Shown is present to shown for 1,000 rectangles.
Text is 50 lines of 48 glyphs. Image covers the tile.

| Series | Layout | 1,000 rectangles | Shown | Image | Text |
|---|---|---:|---:|---:|---:|
| First | Zero | 6787 (4310–13347) | 16893 (15975–24408) | 5049 (3745–18230) | 9480 (7687–20947) |
| First | Direct | 4488 (2542–9858) | 16243 (15994–21206) | 3731 (2564–5831) | 7948 (6721–17088) |
| First | Dense | 4050 (3364–5902) | 15797 (15392–16683) | 4770 (3012–6389) | 9968 (6608–13725) |
| Repeat | Zero | 1844 (1842–3110) | 15989 (15987–16328) | 1826 (1649–2603) | 5815 (5719–6701) |
| Repeat | Direct | 1950 (1729–1963) | 15909 (15819–15937) | 1700 (1634–1914) | 5704 (5116–5745) |
| Repeat | Dense | 2127 (1869–2534) | 15800 (15754–15851) | 1767 (1758–2097) | 5824 (5634–6039) |

The first series used the first three orders above. Seven of nine
rectangle means missed 4 ms. The Mac's one-minute load average reached
92 on 18 logical CPUs. After Home, repeat in order dense/zero/direct,
direct/dense/zero, zero/direct/dense. All nine repeat means met 4 ms,
though individual frames still missed. The ranking reversed. These runs
do not establish an end-to-end speed advantage for any layout.

## Reproduction

Use a fresh checkout at `411434ab9` with this PR's `tools/scene-payload`.
The patches apply only to source copies. The earlier study used the same
directory names by default, so use a clean build or set STUDY_ROOT as
below. Complete the normal build before making the diagnostic image.

```sh
gmake -j8
./run.sh incognito=1 _build/tests/hello.bin
export STUDY_ROOT=_build/retained
sh tools/scene-payload/prepare.sh zero direct dense peak
mkdir -p _build/study
for v in zero direct dense peak; do
  d=$STUDY_ROOT/$v
  gmake -j5 -f Makefile -f tools/scene-payload/study.mk D=$d \
    $d/tests.scene_dense.bin $d/tests.scene_sweep.bin $d/sys.home.bin
  if [ "$v" != peak ]; then
    gmake -j5 -f Makefile -f tools/scene-payload/study.mk D=$d study
    gmake -f Makefile -f tools/scene-payload/study.mk D=$d layout
  fi
done
gmake -f Makefile -f tools/scene-payload/study.mk -o _build/initramfs.cpio \
  -W tools/scene-payload/pages.patch _build/study/pages.cpio
```

Read `$d/layout` for T_2_Node, T_Payload, T_Frame and T_Snapshot.
For each layout run the following in order, one VM at a time. Repeat
the ordinary boots as above. Use peak only for the first two tests
and ordinary Home, reading the occupancy lines. For the other layouts
take resident pages just before the matching payload or ink line in
a separate probe boot. Ignore the timings from that image.

```sh
v=dense
d=$STUDY_ROOT/$v
for t in scene_dense scene_sweep scene_payload scene_ink; do
  ./run.sh incognito=1 $d/tests.$t.bin
  sed 's|_build/initramfs.cpio|_build/study/pages.cpio|' run.sh |
    sh -s -- incognito=1 $d/tests.$t.bin
done
```

Run the [earlier recipes](scene-payload.md#reproduction) starting with
the scene_capacity loop, retaining the value of `d` above. They cover
capacity, states, motion, selection, pixels, lists, scenebench, refusals,
quiet input and Home. Compare Home PNG bytes and inspector rows between
the header and footer. For the Home probe take the count just before
the third composite. The probe initramfs differs from the signed runner
manifest, so guest compilation is unavailable on those boots.
