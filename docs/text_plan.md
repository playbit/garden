# Scalable text and icons in Garden

Build a shared quadratic outline renderer, use it for a proportional Latin
text field in Home, then add variable fonts and color emoji. These projects
build on M7's WebGPU path. Implement the font reader, shaper, outline
preparation and UI integration from scratch in the G source tree, with the
WGSL shader source alongside its G caller. The GPU shaping experiment can
start after the CPU shaper passes project 2. Projects 3 and 4 can proceed
independently of that experiment and of each other.
[M7](m7.md) · [Current text layout](../src/std/text.g) · [Home and the UI kit](home.md)

Two values connect the projects. A **positioned glyph run** belongs to one
font instance and carries glyph IDs, fractional advances and offsets, and
the UTF-8 byte clusters that produced them. The UI uses it to measure a
line and place the caret. A **prepared outline** holds bounds, curves and a
spatial index in local coordinates. A monochrome glyph and an icon use the
same representation and coverage shader. Ink and placement belong to the
draw, so one upload serves multiple colors, sizes and transforms.

```mermaid
flowchart LR
    T["UTF-8 and font instance"] --> S["CPU shaper in G"]
    S --> R["Positioned glyph run"]
    R --> U["Line layout and caret positions"]
    R --> D["Draw placed outlines"]
    G["TrueType glyph contours"] --> P["Prepare curves and bands"]
    I["G icon contours"] --> P
    P --> O["Cached outline"]
    O --> D
    D --> F["Fragment coverage and ink"]
```

## 1. Draw a scalable glyph and a UI icon

Use upright Inter Variable 4.1, the intended default face for Garden and Home,
for projects 1 through 3. The [bundled test subset](../tools/ui-assets/README.md#inter-variable)
preserves its default TrueType outlines and nominal horizontal advances.
Read the character map, horizontal metrics and `loca`/`glyf` tables in G.
Resolve composite glyphs and implied on-curve points in the font reader.
Bound table reads, component expansion and curve counts before preparing
GPU data.

The renderer accepts closed contours of straight lines and quadratic Bézier
segments. Use nonzero winding for fills. Build horizontal and vertical
bands of curve indices once per outline. The fragment shader uses the bands
to find candidate curves and compute antialiased coverage on a bounding
quad. Author a magnifying-glass icon directly as contours in G. This gives
the renderer a second caller while keeping its input small enough to write
by hand. SVG documents, SVG fonts and stroke expansion are outside this
project. [Slug algorithm and reference shaders](https://github.com/EricLengyel/Slug) · [HarfBuzz draw and paint paths](https://harfbuzz.github.io/harfbuzz-hb-gpu.html)

**Acceptance criteria**

- Draw the `EXIT` sign from outlines. The existing near, far, oblique and
  partially occluded views pass their projected bounds, visibility and
  reversed draw-order checks. Draw a label at Home's 11-unit design size
  and inspect unhinted stems and counters at display scale.
  [World-space text test](running.md#world-space-text-and-depth)
- Draw the icon through the UI kit at 16 units and enlarged from the same
  uploaded outline. Sample the transparent center, solid rim and partial
  edge coverage. The diagonal handle stays joined at both sizes.
  [UI asset test](../src/tests/uiassets.g)
- Compare a glyph-only batch before and after connecting the icon caller.
  The same glyph instance stride, shader, resource lookups and draw count
  serve both versions. Recoloring or scaling reuses the prepared curves.
- Exercise a composite glyph, a space with an advance and empty ink, and
  malformed table offsets or cyclic components. The reader reports invalid
  input before it reaches the renderer.

## 2. Shape and edit Latin text on the CPU

Implement horizontal LTR Latin shaping in `std.text`. Select the script,
language and features for the chosen face. Apply its ordered GSUB
substitutions and GPOS positioning, including the GDEF classes those
lookups use. Choose the face and fixtures so they exercise ligatures, pair
kerning and mark attachment. Bidirectional layout and other script-specific
shapers are later work. [OpenType layout](https://learn.microsoft.com/en-us/typography/opentype/spec/chapter2)

Shape in the client that lays out the text. Keep the UTF-8 source and its
mapping to glyphs. The UI uses advances for wrapping and alignment, ink
bounds for painting, and grapheme boundaries for editing. Submit positioned
glyphs for the desktop to draw. Replace the kit's fixed-column width and
caret calculations and the scene host's byte-count hit bounds on this path.
Shape the run before splitting it into scene messages so the payload limit
cannot break a ligature or a mark attachment.
[UI layout and fields](../src/std/ui.g) · [Scene hit testing](../src/std/scene/host.g) · [Desktop drawing](../src/sys/desktop/gpu.g)

**Acceptance criteria**

- In a cell with only its boot console, shape `AV`, `office`, and a base
  with a combining mark that requires positioning in the chosen face.
  Compare IDs, advances, offsets and UTF-8 clusters with host `hb-shape`
  at matching font, scale, language and features. Include empty input and
  retain the existing malformed UTF-8 byte-consumption test.
  [Text test](../src/tests/text.g)
- In a Home field, move the caret through a ligature and past a decomposed
  accent, then delete the accented grapheme in one step. Verify caret and
  selection positions against the drawn run. In a narrowing paragraph,
  verify the wrap point, visible ink and hit bounds agree with the final
  line positions. Repeat with a cluster crossing a scene payload boundary.
- Redraw an unchanged line and observe reuse of its run. Editing the text
  updates both layout and drawing from the new run.

## 3. Vary one font axis

Garden varies Inter’s weight from 100 to 900, with optical size fixed at
14. The shaper and desktop use the same normalized coordinate for outlines,
advances and positioning. The desktop keys prepared geometry by face,
normalized weight and glyph ID. Point size is applied at draw time.
[OpenType font variations](https://learn.microsoft.com/en-us/typography/opentype/spec/otvaroverview)

**Acceptance criteria**

- At the axis minimum, default, an interior value and maximum, compare
  resolved outline points and shaped metrics with host reference values
  for the same font. Include a glyph whose outline varies and check any
  advance or positioning change present in the fixture.
- Adjust the axis beside editable text. Each frame's ink, wrap positions
  and caret must come from the same instance. Draw that instance at two
  sizes and verify that it reuses its uploaded outline.

## 4. Shape and paint color emoji

Target the full 2D Noto Color Emoji COLRv1 face, including flags. Pin version
2.057 of `Noto-COLRv1.ttf` (4,012 color glyphs). Its single CPAL palette
supplies solid fills and linear and radial gradients with clamped ends. Its graphs also
use transformed outlines, ordered layers, clip boxes, source-in masks and
soft-light shading. Keep a reproducible inventory of the paints and bounds
when updating the font.
[Pinned face and license](https://github.com/googlefonts/noto-emoji/tree/99701e07d3d1fe1bdbcdb14964547f0fd592966f/2D/fonts) · [OpenType COLR](https://learn.microsoft.com/en-us/typography/opentype/spec/colr)

Select Inter or Noto for a supported emoji sequence as a unit. Keep the
original UTF-8 clusters for editing and one advance for a shaped emoji.
Lay out each run with its face's metrics. Prepare and share the color
glyph's vector data across sizes. Evaluate gradients in paint coordinates,
interpolate premultiplied linear-light color, and composite source and
backdrop in isolation before drawing onto the desktop's linear P3 target.
[CPAL interpolation](https://learn.microsoft.com/en-us/typography/opentype/spec/cpal#interpolation-of-colors) · [Unicode emoji sequences](https://unicode.org/reports/tr51/)

```mermaid
flowchart LR
    S["Sequence and selected face"] --> G["Shaped base glyph and advance"]
    G --> L["Layout and caret"]
    G --> P["Cached COLRv1 paint graph"]
    O["Quadratic outline coverage"] --> P
    C["CPAL colors and gradient stops"] --> P
    P --> I["Isolated composite"]
    I --> D["Desktop"]
```

**Rendering prototype acceptance**

- Render 🔮, 🇸🇪 and 🇪🇨 from the pinned face in a Garden GPU cell at 24
  and 128 pixels per em from the same uploaded geometry. Compare each
  glyph on black and white and compare its alpha with an independent
  renderer. Check the crystal ball's linear and radial gradients, the
  Swedish flag's mask and soft-light shading, and the detail and outer
  bounds of Ecuador's flag. Oversized outlines must preserve winding across
  work splits and the complete paint sequence must fit.
- Record the fixture, render recipe, prepared geometry and paint storage.
  Keep the prototype isolated from the monochrome text pipeline.
  [Prototype and reference check](../tests/colrv1/README.md)
- When Project 4 is complete, move any remaining gradient and flag-detail
  checks into the full-face suite, then delete the three-glyph prototype,
  its subset font and the `colrv1` build target.

**Full-face acceptance**

- Account for every base glyph and reachable paint in the pinned font.
  Exercise the entire repertoire through preparation and rendering. Check
  clip boxes, palette alpha, transforms and composites against reference
  images, including the largest graphs. Document font packaging, cache
  limits and the handling of unsupported sequences. The full-face rendering
  test prepares all 4,012 base glyphs and compares each with HarfBuzz/Cairo
  at 32 and 128 px/em. [Font packaging and rendering test](../tests/noto/README.md)
- In mixed Latin and emoji text, check text and emoji presentation selectors,
  skin tones, a joiner sequence, a keycap and regional-indicator flags.
  Compare face selection, glyph IDs, advances and UTF-8 clusters against
  reference shaping. In a Home field check the following Latin glyph's
  position and move the caret past or delete each emoji as one grapheme.
  Home now exercises these cases against HarfBuzz and checks both flags
  and the following Latin glyph on the rendered frame. [Home acceptance test](../tests/home-latin.py)
- From an empty compositor cache, supply Noto and an independent COLRv1
  face at runtime. Verify distinct ink for the same glyph ID in both
  faces and reuse of their uploaded vectors at a second size. The stock
  image carries font bytes and prepares visible glyphs on demand.
- The GUI benchmark changes 48 rows per frame in two Inter weights,
  comparing Inter alone with common emoji, reused flags and a newly
  introduced glyph every frame. It records warm frame cost, cold
  preparation and upload, and peak vector and staging bytes. The restart
  experiment measures mapped reads, writes, commits, resident memory and
  GPU re-upload, and checks both font and format invalidation. Keep the
  volatile vector cache. The monochrome batch keeps its shader and
  instance representation. The next rendering performance question is the
  cost of repainting a complex glyph at the same size.
  [Measurements and reproduction](measurements/gui-color-text.md)

The remaining Project 4 cleanup is to transfer the prototype’s unique
reference checks to the full-face suite and remove the prototype.

## Experiment. When does GPU shaping pay for itself?

After project 2, implement a compute prototype for the same Latin profile
and batch independent runs. Use the same validated font data, feature
selection and output contract as the CPU shaper. Measure two callers with
different needs. A Home field needs positions on the CPU for layout and
editing. A scene with many changing world-space labels can consume them
directly on the GPU.

**Acceptance criteria**

- Compare the prototype's glyph IDs, cluster mappings, advances and offsets
  against project 2 on every benchmark input before comparing timings.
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
