# Scalable text and icons in Garden

The UI kit shapes all of its text on the CPU, horizontal Latin in Inter
at the weight asked for, and shapes and paints mixed text and Noto COLRv1
emoji. The remaining experiment concerns GPU shaping.

## Implemented rendering and editing

| Path | Contract and checks |
|---|---|
| Outlines | G prepares closed quadratic contours and indexed bands. The coverage shader draws glyphs and [custom paths](../src/std/ui/vector.g) at multiple sizes. [World-space text](running.md#world-space-text-and-depth) |
| Stock icons | The kit still samples [raster tiles](scene.md#icons-on-first-use). [M4](scene.md#outline-collections) moves them to the contour painter with a separate immutable texture. [UI asset test](../src/tests/ui_assets.g) |
| Shaping and editing | The client shapes a whole run before splitting it into scene records. Glyph IDs, advances, offsets and UTF-8 clusters drive wrapping, hit testing and grapheme editing. [Shaper](../src/std/text.g) · [Home acceptance](../tests/home-latin.py) |
| Variable weight | Inter supports weights 100–900 with optical size fixed at 14. Shaping and painting use the same normalized weight. Prepared outlines are keyed by face, weight and glyph. [Variable text fixture](running.md#animated-variable-text) |
| Color emoji | The renderer prepares visible glyphs on demand. The full-face suite checks the runtime painter against HarfBuzz/Cairo for all 4,012 Noto base glyphs at two sizes. [Gradient, mask and flag checks](../tests/noto/README.md#pixel-acceptance) · [Font identity and reuse](../tests/noto/README.md#runtime-cache) · [Changing GUI text measurements](measurements/gui-color-text.md) |

```mermaid
flowchart LR
    S["UTF-8 and font instance"] --> R["Positioned glyph run"]
    R --> U["Layout and caret"]
    R --> D["Desktop draw"]
    F["Font outlines and color paints"] --> P["Prepared vector cache"]
    P --> D
```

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
