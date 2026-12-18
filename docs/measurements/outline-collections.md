# 2026-12-18, M4, outline collections in bytes, draws and frame time

**Use one separate texture for a collection. Keep the glyph cache as it
is.** The [41 prepared drawings](icon-outlines.md) took one sender slot,
50,176 texture bytes and no retained geometry mapping after upload.
Five boots gave 4.20 ms per warm Home frame, against 4.17 ms with the
stock atlas. A dense file list alternated 216 icons with their labels
using either representation. Grouping the draws cut 433 calls
to three, with no consistent frame time saving across boots.

This is a scratch experiment on [91fd235f](https://github.com/playbit/garden/commit/91fd235fd3e70c0ead86f599ddf25bc510ef0588)
for the [M4 outline target](../scene.md#outline-collections) and A9
reachability. The shipping protocol and artwork are unchanged.

## Smallest representation tried

Keep the 56-byte resource descriptor, 192-byte node and existing
`OutlineResource` kind. The data is one 256-texel-wide RGBA8Unorm
texture. A texel holds a little-endian 32-bit word. Put **N + 1 absolute
word offsets** at the front. The first offset is N + 1, so it also gives
the count. Offsets i and i + 1 delimit shape i. The final offset excludes
zero padding to the next 256-word boundary. Hash the entire padded image.
A singleton starts with `[2, end]`. Pass 2 to `outline.prepare` and select
shape zero. There is no per-shape alignment or extra count, handle or
message.

Use the existing `row_first` word as the zero-based index for OUTLINE.
It keeps its line meaning for GLYPH_RUN and stays zero elsewhere.
The kit scales the padded bounds relative to the logical design box,
including any overhang. At size 16, file is shape 16 in this fixture,
with rectangle (x + 0.25, y − 0.75, 15.5, 17.5). Its prepared words
start at 42 + 4,276. The scene never sees a name, design box or
black/white policy.

```mermaid
flowchart LR
    U["First file icon at size 16"] -->|"One asset before any puts"| A["41 shapes and 42 offsets"]
    A -->|"Hash and check all ranges"| R["Store entry and texture"]
    U -->|"Hash, index 16, padded rectangle, ink"| N["OUTLINE"]
    N -->|"Check sender and index"| R
    R -->|"Snapshot word 4318 and texture binding"| P["paint.contour"]
```

This changes the meaning of bytes on the wire. An old singleton starts
with a band header. An old reader also rejects a nonzero index. A cutover
must coordinate the kit, store, C mirror in `tests/scene.h`, native and
G fixtures, inspectors and retained client binaries. Separate the raw
path checks used by canvas and text from collection validation. There
is no compatibility reader in this experiment.

### Admission and lifetime

The first successful icon addition queues one asset. Local installation
and remote transmission still precede the first change or ring flush.
Keep the name across frames, including frames without icons. Retire
the pending asset at final acknowledgement. The scene retains the
resource until release and last use or disconnect.

1. Check ordinary format, size and dimension constraints before mapping.
   Limit N to 1–256 for this trial. With 16 headers, 256 curves, up to
   16 entries per curve and 255 crossings, the ceiling is 5,135 words
   per shape and 5,137 rows in total. Check directory fit before reading
   any endpoints. Require consecutive, increasing, in-bounds ranges
   of at least 19 words. Check each shape using only its slice. Retain
   all band, segment, mark and index checks and require exact consumption
   through the last band. Reject extra rows and nonzero tail padding.
2. Use the ordinary private copy for a remote outline and the local
   asset in Home. Hash every sender's bytes. Validate geometry once
   on first entry for that hash and descriptor. Cache the directory in
   the resource's existing 8,192-byte colour-font lookup area. The two
   kinds are exclusive. Keep ordinary sender and release bits, the 192
   sender slots and the 64 MiB per-client limit. Check ownership, kind
   and index before unlinking an old node.
3. Share one pending object and GPU binding per immutable outline entry.
   Use the first position of its existing per-scene block, independent
   of which sender arrived first. Drop the mapping after upload. Follow
   the entry serial through the existing texture retirement path, so a
   sender change alone cannot invalidate a survivor's texture. Resolve
   the index into the placed row while building each snapshot. An older
   frame can then draw again after slot reuse with its own offset and
   binding.

## Memory and acquisition

| Remote payload | Slots per sender | Texture uploads | Texture bytes | Object bytes per copy, page rounded | Mapped bytes retained after upload |
|---|---:|---:|---:|---:|---:|
| No icon | 0 | 0 | 0 | 0 | 0 |
| Stock image, 71 icons | 1 | 1 | 2,621,440 | 2,621,440 | 2,621,440 |
| 41 collections of one | 41 | 41 | 69,632 | 167,936 total | 0 |
| One collection of 41 | 1 | 1 | 50,176 | 53,248 | 0 |

The texture column counts bytes submitted for live textures. The mapping
column sums live object view lengths in the store after sync. Neither
measures driver residency or process RSS. The stock image keeps the
sender's mapping. Each remote outline has a sender object and a private
copy during admission. Page totals use 4 KiB objects and exclude staging
and allocation metadata. Home already held a 6,586,368-byte picture.
Its two live textures totalled 6,636,544 bytes with the collection and
9,207,808 with the raster atlas. Mappings totalled 6,586,368 and
9,207,808 bytes respectively.

The no-icon client `tests.color_atlas` kept the same eight blob
dependencies. Neither icon builder was reachable and the bounds table
was absent from the linked symbols. The binary grew from 267,420 to
268,060 bytes. The common emitter still handles an outline icon.

The collection is 168 directory bytes + 49,184 prepared bytes + 824
padding bytes. Its SHA-256 was
`1bcf491bbf3515a17f84e41ac2df7a4ee9ff75d795092c2adebd27ce1f4eedf1`.
The [original 68,608 bytes](icon-outlines.md) for separate outlines
omitted the two-word singleton directories. One extra row was needed
across the 41. Two senders of the collection consumed two charges of
50,176 bytes but shared one entry and one upload. The second paid for
copy and hash again, with zero band checks. A fresh entry after last
release required a fresh upload.

| Remote operation, µs | Stock image | Collection | 41 singletons |
|---|---:|---:|---:|
| First description through send, no icons | 28 (25–37) | 35 (27–44) | 56 (39–76) |
| Fifth description through send, first icon | 1,585 (1,438–1,813) | 132 (115–245) | paced |
| Unchanged icon through send | 19 (18–22) | 21 (16–27) | 20 (17–23) |
| Store SHA-256 | 885 (840–940) | 16 (16–35) | 34 (34–36) |
| Store directory and geometry check | — | 27 (19–33) | 40 (37–43) |
| First icon composite including readback | 3,104 (2,682–5,747) | 2,150 (1,894–2,299) | paced |

The client clock starts after window negotiation and stops after
submission, before acknowledgement. The fifth description takes four
layout passes. Unchanged samples use the next four frames. The scratch
client spent 89 µs (74–195) creating, mapping and filling the collection
from a temporary two-nibble encoding, then 16 µs (16–17) hashing it.
This says little about the eventual stored format. Store times exclude
copying. Singleton verification and hash figures sum the 41 operations.
An unpaced trial filled the channel and failed in `sendresource`. Five
intervening presents, one every eight sends, took the control to
84 ms (83–84) on first use. Exclude it from latency comparisons.

In five more boots, 1,000 checks per boot of the hot fixture took
18.6 µs each (18.2–22.0). Repeating the 256-curve path in
`tests.text.maxoutline` 256 times gave 5,133 words per shape and
5,258,240 bytes. One geometry check per boot took 2.56 ms
(2.47–3.54). The cap bounds real admission work. A collection that
large would put milliseconds on its first frame even before upload.

## Binding and frame cost

| Workload | Asset | Group 0 binds and draws each | Through submission, µs | Through readback, ms |
|---|---|---:|---:|---:|
| Alternating list | Raster | 433 | 322 (318–360) | 5.17 (4.04–6.20) |
| | Collection | 433 | 318 (312–410) | 5.99 (4.17–7.00) |
| | Singletons | 433 | 345 (326–431) | 6.10 (5.44–6.30) |
| Same list grouped | Raster | 3 | 356 (348–441) | 5.03 (4.14–6.07) |
| | Collection | 3 | 337 (328–572) | 5.89 (3.47–6.32) |
| | Singletons | 218 | 350 (329–354) | 5.78 (3.55–6.05) |
| Mixed window | Raster | 25 | 232 (214–307) | 3.87 (3.83–4.82) |
| | Collection | 25 | 225 (221–259) | 4.15 (3.90–4.33) |
| | Singletons | 27 | 267 (222–407) | 4.26 (4.02–4.52) |
| Local Home | Raster | 31 | 204 (181–246) | 4.17 (4.00–4.21) |
| | Collection | 31 | 196 (187–216) | 4.20 (4.13–4.21) |

Count actual group 0 binds and draw calls inside `std.paint.submit`,
including the surrounding scene. No extra backdrop binds occurred.
Timers start immediately before resource sync and composition, ending
after `gpu.frame` or after SDR readback, before display presentation.
These are elapsed times in the guest. They include queueing and the
latter includes GPU completion.

The grouped list estimates the opportunity from avoiding texture
switches. It changes traversal too. Paired by boot, alternating minus
grouped was +0.09 ms (−1.25 to +2.64) for the collection. Its slowest
sampled warm alternating frame took 9.34 ms. The draw count warrants
watching on other hosts. Here the time difference changes sign and
the raster kit already incurs those binds. Keep the texture separate
unless a target device shows a repeatable bottleneck.

## Reproduction and scope

Use the [usual M5 Max Garden VM](README.md#the-usual-machine), macOS
27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB guest pages, four vCPUs,
2 GiB, EL0 without nesting. Use incognito boots, the Mac GPU and
1280 × 800 SDR readback at 1×. Compile scratch G source trees with
`_build/lang build` and the Makefile's `_build/app.env` backend.
Report the median of five per-boot medians with their minimum and
maximum. Rotate remote variants and alternate Home builds. Exclude
development probes from the series.

- Use the [geometry experiment](icon-outlines.md) in concept order.
  Only 36 names match the stock 71. Map missing Home names to the
  fixture placeholder. Keep artwork and temporary encoding out of the
  repository. Compare geometry placement against today's individual
  outlines. Raster timings use the stock artwork.
- For each remote boot draw four plain frames, then a file icon for
  five frames. Next draw 16 frames each of three layouts, omitting
  the first two of each for warm timing. In six 204-unit columns of
  36 rows at pitch 21, alternate a 16-unit icon and a label with a
  six-unit gap. Cycle folder, file and binary with Documents, Notes.txt
  and Preview.bin. Repeat with all icons before all text at the same
  positions. Frame hashes agreed between orders. The mixed window has
  a four-icon toolbar, ten sidebar rows and 24 lines of body text.
- In local Home first exercise late use, replacement by another index,
  removal, explicit release and reacquisition through the normal
  description and install paths. Force redraws of the real desktop
  without changing its contents. Sample composites 13–31.
- A separate grid used all 41 shapes in both inks at 1× through 4× in
  half steps. Frame hashes agreed at every scale across the collection,
  41 singleton collections and 41 original single outlines on the stock
  compositor. At 1× the collection grid took two draws and the singleton
  grid took 84. This checks packing and placement for the same input.
  Artwork conversion and interaction design are separate experiments.

## Machinery

The scratch diff against the base, excluding counters and harnesses,
was +19/−4 lines in `std.outline`, +3/−1 in `std.ui.vector`, +22/−14
in the store and +3/−2 in the host. That adds one directory walk, a
kind-specific use of the existing metadata buffer, a checked index,
a snapshot offset and a shared binding for immutable outlines. It
removes the word-zero draw assumption, per-shape row rounding within
a collection and duplicate uploads for identical outline senders.

Clang's AArch64 record layouts gave 272 bytes per resource entry,
920 per store node and 592 per placed row before and after. Simply
adding the offset took the row to 600 bytes, costing 459,520 bytes
across two 28,720-row buffers. An i32 resource index (−1 or 0–191)
and a u32 first word fit in the old index's eight bytes.

The trial kit adapter was +22/−14 lines in `std.ui`, plus a fixture
loader and name mapping excluded from that count. It used 656 bytes
for 41 bounds and kept the 752-byte layout element. A production kit
could read those bounds directly from its artwork metadata. Icon draws
lose raster tile coordinates, the second ink row and source flipping.
The ordinary asset queue, release rules, image drawing, painter, shader,
glyph cache and scene message set need no additions. The experiment
does not count removal of the general state override or any generator
changes.
