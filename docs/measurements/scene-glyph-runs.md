# 2026-12-13, positioned labels, scene traffic and draw time

The 50 rows in [scenebench](../../tests/scenebench.c) contain 48
printable ASCII characters each. The client now submits 2,400 Inter
placements at 14 units per em. Each row uses three packets of 16 glyphs.
The first also carries the row's 48 source bytes for inspection.

| Cost to install the rows once | Bitmap | Positioned |
|---|---:|---:|
| Node puts | 50 | 150 |
| Scene ring bytes | 12,800 | 62,400 |
| Font pixels supplied by the client | 48,640 | 0 |
| Scene ring bytes per unchanged frame | 0 | 0 |

Each put has a 16-byte header and a 192-byte node. The old row took
256 bytes. The new packets take 448, 400 and 400 bytes. The old client
also created and sent a 760 × 16 RGBA8 atlas once. The new client names
the stock face by hash. Installing 1,000 boxes still takes 208,000 ring
bytes. These counts exclude channel messages, ring wrap and deletes.

The resource descriptor shrank from 72 to 56 bytes and the client
message from 144 to 128. The compositor no longer builds a table of
192 32-byte bitmap face records per frame, saving 6,144 bytes per frame
structure. The stock compositor binary shrank from 965,052 to 960,612 bytes.

## Method

[Usual M5 Max Garden VM](README.md#the-usual-machine), macOS 27.2,
16 KiB Mac pages, Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB,
EL0 without nesting. Metal, 1280 × 800 memory Display at 60 Hz,
`incognito=1`. The baseline was f34a228c with the compiler bound fix
in 27722c44. The new build was 27722c44 plus the scene change. Each ran
with its own shader catalog.

For each of three rounds, boot both builds, then both with the draw
timer ending immediately before SDR conversion and GPU readback in
`sys.desktop.rungpu` as in [text on device pixels](ui-text-pixels.md).
Reverse the order in round two. Each scene has 20 presents per boot.
A temporary `cell_ticks` bracket starts before the client prepares the
labels, including the old atlas creation and send, and ends after the
last put, before presenting. This measures client work up to submission.

## Results

Microseconds unless marked. Median of three boot means and their range,
or of three samples for the one-time client work. Client and presentation
figures use the stock timer. All twelve boots completed. Two preliminary
baseline boots checked the harness. A moving effect drew an extra frame
in one, so the harness checks the client's presents and the absence of
refusals independently of the compositor's total frames.

| Quantity | Bitmap | Positioned |
|---|---:|---:|
| Prepare and submit 50 rows once | 120.8 (101.1–241.9) | 34.4 (33.2–37.0) |
| Put a box on touched pages, ns | 34 (34–35) | 36 (34–45) |
| Draw 50 rows | 336 (329–362) | 486 (450–550) |
| Composite 50 rows including SDR and readback | 8,241 (7,819–17,669) | 13,580 (12,079–14,340) |
| Present 50 rows to shown | 16,160 (16,004–23,976) | 18,575 (17,015–20,090) |
| Draw 1,000 boxes | 380 (319–389) | 387 (334–414) |
| Composite 1,000 boxes including SDR and readback | 8,518 (8,089–9,841) | 7,954 (7,492–14,989) |
| Composite an empty frame including SDR and readback | 9,012 (8,371–9,151) | 8,804 (8,024–10,716) |

The client spent less time installing the rows. The draw timer stops
after encoding and submission, before waiting for the GPU. The full
memory Display composite took 5.34 ms longer for text at the median.
The Mac was shared, with one-minute load averages of 49–87 at boot
starts. These samples cannot isolate GPU time from scheduling or
readback. Both box draws fit the 4 ms budget and both full memory
Display composites exceed it. The budget is unchanged.

An earlier three rounds before allowing for glyph overhang had lower
host load (17–26). Their median composites for the rows were 7.23 ms
and 12.61 ms. The table uses only the rerun with the final bounds.
