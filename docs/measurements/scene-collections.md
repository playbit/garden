# 2026-12-18, M4, outline collection admission and drawing

One collection of 41 prepared shapes used one sender slot, one
50,176-byte texture upload and no retained geometry mapping. Two
clients sending that collection paid for two holds and still used a
single upload. This measures scene resources. The shipping kit and
Home continue to use the raster atlas.

## Workloads

Start at `d7e5ef7cc`. Compare its compositor and client against the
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
  same prepared words in concept order. Use the base single-outline
  format, 41 singleton collections, then one collection. A scratch
  client supplies the geometry and placement. The last two use the same
  production reader. The two 41-send controls need five intervening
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

| Resource | Holds / uploads per client¹ | Charged and uploaded bytes | Hash (µs) | Geometry check (µs) |
| --- | --- | --- | --- | --- |
| Base magnifier | 1 | 1,024 | 0.8 (0.7–1.1) | 0.5 (0.5–0.9) |
| Singleton magnifier | 1 | 1,024 | 1.0 (0.8–1.0) | 0.8 (0.7–1.1) |
| Base × 41 | 41 | 68,608 | 31.6 (29.0–33.3) | 22.5 (20.5–29.2) |
| Singleton × 41 | 41 | 69,632 | 30.6 (29.0–39.1) | 33.0 (29.7–46.7) |
| Collection of 41 | 1 | 50,176 | 16.7 (16.1–30.5) | 19.5 (19.1–27.9) |

¹ One client per timing run, one upload per hold. Sum the two timers
around SHA-256 and validation separately across the sends in each
boot. In a separate stress run, validating 256 copies of a 5,133-word
shape (5,135 rows, 5,258,240 bytes) took 4.14 ms once.

Two live clients each paid one slot and 50,176 bytes for the same
collection. The second hash took 16 µs in both exit orders. The
geometry check was skipped. Replacing the second client kept the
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
| Base magnifier | 27.3 (23.5–105.6) | 76.1 (61.2–77.4) | 19.5 (15.1–21.9) | 1.84 (1.54–1.97) | 16.71 (16.37–16.86) |
| Singleton magnifier | 24.5 (22.4–39.5) | 81.5 (63.5–202.7) | 16.6 (13.9–21.7) | 1.85 (1.59–2.10) | 16.76 (16.72–17.00) |
| Collection of 41 | 28.4 (25.5–39.5) | 106.9 (100.7–188.5) | 19.2 (14.5–22.6) | 1.98 (1.92–2.71) | 16.54 (15.87–16.84) |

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
| Magnifier | Base magnifier | 2 | 116.0 (83.0–180.5) | 1.72 (1.41–1.99) |
| Magnifier | Singleton magnifier | 2 | 152.0 (69.5–159.5) | 1.56 (1.46–2.14) |
| Alternating | Base × 41 | 433 | 522.5 (407.5–780.5) | 6.32 (5.46–6.93) |
| Alternating | Singleton × 41 | 433 | 390.0 (284.5–704.5) | 6.25 (6.03–7.07) |
| Alternating | Collection of 41 | 433 | 411.5 (274.5–699.0) | 6.57 (6.06–6.88) |
| Grouped | Base × 41 | 218 | 368.5 (261.5–568.5) | 5.75 (5.43–6.86) |
| Grouped | Singleton × 41 | 218 | 428.5 (301.5–654.0) | 6.50 (5.81–7.02) |
| Grouped | Collection of 41 | 3 | 615.0 (333.0–830.5) | 6.51 (6.07–6.88) |
| Mixed | Base × 41 | 27 | 192.5 (159.0–554.0) | 4.72 (3.63–5.35) |
| Mixed | Singleton × 41 | 27 | 290.0 (188.5–469.5) | 4.41 (3.88–4.54) |
| Mixed | Collection of 41 | 25 | 275.5 (205.0–498.5) | 4.35 (4.08–4.75) |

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
matched its base at every scale. A retained 768 × 64 half-float frame
with shape 1 matched byte for byte after the entry was reused, and
again with the same shape drawn as a singleton.
