# 2026-12-18, M4, outline collection admission and drawing

One collection of 41 prepared shapes used one sender slot, one
50,176-byte texture upload and no retained geometry mapping. Two
clients sending that collection paid for two holds and still used a
single upload. This measures scene resources. The shipping kit and
Home continue to use the raster atlas.

## Workloads

Start at `cde90c6c2`. Compare its compositor and client against the
collection implementation using the same Makefile backend on the
[usual M5 Max Garden VM](README.md#the-usual-machine), macOS 27.2,
16 KiB Mac pages, Linux 7.3.3, 4 KiB guest pages, four vCPUs, 2 GiB,
EL0 without nesting. Use incognito boots and the Mac GPU with 1280 ×
800 SDR readback at 1×. Rotate the five variants across five boots
each. Report medians and the range of the five boot values.

- Send the ordinary `std.ui.vector.magnifier` once on frame five and
  draw it at 32 units. Repeat the first description four times. Draw
  unchanged through frame 20, omit it for a frame, then reuse it.
- Repeat the [41-shape experiment](outline-collections.md) with the
  same prepared words in concept order. Send 41 individual drawings to
  the base host and the extended host. Then send one collection to the
  extended host. A scratch client supplies the geometry and placement.
  The individual senders and the magnifier binaries were byte-identical
  between builds. The two 41-send controls need five intervening
  presents to drain the channel. They are useful for resource and warm
  drawing costs only.
- For the collection, draw four plain frames before first use, repeat
  the first icon description four times and draw four unchanged frames.
  Draw 16 frames each of the alternating list, its grouped control and
  the mixed window. The list has six columns of 36 rows with a 16-unit
  folder, file or binary icon followed by a label. The mixed window
  has a toolbar, a sidebar and 24 lines of text. Preserve order within
  each workload. Only the explicit grouped control puts all icons
  before all labels.

## Resource costs

| Resource | Holds and uploads each | Charged and uploaded bytes | Hash (µs) | Geometry check (µs) |
| --- | --- | --- | --- | --- |
| Base magnifier | 1 | 1,024 | 1.0 (0.9–1.0) | 0.6 (0.5–0.8) |
| Extended magnifier | 1 | 1,024 | 0.9 (0.9–1.0) | 0.6 (0.5–0.7) |
| Base × 41 | 41 | 68,608 | 35.1 (34.1–38.5) | 30.5 (29.2–32.3) |
| Extended × 41 | 41 | 68,608 | 34.5 (31.4–35.2) | 29.8 (29.2–32.4) |
| Collection of 41 | 1 | 50,176 | 16.2 (15.7–17.9) | 26.5 (26.3–48.3) |

One client per timing run, one upload per hold. Sum the two timers
around SHA-256 and validation separately across the sends in each
boot. In a separate stress run, validating 256 copies of a 5,133-word
shape (5,135 rows, 5,258,240 bytes) took 2.69 ms on one pass.

Two live clients each paid one slot and 50,176 bytes for the same
collection. Hashing the second copy took 25.0 and 16.1 µs in the two runs.
The geometry check was skipped. Replacing the second client kept the
upload count at one. After both exited and the old snapshot retired,
reacquiring the same content brought the count to two. The host held
zero mapped geometry bytes after each sync.

Count actual texture creations and payload bytes in `scene.store.sync`.
Sum the remaining mapped object lengths after each sync. These counts
exclude driver storage, the client's temporary fixture decoding and the
glyph cache. The host copies each remote resource into private memory
before checking its digest. A collection copy occupies 53,248 bytes
rounded to guest pages. The 168-byte directory fits in existing
resource metadata. The descriptor, resource entry, scene node and
placed row remain 56, 272, 192 and 592 bytes respectively in the
AArch64 layouts.

## First use and frames

| Resource | Plain frame 1 (µs) | First use (µs) | Unchanged (µs) | First use with readback (ms) | First use to ack (ms) |
| --- | --- | --- | --- | --- | --- |
| Base magnifier | 28.2 (26.2–46.8) | 79.7 (68.7–118.5) | 20.3 (19.2–22.3) | 2.19 (2.06–2.73) | 16.57 (16.43–16.82) |
| Extended magnifier | 29.2 (27.5–34.0) | 86.1 (76.4–108.4) | 19.3 (17.3–24.7) | 2.06 (1.98–2.26) | 16.65 (16.02–16.73) |
| Collection of 41 | 33.5 (27.7–39.7) | 139.0 (134.2–189.9) | 19.6 (17.2–22.3) | 2.15 (1.94–3.88) | 16.68 (16.18–17.22) |

The first three columns time client submission. Unchanged is the median
of frames 6–9 in each boot. The four plain frames had zero uploads.
Four descriptions on frame five produced one upload and one put.
The next two frames sent no puts.

Measure from before acquisition through submission and through the final
frame acknowledgement. The latter includes display scheduling. The
collection client unpacks the same temporary encoding as the study.
These figures do not predict the cost of the eventual generated artwork.

| Warm layout | Resource | Binds and draws each | Through submission (µs) | Through readback (ms) |
| --- | --- | --- | --- | --- |
| Magnifier | Base magnifier | 2 | 111.5 (108.0–157.0) | 1.84 (1.76–1.96) |
| Magnifier | Extended magnifier | 2 | 140.0 (108.5–164.5) | 1.92 (1.82–2.01) |
| Alternating | Base × 41 | 433 | 799.5 (314.0–835.0) | 7.10 (6.23–7.22) |
| Alternating | Extended × 41 | 433 | 820.0 (393.5–851.5) | 7.10 (6.42–7.25) |
| Alternating | Collection of 41 | 433 | 379.5 (320.5–831.5) | 6.25 (4.91–7.06) |
| Grouped | Base × 41 | 218 | 851.5 (325.5–861.5) | 6.99 (6.10–7.02) |
| Grouped | Extended × 41 | 218 | 755.0 (353.0–861.5) | 6.84 (6.11–6.98) |
| Grouped | Collection of 41 | 3 | 539.5 (409.0–854.0) | 6.31 (5.33–6.75) |
| Mixed | Base × 41 | 27 | 452.0 (216.5–545.0) | 4.82 (4.25–4.93) |
| Mixed | Extended × 41 | 27 | 336.0 (250.0–543.0) | 4.34 (4.11–5.13) |
| Mixed | Collection of 41 | 25 | 542.0 (471.0–584.0) | 4.79 (4.41–5.23) |

Count actual group 0 binds and draws in `std.paint.submit`. Time from
resource sync through `gpu.frame` and separately through SDR readback,
before display presentation. These are guest elapsed times including
queueing. For each warm comparison take the median of 14 frames per
boot, dropping the first two in the layout. The magnifier uses frames
7–20. The partial presents are outside all warm samples.

The 216 alternating pairs still require 433 draws. Even when grouping
brings that to three, the frame ranges overlap. Keep the separate
outline texture, text cache and ordinary paint order.

## Pixels

Compare full-frame hashes of the same grid in both inks at 1× through
4× in half steps. All seven matched across the base, 41 singletons and
one collection. The ordinary UI assets window with the magnifier also
matched at every scale for all four combinations of sender and host.
The two builds of that client were byte-identical. A retained
768 × 64 half-float frame with shape 1 matched byte for byte after the
entry was reused, and again with the same shape drawn as a singleton.
