# 2026-12-17, native QUIC, cold Gallery text load

M13 public first-touch reads. On the [usual M5 Max Garden VM](README.md#the-usual-machine)
(Linux 7.3.3, 4 KiB guest pages, 16 KiB Mac pages, EL0, no nesting), open
UI Gallery's Text page on a fresh store and read from `https://blob.garden`.
The time runs from the click until the mixed-script sample appears in the
compositor tree. It includes fetching, verifying and laying out the fonts.

| Stream / connection credit | Connection policy | Cold loads, s | Median, s |
|---|---|---|---:|
| 8 KiB / 64 KiB | Dial per GET | 74.06, 72.49, 86.46 | 74.06 |
| 256 KiB / 1 MiB | Dial per GET | 10.49, 9.80, 9.38, 12.12, 11.68, 12.11 | 11.08 |
| 256 KiB / 1 MiB | Reuse | 9.00, 8.50, 8.78, 8.59, 12.72, 12.88 | 8.89 |

The old stream window let the server send just 8 KiB before it needed
more credit. The new one returns credit every 16 KiB while most of the
window is still available. This accounts for most of the time saved.
Reuse was faster in one of three alternating pairs. The difference
between the two new medians is too variable to count on per load.

Separate traces counting public opens and QUIC dials showed 19 GETs
on 19 connections before and 19 on one after. Both transferred 30,204,860
body bytes, including 14 full 2 MiB chunks. The Scripts crops matched
byte for byte and no glyph ID was zero.

The larger rings, bitmaps and disconnected-stream buffers increase the
provider's BSS from 4,000,368 to 17,332,880 bytes (`llvm-size`), a 12.7 MiB
increase in reserved space. The test did not measure resident memory.

## Repeating the comparison

Build with `gmake`. Hold the website's native reference checkout
(`0c631bb4`) fixed, including the filesystem, compositor and Gallery.
For the middle row substitute only the patched `quicprovider.g.bin`.
For the last row substitute both that and `gardenap.g.bin`, built on
`1cd5aedc`. The source for the two providers and Gallery was unchanged
between the two revisions.

Use the [Gallery helpers](../../tests/ui-gallery.py) to boot offscreen
with `incognito=1 service=0 buildport=0 frames=400` and the compositor,
gateway, GPU, filesystem, source, QUIC, Garden AP and vault in slots
0–7 respectively. Load `_build/programs/sys/ui_gallery.g.bin` as a client.
Wait for the first frame and DHCP, click Text with `point`, then poll
`tree glyphs` for `Camélia` at 250 ms intervals. Halt between samples.

The first three samples per row were grouped by build. The last three
pairs alternated reuse first, new connection first, then reuse first.
These are live network measurements on a shared Mac. Some runs overlapped
builds and VM tests. An initial baseline during the first full build took
111.49 s and is excluded from the table. Diagnostic builds with tracing
are also excluded.
