# The scene: a UI system for Garden

Garden's scene protocol draws boxes, outlines and text, and eases a
node's position. This plan turns it into a UI system: shapes with round
corners, strokes and shadows, spring motion, group opacity,
a free drawing canvas, effects, menus and text fields, with the program
asleep while any of it moves. The scene becomes a library that a
compositor runs for many programs and a program can run for itself. The
client library, `std.ui`, is rebuilt on it.

The model for paint and motion is [Rune](https://github.com/anomalyco/rune),
read at `e9233e3` on 2026-11-28 and at `aeba0986` on 2026-12-06. The
model for the canvas is Playbit Engine's, and for the behaviour of text
editing, scrolling and menus Archipelago's desktop UI.

Lines marked **Guess** are not checked against code or a measurement.
Section 6 lists what Rasmus decided on 2026-12-06 and what is open.
The record, the box and the gallery's first page are built (3.2, 3.3).
The steps of section 4 are what is not. Namespace names are proposals.

[Scene protocol](m4.md) · [Compositor on the GPU](m7.md#7-stage-b-the-compositor) ·
[Home and the kit](home.md#5-the-kit-stdui) · [Text](text_plan.md)

## 1) Where Garden stands

| Part | Today | Source |
|---|---|---|
| Node kinds | GROUP, BOX, TEXT, CELL, OUTLINE, GLYPH_RUN. A record is 192 bytes, in float units | `cell/scene.h` |
| Motion | A put's `curve` moves what it changes of a node: position, size, scroll, radii, colours. CSS's cubic curves and a spring by duration and bounce, in closed form on the display's tick. A scene at rest draws nothing, and a frame of motion alone tells no client | `std.scene.store.advance`, `std.math` |
| Geometry | Binary32 scene units. A unit is a half to four pixels | `std.paint` |
| Clip | Rectangles, which the walk trims each quad to, and a CELL node's rounded corners, a number in the instance | m7.md decision 29 |
| Renderer | One pipeline, 128-byte float instances: a box with radii, fill and border, a bitmap glyph, an outline. Glyph runs and emoji have their own paths | `std.paint` |
| Target | Premultiplied linear extended Display P3, `RGBA16Float` | m7.md 7 |
| Not drawn | Shadows, group opacity, a group's rounded clip | home.md 5 |
| Text | The program shapes runs and sends positioned glyphs. Editing is the kit's | `std.text`, `std.ui.latin` |
| Kit | Describe the window on change, by blocks, lay out within minimums and maximums, reconcile by key, send changed records. Lists that describe their rows in view, blocks kept by a version, boxes that move with their content and come in and go out (3.11) | `std.ui` |
| Structure | Three layers (3.1): the painter, the scenes with their resources and walk, and the host with its clients and protocol. A cell's scenes are named by index and share one table of resources | `std.paint`, `std.scene.store`, `std.scene.host` |
| Budget | 1,000 rects within a 4 ms compositor turn. The draw is 0.20 ms of it, and a frame of them 128,640 bytes of the GPU ring | m7.md 8, criterion 10 · [float records](measurements/ui-floats.md) |
| `std.wgpu` | Render and compute passes, textures as attachments. No texture-to-texture copy, no async pipeline creation | `src/std/wgpu/` |

A device error ends the compositor, since it sends nothing a client
chose but numbers it has checked (`std.scene.store.put`). This plan keeps
that property.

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

Three changes in Rune since the first read bear on this plan.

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
  frames and rests when nothing moves. Damage stays out of this plan.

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
    S["std.scene.store<br/>one tree: nodes, tracks, states,<br/>fields, walk, layer plan"]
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
  on the display, as today. This is the watch-style system that gets
  scene data from programs.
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
program gives the GPU up, both ends before it used either. That is
enough for a program that leaves all drawing to its worker. For both to
draw, the `gpu` cell needs a note that mints a second Channel under the
same cell: about 100 lines in `apps/gpu.c`, `cell/gpu.h` and `std.wgpu`
by a spike's estimate, with no change to `sv` or init (open question 3).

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

The inspector reads the scene, as it reads the compositor's tree today.
An agent then sees a field's text, an open menu and a hovered node as
what they are.

### 3.2 One draw vocabulary, in floats

A **draw** is a shape, a coverage and a paint (3.3), in `f32` scene
units. A **node** is a draw with an id, a parent, an order and a motion.
A **display list** is draws alone, in order. `std.paint` consumes both,
so a retained scene and a free drawing canvas share one painter and one
set of pixel tests.

Floats replaced whole units throughout, in records, instances and the
pointer's messages. Playbit Engine moved its canvas commands from
integer pixels to `f32` for the reason that matters here: a slow-moving
disc stepped by whole pixels. Floats also let a host scale a scene. The
record changed shape once, under the ring magic `RIN3`: a node is 192
bytes, of which five words are spare and zero. A spring's bounce took the
seventh and what a glyph run says the sixth. The steps below name the
rest: a box's blur, a group's opacity, an effect's id and seed. A field a
node's kind does not name is refused unless it is zero, so a client that
never knew a field never set it.

An instance is 128 bytes, so a part of `std.paint`'s 393,216 staged
bytes holds 3,072 instances in place of 6,144.

### 3.3 Shape, coverage, paint

| Axis | Values | Notes |
|---|---|---|
| Shape | Box (rect and four radii), outline resource, glyph run | A rect is a box of radius 0 |
| Coverage | Fill, stroke of a width, blur of a sigma | Stroke and blur are a box's. An outline and a glyph run are filled |
| Paint | Color, texture, effect, backdrop | See below |

A box carries a fill and a border together, because that pair is the
common case and costs one instance. A box's blur is its shadow, an
analytic Gaussian with no texture, and a shadow is a second draw.

A **texture paint** fills the shape with pixels that something else
made. Every source is the same paint, so each can be masked by any
shape:

| Source | Made by |
|---|---|
| Image resource | The client's bytes, as a box's image paint today |
| Layer | The scene, from a group that needs isolating (3.5) |
| Another scene | The host, as today's CELL node. The design's cell picture has round corners, which this gives |
| Canvas | A display list, or a cell's WebGPU surface (3.6) |

This is Playbit Engine's rule that a canvas is a texture usable wherever
a texture is, applied to every producer of pixels.

A box's coverage is one function per pixel: the area of the pixel the
box covers, round corners included, in closed form (m7.md 7,
"Coverage"). The walk still trims a quad to
its rectangular clip, so decision 29 holds. Each instance names at most
one rounded clip, which today is a CELL node's. A second rounded clip
around it makes the inner group a layer.

### 3.4 Motion and frames

A node's motion names a curve, a duration and a bounce. It applies to
every animatable field whose target this put changes: position, size,
scroll, radii and color. Opacity joins them with the scopes of 3.5.

- **Curves.** A spring by duration and bounce in closed form, and CSS's
  four cubic curves and the straight line.
- **Time.** The display's tick, so a frame that was missed is skipped
  and a tick's number still decides the picture.
- **Retarget.** A put to a moving node starts from the presented value,
  and a spring from the velocity too.
- **Enter.** A node put twice in one present, at its start pose and then
  at its target with motion. Records of one present apply in order, so
  this needed nothing new.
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

A GROUP moves, clips and scrolls its children. It gains opacity and a
corner radius for its clip.

```mermaid
flowchart TB
  G["group with opacity or a rounded clip"] --> Q{"needs a target?"}
  Q -- "opacity 1, or children<br/>do not overlap" --> I["inline: opacity multiplies<br/>each child's paint"]
  Q -- "opacity below 1 and<br/>children overlap" --> T["children into a pooled<br/>RGBA16Float target"]
  T --> K["one texture paint<br/>at the group's opacity"]
```

The decision is made on the snapshot's rows before anything is sent.
Targets come from a pool with a fixed byte limit. A scope the pool cannot
serve is drawn inline and the log says so. A frame with no isolated scope
makes no target and no extra pass.

### 3.6 The canvas

A canvas node shows pixels its program draws freely. It has two
producers.

- **A display list.** Draws in order, replaced whole. The scene paints
  them into the node's box, or into a texture when the node is masked or
  faded. This is the stateless path inside the retained tree: a chart, a
  game board or a code editor's text need no node per mark. Whether the
  list travels in the ring or in an object of its own is step 7's to
  settle.
- **A WebGPU surface.** The cell's own device draws into a texture the
  scene places. This is m7.md 11's surface node.

A canvas nests: a display list can name another canvas's texture as a
paint.

The spike read both hosts for the second producer and ran nothing. Each
stream has its own wire server and its own device, and devices share no
texture. **Guess**, the spike's: on the Mac `vzrun` makes IOSurfaces,
imports each into both devices as shared texture memory and injects the
textures under ids the two clients reserved, as the window's surface is
injected today, with a fence between the streams' frames. In the browser
one device for all streams gives sharing for nothing and gives up
isolation between them, and a copy per frame on the GPU keeps it. Until
then a WebGPU canvas reads back and sends an image: about 0.6 ms for
1 MiB and 9 to 20 ms for a full 2560 by 1600 window, from
[the buffer measurements](measurements/m7-a2-wgpu.md).

### 3.7 Effects

An effect is a paint: an id from a fixed catalog and four parameters,
checked like any field. `std.fx` holds the catalog. Each entry is a WGSL
`shade` function, a packer, a predicate that says whether it animates
and until which tick, and a declared cost per pixel.

- An effect is a pure function of pixel, parameters, time and seed, with
  integer hashes.
- An effect that draws nothing is not drawn, and one that does not
  animate does not keep the display ticking.
- A pipeline is built the first time its entry is drawn.

A shader a client wrote is not in this plan. Rune's element shaders are
the model if that changes.

### 3.8 Backdrop

A backdrop paint draws a function of what is beneath the node, a blur
first. What is beneath can be another cell's picture, so the pixels stay
in the scene's cell.

- A frame with a reader goes to an intermediate target and then to the
  surface, since a drawable cannot be copied from.
- The cut is the seam `std.paint.part` makes when its buffer fills.
- `std.wgpu` gains `copytexturetotexture`, and `host/web/wire.js` its
  handler.
- A reader applies its own opacity and is never isolated for it.

### 3.9 What the scene does without the program

The rule is the browser's: what a document declares, the engine does.
Motion is so by 3.4. Four more follow it.

**States.** A node may carry a second style for hover, for press and for
focus. The scene switches between them with the node's motion and tells
the program only of the click. A hover costs the program no turn. All
three are in ([the protocol](m4.md), "States"; `std.ui.Box`'s
`hover`, `pressed` and `keyed`, `std.ui.states`). A node is focused
while the field that has the keys is it or under its group.

**Scrolling.** A scroll group moves by the wheel with no round trip, as
today. The scene also draws its scrollbars and takes their drags
([the protocol](m5.md), "Scrollbars"). They show from a scroll until
the pointer leaves the group, since the scene has no clock but its
frames to hold them a while by.

**Text fields.** A text field is a node kind
([the protocol](m4.md), "Fields"; [its keys and pointer](m5.md),
"Fields"; `std.ui.field`). The scene shapes and draws its text and owns
the caret, the selection, undo and redo. One field of a host has the
keyboard, and the scene is where that is known. Section 3.10 says what
version 1 is and what it leaves room for.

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

### 3.10 Text fields

Version 1 edits plain text in one style, and is built. Each choice
below is made so that rich text is more data in the same field and not
a second kind of field. A chat composer and a Markdown editor are the
cases it has to reach.

| To define | Version 1, as built | How rich text extends it |
|---|---|---|
| Content | UTF-8 bytes in the scene, one style from the node: size, weight, color, line height, in Inter and the colour font the node names | A table of **runs** beside the bytes: a byte range and a style from a table the program sent. Paragraph styles are runs over whole lines. No tree |
| Who styles | The node's one style | The program sets runs with the revision they answer. A Markdown editor restyles on each change. Typed text takes the run at the caret |
| Things in the text | None | An attachment is one replacement character whose box is a node the program owns: an image, a mention, a chip |
| Shaping | `std.text` runs in the scene's cell, on the faces it has. The rows that show are shaped at each draw. Text that is only shown still arrives shaped | The same |
| Lines | One line, or many with wrap. A field has a box and scrolls inside it. The scene tells the height of its rows, and `std.ui` grows the box to a maximum | The same |
| Selection | One, as an anchor and a head with an affinity. A press, a word at the second, all at the third, and a drag by grapheme and by word, to the edge nearest the pointer | A list of selections |
| Keys | A fixed set: movement and deletion by grapheme, word, row and text, select all, cut, copy, paste, undo, redo, and the Emacs keys macOS has | The same |
| The program's keys | A rule and two flags, not a list a field declares: Enter submits a line and, with `ENTER`, a field of many; Command-Enter submits any; Escape, every chord the field has no use for, and Tab where the program has no other field in view that a press could reach are sent on as keys. No round trip decides, but a key sent on takes a turn of the program, and what is typed before the program acted is the field's still | Formatting chords are sent on the same way and answered with runs |
| Changes | The program is told no edit and `std.ui` keeps no copy. It hears FIELD when the field gets or loses the keys, when it becomes empty or stops being, and when its rows' height changes, and has the text in TEXT messages at a submit, a copy or a cut. A submit may take the text (`TAKE`), so that what is typed after it is the next text's | A program that restyles asks for the text, or CHANGED comes back with the runs |
| Setting | The program sends an edit of a byte range with the revision it read. The scene moves it past edits it made since, keeps what they put inside its range, and applies it, so an edit from elsewhere never loses a race with typing. One older than the last 32 edits, or whose range was typed into in more than eight places, is dropped with a line on the log | Runs are set the same way |
| Undo | In the scene, for the field that has the keys, grouped by word and by pauses in typing of 350 ms: 64 steps and 128 KiB of them, the oldest going first. A step is an edit, not a copy of the text. A program's edit of that field forgets the steps, and so does the keys' going to another field. A secret field keeps none | A step holds runs too |
| Focus | One field of a host has the keyboard. It moves by a press on a field, by Tab and Shift-Tab among the program's fields in view that a press could reach, in the order of their nodes, so not to one under a dialog, and by the program's request. A key held when the keys move types nothing into the field that has them next. A node shows a look for it (3.9) | The same |
| Clipboard | Plain text through the paste tickets the scene already carries: the program redeems a ticket and inserts, and is told a copy's or a cut's text | A second flavor with runs |
| Secret | A flag, of a field of one line: drawn as dots, no undo, no copy, and no text in the inspector's tree | The same |
| Limits | A length the field takes nothing past, a paste going in as far as it fits, and one line. 65,536 bytes and 4,096 rows a field, 8 fields a client, and 1,048,576 bytes of text worked over by the field puts and records of one present, past which they are refused: an edit shapes the text it is in | The run table has a limit too |

Left for a caller, each a row of the first design that nothing built
needs yet:

- **Edits told as operations**, in the scene's direction too: a filter
  as one types, a counter, collaborative editing. Until then a program
  that wants the text asks for it (`std.ui.ask`). The queue from the
  compositor to a program drops what it has no room for, so an edit
  told once could be lost for good: such a message needs the queue's
  rule changed first, or the text read in place from memory the two
  share, which today's capability rules do not allow (a program cannot
  give another cell a writable Memory, and a message of bytes carries
  no capability).
- **Proposals**: a field that asks before each edit.
- **Composition**: no host sends composed text.
- **A caret anchor**: a node placed at the caret or at a range.
- **A set of characters** a field takes, undo of the person's edits
  moved past a program's, and the caret's blink, which needs a clock
  the scene does not have while it rests.
- **Declared keys.** Tab moves between fields in the scene. Any other
  key a program acts on, Escape or a chord, reaches it a turn later,
  and what is typed in between is the field's: a field that says
  which keys end its turn would close that.
- **A row cache.** A draw shapes the rows that show, 75 µs for eight,
  and a typed character lays out its paragraph again: 0.2 ms in
  paragraphs of 600 bytes, 21 ms in one paragraph of 64 KiB. The
  pointer on one row costs that row's length too: a press shapes it
  three times, 15 ms in a row of 16 KiB
  ([measured](measurements/ui-fields.md)).

The keys, the selection's shape and the timings are Archipelago's text
editor's, where they were worked out.

**Collaborative editing** is not in version 1, and three choices above
are made for it. Edits are operations in both directions, which is what
an event graph in the manner of eg-walker records and replays. The scene
moves an incoming operation past its own later edits, a transform
between two straight lines of edits and no more, while the merge of many
writers stays with the program and Garden's store. Carets, selections,
anchors and runs are ranges that every operation moves, so another
person's caret is a run. The field's revision is a count between one
scene and one program. Versions of the document are the program's.

What a field is not, in any version: a document too large to hold in the
scene, several views of one buffer, or an editor with its own layout. A
code editor draws on a canvas and takes keys. Where the line falls is a
number to choose with a measurement.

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
- Text is Inter Variable at the design's one size, shaped in the
  program and sent as glyph runs: a line is shaped once and kept by
  its element's key while it says the same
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
would need closures that escape, which G's static stacks, no-recursion
rule and replaceable code argue against. States, fields and menus in the
scene leave few handlers to want.

Functions nested in a function that read and write its locals and
cannot outlive them would help in two places: a piece of a description
used twice in one window, and a control that takes more than one body,
such as a list with a row and an empty state. Goose's form fits G, since
a nested function there is a compile-time entity and every call stays
known to the compiler. HopHop's draft gives every function value a code
and a data pointer and calls through it, which hides the callee from the
stack sizing of docs/lang.md unless the compiler resolves it first. This
is a language change of its own and no step waits for it.

`sys.ui_gallery` shows every feature of the library with its controls.
It is each step's first caller, the place to tune details, and a test
whose frames are hashed.

## 4) Steps

Each step builds and runs and ends with a measurement entry where it
touches the compositor's turn, against
[the baselines](measurements/ui-baseline.md) of `tests/scenebench` and
Home's first frame on the Mac and the web host, as
[the float records'](measurements/ui-floats.md) does. The gallery is every
step's caller. Home follows its design in Figma, the file home.md names.

| Step | Change | Done when |
|---|---|---|
| 6 | Scopes (3.5): group opacity and rounded clip | Two overlapping half-opaque children under a half-opaque group give the composite's pixel. A frame without such a group makes no target |
| 7 | Canvas with a display list (3.6) | A gallery page draws a chart through it. The same list drawn by `std.paint` in the program gives the same pixels |
| 8 | `std.fx` and the effect paint (3.7), with one entry, a shimmer for Home's line that waits for an agent | The program sleeps while it runs. The display ticks only while it is shown. A tick's frame hashes the same on two runs |
| 9 | Canvas with a WebGPU surface | A small canvas works by readback first. Shared textures follow open question 4 |
| 10 | Backdrop (3.8) | It has no caller in the design and waits for one |

Steps 6 to 8 come next, in any order.

## 5) Left out, by name

- **Rich text and collaborative editing.** 3.10 leaves room for both.
  Rich text comes after the first apps are written on the library.
- **The input method's port** from the host to the scene, and what
  3.10 lists as left for a caller.
- **Gradients.** Playbit Engine's linear, radial, conic and mesh
  gradients are the model. They are paints and fit 3.3 when the design
  asks.
- **Blend modes, scale and rotation** of a group.
- **Group blur and masks by arbitrary content.** A shape masks a texture
  paint already. A mask drawn by other nodes is a second target.
- **Damage.** Whole frames and rest are the rule until a measurement
  says otherwise.
- **Asynchronous pipeline creation.** First use pays a cold compile on
  the frame until `std.wgpu` has the call.
- **Accessibility.** The scene is what an assistive tool would read. No
  step builds that.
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
- Menus are the host's, on surfaces. Text editing, hover states
  and transitions live in the scene, as a browser's do (3.9).
- Text fields as 3.10 has them. Rich text comes after the first apps.
  Collaborative editing comes later.
- The design is Home's in Figma. A gallery program is built, and it is
  `sys.ui_gallery`.
- This plan is a project of its own.

Decided by Rasmus on 2026-12-07:

- The kit's text is Inter Variable, as Home's design has it. The
  pixel-font labels the kit began with are gone.
- A glyph run says text in its payload, after its placements, a word
  of the node record saying how many bytes (`said_size`, docs/m4.md
  5): the inspector's tree reads what is on screen as text. The kit's
  first run of a row says the row.

Open:

1. **Where a field ends and a canvas begins** (3.10): the size a field
   holds. It is built at 65,536 bytes, where a typed character costs
   0.2 ms in paragraphs of 600 bytes and 21 ms in one paragraph of that
   size, and a press on one line of that size 59 ms where it is words
   and 0.35 s where it is brackets
   ([measured](measurements/ui-fields.md)).
2. **Nested functions in G** (3.11).
3. **A second GPU Channel for one cell** (3.1), so a program and its
   worker both draw.
4. **Texture sharing** for a WebGPU canvas (3.6): who may attach whose
   canvas, the fence's order across streams, RGBA16Float IOSurfaces, and
   whether Dawn's wire passes the native features. None of it is run.
