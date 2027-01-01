# The scene: a UI system for Garden

Garden's scene is a UI system: shapes with round corners, strokes and
shadows, spring motion, group opacity, a free drawing canvas, effects,
menus, text fields and images, with the program asleep while any of it
moves. The scene is a library that a compositor runs for many programs
and a program can run for itself. The client library, `std.ui`, is
built on it. This is its design.

The model for paint and motion is [Rune](https://github.com/anomalyco/rune),
read at `e9233e3` on 2026-11-28 and at `aeba0986` on 2026-12-06. The
model for the canvas is Playbit Engine's, and for the behaviour of text
editing, scrolling and menus Archipelago's desktop UI.

Section 5 names what is left out, and section 6 what Rasmus decided
and what is open.

[Scene protocol](m4.md) · [Compositor on the GPU](m7.md#7-stage-b-the-compositor) ·
[Home and the kit](home.md#5-the-kit-stdui) · [Text](text_plan.md)

## 1) The parts

| Part | What it is | Source |
|---|---|---|
| Node kinds | GROUP, BOX, CELL, OUTLINE, GLYPH_RUN, SURFACE, CANVAS. A record is 192 bytes, in float units | [std.scene.Node](../src/std/scene.g) |
| Motion | A put's `curve` moves what it changes of a node: position, size, scroll, radii, colours. CSS's cubic curves and a spring by duration and bounce, in closed form on the display's tick. A scene at rest draws nothing, and a frame of motion alone tells no client | `std.scene.store.advance`, `std.math` |
| Geometry | Binary32 scene units. A unit is a half to four pixels | `std.paint` |
| Clip | Rectangles, which the walk trims each quad to, and the rounded corners of a group that clips or of a CELL node, two of them a number in the instance | m7.md decision 29 |
| Renderer | One pipeline of the painter's own, 128-byte float instances: a box with radii, fill and border, an outline. An effect has a pipeline of its own, built when it is first drawn (3.7). Glyph runs and emoji have their own paths | `std.paint`, `std.fx` |
| Target | Premultiplied extended Display P3, encoded for composition and Mac presentation, linear for capture, `RGBA16Float` | m7.md 7 |
| Text | The program shapes runs and sends positioned glyphs. Editing is the kit's | `std.text`, `std.ui.latin` |
| Kit | Describe the window on change, by blocks, lay out within minimums and maximums, reconcile by key, send changed records. Lists that describe their rows in view, blocks kept by a version, boxes that move with their content and come in and go out (3.11) | `std.ui` |
| Structure | Three layers (3.1): the painter, the scenes with their resources and walk, and the host with its clients and protocol. A cell's scenes are named by index and share one table of resources | `std.paint`, `std.scene.store`, `std.scene.host` |
| Budget | 1,000 rects within a 4 ms compositor turn. The draw is 0.20 ms of it, and a frame of them 128,640 bytes of the GPU ring | m7.md 8, criterion 10 · [float records](measurements/ui-floats.md) |
| `std.wgpu` | Render and compute passes, textures as attachments. No texture-to-texture copy, no async pipeline creation | `src/std/wgpu/` |

A device error ends the compositor, since it sends nothing a client
chose but numbers it has checked (`std.scene.store.put`). Every part
below keeps that property.

## 2) What Rune shows

Rune turns its element tree into one flat list of 128-byte records in
painter order and draws most of them with one instanced pipeline. Every
shape is an analytic rounded rect. Borders, shadows and glows are
functions of the distance to it. Group opacity, blur and rotation are
scope records in the same list, and a scope gets an offscreen target only
when it needs one. Motion is closed-form tracks sampled at absolute time,
so view code never runs to animate. An effect is a record that holds a
place in painter order.

Rune is three models at three seams. Its API is immediate: a view
function runs when state changed and returns a fresh tree. Its runtime is
stateful: it keeps keyed nodes and reconciles the fresh tree into them.
Its GPU boundary is stateless: every drawn frame is a new flat list of
records, with caches beside it.

Rune's own plan is to move motion and paint to a render thread that owns
the presented tree. Garden already has that split, with a cell boundary
in it: the display owner holds every client's retained nodes and advances
their motion.

Three things in Rune at the second read bear on this design.

- **Element shaders** (`El::shader`, 2026-12-01). An element carries WGSL
  fragment source and up to 256 bytes of uniforms. The pipeline cache is
  keyed by a hash of the source. The shader samples only the element's
  own layer. Section 3.7 leaves it out.
- **A backdrop reader applies its own opacity**
  (`El::effect_applies_opacity`). A glass surface that fades inside an
  opacity layer reads that layer in place of the window behind it. Rune
  now lets such a slot skip the layer and take the opacity as a number.
  Section 3.8 adopts the rule from the start.
- **Partial frames for compositors.** Rune redraws only damaged
  rectangles and keeps the last frame in a texture. Garden draws whole
  frames and rests when nothing moves. Damage is left out (5).

## 3) The architecture

### 3.1 Three layers, three ways to run

The word for the middle layer is **scene**, not renderer. It holds what a
web browser holds for a document: the tree, its motion, hover and focus,
text being edited, the open menu. `std.paint` is the part that only
draws. A program has a scene. A compositor hosts many.

```mermaid
flowchart TB
  U["std.ui, in the program<br/>describe, lay out, reconcile"]
  subgraph lib["the scene, a library"]
    S["std.scene.store<br/>one tree: nodes, tracks, states,<br/>walk, layer plan"]
    P["std.paint<br/>draws to instances to passes<br/>on a view the caller owns"]
    F["std.fx<br/>effect pipelines"]
    S --> P
    S --> F
  end
  H["std.scene.host<br/>many scenes: mounting, surfaces,<br/>the ring protocol, input routing"]
  C["sys.compositor, sys.home<br/>display, input devices"]
  U -- "records, by a call" --> S
  U -- "records, on a ring" --> H
  C --> H
  H --> S
```

| Layer | Holds | Knows nothing of |
|---|---|---|
| `std.paint` | A list of draws becomes instances and passes. No state between frames but pipelines and textures | Nodes, time, clients |
| `std.scene.store` | One scene: retained nodes, their tracks and states, the walk and the layer plan. It takes records, input, a tick and a target view | Cells, tiles, the display, input devices |
| `std.scene.host` | A scene per client, mounting one in another, surfaces, the ring protocol, refusals, which scene the pointer and keys go to | Which display or window it draws on |
| `std.ui` | The program's side: description, layout, reconciling, a copy of what it needs of the scene's state | How anything is drawn |

The same scene runs three ways.

- **Central.** `spawn prog sys.compositor`: the host serves many clients
  on the display. This is the watch-style system that gets scene data
  from programs.
- **A worker of one's own.** `spawn cell std.scene.worker.serve`: a host
  for the one program that spawned it, which speaks to it as a
  compositor's client does, over channels it made. A full-screen app or
  a person's own desktop gets a cell for it on another core.
- **In the program.** A game calls the store, or only `std.paint`, in its
  own cell on its own surface.

`python3 tests/scene-modes.py` runs one scene the three ways and compares
the frame.

The worker has its program's GPU Channel. The `gpu` cell knows a client
by its own end of the Channel and has one stream a Channel, so the
program moves the intact GPU Mailbox to the worker, which opens it. That is
enough for a program that leaves all drawing to its worker. For both to
draw, the program would ask the `gpu` cell for a second Channel with
the note a compositor vouches for its client with (3.6,
`GPU_NOTE_MINT`). No program does, and none is run.

A worker cannot hold the Display. init lends it to the cell it started
in the display owner's place, and a send of it to another cell is
refused. Nor can a program hand its worker the boot endpoint init
speaks on: what init said before the move stays with the program. So
the display owner as a worker of Home's is not this worker, and a
worker with no window converts each frame into a Memory object its
program gave it. It has no display's tick then either, a cell's being
a Display's frames and a window's ticks, so it draws when its client
presents or asks for a frame, and a motion is then where the worker's
own clock has it. Drawing on the window of the Channel it was given,
at that window's ticks, waits for a run with a window.

The inspector reads the scene (`garden tree`). An agent sees a field's
text, an open menu and the node the pointer is over as what they are:
a glyph run with what it says, a surface, a node's name.

### 3.2 One draw vocabulary, in floats

A **draw** is a shape, a coverage and a paint (3.3), in `f32` scene
units. A **node** is a draw with an id, a parent, an order and a motion.
A **display list** is draws alone, in order. `std.paint` consumes both,
so a retained scene and a free drawing canvas share one painter and one
set of pixel tests.

Scene records and pointer messages carry fractional scene units.
The tree and hit testing keep those coordinates. To draw a box the
compositor rounds its four display edges independently to the nearest
device pixel. It uses the display origin after adding all parent
positions and scrolls. Two boxes that meet therefore share a pixel
edge during motion, even under different parents. It carries the
display origin and adds each box's extent in binary64 before rounding
either edge. The painter keeps both endpoints through clipping and
coverage, so a visible corner or border stays in place even when the
other edge is millions of units offscreen. A tie rounds toward
increasing display coordinates.

Each corner of a box or clip turns through three tangent quadratic
Béziers. The turn starts up to 1.308 radii from the vertex. Radii
are limited to half the shorter side. Each side shares its spare
length between the two turns in proportion to their radii.

The two halves of a turn meet the circle tangentially at 45 degrees.
Where two radii fill a side, the halves facing that side are exact
circular arcs. A disc is circular throughout. A capsule keeps a
90-degree arc at each tip and eases into the straight edges on either
side. A border's inner edge follows the same rule on the inset box
with the radius reduced by the border width.

Root client tiles, groups, embedded cells and canvases round their
four draw-clip edges by the same rule. A program painting a display
list rounds its supplied clip the same way. Rounded clips use those
edges with the original corner radii, limited to half the shorter
snapped side. The inspector and pointer use the fractional clip and
its original corners. A canvas or outline can therefore paint a pixel
where the inspector reports an empty intersection. An opacity group
includes partially covered outline pixels in its draw bounds.

The inspector picture draws a frozen frame at one pixel per scene
unit. The frame's display scale determines where its edges snapped.
Each edge maps separately into the picture's pixels, so a half-unit
edge on a 2× display remains halfway through a pixel in the picture.

A glyph run's `row_first` names a glyph run with the same parent in
the same scene. That run's display position plus its first placement
gives the row's starting x and baseline. The compositor rounds each to
a device pixel and shifts all the row's glyphs by the same amount,
including glyphs in later packets. A missing id, another kind of node
or another parent makes the run use its own first placement. A frame keeps its placement when a
group moves again or its first glyph run changes. Packet origins, the
row's shift and signed 26.6 glyph offsets are added in binary64 before
conversion to the painter's binary32 coordinates. A far-off packet
can therefore draw a glyph on screen at the same position as a packet
that starts there.

```mermaid
flowchart LR
    parent["Parent position and scroll"] --> origin["First placement on the display"]
    first["Row's first glyph run"] --> origin
    origin --> shift["Shift to nearest device pixel"]
    shift --> glyph["Draw each glyph"]
    packet["Packet position and shaped placement"] --> glyph
```

A node is 192 bytes under the ring magic `RIN3`. The last word holds
a group's blend mode. Its color's alpha gives the group opacity.
A field a node's kind does not name is refused unless it
is zero, so a client that never knew a field never set it.

An instance is 128 bytes, so a part of `std.paint`'s 393,216 staged
bytes holds 3,072 instances.

### 3.3 Shape, coverage, paint

| Axis | Values | Notes |
|---|---|---|
| Shape | Box (rect and four radii), outline resource, glyph run | A rect is a box of radius 0 |
| Coverage | Fill, stroke of a width, blur of a sigma | Stroke and blur are a box's. An outline and a glyph run are filled |
| Paint | Color, texture, effect, backdrop | See below |

A box carries a fill and a border together, because that pair is the
common case and costs one instance. A box's blur is its shadow, an
analytic Gaussian with no texture, and a shadow is a second draw.
A borderless color box with `NODE_PIXEL_SHADOW` holds horizontal offset,
vertical offset and nonnegative spread in the first three fields of
`source`. These are whole device pixels. The compositor snaps the box
edges first, then applies the offsets and spread. The spread also
grows each rounded corner. The blur stays in scene units.

Inter and Noto CJK glyphs in the scene share a 256 × 2,048 RGBA8 texture. A glyph
instance passes the first word of its curves and winding bands from
`std/paint.wgsl` to `coverage` in `std/outline/gpu.wgsl`. Adjacent
outlines on the same pipeline can then draw in one call, keeping their
order. The painter reuses an outline at any em size and retains up to
65 normalized weights per face and glyph ID. New outlines go into consecutive
rows. At the end of the texture allocation starts again at the top.
It submits any staged quads that still read rows before replacing them.
Only the new outline's rows are uploaded.
[Shared outline measurements](measurements/shared-glyph-outlines.md)

The compositor uses [Playbit Engine’s stem darkening](https://github.com/playbit/engine/commit/0d4cf03c86938b8c7c7d9d574f9bc0667a8f856d)
when choosing a variable font outline. It estimates the ink’s brightness
from its Display P3 channels after applying the transfer curve. Dark
ink gets more weight through 26 physical pixels per em. The adjustment
tapers to zero at 52 pixels. White ink keeps its weight. Only the
estimate clips channels to SDR. Compositing stays in extended encoded
P3. The frame’s scale and the adjusted weight determine which outline
is drawn, even in the inspector picture. The shaper’s advances, line
breaks and the weight in the scene stay unchanged.

Stock glyph runs name the SHA-256 of the exact sfnt bytes. The shaper
and the compositor each declare the two Noto faces by their verified range
IDs. The scene checks the stock glyph ID and weight, then the painter reads
the face it needs. If its own first chunk is unavailable, the painter draws
Inter’s regular missing glyph in the run’s color at each supplied placement.
A client may also register a COLRv1 face through its
existing scene resource channel. [Scene protocol](../src/std/scene.g)

| Stock face | Verified public range | Bytes | Licence |
|---|---|---:|---|
| Noto Sans CJK JP Variable | [Bze3zDRqjwKtyMATJdw3cxJzf6HDQV8QPjNNvpozVWww](https://blob.garden/Bze3zDRqjwKtyMATJdw3cxJzf6HDQV8QPjNNvpozVWww) | 36,174,296 | [SIL OFL 1.1](../tools/ui-assets/Noto-CJK-LICENSE.txt) |
| Noto Color Emoji | [CqKRnqi19A7QwsSDtzjNF9cCb6XswPJ1U2eieYH1LP6R](https://blob.garden/CqKRnqi19A7QwsSDtzjNF9cCb6XswPJ1U2eieYH1LP6R) | 5,038,236 | [SIL OFL 1.1](../tools/ui-assets/colr/LICENSE) |

The outline reader uses the face's cmap, variation axis and default metrics.
CJK uses cmap format 12 for both BMP and supplementary characters. When a
contour or its winding bands exceed the painter's fixed bounds, the painter
uses glyph zero from the same face. At the default weight, 21 CJK glyphs
exceed these bounds, including U+9F98. Ideographs use their Japanese forms.
An ideographic variation selector leaves the base form in place. Color emoji
keeps its COLRv1 paint graph.
[Verified range mappings](file_system.md#first-touch-of-a-public-range)

A **texture paint** fills the shape with pixels that something else
made. Every source is the same paint, so each can be masked by any
shape:

| Source | Made by |
|---|---|
| Image resource | The client's bytes, a box's image paint |
| Layer | The scene, from a group that needs isolating (3.5) |
| Another scene | The host, for a CELL node. The design's cell picture has round corners, which this gives |
| Canvas | A display list, or a cell's WebGPU surface (3.6) |

This is Playbit Engine's rule that a canvas is a texture usable wherever
a texture is, applied to every producer of pixels.

A box's coverage is one function per pixel: the area of the pixel the
box covers, round corners included, in closed form (m7.md 7,
"Coverage"). The walk still trims a quad to
its rectangular clip, so decision 29 holds. Each instance names at most
two rounded clips, a group's or a CELL node's, one inside the other. A
third around them makes the innermost group a layer (3.5).

### 3.4 Motion and frames

A node's motion names a curve, a duration and a bounce. It applies to
every animatable field whose target this put changes: position, size,
scroll, radii and color, a group's opacity among them (3.5).

- **Curves.** A spring by duration and bounce in closed form, and CSS's
  four cubic curves and the straight line.
- **Time.** The display's tick, so a frame that was missed is skipped
  and a tick's number still decides the picture.
- **Retarget.** A put to a moving node starts from the presented value,
  and a spring from the velocity too.
- **Enter.** A node put twice in one present, at its start pose and then
  at its target with motion. Records of one present apply in order, so
  this needs no record of its own.
- **Exit.** A flag on a put: the node goes when its tracks settle. A
  later put to that id cancels the exit.
- **Rest.** A track knows its settle tick. The scene draws nothing after
  the last one.
- **Frames on request.** A frame that holds only the scene's own motion
  tells no client. A client that draws per frame asks for the next one,
  as `requestAnimationFrame` does, and is told once. A present is still
  answered.

A `std.ui.Box` names a curve for its place, size, corners and colours,
and moves with what is in it: the library gives it a group of its own
(3.11).

### 3.5 Scopes and layers

A GROUP moves, clips and scrolls its children, clips them at its
corners' radii, and shows them at its opacity as one thing.

```mermaid
flowchart TB
  G["group with opacity, clipping or blending"] --> Q{"needs a target?"}
  Q -- "visible non-normal blend" --> D{"single hard pixel shadow,<br/>direct blend available?"}
  D -- "yes" --> B
  D -- "no" --> T
  Q -- "normal at opacity 1 or 0, under a group at 0,<br/>or at most 64 draws that show,<br/>no two overlapping" --> I["inline: the opacity multiplies<br/>each draw"]
  Q -- "rounded clip inside<br/>at most one other" --> R["inline: each draw names<br/>its two rounded clips"]
  Q -- "opacity between 0 and 1, under no<br/>group at 0, and two draws that show<br/>overlap or are more than 64" --> T["what is under it into a<br/>target of the frame's format"]
  Q -- "rounded clip inside<br/>two others" --> T
  T --> K["one texture paint in its place,<br/>at the group's opacity"]
  K -->|non-normal| B["combine with the current target once"]
```

The decision is made on the frame's rows before anything is sent
(`std.scene.store.closescope`). A draw that shows is one under no group
at 0, and a group in which none shows is no draw that shows either. A
frame has 16 rounded clips for its groups, a CELL node's apart from
them, and 8 targets of 64 MiB together, each kept from frame to frame
while its group's size stays within 64 pixels. They are every scene's,
first come in the order the nodes are drawn. A group past them is drawn
with a square clip, or with its opacity on each draw, or cut by the two
clips around it and not by its own corners nor those of a group in it.
What a group in it draws onto a target of its own keeps its clips there,
and the target is cut by those two alone, so a group in it whose own
rounded clip is inside two, in no other such target, is not cut by the
corners of its two. The log says each once. What a program draws stays
inside its CELL node's corners whatever the frame is short of: there
the node's corners and the nearer of the two cut it, and the target of
a group in its scene, each once, over what cut that group's things on
it. A target whose group's rounded clip is inside two others is as
large as what shows on it, and such a group in which nothing shows has
none: its corners cut the pointer all the same. A frame with no
isolated scope needs no group target or group pass.
[What a frame with scopes costs](measurements/ui-scopes.md)

#### Blending a group

Set `std.ui.Box.blend` to a `std.scene.Blend` such as `Multiply`. The box,
its shadow and its contents form one source. The compositor draws that
source in isolation and applies its opacity and outer clips once. The
backdrop is what the current target already holds under the group.
Inside another isolated group that means the earlier children of that
group. A blend mode changes neither input nor layout.

Normal uses premultiplied source-over. A visible group with any other
mode normally requires a picture even for one draw. For a group containing
only an unblurred pixel shadow, the blend shader can draw the box directly.
Up to eight such blends per frame can skip the group target, each within
the same 64 MiB size limit. Further blends and groups that need a picture
for nested rounded clips use the usual target budget. A top-level blend uses the
same readable frame texture as backdrop blur. At the group's place in
the draw order the painter finishes earlier draws, copies the affected
rectangle to a temporary texture, and replaces those destination pixels
with the result. No pixel comes back to the CPU. A group beyond the
picture limits or with a visible backdrop blur falls back to Normal
and logs the limitation.

The painter encodes straight linear Display P3 colors before applying
alpha and coverage. The transfer curve mirrors around zero and extends
above white. Source-over, group opacity and backdrop blur all operate on
premultiplied encoded components. Alpha stays linear. Half white over
black gives encoded 0.5 (linear 0.214). Image filtering still averages
premultiplied linear texels before encoding. On a Mac the compositor can
draw straight into a readable encoded P3 drawable, including when a blur
or blend samples earlier layers. Linear surfaces, the memory Display and
inspector captures still get a final conversion to premultiplied linear P3.

White at 50% opacity over an opaque black box leaves premultiplied
encoded RGB 0.5 and alpha 1. Over a clear scene it leaves the same
RGB with alpha 0.5. On the Mac’s direct `EdrP3` path the window
supplies black in the second case. Both pixels appear at encoded 0.5.
The inspector preserves the difference in alpha. Give the scene an
opaque fill when its background is part of the picture. See the
[Mac window comparison](measurements/mac-direct-p3.md#partial-coverage).

[W3C blend functions](https://www.w3.org/TR/compositing-1/#blending)
operate on straight encoded components in the overlap. Soft Light follows
Figma's choice of branches. For backdrop `b` and source `s`, it adds
`(2s − 1) × (D(b) − b)` to `b` below half source intensity, and
`(2s − 1) × b × (1 − b)` above it. Chrome uses the opposite branches. Color Dodge treats a source at
or above white as white unless the backdrop is at or below black.
Color Burn treats a source at or below black as black unless the
backdrop is at or above white. Plus Lighter adds premultiplied
values and saturates alpha, retaining color above one. Plus Darker
subtracts the product of the alphas from the sum of the premultiplied
colors, then floors at zero. Over an opaque backdrop that gives
`max(0, b + opacity × (s − 1))`. Coverage scales the subtraction too.

The gallery's **Blending** page compares the 18 modes six at a time.
Set the group to half opacity or swap the layers to see how order
affects each result. `tests.scene_scopes` checks the encoded group pixels.

### 3.6 The canvas

A canvas node shows pixels its program draws freely. It has two
producers.

- **A display list.** Draws in order, replaced whole. The scene keeps
  the list and paints it in the
  node's box, cut to it, in the batch its nodes are in, and a canvas of
  more than one draw under a group with an opacity is in that group's
  picture (3.5). This is the stateless path inside the retained tree: a
  chart, a game board or a code editor's text need no node per mark,
  and the inspector's tree has the canvas and none of its draws. A
  draw is a box of a color or a run of glyphs from a stock face. In a list,
  `row_first` names the current line's first glyph draw by its byte
  offset plus one. Zero or any other offset starts a new line at the
  draw's first placement. Boxes leave the line alone. Both list painters
  apply that line's shift through every packet. The list travels
  in the ring, one record of at most 256 KiB, and a client's lists are
  1 MiB together. An object of its own would need a capability, and an
  order with the ring's records that a record has by its place.
  **Debt:** a draw is a node's record, 192 bytes of which a box uses a
  third. A record of its own would let a list hold three times the
  marks.
  [What a chart costs as a canvas and as nodes](measurements/ui-canvas.md)
- **A WebGPU surface.** The cell's own device draws into a texture the
  scene places: a canvas shows the texture under its list's draws, the
  whole picture over its whole rectangle, when the program names the
  texture in a record of its own (`std.scene.NodeTexture`,
  docs/m4.md 3; `std.ui.image.show`, docs/home.md 5, "Images"). The
  program presents a picture when it has drawn one and the compositor
  draws a frame with it: no pixel is read back, no description is
  made, and neither waits for the other. A client has four such
  canvases at once and 64 MiB of them.
  **Debt:** a picture that comes has the compositor place the whole
  scene again. A canvas given another texture shows nothing for a
  frame when that texture's first picture is still being drawn.
  The inspector's tree does not say that a canvas has a texture. What
  a client's own device holds is not bounded by the scene's 64 MiB.
  [What a picture costs to pass](measurements/ui-shared-texture.md)

  A picture that is drawn once is an image instead: the program reads
  its texture back and sends the pixels, which a box shows and which
  it lets go by name when the next one is shown (`std.ui.image`).

A canvas is to nest: a display list names another canvas's texture as a
paint. A list currently draws boxes and stock glyph runs.

Each stream has its own wire server and its own device, and devices
share no texture. One IOSurface imported into both devices as shared
texture memory does not serve: Dawn's wire passes neither the memory
nor its access, a texture of shared memory is valid only between an
access's begin and end, and a client's commands are in no order with
another stream's. So each client has an ordinary texture of its own
device and the host copies the picture between them, through the
IOSurface on the Mac and through a canvas on no page in the browser,
where each stream keeps a device of its own (docs/m7.md 6, "Shared
textures"; docs/web.md). The two copies are the price, named there as
a debt.

The read back is measured: on the Mac 0.4 ms for 1 MiB and 3.2 ms for
a full 2560 by 1600 window at the least, 1.2 to 1.4 and 6.8 to 8.2 ms
the first time. The hash an image is named by costs more than that,
0.33 ms a mebibyte in the program and again in the compositor, which
checks it, and 6.4 ms a mebibyte in the browser tab.
[What an image costs](measurements/ui-images.md)

A program that is a compositor's client asks the compositor for a GPU
stream of its own (`std.scene.MsgGpu`, `std.ui.image.gpu`). Init gives the
`gpu` cell's Channel to the display's owner alone, so the compositor
vouches for its client to the `gpu` cell, which makes the stream and
answers the client (docs/m7.md 4, "A stream at a client's word"). The
answer brings a Channel's two ends, which a client's inbox of bytes
cannot take, so the ask brings the channel its answer comes on:
`sendraw` gives a channel's sending handle for that (docs/lang.md 2).
The gallery's image is drawn by a shader on such a stream and read
back, to the bytes its own fill makes, which it falls back to.

### 3.7 Effects

An effect is a paint: an id from a fixed catalog, four numbers and a
seed, checked like any field (`std.scene.EffectPaint`). A
box's fill and an outline glyph run may have one. `std.fx` holds the
catalog. Each entry is a WGSL fragment stage, which the painter's own
shader goes before, the ranges of its four numbers, a predicate that
says whether it changes with time, and a packer, which makes of the
numbers, the seed and the scene's time what the stage reads.

- An effect is a pure function of pixel, numbers, time and seed, with
  integer hashes where it needs noise. Time is the scene's tick, so a
  frame is a function of its tick and the program has no part in it.
  What an entry does in a time it does in the nearest whole number of
  ticks, so its frames come round again exactly.
- An effect that draws nothing is not drawn, and one that does not
  change with time, or does not show, does not keep the display
  ticking.
- A pipeline is built the first time its entry is drawn. The painter's
  bind groups serve it: their layout is written out, where it was the
  painter's pipeline's own.
- An entry's WGSL lives in a file named by a blob constant. The image
  carries it among its system assets. The painter uses a [small shader
  module](../src/std/paint/base.wgsl) for vertex stages, interior fills
  and pixel transfers. Shape and effect fragments add [the painter's
  coverage and shading code](../src/std/paint.wgsl) and outline coverage
  to that same source.

The catalog has one entry, a shimmer for what waits: bands of light
that go from left to right over the display, of which a shape shows
what falls on it. Where the bands are is the display's and no shape's
own, since a text is a glyph run a row and more, and a band of each
run's own would cross each row at its own place and pace.
`std.ui.shimmer` is the kit's block for it, with Home's lines that wait
for an agent as its callers.
[The catalog](../src/std/fx.g) ·
[Its pixels, and when a display ticks](../src/tests/scene_fx.g) ·
[What a shimmer costs](measurements/ui-effects.md)

Left for the entry that needs it: the tick an effect ends at, which a
shimmer has not; a cost per pixel, which nothing reads yet; an
outline, an image and a canvas's draw as an effect's shape.

A shader a client wrote is not built. Rune's element shaders are the
model if that changes.

### 3.8 Backdrop

A backdrop paint fills a box with a function of what the frame has
under it: a Gaussian blur of the deviation the node gives, with the
node's color over it (`std.scene.BackdropPaint`). What is
under a box can be another cell's picture, so the pixels stay in the
scene's cell.

- A reader samples the same encoded frame texture as a blend group.
- A reader cuts the frame's draws at the seam `std.paint.part` makes
  when its buffer fills. Staged draws go onto that texture. A picture
  of what is under the box is made on two textures of the painter's, a
  texel for 1 to 16 pixels a side: the mean, then a pass of the
  Gaussian along each axis. The box is one draw of the frame, which
  reads the picture.
- `std.paint.backdrop` stages each of these in a turn of the store's
  loop and sends nothing, so it adds no place where the loop suspends:
  a function that can suspend is compiled into each of its callers.
- The picture is sampled where it was drawn. `std.wgpu` has no copy
  from one texture to another, and `host/web/wire.js` no handler for
  one.
- A reader applies its own opacity and is never isolated for it: a
  group under which one shows has no texture, and its opacity is on
  each thing under it.
- Glass is opaque but for its fade. Its picture is the frame over
  black, as a display shows it, so nothing under it shows sharp where
  the frame has no alpha.

`std.ui.Box.backdrop` is the kit's field for it. The gallery's
Backdrop page is its caller: the design has none.
[The painter's turns](../src/std/paint.g) ·
[Its pixels, against the Gaussian](../src/tests/scene_backdrop.g) ·
[What glass costs](measurements/ui-backdrop.md)

Left for the caller that needs it: a blur that moves by a curve; the
things of a group after its reader as one texture, where each has the
group's opacity; more than 8 readers a frame; and a function of
what is beneath other than a blur.

### 3.9 What the scene does without the program

The rule is the browser's: what a document declares, the engine does.
Motion is so by 3.4. Three more follow it, a fourth is decided, and
text fields do not.

**States.** A node may carry a second style for hover, for press and for
focus. The scene switches between them with the node's motion and tells
the program only of the click. A hover costs the program no turn. Hover
and press are in ([the protocol](m4.md), "States"; `std.ui.Box`'s
`hover` and `pressed`, `std.ui.states`). Which field has the keys is
the kit's to know (3.10), and a field's box in its focused look is a
box the program describes so.

**Scrolling.** A scroll group moves by the wheel with no round trip.
At a limit its contents stretch under the pointer and spring back.
The compositor keeps that motion separate from the scroll position
reported to the client.
The scene also draws its scrollbars and takes their drags
([the protocol](m5.md), "Scrollbars"). They show from a scroll until
the pointer leaves the group, since the scene has no clock but its
frames to hold them a while by.

**Surfaces and menus.** A client's scene is placed by a host: in its
tile, or in the box of a mounted cell. A **surface** is a node of that
scene whose subtree the host draws above everything, from where the
node is in the tree: its parent is what it is anchored to. It is free
of its client's tile and of every clip but the display's, kept on the
display, gone with its parent and drawn wherever its client is. A host
has one chain of surfaces open at a time, as macOS has one menu chain:
opening one ends every surface it is not under, and a press outside or
Escape ends them all. The host owns that rule, the placement and what
the pointer and the keys do meanwhile (docs/m4.md 4, "Surfaces", and
docs/m5.md 4). The content is nodes.

- `std.ui.menu` is a menu on a surface, under the box that opens it or
  beside its row for a menu in a menu. Its look is its box's.
- A program that is its own OS puts surfaces directly.

Archipelago's menus on macOS are child windows of this kind.

**A selection of shown text** belongs to one `std.scene.NODE_SELECTABLE` group.
The compositor resolves a left drag against the shown frame, draws a box
behind each selected row and publishes its bytes on Command-C. A double-click
selects a word and a triple-click selects its source paragraph, including the
hard break. A drag holds the initial word or paragraph and includes whole
units on either side as the pointer moves across it. Highlight boxes follow
the displayed glyph positions, including separate intervals on the same
row. Copy preserves source byte order. Picking a
button keeps the press in the button. A press outside the group, a key
sent to a field or replacement of the group’s source clears the selection.
While the shown-text range is nonempty the compositor omits the boxes the kit
marked as field-selection backgrounds. The field retains its range and a typed
character replaces it. A selected hard line break draws a four-unit mark at the end of its row,
including an empty row. A pending frame can prepare new geometry. The display’s
acknowledgment retires a range whose source changed. While a surface chain
is open, only selection within an open surface can copy. Selection and copy
take no program turn.

```mermaid
flowchart LR
  G["Selectable group"] --> P["Indexed glyph runs in drawing order"]
  P --> R["Row carets and original UTF-8"]
  D["Pointer drag in the shown frame"] --> R
  R --> B["Draw boxes behind the selected rows"]
  R --> C["Publish the byte range on Command-C"]
```

**Text fields are the program's**, in the kit. A browser's rule holds
for what a document declares and the engine then owns. A field's text
is not that: it is in the program's memory before the field shows it
and it is the result of the program's work, a remembered address, a
rate that just changed, the cell of a table of a million rows that is
in view. A copy of it in the scene has to be filled, kept in step with
the program's and read back, by a protocol of revisions and edits
moved past each other, for one gain, that a typed character costs the
program no turn. The text stays where it is instead, the kit edits it
there, and a key in a field is a turn of the program (3.10).

### 3.10 Text fields

A field edits text that the program holds: the program hands the kit
its bytes and a small record of the field's state at each description,
and the kit edits them in place (`std.ui.field`, `std.ui.edit`).
Version 1 edits plain text in one style. Each choice below is made so
that rich text is more data beside the same bytes and not a second
kind of field. A chat composer and a Markdown editor are the cases it
has to reach.

| To define | Version 1 | How rich text extends it |
|---|---|---|
| Content | UTF-8 bytes in an array of the program's, and beside it a record the program keeps: the length, the selection, what the field is (one line or many, a secret). One style from the call: size, weight, color | A table of **runs** beside the bytes, the program's too: a byte range and a style. Paragraph styles are runs over whole lines. No tree |
| Who styles | The call's one style | The program's runs, which the kit moves with each edit. A Markdown editor restyles after a call that changed the text. Typed text takes the run at the caret |
| Things in the text | None | An attachment is one replacement character whose box is an element the program describes: an image, a mention, a chip |
| Shaping | `std.text` in the program, as for all of the kit's text. A row's shaped run is kept while the row says the same | The same |
| Lines | One line, or many with wrap. A field has a box and scrolls inside it: one line left and right to keep its caret in view, and the rows of many are a list, described for the rows in view and scrolled by the scene (3.11). It may grow with its rows to a maximum height. Where the rows break is kept for the fields in view and laid out anew, a paragraph at an edit | The same |
| Selection | One, as an anchor and a head with an affinity. Drag by grapheme, word and paragraph | A list of selections |
| Keys | A fixed set: movement and deletion by grapheme, word, row and document, select all, cut, copy, paste, undo, redo, and the Emacs keys macOS has | The same |
| The program's keys | Enter submits a line, and in a field of many lines either breaks the line or submits, as the field says, with Cmd-Enter and Shift-Enter the other. Tab moves the keys to the next field and Escape lets them go. The call says what happened; the program acts on it in the same turn | Formatting chords are the program's to read |
| Changes | None to tell: the text is the program's, and the call returns whether it was submitted. A program that filters or completes rewrites its text after the call | The same |
| Setting | The program writes its bytes and the length and says that it did by the field's version, a number it changes, as `memo`'s is. `std.ui.set` does the three. The kit reads no text to see whether it changed: at another version the rows are laid out anew, the selection is kept within the text and the field's undo steps undo nothing. Next, when a caller wants it: a set that tells the range it changed, the text's common start and end left out, so that an append lays out its own paragraphs and the selection and the steps move with the text | Runs are set the same way |
| Undo | In the kit: one list of steps for the window's fields, each step its field's. An undo in a field takes out that field's last step, whichever field had the keys or was edited since. Typing is grouped by pauses of 350 ms. A step is an edit, the bytes it took out and put in, not a copy of the text. A program with its own undo reads those chords before the field does | A step holds runs too |
| Focus | One field of a window has the keys. It moves by a press, by Tab in the order the fields are described, and by the program's request | The same |
| Clipboard | The program's: the field hands it the text of a copy or a cut and the ticket of a paste, and the program puts in what the clipboard answers | A second flavor with runs |
| Composition | The Mac input method sends a mark, a decision or a cancellation independently of keys. The kit draws the mark underlined and commits a decision as one paste. The sender receives the focused field kind and the caret rectangle on its aligned, scrolled row. On the Mac, the field handles editing shortcuts while the input method is active. | The same |
| Secret | A flag: drawn as dots, nothing of it shaped or said to the scene, so it is in no inspector's tree, and no undo step is kept of it. A picture shows the dots | The same |
| Limits | The length of the program's array, to 64 KiB a field, and 4,096 rows. At that size a key is tens of microseconds in text of paragraphs and a frame and more in one paragraph of all of it ([measured](measurements/ui-fields.md)), so the numbers stand until open question 1 is answered. Control characters are refused, a line feed too in a field of one line | The run table has a limit too |
| Caret anchor | A focused field sends its local caret box. When a scroll group inside that field moves within the rows already described, the kit sends the moved caret box without describing the field again. The compositor clips it to the field in the shown frame and sends the box to the input method for its candidate window. | A range anchor serves a link’s popover |

The keys, the selection's shape and the timings are Archipelago's text
editor's, where they were worked out.

**What a key costs.** A key in a field is a turn of the program: the
kit edits the bytes, lays out the paragraph the edit is in and
describes the window, of which the kept blocks and the rows out of
view are not run (3.11). [Measured](measurements/ui-fields.md): 23 to
40 µs of editing in 64 KiB of short paragraphs, and 18 to 19 ms where
the 64 KiB are one paragraph.

After a large multiline field is set or resized, the kit measures the
paragraphs in view and the list's overscan first. It estimates the
remaining height and refines it over subsequent descriptions, adjusting
the scroll when rows above the view change height. [First-view timings
and limits](measurements/ui-text-slices.md)

**Collaborative editing** is not in version 1. With the text in the
program there is no second copy to keep in step: an edit from
elsewhere is the program writing its own bytes between two
descriptions, and the merge of many writers is the program's and
Garden's store's. What the kit then needs is how the positions moved,
so that the caret, the selection and the undo steps follow an edit
from elsewhere where version 1 resets them: a call that tells the
field an edit as a range and a length. Another person's caret is a
run.

What a field is not, in any version: a document too large to hold in
one array and lay out whole, several views of one buffer, or an editor
with its own layout. A code editor draws on a canvas and takes keys.
Where the line falls is a number to choose with a measurement.

### 3.11 The client library

The wire keeps a retained tree in the scene. That copy is what lets the
scene move, scroll, hit-test, rescale, inspect and keep drawing a paused
or busy program without asking it.

On top of it `std.ui` is immediate and stateful, as Rune's library is:
the program describes its window when state changed, the library lays
it out, reconciles by key and sends what differs. Layout stays in the
program, with text it only shows shaped there for measuring. G's
trailing blocks are statically bound (docs/lang.md), which is enough to
give that API structure ([the kit](home.md#5-the-kit-stdui)):

- A container takes its children as a block: `std.ui.box b { ... }`.
- A list takes a block per row and runs it only for rows in view:
  `std.ui.list`. Its rows are one height. Rows of their own heights, a
  conversation's, are still described whole.
- A keyed block whose version did not change is not run, and its nodes
  stay: `std.ui.memo`. A text in it keeps its shaped line.
- Text uses the kit's face chain at the design's one size, shaped in the
  program and sent as glyph runs. Elements share a shaped line while its
  UTF-8 bytes and normalized weight match. A wrapped line keeps its row
  boundaries at one width
  ([the kit](home.md#5-the-kit-stdui), "Text").
- A box with a curve is a group of its own in the scene and moves with
  what is in it. It says where it comes in from and goes out to, and
  the scene takes it when it has gone (3.4). **Debt:** a box shown
  again while it goes out comes in anew beside the one going. The wire
  lets a put take a going node back, but the kit frees a going node's
  key at once, since nothing tells it when the scene has taken the
  node. Taking it back needs the kit to keep such nodes by key for as
  long as the motion lasts, by its own count of the time.
- A box's size stays within a minimum and a maximum.

A control's call still returns what happened to it. Handlers as values
would need closures that escape, which G's lexical storage, no-recursion
rule and replaceable code argue against. States and menus in the scene,
and fields whose call returns what happened, leave few handlers to
want.

Functions nested in a function that read and write its locals and
cannot outlive them would help in two places: a piece of a description
used twice in one window, and a control that takes more than one body,
such as a list with a row and an empty state. Goose's form fits G, since
a nested function there is a compile-time entity and every call stays
known to the compiler. HopHop's draft gives every function value a code
and a data pointer and calls through it, which hides the callee from the
stack sizing of docs/lang.md unless the compiler resolves it first. This
is a language change of its own and nothing here waits for it.

`sys.ui_gallery` shows every feature of the library with its controls.
It is each feature's first caller, the place to tune details, and a
test whose frames are hashed (`tests/ui-gallery.py`).

### Who manages windows

**G4 experiment.** Imagine a classic desktop with two overlapping
windows. I drag Sketch by its caption. The drawing comes along. I
drag inside the paper and draw a line. I switch to a tiling shell
and keep drawing in the very same client.

The desktop chooses a **window manager**. The manager draws the title
bar, border, controls and resize handles as ordinary scene nodes. It
places the client's scene inside the frame. Changing position, size
or stacking order is an edit to the manager's scene. The compositor
clips and draws the result, reports size changes and routes input
against the frame actually shown. It enforces focus and grabs.

```mermaid
flowchart LR
  M["Home or a tiler"] -->|"Frame, controls and content bounds"| C["Compositor"]
  V["Sketch"] -->|"Paper and strokes"| C
  C -->|"Press on the caption"| M
  C -->|"Press on the paper"| V
  C -->|"Composed frame"| D["Display"]
```

Let the desktop choose which connection the compositor admits as
manager. A client cannot claim that role by calling itself Home.
Today [the host](../src/std/scene/host.g) already gives one client
(`BOOT_CLIENT_HOME`) exclusive use of `CELL` nodes and focus requests.
[`std.ui.show`](../src/std/ui.g) embeds a client's picture. Without
a designated client the host tiles. Use these operations first. A
second window tree, drawing protocol or Bedrock `Manager` object
would duplicate much of that machinery.

The manager can arrange, obscure and focus clients on this display.
Choose it accordingly. It needs no raw Input, access to another client's
ring, inspection rights or power to stop a cell. Route a close request to the program
that owns the view. Treat a missing manager separately from a desktop
configured for tiling. Today [losing the manager](../src/std/scene/host.g)
falls back to tiling. In the experiment, clear stale focus and grabs
and withhold client presentation and input until the new layout is
shown. Never reveal a hidden window merely because the shell exited.

Today a `CELL` names a numeric cell. Before relying on independent
replacement, bind each placement and focus request to a live client
connection. Reuse the host's incarnation and generation checks. Test
slot reuse, a late request from the old manager, overlapping frames,
clipping, pointer capture across a drag and keyboard focus after resize.
Compare memory, idle wakeups, frame time, input latency and time to
the first usable frame after replacing the shell. Keep the
[display recovery](system.md#one-desktop-recovery) test separate.

### A desktop in a window

**G4 experiment.** I edit Home's snapping rule, run my draft and
drag two windows together inside the resulting window. I can pause,
inspect, fault and restart the inner window server from the outer
desktop. The editor, keyboard shortcut to leave the preview and
controls to stop it stay outside the subtree under test.

```mermaid
flowchart LR
  D["Outer desktop"] -->|"One window, size and routed input"| H["Inner scene host"]
  H -->|"One clipped presentation"| D
  M["Draft manager"] -->|"Layout inside that window"| H
  A["Test client A"] -->|scene| H
  B["Test client B"] -->|scene| H
```

First try the same manager and two ordinary clients with a
[supplied window](#a-supplied-window) as the output. Reuse scene
embedding or a worker rendering to a surface. Compare what each lets
us replace independently. A manager running as a client of the outer
compositor alone does not test a changed inner host.

Limit management to the inner clients. Keep the physical Display,
raw Input and outer focus policy outside. Route coordinates through
resize and clipping. Test dragging across the edge, losing focus
during capture, stale input after restart and an unresponsive inner
host. Close the preview and recover its cells, buffers and loans.
Measure frame latency, idle work and memory. Run the same test layout
offscreen. No second Bedrock or cloned system disk should be needed.

### A supplied window

The transferable part of a window is a connection to the compositor.
The client [opens its window](../src/std/ui.g) on that connection,
maps a new ring, asks for its size and describes frames. The ring,
the borrowed view of its bytes and the kit's input and layout state
stay in the client. A program can do all this without holding the
Display or the Input device.

The [scene host](../src/std/scene/host.g) accepts one ring per client.
It associates frames, resources and input with that lifetime. Closing
a Channel alone cannot establish that a client ended. On replacement
give the new client a fresh connection. Preserve the generation checks
for work in flight as the old client retires. The desktop can
keep showing the same logical window. [Replacing a view](system.md#replace-a-view)
needs no operation to reset a ring.

**G composition experiment.** Today the kit sends encoded
[`scene.Up`](../src/std/scene.g) bytes and attaches capabilities with
`sendraw`. The host receives `host.Up` with typed optional attachments.
The [two-view Sketch demo](running.md#sketch-with-two-local-views)
constructs the latter Channel directly and repeats the kit's setup
and presentation code. Try one public G connection with a typed
request writer and a scene message reader. Keep the declaration in
the protocol library so clients need no host implementation.

- Put the operation tags in the agreed message declaration. Use
  ordinary Channel transfers for the ring, images and GPU reply writer.
  Check attachment rights and lifetime, refusal and progress under
  backpressure. A typed send can wait where `sendraw` fails immediately.
- Exercise the same kit calls for a desktop assembled in G and a
  client launched by init. Keep [native test peers](../tests/scene.h)
  working. Test resize, pointer order, frame acknowledgement, resource
  release, clipboard input, GPU replies and replacement with a frame
  outstanding. Delete duplicate records and manual slot encoding as
  their last callers move.

### Icons on first use

The first [`ui.icon`](../src/std/ui.g) in a window description builds
the [atlas](../src/std/ui/icons.g) as one ordinary image. The kit keeps
its name for the connection. Repeating the description, changing ink
or removing and restoring an icon uses that same name. A program with
no reachable icon call omits the builder and its data. A reachable
call that never runs costs no atlas allocation or transfer.

For example, a File icon first described in frame five needs its
64×64 tile even if the ring fills halfway through that frame.

```mermaid
flowchart LR
    I[File icon] -->|First use| A[RGBA8 image and hash]
    A -->|Remote| S[Send resource before writing the ring]
    A -->|Local Home| H[Install resource before applying nodes]
    S --> P[Image paint names the hash]
    H --> P
    I -->|Later uses| P
```

The remote scene receives the resource before any present that can
drain the ring. Home's display coroutine takes the image from the same
description as the nodes. The kit drops its Memory handle when the
final frame is acknowledged. The scene holds the image until the
client goes away. [First-frame and first-icon measurements](measurements/ui-icons.md)

### Outline collections

**M4 production design.** Draw [stock and application icons](home.md#icons-as-outlines)
through the same [contour painter](../src/std/paint.g) and coverage shader
as text. Give each immutable collection its own texture. Leave shaping,
weight, metrics and the dynamic glyph cache alone. The [collection study](measurements/outline-collections.md)
found no consistent frame saving from grouping alternating icons and
labels. Preserve paint order. Revisit bindings only on evidence from
a target GPU.

**One shape lookup.** Preserve the [vector sender](../src/std/ui/vector.g).
A single drawing starts at word zero. Its implicit directory has one
entry at offset zero. The [generator](shared-code.md#generated-data)
writes an explicit directory only for two or more drawings.

- Read the first little-endian u32 of the 256-texel-wide RGBA8Unorm
  texture. A [single drawing's first band header](../src/std/outline.g)
  encodes a list offset of at least 19 words, so its value is at least
  19 × 512 = 9,728. Preserve the original validation and row padding
  rules. Only shape index zero is valid.
- Values 3–257 introduce N + 1 absolute word offsets for N = 2–256
  drawings. The first offset equals the directory length. Consecutive
  offsets delimit the exact words from `outline.prepare`. Band and
  curve addresses stay relative to each drawing. The final offset
  excludes zero padding to the next row boundary.
- Reject other prefixes, including the study's two-word singleton
  directory. A prefix only selects framing. Validate each drawing
  with the same band and curve checks. Hash the entire padded image.
  Keep names, design boxes and placement metadata in the kit.
- Reuse the 192-byte node's `rowfirst` word for the zero-based OUTLINE
  index. Keep its GLYPH_RUN meaning and require zero elsewhere.
  The node supplies rectangle and ink. The 56-byte descriptor, painter
  and shader need no icon fields. [Opening a connection](m4.md#opening-a-connection)

**Admission and lifetime.** Follow the [first-use order](#icons-on-first-use)
for one collection per connection. Install locally or send before the
first referring put, even across a partial present. Keep the name when
a frame omits the icons. Release the sender's pending handle at final
acknowledgement. A reachable but unused set costs no allocation or traffic.

1. Validate dimensions and byte limits before mapping. Snapshot remote
   bytes and check every sender's hash. Bound both count and total work.
   Allow up to 5,135 words per drawing and 5,137 texture rows per
   collection. For an explicit directory check that it fits
   before reading offsets. Require strictly increasing ranges, exact band
   consumption within each slice and canonical final padding. Reject
   cross-shape references, extra rows and out-of-range indices.
2. Validate geometry once per immutable entry. Store the drawing count
   and one start offset per drawing. A singleton has count 1 and start
   0. An explicit directory contributes its first N offsets. Discard
   the final end after validation. Share one binding and upload for
   identical content and descriptor. Keep independent sender holds,
   slot and byte charges. Check ownership, kind and index before
   replacing a node. Drop the temporary geometry mapping after upload.
3. Resolve the offset when placing a row. Snapshot the binding and offset
   together so an old frame survives sender departure and slot reuse.
   Retire through ordinary last release and last use. The start table
   occupies the same metadata area as a colour font's base glyph bitset.
   The u32 offset fits beside the i32 resource index in each placed row.

```mermaid
flowchart LR
    A["Sender A"] -->|"Hash and charge"| R["One verified collection"]
    B["Sender B"] -->|"Same hash and descriptor, separate charge"| R
    R -->|"One upload"| T["Texture"]
    R -->|"Index below count selects start"| S["Placed row with first word"]
    T -->|"Binding for this frame"| S
    S -->|"Rectangle, ink, binding and offset"| P["paint.contour"]
```

**Acceptance.** Compare complete artwork against [today's atlas](measurements/ui-icons.md)
in local Home and remote clients. Include a dense file list, a mixed
desktop, no icons, late first use, repeated descriptions, size and ink
changes, two senders, release in either order, reacquisition and a stale
snapshot. Check identical pixels against individual outlines. Report
slot use, mapped and uploaded bytes, binds, draws, first submission,
acknowledgement and warm frame time separately. The [41-shape trial](measurements/outline-collections.md)
used placeholders in Home and cannot establish full-set quality or cost.

### Node payloads

**M4 plan.** The [store](../src/std/scene/store.g) owns what can change.
Each frame owns the glyph bytes it showed. Motion history is useful only
while a transition runs. Keep the [state operations](m4.md#outline-and-state-changes)
and capacity of each client independent of these storage choices.

**Leave unused pages alone.** The `nodes` buffer starts empty and
`styles` starts with no fields set. Neither needs a startup clear.
`make` appends valid Group records. Deletion and reuse still reset
the node and its looks.
In the [payload study](measurements/scene-payload.md) this alone saved
23.30 MiB resident at Home's third frame with the same 106 MiB startup
grant. At full text capacity it saved just 441 pages of 4 KiB each.
Use this change as the baseline for further experiments. A capacity
limit needn't force a write to every page at startup.

#### Retained values

If a smaller fixed layout matters, prefer the study's `direct` layout.
Index a separate 256-byte slot by node. The kind already distinguishes
a validated glyph packet from two box crop rectangles. Keep two compact
state tags and two independent inks outside the slot. Even a full packet
can need both inks. This removes `Style`, `styled`, separate crop storage
and redundant value clears. It saved 1,344 KiB linked and 248 more
resident pages in Home. The standalone compositor's grant fell from
94 to 92 MiB. Home's stayed at 106 MiB. Defer the layout change for now.

Sample the old look before mutation. Pick press before hover, then check
eligibility and crop bounds against the current paint. A dormant press
can mask hover. Preserve transparent black, clearing a held state and
same-kind paint changes. Clear tags on kind change, deletion and reuse.

The [dense array study](measurements/scene-dense.md) kept only live
glyph packets and boxes with crop overrides together per scene. Moving
the last slot into a hole requires an owner index and a repair on
removal. This saved 6.97 MiB over direct when cycling through every ID
with one live glyph, but only 28 KiB in Home and no startup blocks.
Defer that machinery unless clients routinely scatter a small live set
across many IDs. Avoid a general allocator. Keep canvas lists separate.
Lists and glyphs can fill their budgets together and sharing adds
scratch space and copying.

#### Frozen frames

An edit can replace text without changing the node's lifetime. Selection,
drawing and inspection must still agree on the original bytes, even
after deletion and reuse. Never borrow them from the live slot or ring.

```mermaid
flowchart LR
    A["Glyph 17"] -->|"Freeze Documents"| B["Frame A"]
    A -->|"Edit and freeze Downloads"| C["Frame B"]
    B -->|"Documents"| D["Selection and inspection of A"]
    C -->|"Downloads"| E["Draw B"]
```

Keep inline rows for now. Packing saved only 24,560 linked bytes across
both snapshots. It touched substantially fewer pages with seven scenes
of boxes, but saved none at full text capacity. Revisit if representative
frames justify it. In that case, append packets in walk order to each
frame's own bounded array. For glyphs use `Placed.first` as a byte offset and
`textsize` as the length. Outlines keep their word offset. Reconstruct
the zero-padded 504-byte inspector record at [publication](../src/sys/desktop.g).
Reset the cursor when that frame is reused. No reference counting is needed.

#### Active motion

Keep the current pose on the node. In a lively scene `advance` examines
all 4,096 IDs. Compare indexing just the active nodes with also moving
start values, velocities and tracks into dense per-scene records.
The latter occupy 344 bytes per node today. All nodes can move together.
Count exits even with no track and handle cancellation and subtree
deletion during a tick. Preserve scrollbar activity, interrupted motion,
scroll overrides, period changes, hidden scenes and quiet idle frames.
Retire the scans in `advance` and `setperiod` only if the simpler traversal
pays for maintaining the index.

## 4) What it costs

Each part has a measurement entry against
[the baselines](measurements/ui-baseline.md) of `tests/scenebench` and
of Home's first frame, on the Mac and the web host:
[the three layers](measurements/ui-split.md) ·
[float records](measurements/ui-floats.md) ·
[motion](measurements/ui-motion.md) ·
[scopes](measurements/ui-scopes.md) ·
[the canvas](measurements/ui-canvas.md) ·
[images](measurements/ui-images.md) ·
[a client's GPU stream](measurements/ui-gpu-stream.md) ·
[shown textures](measurements/ui-shared-texture.md) ·
[effects](measurements/ui-effects.md) ·
[the backdrop](measurements/ui-backdrop.md) ·
[states](measurements/ui-states.md) ·
[scrollbars](measurements/ui-scrollbars.md) ·
[menus](measurements/ui-menus.md) ·
[fields](measurements/ui-fields.md) ·
[shaping and wrapping text](measurements/ui-text.md) ·
[the library](measurements/ui-library.md) ·
[Inter](measurements/ui-inter.md).
Find [current results](measurements/current/) under `scene-` and `ui-`.

The baselines were taken twice: on a shared Mac, where the entry gives
the load beside each series, and
[on a quiet one](measurements/ui-baseline-quiet.md), in a window too,
with the tree that has every part here beside the tree before any of
them. A quiet Mac draws a frame more slowly than a busy one, so a
part's figures compare with those of its own sitting. Home's first
frame in a tab was not taken again on the quiet Mac.

Home follows its design in Figma, the file home.md names. That design
has no canvas, no image or texture of a program's and no backdrop: the
gallery is the one caller of each.

## 5) Left out, by name

- **Rich text and collaborative editing.** 3.10 leaves room for both.
  Rich text comes after the first apps are written on the library. Formatting
  lives beside the text. A change in face, size, axes or shaping features
  starts a new shaping run.
- **Text layout.** Large fields lay out paragraphs in slices on the UI cell.
  A separate layout worker would need an idle-cell memory measurement.
  Soft hyphens, automatic hyphenation and dictionary line breaks remain open.
- **Text rendering.** The painter draws unhinted outlines. A cache of glyph
  coverage at a fixed size would need a measured gain over outlines and a
  memory budget. A blinking caret needs a repeating scene motion so the
  program can sleep between edits.
- **Other input methods.** Garden’s hardware input method, text replacement and a web composition sender remain open. The Mac sender is described in [the runner](vzrun.md).
- **Reading aloud and dictionary lookup** for a selection of shown text (3.9).
- **Undo among several people, and changes of focus as undo steps.** A
  person's undo should take out that person's own edit and leave what
  another typed since. The steps are edits and say whose field they
  are of, which is what both need.
- **Gradients.** Playbit Engine's linear, radial, conic and mesh
  gradients are the model. They are paints and fit 3.3 when the design
  asks.
- **Scale and rotation** of a group.
- **Group blur and masks by arbitrary content.** A shape masks a texture
  paint already. A mask drawn by other nodes is a second target.
- **Damage.** Whole frames and rest are the rule until a measurement
  says otherwise.
- **Asynchronous pipeline creation.** First use pays a cold compile on
  the frame until `std.wgpu` has the call.
- **Accessibility.** The scene is what an assistive tool would read.
  Nothing builds that.
- **Shaders a client wrote**, and **lighting**.

## 6) Decisions and open questions

Decided by Rasmus on 2026-12-06:

- The scene owns motion and effect time. It is a library that a
  compositor or a program runs (3.1).
- A retained tree in the scene, an immediate library with state above
  it, and a canvas for free drawing (3.11).
- Floats.
- A frame that holds only motion tells no client. Frames on request.
- A fixed effect catalog for now. A canvas with a 2D producer and a
  WebGPU producer (3.6).
- Menus are the host's, on surfaces. Hover states and transitions
  live in the scene, as a browser's do (3.9).
- Rich text comes after the first apps. Collaborative editing comes
  later.
- The design is Home's in Figma. A gallery program is built, and it is
  `sys.ui_gallery`.

Decided by Rasmus on 2026-12-07:

- The kit starts its font chain with Inter Variable, as Home's design specifies. The
  pixel-font labels the kit began with are gone.
- A glyph run says text in its payload, after its placements, a word
  of the node record saying how many bytes (`said_size`, docs/m4.md
  5): the inspector's tree reads what is on screen as text. The kit's
  first run of an ordinary row says the row. The indexed runs of a selectable group say their text in drawing order.

Decided by Rasmus on 2026-12-08:

- A program says that it wrote a field's text, by a version as
  `memo`'s is, and a setter does that for it (3.10, "Setting").
- Undo outlives focus (3.10, "Undo").
- Composed text is an event of its own. Garden has its own input method
  and text replacement on hardware and takes a host's where it runs
  under one. A key carries the text it made, as Playbit Engine's
  keyboard event does (3.10, "Composition").
- Shown text is selectable where a flag says so, and the scene holds
  that selection (3.9).
- Baselines, bounds and the x where a line starts are on device pixels,
  always, with the glyphs' shaped spacing preserved (3.2).
- Text editing lives in the program, in the kit, and not in the scene:
  the text a field shows is in the program's memory already and is the
  result of the program's work (3.9, 3.10).

Decided by Rasmus on 2026-12-09:

- A compositor's client gets a GPU stream of its own from the `gpu`
  cell, which mints one at the compositor's word. The language changes
  first, so that the ask can bring the channel its answer comes on
  (3.6).
- A canvas shows a texture its program draws, now and not when a
  program first needs one (3.6). A client shows the texture of a
  stream it vouched for and of no other, which the `gpu` cell keeps.

Open:

1. **Where a field ends and a canvas begins** (3.10): the size a field
   holds. Built to 64 KiB and 4,096 rows, where one
   paragraph of 64 KiB costs a key more than a frame.
2. **Nested functions in G** (3.11).
3. **A second GPU Channel for one cell** (3.1), so a program and its
   worker both draw. The `gpu` cell's note for it is there (3.6) and
   has no such caller.
