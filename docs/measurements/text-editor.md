# 2026-12-25, scoped text editing

2026-12-25. Five disposable boots on pbmini1, Apple M4 Pro, macOS
27.0.1 (26A434), 16 KiB host pages, Linux 7.3.3 in Virtualization.framework,
EL0 cells, no nesting. Shared machine, load averages 4.11 / 8.54 / 7.17
before the build. Staged tree `b35cf376493023123b31c1c6afa4755a9f9065e4`
on `0294abd90`, gmake -j3, GARDEN_TEST_JOBS=3. The standalone editor
binary was 365,388 bytes. Hello ran at 1,108 ns synchronous and 5 ns batched.

Run the [headless two-program test](../running.md#editing-a-supplied-text-file)
five times. Each [guest](../../src/tests/text_editor/guest.g) times its
first refresh after attachment and each successful save using monotime.
Read includes lookup, head check, payload, close, validation and setting
the field. Save includes a fresh request ID, conditional replacement, one
write, synchronous close and updating the saved bytes. These are elapsed
microseconds through the reply. They exclude launch, keystrokes, drawing
and the other application's refresh. No separate visibility or physical
disk flush latency was measured.

| Operation in test order | Bytes | Median µs | Range µs |
|---|---:|---:|---:|
| Open SVG | 73 | 304 | 292–316 |
| Replace SVG color | 73 | 9,592 | 9,371–9,671 |
| Open settings sample | 20 | 418 | 373–2,729 |
| Save malformed sample | 19 | 9,565 | 9,466–9,628 |
| Repair | 20 | 9,529 | 9,465–10,456 |
| Save after rename | 21 | 15,334 | 9,629–16,351 |

Each row has five observations. The last save follows more publications
in the same store. This sequence does not isolate the cost of rename.
The caller and guest use two sessions at a time. There is no observer in
this run. The SVG is an ordinary file. Matching its descriptor digest to
the replacement checks the payload, without measuring a project commit
or a build.

## After comparison and supplier fixes

Repeated on the same machine with staged tree
`76912ac0e300f4b6d028a68623652b76bf9e02a6`, including a 4096-LF comparison
before the SVG save. Load before build was 11.31 / 8.09 / 7.16.
Editor binary 367,916 bytes. Hello 1,198 ns synchronous and 6 ns batched.
Five fresh boots, same timer boundaries. No speed comparison intended.

| Operation | Median µs | Range µs |
|---|---:|---:|
| Open SVG | 373 | 335–440 |
| Replace SVG color | 10,751 | 10,384–14,553 |
| Open settings sample | 597 | 544–2,394 |
| Save malformed sample | 10,455 | 9,475–12,448 |
| Repair | 10,502 | 10,410–23,204 |
| Save after rename | 10,482 | 10,467–16,122 |

## Opening through Home

The [launch test](../running.md#editing-a-supplied-text-file) starts its
timer just before Home asks for the file session and stops at the first
Present from the editor. Includes a checked file lookup, startup of the
preloaded starter and editor, the scene handshake, opening the document
and issuing the first frame. The supplier answers scene messages. This
excludes preparation, display, GPU work and rendering in the compositor.

Five disposable boots on pbmini1 as above, staged tree
`2472ec48dea83dd8b5fda8b7eb33bfe63ada5d81` on #774 with the launch changes.
2,508, 2,580, 2,597, 2,649 and 2,524 µs, median 2,580 µs. Hello ran at
1,192 ns synchronous and 6 ns batched. The starter was 80,692 bytes and
the editor 367,916 bytes. This path uses a scoped session and one buffered
close channel. Regular program launches receive their two scene endpoints.

## Automatic refresh

[Launch test](../running.md#editing-a-supplied-text-file) on the same
pbmini1 host, staged tree `e4bcd1de68a3d0a3fa8ebd4405af1e16ec585ae2`
with #778 at `99aebee1f` and #781. Load 22.18 / 25.71 / 21.13 before
the build, gmake -j2. Hello 1,180 ns synchronous and 6 ns batched.
Editor 375,884 bytes, starter 80,964 bytes.

| Five fresh boots | Median µs | Range µs |
|---|---:|---:|
| Request to first Present | 3,251 | 2,240–3,453 |
| Supplier receives repair reply to receiving refreshed Present | 413 | 380–539 |

The supplier wrote CRLF text, received a frame, wrote a valid 21-byte
settings document, then timed receipt of the next Present after SYNC
returned. Publication and the wake may precede the reply. This measures
the delay still visible to the supplier, excluding the GPU and display.
Appending a question mark and saving checked that the field contained
the repaired bytes. All seven remaining sessions could be acquired again
after closing. A window now occupies two of the service's eight sessions.
With one supplier session held, three such windows fit before other users.

In an offscreen standalone run on Apple M5 Max (macOS 27.2, 16 KiB pages,
same guest and virtualization), two `garden cells`
samples two seconds apart after saving the icon showed unchanged exit
counts for the supplying cell (52), filesystem (197) and editor (575).
All three were waiting. This checks for idle polling over that interval.

## After protecting queued input

Same pbmini1 recipe, staged tree
`46e515b51343c71fa1587d1af026fec89cd6b8aa`. The editor now reads queued
scene input before applying new text and keeps observing when a revision
arrives without a body. Hello 1,208 ns synchronous and 6 ns batched.
Five fresh boots took 2,814, 2,970, 2,798, 3,129 and 2,744 µs through
first Present (median 2,814 µs). From repair reply to refreshed Present
the intervals were 422, 597, 505, 553 and 652 µs (median 553 µs).
The shared host and overlapping wake and reply make these samples
unsuitable for inferring the cost of the input check.
