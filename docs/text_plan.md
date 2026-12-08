# Scalable text and icons in Garden

The UI kit shapes all of its text on the CPU, horizontal Latin in Inter
at the weight asked for, and shapes and paints mixed text and Noto COLRv1
emoji. Remaining work covers
one test-suite cleanup and a GPU shaping experiment.

## Implemented rendering and editing

| Path | Contract and checks |
|---|---|
| Outlines and icons | G prepares closed quadratic contours and indexed bands once. The coverage shader draws glyphs and UI icons at multiple sizes. [World-space text](running.md#world-space-text-and-depth) · [UI asset test](../src/tests/uiassets.g) |
| Shaping and editing | The client shapes a whole run of text it shows before splitting it into scene records. A text field's text is the compositor's, which shapes its rows with the same shaper at each draw. Glyph IDs, advances, offsets and UTF-8 clusters drive wrapping in both, and hit testing and grapheme editing in a field. [Shaper](../src/std/text.g) · [A field's engine](../src/std/scene/field.g) · [Home acceptance](../tests/home-latin.py) |
| Variable weight | Inter supports weights 100–900 with optical size fixed at 14. Shaping and painting use the same normalized weight. Prepared outlines are keyed by face, weight and glyph. [Variable text fixture](running.md#animated-variable-text) |
| Color emoji | The renderer prepares visible glyphs on demand. The full-face suite checks all 4,012 base glyphs of the pinned Noto face against HarfBuzz/Cairo at two sizes. [Full-face suite](../tests/noto/README.md) |

```mermaid
flowchart LR
    S["UTF-8 and font instance"] --> R["Positioned glyph run"]
    R --> U["Layout and caret"]
    R --> D["Desktop draw"]
    F["Font outlines and color paints"] --> P["Prepared vector cache"]
    P --> D
```

## Remaining rendering work

Move the three-glyph prototype's unique gradient, mask and flag-detail
checks into the full-face suite, then remove the prototype, its subset
font and the separate build target. Keep runtime font identity and
cross-size reuse covered by the cache tests. The next performance question
is the cost of repainting a complex glyph repeatedly at the same size.
[Prototype checks](../tests/colrv1/README.md) · [Runtime cache tests](../tests/noto/cache.py) · [Changing GUI text measurements](measurements/gui-color-text.md)

## Experiment. When does GPU shaping pay for itself?

Implement a compute prototype for horizontal left-to-right Latin text
and batch independent runs. Use the same validated font data, feature
selection and output contract as the CPU shaper. Measure two callers with
different needs. A Home field needs positions on the CPU for layout and
editing. A scene with many changing world-space labels can consume them
directly on the GPU.

**Acceptance criteria**

- Compare the prototype's glyph IDs, cluster mappings, advances and offsets
  against the CPU shaper on every benchmark input before comparing timings.
- Measure one field edit and sweep the number of changed world-space runs
  per frame at recorded run lengths. Give both paths the same unchanged
  runs to reuse. Include preparation, upload, dispatch, synchronization and
  readback wherever the caller needs them. Measure through the point where
  layout or drawing can consume the result.
- Report the hardware, workloads, end-to-end latency and throughput for
  both paths. Give the latency of a single field edit and identify the
  crossover in changed world-space runs per frame. If one path wins
  throughout the measured range, report that range. Use the results to
  decide whether a production caller should use compute.
