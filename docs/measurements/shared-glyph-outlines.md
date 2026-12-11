# 2026-12-11, drawing Inter runs from one outline texture

On a quiet M1 Max, Home's 466 placed glyphs took 402 draws containing
text with the old per-glyph textures and 15 with one retained texture.
Every pixel of the 1280 × 800 frame matched. The full frame went from
6.50 to 6.23 ms at the median, including the memory Display's readback.
The three boot means ranged from 6.41 to 6.56 ms before and 6.12 to
7.13 ms after. The draw count repeated in every boot.

## Three paths through the same scene

The experiment branches from Garden `cd8ce84f`. The first path uses the
painter's two textures per glyph, one per normalized weight. The second
packs curves and winding bands into a shared 2 MiB texture, filling it
on demand and retaining entries across frames. The third reuses entries
within a frame, then clears the index and starts writing at word zero for
the next frame. The probe could hold all 65 weights of the wave.

| Workload | Path | GPU draws (with glyphs) | Uploaded bytes (outline bytes) | CPU, µs | Completed frame, µs |
|---|---|---:|---:|---:|---:|
| Home at rest | Per glyph | 418 (402) | 57,984 (0) | 205 | 6,498 |
| | Retained | 31 (15) | 57,984 (0) | 172 | 6,233 |
| | Rewritten | 31 (15) | 91,776 (33,792) | 984 | 6,202 |
| Six digits at 200 units/em | Per glyph | 7 (6) | 768 (0) | 28 | 2,020 |
| | Retained | 2 (1) | 768 (0) | 25 | 2,043 |
| | Rewritten | 2 (1) | 5,888 (5,120) | 107 | 2,162 |
| One wave, 348 glyphs | Per glyph | 304 (304) | 310,226 (301,858) | 360 | 14,034 |
| | Retained | 1 (1) | 10,715 (2,347) | 399 | 2,643 |
| | Rewritten | 1 (1) | 145,371 (137,003) | 359 | 4,793 |
| Dense wave, 5,568 glyphs | Per glyph | 4,864 (4,864) | 4,968,737 (4,835,089) | 5,545 | 199,056 |
| | Retained | 1 (1) | 133,648 (0) | 5,515 | 12,209 |
| | Rewritten | 1 (1) | 680,191 (546,543) | 5,350 | 18,434 |

Each cell in the table is per frame, the median of three boot means.
Upload counts are the actual buffer and texture payloads, including
quad placement and uniform bytes. The draw count includes the SDR
conversion pass for the two Display workloads. The CPU interval for
Home and digits covers encoding. The wave's CPU timer covers shaping
and placement, as in its published benchmark.

**Home and digits.** Home ran as display owner with a private gateway
(`service=0`), source cell, GPU and clipboard. After 3.5 seconds one
pointer move took a snapshot of Home at rest. The probe replayed that
snapshot, then drew `012345` at 200 units/em and default weight. Each
case had eight warm-up frames and 30 timed frames, including linear P3
to SDR conversion and GPU readback. Hashing followed the timer.
As in the [UI baseline](ui-baseline.md), the frame includes the memory
Display readback. The baseline's first-Home-frame timer also includes
boot and construction. Here only a settled frame is replayed.

Home shows its own cell name. An initial series used a different binary
name for each mode, so the Home images differed between modes and
repeated within each. Giving all three binaries the same guest path
produced the same Home SHA-256 in all nine boots,
`96094c1b37aeead48dfc8a8d9df048d2ad10b629e91c679586e1dd7d8c86bf85`.
The six digits hashed to
`6141357579f9085d3468c8aea3cecb4a3dc5eea0804048bdb391171e545302cc`.
A separate run switched all three paths within one boot on the same
frozen Home snapshot and also matched byte for byte.

**Wave.** The wave owns its GPU device. Its stock renderer prepares
65 weights at startup and issues one instanced draw for the whole
specimen. For the three probes it kept its layout, vertex and fragment
stages, and first eight warm-up and 120 timed phases per density.
The timer ends when the queue reports the frame complete. Comparing
the original renderer's readbacks at phases 0, 18, and 72, and the dense
sheet at phase 73, gave identical hashes for all three paths.

The unmodified wave cell took 2,663 µs for one specimen and 12,093 µs
for the dense sheet in the same sitting. The prior M5 Max entry recorded
2.03–2.17 ms and 21.58–22.59 ms, using the same counter and queue fence.
The direct-GPU wave keeps its prebuilt atlas. Its full generated C has
the same SHA-256 on main at `5c95ea8d` and with the production painter,
`06db6f2ed09ad0fe084ce2022fcd646ff5bc615022156476a70d7363e3e5b595`.
The scene retains outlines for both small and large type. Rewriting once per frame saved
no draws over retaining entries and uploaded more bytes in all cases.
[Animated Inter text](textwave.md)

**Machine.** Apple M1 Max, MacBookPro18,4, macOS 27.0 (26A428), 16 KiB
host pages, on AC. The incognito VM used Virtualization.framework,
Garden Linux 7.3.3 with 4 KiB guest pages, four virtual CPUs, 2 GiB RAM
and a 1280 × 800 memory Display at 60 Hz. Cells ran as EL0 Linux processes
with nesting disabled.
All runs were serial. Each series held a system-idle assertion. A boot
waited for two consecutive CPU samples above 85% idle and for compilers,
other VMs and headless browsers to finish. The screen had last received
input 753,353–753,806 seconds before each boot. Idle samples were
90.55–97.50% and the one-minute load was 1.56–3.22. Three rounds rotated
the starting path to change the order of the trials.

## Production painter

On `5c95ea8d`, three paired boots compared the old painter and the
production row allocator with the same Home and six-digit replay. The
production painter writes the rows of a missing outline straight to the
texture. It can evict entries and submit pending draws before reusing
their rows. After warm-up both painters uploaded only the instances.
All six boots produced the Home and digit hashes above.

| Workload | Painter | GPU draws (with glyphs) | Uploaded bytes | CPU, µs | Completed frame, µs |
|---|---|---:|---:|---:|---:|
| Home | Per glyph | 418 (402) | 57,984 | 186 | 6,275 |
| | Shared | 31 (15) | 57,984 | 172 | 6,123 |
| Six digits at 200 units/em | Per glyph | 7 (6) | 768 | 23 | 2,028 |
| | Shared | 2 (1) | 768 | 29 | 2,044 |

The Home boot means ranged from 6,271 to 6,456 µs before and 5,880 to
6,534 µs after. For the digits they ranged from 2,018 to 2,039 µs
before and 2,043 to 2,053 µs after. The same M1 Max and quiet gate were
used throughout this sitting. CPU idle ranged from 90.53 to 96.44%,
one-minute load from 2.25 to 2.73 and time since the last input from
754,911 to 754,945 seconds.
